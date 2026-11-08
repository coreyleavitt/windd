# device_contention_e2e: RFC-0002 s14, lock contention end to end, on the host,
# elevated. A PowerShell child holds a file on the fixture's volume open while
# windd writes the disk, then the volume; both runs must retry the lock through
# lockplan's whole schedule, name the child in the exit-2 message, and write
# nothing.
#
# Fixture: F, New-FormattedVhd's NTFS VHD (64 MiB, WINDDFIX, known.bin), mounted
# with a letter. The child (`pwsh -File holder.ps1`) opens F:\held.bin for READ
# with FileShare.ReadWrite, writes its pid to a ready file and waits for a quit
# file: a plain file handle on the volume, which is what FSCTL_LOCK_VOLUME
# refuses (access denied or a sharing violation; the access mode of the handle
# does not matter, so a read-only holder blocks the lock as a writer would, and
# cannot change a byte). If a read-only holder ever stopped blocking the lock,
# the first vector fails with the code and the trace it saw.
#
# Vectors, for `of=disk:N` and for `of=vol:X`:
# - exit 2;
# - the message names the child's image (pwsh.exe) and its pid, and held.bin's
#   NT path;
# - the trace shows every attempt of the schedule (12 `lock` lines, attempt=1..12
#   on the volume's GUID path), then one `holders` line with found >= 1, and no
#   dismount, flush, update or unlock;
# - the volume is still mounted under its letter with its label, and known.bin
#   reads back;
# - no byte was written: the whole disk's hash, by Read-PhysicalDisk (plain
#   ReadFile on the disk device), is the same before and after. The volume's
#   cache is flushed and left to settle before the first hash, so NTFS's own
#   lazy metadata writes from the format are not mistaken for windd's.
#
# Each run takes about 15 s of backoff (lockplan's backoffTotalMs) plus the walk.
# The child is ended through the quit file, then killed, in the finally.
#
# The runners and trace helpers are copies of device_guard_e2e.ps1's (New-TracePath,
# Complete-Run, Invoke-Windd, Get-Field, Get-TraceLine, Get-Hash, Read-PhysicalDisk,
# Set-FixtureWritable, Wait-FixtureVolume, New-RandomImage), as that script's are
# of device_write_e2e.ps1's: the two gates' copies had already diverged in
# signature, so lifting them into a module was left for a slice of its own
# rather than touching two passing gates here. One line per vector; ends with
# DEVICE-CONTENTION-E2E: PASS.
$ErrorActionPreference = 'Stop'

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  [Console]::Error.WriteLine('device_contention_e2e: this script must run from an elevated shell')
  exit 1
}
. "$PSScriptRoot\New-FixedVhd.ps1"

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$exe = Join-Path $repo 'bin\windd.exe'
Import-Module "$PSScriptRoot\WinddBuild.psm1" -Force
Assert-WinddBuild -Exe $exe -Repo $repo | Out-Null
$results = Join-Path $repo 'testresults'
[IO.Directory]::CreateDirectory($results) | Out-Null

$failures = 0
function Vector([string] $name, [bool] $ok, [string] $detail = '') {
  if ($ok) { Write-Host "ok   $name" }
  else {
    Write-Host "FAIL $name $detail"
    $script:failures++
  }
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('windd-contention-' + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($tmp) | Out-Null
$seq = 0
$maxAttempts = 12     # lockplan.maxAttempts: backoffMs.len + 1

# ---------------- running windd ----------------

function New-TracePath([string] $label, [string] $dir = '') {
  $script:seq++
  if (-not $dir) { $dir = $tmp }
  $trace = Join-Path $dir ("trace{0}.txt" -f $script:seq)
  $env:WINDD_TRACE = $trace
  [pscustomobject]@{ Path = $trace; Seq = $script:seq; Label = $label }
}

function Complete-Run($t, [int] $code, [string] $output, [string] $stderr) {
  Remove-Item Env:\WINDD_TRACE -ErrorAction SilentlyContinue
  $lines = @()
  if (Test-Path -LiteralPath $t.Path) {
    $lines = @(Get-Content -LiteralPath $t.Path | Where-Object { $_ })
    $safe = ($t.Label -replace '[^A-Za-z0-9._-]', '_')
    Copy-Item -LiteralPath $t.Path -Destination (Join-Path $results ("device_contention_e2e_{0:D2}_{1}.trace" -f $t.Seq, $safe)) -Force
  }
  [pscustomobject]@{ Code = $code; Output = $output; StdErr = $stderr; Trace = $lines }
}

# The exe itself, stdout and stderr merged. Stdin is the pipe the empty string
# arrives on, never a console, so a prompt that is reached is refused and no
# vector can block waiting for a typist.
function Invoke-Windd([string] $label, [string[]] $WinddArgs, [string] $Exe = '', [string] $Cwd = '', [string] $TraceDir = '') {
  if (-not $Exe) { $Exe = $script:exe }
  $t = New-TracePath $label $TraceDir
  if ($Cwd) { Push-Location -LiteralPath $Cwd }
  $out = ''
  $code = -1
  try {
    $out = '' | & $Exe @WinddArgs 2>&1 | Out-String
    $code = $LASTEXITCODE
  } finally {
    if ($Cwd) { Pop-Location }
    $r = Complete-Run $t $code $out ''
  }
  $r
}

# ---------------- reading the trace and the disk ----------------

function Get-Field([string] $line, [string] $key) {
  foreach ($part in $line -split '\s+') {
    if ($part.StartsWith("$key=")) { return $part.Substring($key.Length + 1) }
  }
  $null
}

# The leading comma keeps a one-line result an array.
function Get-TraceLine($run, [string] $prefix) {
  , @($run.Trace | Where-Object { $_.StartsWith($prefix) })
}

function Get-Hash([byte[]] $b) {
  [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($b))
}

# The first $Length bytes of \\.\PhysicalDriveN, by plain ReadFile on the disk
# device: an oracle that shares no code with windd.
function Read-PhysicalDisk([int] $Number, [long] $Length) {
  $buf = New-Object byte[] $Length
  $fs = New-Object IO.FileStream("\\.\PhysicalDrive$Number", [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite, 1)
  try {
    $got = 0
    while ($got -lt $Length) {
      $n = $fs.Read($buf, $got, [Math]::Min(1MB, $Length - $got))
      if ($n -le 0) { throw "short read from PhysicalDrive$Number at $got" }
      $got += $n
    }
  } finally { $fs.Dispose() }
  , $buf
}

# Online and writable, or the guard's verdict is offline/read-only, which it
# ranks ahead of fixed. The identity is checked before and after.
function Set-FixtureWritable([string] $Path, [int] $Number, [uint64] $SizeBytes) {
  Assert-VhdDisk -Path $Path -DiskNumber $Number -SizeBytes $SizeBytes
  $d = Get-Disk -Number $Number
  if ($d.IsOffline) { Set-Disk -Number $Number -IsOffline $false }
  if ($d.IsReadOnly) { Set-Disk -Number $Number -IsReadOnly $false }
  Assert-VhdDisk -Path $Path -DiskNumber $Number -SizeBytes $SizeBytes
  $d = Get-Disk -Number $Number
  if ($d.IsOffline -or $d.IsReadOnly) { throw "disk $Number is still offline=$($d.IsOffline) readonly=$($d.IsReadOnly)" }
}

function New-RandomImage([string] $path, [int] $seed, [int] $length) {
  $b = New-Object byte[] $length
  [Random]::new($seed).NextBytes($b)
  $b[510] = 0; $b[511] = 0        # never an MBR signature: Windows must keep seeing a raw disk
  [IO.File]::WriteAllBytes($path, $b)
  , $b
}

# The mounted volume on disk $Number: Path, GUID, DriveLetter ("E:" or $null),
# Root ("E:\" or the GUID path). Waits up to 30 s and assigns a letter when the
# attach lost it.
function Wait-FixtureVolume([int] $Number) {
  $deadline = [DateTime]::UtcNow.AddSeconds(30)
  $v = $null
  while ([DateTime]::UtcNow -lt $deadline) {
    $v = Get-Partition -DiskNumber $Number -ErrorAction SilentlyContinue | Get-Volume -ErrorAction SilentlyContinue |
      Where-Object { $_.Path } | Select-Object -First 1
    if ($v) { break }
    Start-Sleep -Milliseconds 250
  }
  if (-not $v) { throw "timed out waiting for a volume on disk $Number" }
  if (-not $v.DriveLetter) {
    try {
      Get-Partition -DiskNumber $Number | Where-Object { $_.Type -ne 'Reserved' } |
        Add-PartitionAccessPath -AssignDriveLetter -ErrorAction Stop
    } catch { Write-Host "note: could not assign a drive letter: $($_.Exception.Message)" }
    $v = Get-Partition -DiskNumber $Number | Get-Volume | Where-Object { $_.Path } | Select-Object -First 1
  }
  $letter = if ($v.DriveLetter) { "$($v.DriveLetter):" } else { $null }
  [pscustomobject]@{
    Path = $v.Path
    Guid = [regex]::Match($v.Path, '\{[0-9a-fA-F-]+\}').Value
    DriveLetter = $letter
    Root = if ($letter) { "$letter\" } else { $v.Path }
    Label = $v.FileSystemLabel
  }
}

# ---------------- the holder ----------------

# The child's script: open $Path for read, sharing read and write, say the pid,
# hold until $Quit appears. Its own exit closes the handle.
$holderScript = Join-Path $tmp 'holder.ps1'
@'
param([string] $Path, [string] $Ready, [string] $Quit)
$fs = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
try {
  [IO.File]::WriteAllText($Ready, "$PID")
  while (-not (Test-Path -LiteralPath $Quit)) { Start-Sleep -Milliseconds 200 }
} finally { $fs.Dispose() }
'@ | Set-Content -LiteralPath $holderScript -Encoding utf8

$quitFile = Join-Path $tmp 'quit'
$holder = $null

function Start-Holder([string] $path) {
  $ready = Join-Path $tmp 'ready'
  Remove-Item -LiteralPath $ready -ErrorAction SilentlyContinue
  $p = Start-Process -FilePath 'pwsh' -NoNewWindow -PassThru `
    -ArgumentList @('-NoProfile', '-NonInteractive', '-File', $holderScript, $path, $ready, $quitFile)
  $null = $p.Handle
  $deadline = [DateTime]::UtcNow.AddSeconds(30)
  while (-not (Test-Path -LiteralPath $ready) -and [DateTime]::UtcNow -lt $deadline) {
    if ($p.HasExited) { throw "the holder exited with $($p.ExitCode) before it was ready" }
    Start-Sleep -Milliseconds 100
  }
  if (-not (Test-Path -LiteralPath $ready)) { throw 'the holder did not report ready in 30 s' }
  $saidPid = [int] (Get-Content -LiteralPath $ready -Raw).Trim()
  if ($saidPid -ne $p.Id) { throw "the holder says pid $saidPid, Start-Process says $($p.Id)" }
  $p
}

# One contended run: the assertions above, for the target $spelling.
function Test-Contended([string] $name, [string] $spelling, [int] $disk, $vol, [string] $image, [long] $diskBytes, [string] $knownPath, [byte[]] $knownBytes, [int] $holderPid) {
  Write-VolumeCache -DriveLetter $vol.DriveLetter.TrimEnd(':') | Out-Null
  Start-Sleep -Seconds 2
  $before = Get-Hash (Read-PhysicalDisk $disk $diskBytes)
  $r = Invoke-Windd $name @("if=$image", "of=$spelling", '--allow-fixed', '--yes')
  $after = Get-Hash (Read-PhysicalDisk $disk $diskBytes)
  $out = $r.Output.Trim()
  $locks = Get-TraceLine $r 'lock '
  Vector "$name`: exit 2 (a read-only holder blocks the lock)" ($r.Code -eq 2) "code=$($r.Code) output=$out trace=$($r.Trace -join ' | ')"
  Vector "$name`: the message names pwsh.exe ($holderPid)" ($out.Contains("pwsh.exe ($holderPid)")) "output=$out"
  Vector "$name`: the message names held.bin by its NT path" ($out -match '\\Device\\HarddiskVolume\d+\\held\.bin') "output=$out"
  Vector "$name`: the message says the volume is in use" ($out.Contains("$($vol.DriveLetter) is in use")) "output=$out"
  $attempts = @($locks | ForEach-Object { [int] (Get-Field $_ 'attempt') })
  $vols = @($locks | ForEach-Object { Get-Field $_ 'vol' } | Sort-Object -Unique)
  Vector "$name`: $maxAttempts lock attempts traced, 1..$maxAttempts, on $($vol.Path)" `
    ($locks.Count -eq $maxAttempts -and ($attempts -join ',') -eq ((1..$maxAttempts) -join ',') -and $vols.Count -eq 1 -and $vols[0] -eq $vol.Path) `
    "locks=$($locks -join ' | ')"
  $holders = Get-TraceLine $r 'holders '
  $found = if ($holders.Count -eq 1) { [int] (Get-Field $holders[0] 'found') } else { -1 }
  Vector "$name`: one holders line for $($vol.Path) with found >= 1" ($holders.Count -eq 1 -and (Get-Field $holders[0] 'vol') -eq $vol.Path -and $found -ge 1) "holders=$($holders -join ' | ')"
  Write-Host "     $($holders -join ' | ')"
  $after12 = @($r.Trace | Where-Object { $_.StartsWith('dismount') -or $_.StartsWith('flush') -or $_.StartsWith('update') -or $_.StartsWith('unlock') })
  Vector "$name`: no dismount, flush, update or unlock" ($after12.Count -eq 0) "trace=$($after12 -join ' | ')"
  Vector "$name`: no byte written (whole-disk hash unchanged)" ($before -eq $after) "before=$before after=$after"
  $now = Get-Volume -DriveLetter $vol.DriveLetter.TrimEnd(':') -ErrorAction SilentlyContinue
  Vector "$name`: the volume is still mounted as $($vol.DriveLetter) with label $($vol.Label)" ($null -ne $now -and $now.FileSystemLabel -eq $vol.Label) "volume=$now"
  $known = try { [IO.File]::ReadAllBytes($knownPath) } catch { $null }
  Vector "$name`: known.bin reads back" ($null -ne $known -and (Get-Hash $known) -eq (Get-Hash $knownBytes)) "read=$($null -ne $known)"
}

$fVhd = Join-Path $tmp 'f.vhd'
try {
  $fBytes = 64MB
  $f = New-FormattedVhd -Path $fVhd -SizeBytes $fBytes
  $mf = Mount-TestVhd -Path $fVhd -ReadWrite
  $nf = $mf.Number
  Set-FixtureWritable $fVhd $nf $fBytes
  $vf = Wait-FixtureVolume $nf
  if (-not $vf.DriveLetter) { throw 'the fixture volume has no drive letter; the vectors need one' }
  Write-Host "fixture: disk $nf, volume $($vf.DriveLetter) $($vf.Path)"
  $knownPath = Join-Path $vf.Root $f.KnownFile
  $heldPath = Join-Path $vf.Root 'held.bin'
  [IO.File]::WriteAllBytes($heldPath, [byte[]](1..4096 | ForEach-Object { [byte]($_ -band 0xFF) }))
  $image = Join-Path $tmp 'image.bin'
  $null = New-RandomImage $image 1401 4MB

  $holder = Start-Holder $heldPath
  Write-Host "holder: pwsh.exe $($holder.Id) holds $heldPath for read"

  Test-Contended 'disk target' "disk:$nf" $nf $vf $image $fBytes $knownPath $f.KnownBytes $holder.Id
  Test-Contended 'volume target' "vol:$($vf.DriveLetter.TrimEnd(':'))" $nf $vf $image $fBytes $knownPath $f.KnownBytes $holder.Id
} catch {
  Write-Host "FAIL exception: $($_.Exception.Message)"
  Write-Host $_.ScriptStackTrace
  $failures++
} finally {
  Remove-Item Env:\WINDD_TRACE -ErrorAction SilentlyContinue
  if ($holder) {
    try { Set-Content -LiteralPath $quitFile -Value 'quit' } catch { }
    if (-not $holder.WaitForExit(5000)) {
      try { & taskkill.exe /T /F /PID $holder.Id | Out-Null } catch { }
    }
  }
  try { Dismount-TestVhd -Path $fVhd } catch { Write-Host "warning: could not detach ${fVhd}: $($_.Exception.Message)" }
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

if ($failures -gt 0) { Write-Host "DEVICE-CONTENTION-E2E: FAIL ($failures)"; exit 1 }
Write-Host 'DEVICE-CONTENTION-E2E: PASS'
