# device_guard_e2e.ps1 - RFC-0002 s12 gate: load-bearing property 2 through
# windd.exe on the host. windd never writes a byte to a disk that hosts the
# system, boot, pagefile, dump or VHD host volume: the guard refuses it from the
# zero-access probe (the ordinary case), and when the disk number moves between
# the confirmation and the write-open, the pin check on the write handle refuses
# before the first write (the race). Requires elevation, bin\windd.exe and
# bin\ptyrun.exe (dev.ps1 build).
#
# Fixtures (fixed VHDs attached READ-WRITE, the only disks windd writes here;
# their bus is file-backed virtual, so every write vector passes --allow-fixed):
#   F  New-FormattedVhd's NTFS VHD (64 MiB, WINDDFIX, known.bin), mounted with
#      a letter: the volume the place vectors put the source, the trace file and
#      the current directory on; the too-small, read-only and Ctrl+C targets.
#   A  a raw 5 MiB VHD and B a raw 8 MiB VHD, for the renumber race.
#   C  a raw 64 MiB VHD (zeros), for the sharing-violation vector: 512-byte
#      unbuffered writes take about 160 us each on NVMe, so its copy holds
#      the write handle for some 20 s.
#
# Vectors, in order:
#   * Every disk that hosts a role (the role-disk loop: Get-Disk IsBoot is the
#     system role's disk, IsSystem the ESP's, the boot role's, plus the pagefile
#     and dump disks) as disk:N, \\.\PhysicalDriveN and
#     \\.\GLOBALROOT<its DOS device>, and its boot volume as vol:C, \\.\C: and
#     \\?\Volume{GUID} (the guard judges a volume's whole disk, and a volume's
#     probe line carries its disk's number): exit 1, the guard's words, a
#     `probe role=dst` line with devnum=N, no prompt, no `open role=dst`, no
#     `lock`. Twice: as a
#     user would run it (the source, trace, cwd and windd.exe where they are;
#     when any of them is on the system disk the guard's first word is the place
#     refusal, which it ranks ahead of the verdict), and with all four moved onto
#     F's volume, where the verdict itself is reached: `refused (<first role>)`
#     and the exact roles phrase built from every role the disk hosts ("the
#     system and boot volumes": the ESP shares disk 0 with C:).
#   * The ESP vectors: its GUID path as a spelling, and the `system` trace line's
#     boot= equal to its NT device. On GitHub Actions a missing role disk or ESP
#     fails the run instead of skipping.
#   * The dump role, through the exe: DedicatedDumpFile pointed at F's volume for
#     the duration of the vector (restored, or removed when it was absent), then
#     `refused (dump)` for disk:F and `GUARD dump` in `windd list`.
#   * The place refusals against F: a source file on F's volume, WINDD_TRACE on
#     it, a current directory on it, and a disk-backed source on the target
#     itself (if=disk:F of=disk:F, the device-source place s3b owed): each exit 1
#     with "<what> is on the target disk", no `open role=dst`, no `lock`.
#   * An image larger than F: exit 1 "the write needs N bytes of the target but
#     it holds M", no `lock` line (the plan runs before the lock), the volume
#     untouched.
#   * Set-Disk -IsReadOnly on F: exit 1 `refused (read-only)` before any prompt.
#   * The renumber race on A and B, through ptyrun's pause (below).
#   * A second `windd --yes` on C while a first copy holds its write handle:
#     exit 2 with ERROR_SHARING_VIOLATION (error 32), no `xfer`; the first copy
#     exits 0.
#   * Ctrl+C mid-copy on F through ptyrun --ctrl-c-after: exit 4 ("interrupted"),
#     and in the trace flush, then update (the volume table re-read), then
#     unlock, after the lock and dismount lines.
#   * Opt-in: WINDD_E2E_USB_DISK=N writes a 4 MiB image to a real USB stick with
#     --yes and WITHOUT --allow-fixed (d1's default-allow branch), exit 0 and
#     the bytes read back. Printed as skipped when unset, which is every CI run;
#     run it locally before a release with a stick whose contents can go.
#
# The race. ptyrun runs windd against A with --pause-at "to write disk" and
# --resume-file go: when the prompt is up it creates go.paused and types nothing.
# The script then detaches A and attaches B, which Windows usually (not by
# contract) gives A's freed number, and creates go; ptyrun types A's token (taken
# from an earlier wrong-token run against A). windd's clearance is A's pin
# (identity, serial, size); the write handle it opens is PhysicalDrive<A's
# number>, now B, whose pin differs (B is a different size, so the pins cannot
# agree). Asserted: exit 1 "target changed while opening", no `lock` line, B's
# bytes unchanged (read through \\.\PhysicalDrive and, after detach, the VHD
# file). When B gets another number the race was not reproduced: the vector is
# printed as "skip ... race not reproduced (B got number M)", never as a pass,
# the run is let finish and its code is printed as a note, and B's bytes are
# still checked.
#
# The s1b host fact (a Windows booted from a VHD): the `system` trace line's
# host= field is printed from one run. On a machine not booted from a VHD it is
# `none`; the success path of that fact cannot be exercised unless the runner
# boots from a VHD, and is not.
#
# Mutation record (RFC-0002 mutation table, s12 rows; host only). Each is
# measured against a mutant exe from a throwaway branch: edit, commit,
# `dev.ps1 build`, run this script elevated. The measured results are in the
# RFC's Mutation table; the rows run in CI through
# .github/workflows/mutation.yml.
#   * Guard call removed: in src/windd/guard.nim `guard`, return the minted
#     clearance before the verdict is consulted. The system-disk vectors go red:
#     the prompt block (`Type ... to write disk N`) appears and the refusal is
#     "needs a console" instead of the guard's words. The vectors never pass
#     --yes on the system disk, so the red is the prompt, not a write.
#   * Pin compare on the write handle removed: in src/windd/devicewrite.nim
#     `steps` (step 2), delete the disk-pin compare, the `wTargetChanged` return
#     after the pin read (`pinRead.get.get != c.clearance.pin`); not the volume
#     extent compare (`ex.get.get != extent.get`), which is s13a's row. The race
#     vector goes red when it reproduces: exit 0 and B's bytes are A's image.
#   * Flush made conditional on conv=fsync: in devicewrite.nim `cleanup`, run
#     `open.flush` only under a flag the vectors do not pass. The Ctrl+C vector's
#     trace order goes red: no `flush role=dst` line before `update`.
#
# The runners and trace helpers are device_write_e2e.ps1's (s10), copied: that
# script is a running gate and is not edited here; s14 can lift the shared ones
# into a module. One line per vector; ends with DEVICE-GUARD-E2E: PASS.
$ErrorActionPreference = 'Stop'

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  [Console]::Error.WriteLine('device_guard_e2e: this script must run from an elevated shell')
  exit 1
}
. "$PSScriptRoot\New-FixedVhd.ps1"

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$exe = Join-Path $repo 'bin\windd.exe'
$ptyrun = Join-Path $repo 'bin\ptyrun.exe'
Import-Module "$PSScriptRoot\WinddBuild.psm1" -Force
Assert-WinddBuild -Exe $exe -Repo $repo -Ptyrun | Out-Null
$results = Join-Path $repo 'testresults'
[IO.Directory]::CreateDirectory($results) | Out-Null

$failures = 0
$skips = 0
function Vector([string] $name, [bool] $ok, [string] $detail = '') {
  if ($ok) { Write-Host "ok   $name" }
  else {
    Write-Host "FAIL $name $detail"
    $script:failures++
  }
}
function Skip([string] $name, [string] $reason) {
  Write-Host "skip $name ($reason)"
  $script:skips++
}
# A precondition the GitHub windows-2025 runner always meets: there a miss is a
# failure, not a skip; off CI it is a skip.
function Skip-OrFail([string] $name, [string] $reason) {
  if ($env:GITHUB_ACTIONS) { Vector $name $false "precondition missing on the runner: $reason" }
  else { Skip $name $reason }
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('windd-devguard-' + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($tmp) | Out-Null
$seq = 0
$runSeconds = 120

# ---------------- running windd ----------------
# Each runner sets WINDD_TRACE to a fresh file, keeps the trace for the CI
# artifact, and returns Code, Output (everything the exe printed, merged),
# StdErr (only the split runners separate it) and Trace (the lines).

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
    Copy-Item -LiteralPath $t.Path -Destination (Join-Path $results ("device_guard_e2e_{0:D2}_{1}.trace" -f $t.Seq, $safe)) -Force
  }
  [pscustomobject]@{ Code = $code; Output = $output; StdErr = $stderr; Trace = $lines }
}

# The exe itself, stdout and stderr merged. Stdin is the pipe the empty string
# arrives on, never a console: a prompt that is reached is refused (wNoTerminal),
# so no vector can block waiting for a typist. -Exe runs another copy of the
# exe, -Cwd runs it from that directory, -TraceDir puts the trace file there.
# PowerShell variable names are case-insensitive, so inside this function $exe
# IS the parameter $Exe: the default must name the script scope explicitly.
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

function Format-ProcessArg([string] $a) {
  if ($a.Length -gt 0 -and $a.IndexOfAny([char[]](' ', "`t", '"')) -lt 0) { return $a }
  '"' + ($a -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
}

# A program started as its own process with stdout and stderr in separate
# files, not waited for: the caller polls, then calls Wait-Run. WINDD_TRACE is
# in the child's environment at start and cleared here at once, so a later
# runner cannot inherit it.
function Start-Run([string] $label, [string] $File, [string[]] $ProgArgs) {
  $t = New-TracePath $label
  $outFile = Join-Path $tmp ("out{0}.txt" -f $t.Seq)
  $errFile = Join-Path $tmp ("err{0}.txt" -f $t.Seq)
  $p = Start-Process -FilePath $File -NoNewWindow -PassThru -RedirectStandardOutput $outFile -RedirectStandardError $errFile `
    -ArgumentList @($ProgArgs | ForEach-Object { Format-ProcessArg $_ })
  $null = $p.Handle
  Remove-Item Env:\WINDD_TRACE -ErrorAction SilentlyContinue
  [pscustomobject]@{ Process = $p; T = $t; OutFile = $outFile; ErrFile = $errFile; Started = [DateTime]::UtcNow }
}

function Wait-Run($h, [int] $seconds = $runSeconds) {
  $code = -1
  if (-not $h.Process.WaitForExit($seconds * 1000)) {
    & taskkill.exe /T /F /PID $h.Process.Id | Out-Null
    $h.Process.WaitForExit(30000) | Out-Null
    $code = -2
  } else { $code = $h.Process.ExitCode }
  $so = if (Test-Path -LiteralPath $h.OutFile) { Get-Content -LiteralPath $h.OutFile -Raw } else { '' }
  $se = if (Test-Path -LiteralPath $h.ErrFile) { Get-Content -LiteralPath $h.ErrFile -Raw } else { '' }
  $r = Complete-Run $h.T $code ("$so$se") "$se"
  $r | Add-Member -NotePropertyName StdOut -NotePropertyValue "$so" -PassThru |
    Add-Member -NotePropertyName Seconds -NotePropertyValue ([DateTime]::UtcNow - $h.Started).TotalSeconds -PassThru
}

# The exe in ptyrun's pseudo console, with ptyrun's own options first. The
# console merges the two streams; Output is that stream.
function Invoke-WinddPty([string] $label, [string[]] $PtyArgs, [string[]] $WinddArgs) {
  $t = New-TracePath $label
  $out = ''
  $code = -1
  try {
    $out = & $ptyrun @PtyArgs '--timeout' "$runSeconds" '--' $exe @WinddArgs | Out-String
    $code = $LASTEXITCODE
  } finally { $r = Complete-Run $t $code $out '' }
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

# The index of the first trace line with the prefix, or -1; and every index.
function Get-TraceIndex([string[]] $trace, [string] $prefix) {
  $all = @()
  for ($i = 0; $i -lt $trace.Count; $i++) { if ($trace[$i].StartsWith($prefix)) { $all += $i } }
  , $all
}

function Test-NoWrite($run) {
  (Get-TraceLine $run 'open role=dst').Count -eq 0 -and (Get-TraceLine $run 'lock ').Count -eq 0
}

function Test-ProbeOf($run, [int] $disk) {
  $probe = Get-TraceLine $run 'probe role=dst '
  $probe.Count -eq 1 -and (Get-Field $probe[0] 'kind') -eq 'device' -and (Get-Field $probe[0] 'devnum') -eq [string]$disk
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

# `Type <token> to write disk N:` or `Type <token> to write volume V on disk N:`
# (guard.nim) from an output; $null when absent.
function Get-PromptToken([string] $text) {
  if ($text -match 'Type (?<tok>\S+(?: \S+)*?) to write (?:disk|volume \S+ on disk) (?<n>\d+):') {
    return [pscustomobject]@{ Token = $Matches.tok; Disk = [int] $Matches.n }
  }
  $null
}

function New-RandomImage([string] $path, [int] $seed, [int] $length) {
  $b = New-Object byte[] $length
  [Random]::new($seed).NextBytes($b)
  $b[510] = 0; $b[511] = 0        # never an MBR signature: Windows must keep seeing a raw disk
  [IO.File]::WriteAllBytes($path, $b)
  , $b
}

# A zero-filled file of $length bytes, without writing them.
function New-ZeroFile([string] $path, [long] $length) {
  $fs = [IO.File]::Create($path)
  try { $fs.SetLength($length) } finally { $fs.Dispose() }
}

# The mounted volume on disk $Number: Path, GUID, DriveLetter ("E:" or $null),
# Root ("E:\" or the GUID path). Waits up to 30 s and assigns a letter when the
# attach lost it (list_e2e).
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

Add-Type -Namespace WinddTest -Name Dos -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = true)]
public static extern uint QueryDosDevice(string name, System.Text.StringBuilder target, uint max);
'@
function Get-DosDevice([int] $Number) {
  $sb = New-Object Text.StringBuilder 1024
  if ([WinddTest.Dos]::QueryDosDevice("PhysicalDrive$Number", $sb, 1024) -gt 0) { $sb.ToString() }
  else { "\Device\Harddisk$Number\DR$Number" }
}

# The NT device of a DOS-namespace name, as QueryDosDevice spells it
# (`Volume{GUID}` -> `\Device\HarddiskVolumeN`); $null when it does not resolve.
function Get-NtDevice([string] $Name) {
  $sb = New-Object Text.StringBuilder 1024
  if ([WinddTest.Dos]::QueryDosDevice($Name, $sb, 1024) -gt 0) { $sb.ToString() } else { $null }
}

# The roles disk $Number hosts, in guard.nim's order, as the guard's words.
# IsBoot is the Windows volume's disk (the RFC's system role); IsSystem is the
# firmware system partition's disk (the RFC's boot role); the pagefile is the
# disk of each Win32_PageFileUsage drive; dump is the disk of the volume named by
# CrashControl DedicatedDumpFile, read as win32system.nim dumpVolume reads it (an
# absent or empty value is none; the path's volume is its drive letter's).
# host is not derived: a runner is not booted from a VHD.
function Get-DumpDisk {
  $v = (Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\CrashControl' -Name DedicatedDumpFile -ErrorAction SilentlyContinue).DedicatedDumpFile
  if ($v -and "$v" -match '^(?:\\\?\?\\|\\\\\?\\)?(?<l>[A-Za-z]):') {
    Get-Partition -DriveLetter $Matches.l -ErrorAction SilentlyContinue | ForEach-Object DiskNumber
  }
}
function Get-HostedRoles([int] $Number) {
  $d = Get-Disk -Number $Number
  if ($d.IsBoot) { 'system' }
  if ($d.IsSystem) { 'boot' }
  $pf = @(Get-CimInstance Win32_PageFileUsage -ErrorAction SilentlyContinue | ForEach-Object {
    if ($_.Name -match '^(?<l>[A-Za-z]):') {
      Get-Partition -DriveLetter $Matches.l -ErrorAction SilentlyContinue | ForEach-Object DiskNumber
    }
  })
  if ($pf -contains $Number) { 'pagefile' }
  if (@(Get-DumpDisk) -contains $Number) { 'dump' }
}

# refusal.nim rolesWords: "the system volume", "the system and boot volumes",
# "the system, boot and dump volumes", in the order Get-HostedRoles returns.
function Format-RolesWords([string[]] $Roles) {
  if ($Roles.Count -eq 0) { return 'no volume' }
  if ($Roles.Count -eq 1) { return "the $($Roles[0]) volume" }
  "the $($Roles[0..($Roles.Count - 2)] -join ', ') and $($Roles[-1]) volumes"
}

# A refusal of the system disk: exit 1 with $words, the probe saw disk $disk, no
# prompt was reached, nothing opened it for write, nothing was locked.
function Test-SystemRefused([string] $name, $r, [int] $disk, [string] $words) {
  $probeOk = Test-ProbeOf $r $disk
  $noPrompt = $null -eq (Get-PromptToken $r.Output)
  Vector "$name`: exit 1 with '$words'" ($r.Code -eq 1 -and $r.Output.Contains($words)) "code=$($r.Code) output=$($r.Output.Trim())"
  Vector "$name`: probe role=dst devnum=$disk, no prompt, no open role=dst, no lock" `
    ($probeOk -and $noPrompt -and (Test-NoWrite $r)) "probeOk=$probeOk noPrompt=$noPrompt trace=$($r.Trace -join ' | ')"
}

$fVhd = Join-Path $tmp 'f.vhd'
$aVhd = Join-Path $tmp 'a.vhd'
$bVhd = Join-Path $tmp 'b.vhd'
$cVhd = Join-Path $tmp 'c.vhd'
$pty = $null
$first = $null
$raceNote = 'race vector did not run'
$savedInterval = $env:WINDD_PROGRESS_INTERVAL_MS
try {
  $small = Join-Path $tmp 'small.bin'
  $null = New-RandomImage $small 1201 1MB

  # ---------------- F: the NTFS fixture ----------------
  $fBytes = 64MB
  $f = New-FormattedVhd -Path $fVhd -SizeBytes $fBytes
  $mf = Mount-TestVhd -Path $fVhd -ReadWrite
  $nf = $mf.Number
  Set-FixtureWritable -Path $fVhd -Number $nf -SizeBytes $fBytes
  $fv = Wait-FixtureVolume $nf
  Write-Host "F: PhysicalDrive$nf, $fBytes bytes, volume $($fv.Path) letter '$($fv.DriveLetter)' label '$($fv.Label)'"
  Vector 'F: the fixture volume is mounted with a drive letter' ([bool] $fv.DriveLetter) "volume=$($fv.Path)"
  if (-not $fv.DriveLetter) { throw 'the place vectors need a drive letter on F' }
  $dimg = Get-DiskImage -ImagePath $fVhd
  $bad = @(Test-VhdDiskIdentity -Disk (Get-Disk -Number $nf) -ImageNumber $dimg.Number -DiskNumber $nf -SizeBytes $fBytes)
  Vector "F: Test-VhdDiskIdentity agrees disk $nf is the fixture" ($bad.Count -eq 0) ($bad -join '; ')
  if ($bad.Count -gt 0) { throw "disk $nf is not the fixture; not continuing" }
  $knownPath = $fv.Root + $f.KnownFile
  function Test-KnownIntact {
    try {
      $k = [IO.File]::ReadAllBytes($knownPath)
      $k.Length -eq $f.KnownBytes.Length -and (Test-BytesEqual $k 0 ([byte[]]$f.KnownBytes) 0 $k.Length)
    } catch { $false }
  }
  Vector 'F: known.bin reads back before any run' (Test-KnownIntact)

  # ---------------- the real system disks ----------------
  # The disks that host a role, each with its own expected refusal word: the
  # first role the disk hosts, in guard.nim's order (system, boot, pagefile).
  # Terminology: Get-Disk IsBoot is the Windows volume's disk, the RFC's system
  # role; IsSystem is the firmware system partition's disk, the RFC's boot role.
  # dump and host are not derived here; they rank after these three.
  $espGpt = '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}'
  $roleDisks = @(Get-Disk | Sort-Object Number | ForEach-Object {
    $w = @(Get-HostedRoles $_.Number)
    if ($w.Count -gt 0) { [pscustomobject]@{ Number = $_.Number; Roles = $w } }
  })
  if ($roleDisks.Count -eq 0) {
    Skip-OrFail 'system disk vectors' 'no disk hosts the system, boot or pagefile role (Get-Disk IsBoot, IsSystem, Win32_PageFileUsage)'
  }
  foreach ($rd in $roleDisks) {
    $ns = $rd.Number
    $want = $rd.Roles[0]
    $dos = Get-DosDevice $ns
    $rolesPhrase = "the disk hosts $(Format-RolesWords $rd.Roles), which windd never writes"
    Write-Host "role disk: PhysicalDrive$ns is $dos, hosts $($rd.Roles -join ', '), expected word '$want', phrase '$rolesPhrase'"
    $spellings = [ordered]@{ "disk:$ns" = "disk:$ns"; "\\.\PhysicalDrive$ns" = "\\.\PhysicalDrive$ns"; "\\.\GLOBALROOT$dos" = "\\.\GLOBALROOT$dos" }

    # The boot volume's spellings (the Identity section: a volume spelling meets
    # the same guard, over its whole disk): its letter as vol:C and \\.\C:, and
    # its GUID path without the trailing backslash (with it the open is the root
    # directory, not the volume).
    $bootLetter = $env:SystemDrive.TrimEnd(':')
    $bootVol = Get-Volume -DriveLetter $bootLetter -ErrorAction SilentlyContinue
    $bootPart = @(Get-Partition -DiskNumber $ns | Where-Object { "$($_.DriveLetter)" -eq $bootLetter })
    if ($bootPart.Count -eq 1 -and $bootVol -and $bootVol.Path) {
      $guid = $bootVol.Path.TrimEnd('\')
      Write-Host "boot volume: ${bootLetter}: is $guid on disk $ns"
      $spellings["vol:$bootLetter"] = "vol:$bootLetter"
      $spellings["\\.\${bootLetter}:"] = "\\.\${bootLetter}:"
      $spellings[$guid] = $guid
    } elseif ($rd.Roles -contains 'system') {
      Skip-OrFail 'system volume vectors' "the boot volume $env:SystemDrive is not a lettered partition of disk $ns"
    }

    # The ESP (the firmware system partition) by its GUID path, trimmed of the
    # trailing backslash as the boot volume's is. Its NT device, as
    # QueryDosDevice spells it, is what the `system` trace line's boot= must equal.
    $espGuid = $null
    $espNt = $null
    $esp = @(Get-Partition -DiskNumber $ns -ErrorAction SilentlyContinue |
      Where-Object { $_.GptType -eq $espGpt -or $_.Type -eq 'System' })
    foreach ($ep in $esp) {
      $ap = @($ep.AccessPaths | Where-Object { $_ -like '\\?\Volume{*' })
      if ($ap.Count -gt 0) { $espGuid = $ap[0].TrimEnd('\'); break }
    }
    if ($espGuid) {
      $espNt = Get-NtDevice ($espGuid -replace '^\\\\\?\\', '')
      Write-Host "ESP: $espGuid is $espNt on disk $ns"
      Vector "ESP $espGuid resolves to an NT device through QueryDosDevice" ([bool] $espNt) "name=$espGuid"
      $spellings[$espGuid] = $espGuid
    } else {
      # Only the disk hosting the boot role must carry the ESP; another role
      # disk (a pagefile disk, say) has none, and that is not a fault.
      if ($rd.Roles -contains 'boot') {
        Skip-OrFail "ESP vectors on disk $ns" 'the disk hosts the boot role, but no firmware system partition with a volume GUID path was found on it'
      } else {
        Skip "ESP vectors on disk $ns" 'the disk does not host the boot role, so it carries no ESP'
      }
    }

    # As a user runs it: whatever the guard says first. When the source, the
    # trace, the cwd or the exe is on the system disk that is the place refusal
    # (ranked ahead of the verdict); otherwise the verdict.
    $sysLine = $null
    $espLine = $null
    foreach ($k in $spellings.Keys) {
      $r = Invoke-Windd "system $k as run" @("if=$small", "of=$($spellings[$k])")
      $words = if ($r.Output.Contains('is on the target disk')) { 'is on the target disk' } else { "refused ($want)" }
      Test-SystemRefused "system disk of=$k" $r $ns $words
      $sl = Get-TraceLine $r 'system '
      if ($sl.Count -eq 1) { $sysLine = $sl[0]; if ($k -eq $espGuid) { $espLine = $sl[0] } }
    }
    if ($sysLine) {
      Write-Host "system facts: $sysLine"
      Write-Host "s1b host fact: host=$(Get-Field $sysLine 'host') (a Windows not booted from a VHD reads none; the success path is not exercised here)"
    }
    if ($espGuid -and $espNt) {
      $gotBoot = if ($espLine) { Get-Field $espLine 'boot' } else { $null }
      Vector "ESP $espGuid`: the system line's boot= is the ESP's NT device $espNt (QueryDosDevice)" `
        ($null -ne $gotBoot -and $gotBoot -ieq $espNt) "boot=$gotBoot line=$espLine"
    }

    # With every place on F's volume: the verdict itself.
    $fExe = $fv.Root + 'windd.exe'
    Copy-Item -LiteralPath $exe -Destination $fExe -Force
    $fSmall = $fv.Root + 'small.bin'
    Copy-Item -LiteralPath $small -Destination $fSmall -Force
    foreach ($k in $spellings.Keys) {
      $r = Invoke-Windd "system $k from F" @("if=$fSmall", "of=$($spellings[$k])") -Exe $fExe -Cwd $fv.Root -TraceDir $fv.Root
      Test-SystemRefused "system disk of=$k, every place on F" $r $ns "refused ($want)"
      Vector "system disk of=$k, every place on F: the words name every hosted role ($($rd.Roles -join ', '))" `
        ($r.Output.Contains($rolesPhrase)) "want '$rolesPhrase' output=$($r.Output.Trim())"
    }
    Remove-Item -LiteralPath $fExe, $fSmall -Force
    Vector 'F: known.bin intact after the system-disk vectors' (Test-KnownIntact)
  }

  # ---------------- the dump role, through the exe ----------------
  # DedicatedDumpFile pointed at a path on F's volume (nothing is created there;
  # only the value is read), set for these vectors alone: while it is set F's disk
  # reads dump before read-only, which the later F vectors do not expect.
  $crashKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\CrashControl'
  $dumpWasSet = $null -ne (Get-ItemProperty -LiteralPath $crashKey -ErrorAction SilentlyContinue).PSObject.Properties['DedicatedDumpFile']
  $dumpOld = if ($dumpWasSet) { (Get-ItemProperty -LiteralPath $crashKey).DedicatedDumpFile } else { $null }
  try {
    Set-ItemProperty -LiteralPath $crashKey -Name DedicatedDumpFile -Value ($fv.Root + 'windd-dedicated.dmp') -Type String
    $fRoles = @(Get-HostedRoles $nf)
    Vector "dump: Get-HostedRoles reads dump for disk $nf from DedicatedDumpFile" ($fRoles -contains 'dump') "roles=$($fRoles -join ', ')"
    $dumpWords = "the disk hosts $(Format-RolesWords $fRoles), which windd never writes"
    $r = Invoke-Windd 'dump disk' @("if=$small", "of=disk:$nf", '--allow-fixed')
    Vector "dump: disk:$nf exit 1 with 'refused (dump)' and '$dumpWords'" `
      ($r.Code -eq 1 -and $r.Output.Contains('refused (dump)') -and $r.Output.Contains($dumpWords)) "code=$($r.Code) output=$($r.Output.Trim())"
    Vector 'dump: probe role=dst, no prompt, no open role=dst, no lock' `
      ((Test-ProbeOf $r $nf) -and $null -eq (Get-PromptToken $r.Output) -and (Test-NoWrite $r)) "trace=$($r.Trace -join ' | ')"
    $r = Invoke-Windd 'dump list' @('list')
    Vector "dump: windd list shows GUARD dump for disk:$nf" `
      ($r.Code -eq 0 -and $r.Output -match "(?m)^disk:$nf\s.*\s(?:-|\d+(?:\.\d+)? [A-Za-z]+)\s+dump(?:\s|$)") "code=$($r.Code) output=$($r.Output.Trim())"
  } finally {
    if ($dumpWasSet) { Set-ItemProperty -LiteralPath $crashKey -Name DedicatedDumpFile -Value $dumpOld -Type String }
    else { Remove-ItemProperty -LiteralPath $crashKey -Name DedicatedDumpFile -ErrorAction SilentlyContinue }
  }
  Vector 'dump: DedicatedDumpFile is back to what it was' `
    ($dumpWasSet -eq ($null -ne (Get-ItemProperty -LiteralPath $crashKey -ErrorAction SilentlyContinue).PSObject.Properties['DedicatedDumpFile'])) "wasSet=$dumpWasSet old='$dumpOld'"
  Vector 'F: known.bin intact after the dump vectors' (Test-KnownIntact)

  # ---------------- the places, against F ----------------
  $fSrc = $fv.Root + 'src.bin'
  Copy-Item -LiteralPath $small -Destination $fSrc -Force
  $r = Invoke-Windd 'source on the target volume' @("if=$fSrc", "of=disk:$nf", '--allow-fixed')
  Vector 'source on the target volume: exit 1, the source is on the target disk' `
    ($r.Code -eq 1 -and $r.Output.Contains('refused: the source is on the target disk')) "code=$($r.Code) output=$($r.Output.Trim())"
  Vector 'source on the target volume: no open role=dst, no lock' (Test-NoWrite $r) "trace=$($r.Trace -join ' | ')"
  Remove-Item -LiteralPath $fSrc -Force

  $r = Invoke-Windd 'trace on the target volume' @("if=$small", "of=disk:$nf", '--allow-fixed') -TraceDir $fv.Root
  Vector 'WINDD_TRACE on the target volume: exit 1, the trace file is on the target disk' `
    ($r.Code -eq 1 -and $r.Output.Contains('refused: the trace file is on the target disk')) "code=$($r.Code) output=$($r.Output.Trim())"
  Vector 'WINDD_TRACE on the target volume: no open role=dst, no lock' (Test-NoWrite $r) "trace=$($r.Trace -join ' | ')"

  $r = Invoke-Windd 'cwd on the target volume' @("if=$small", "of=disk:$nf", '--allow-fixed') -Cwd $fv.Root
  Vector 'cwd on the target volume: exit 1, the current directory is on the target disk' `
    ($r.Code -eq 1 -and $r.Output.Contains('refused: the current directory is on the target disk')) "code=$($r.Code) output=$($r.Output.Trim())"
  Vector 'cwd on the target volume: no open role=dst, no lock' (Test-NoWrite $r) "trace=$($r.Trace -join ' | ')"

  # The device-source place (s3b): the target disk itself as the source.
  $r = Invoke-Windd 'disk source on the target' @("if=disk:$nf", "of=disk:$nf", '--allow-fixed')
  $srcOpen = Get-TraceLine $r 'open role=src '
  Vector 'if=disk:F of=disk:F: exit 1, the source is on the target disk' `
    ($r.Code -eq 1 -and $r.Output.Contains('refused: the source is on the target disk')) "code=$($r.Code) output=$($r.Output.Trim())"
  Vector "if=disk:F of=disk:F: the source open line has place=disk:$nf; no open role=dst, no lock" `
    ($srcOpen.Count -eq 1 -and (Get-Field $srcOpen[0] 'place') -eq "disk:$nf" -and (Test-NoWrite $r)) "trace=$($r.Trace -join ' | ')"
  Vector 'F: known.bin intact after the place vectors' (Test-KnownIntact)

  # ---------------- an image larger than F ----------------
  $big = Join-Path $tmp 'big.bin'
  New-ZeroFile $big ($fBytes + 1MB)
  Assert-VhdDisk -Path $fVhd -DiskNumber $nf -SizeBytes $fBytes
  $r = Invoke-Windd 'image larger than the disk' @("if=$big", "of=disk:$nf", '--allow-fixed', '--yes')
  Vector 'image larger than the disk: exit 1, the write needs more bytes than the target holds' `
    ($r.Code -eq 1 -and $r.Output -match "the write needs \d+ bytes of the target but it holds $fBytes") "code=$($r.Code) output=$($r.Output.Trim())"
  Vector 'image larger than the disk: no lock, no xfer, no flush' `
    ((Get-TraceLine $r 'lock ').Count -eq 0 -and (Get-TraceLine $r 'xfer ').Count -eq 0 -and (Get-TraceLine $r 'flush ').Count -eq 0) "trace=$($r.Trace -join ' | ')"
  Vector 'image larger than the disk: known.bin intact' (Test-KnownIntact)
  Remove-Item -LiteralPath $big -Force

  # ---------------- Set-Disk -IsReadOnly ----------------
  Assert-VhdDisk -Path $fVhd -DiskNumber $nf -SizeBytes $fBytes
  Set-Disk -Number $nf -IsReadOnly $true
  try {
    $r = Invoke-Windd 'read-only disk' @("if=$small", "of=disk:$nf", '--allow-fixed')
    Vector 'read-only disk: exit 1, refused (read-only), before any prompt' `
      ($r.Code -eq 1 -and $r.Output.Contains('refused (read-only)') -and $null -eq (Get-PromptToken $r.Output)) "code=$($r.Code) output=$($r.Output.Trim())"
    Vector 'read-only disk: no open role=dst, no lock' (Test-NoWrite $r) "trace=$($r.Trace -join ' | ')"
  } finally {
    Set-Disk -Number $nf -IsReadOnly $false
  }
  Set-FixtureWritable -Path $fVhd -Number $nf -SizeBytes $fBytes
  Vector 'read-only disk: known.bin intact once the disk is writable again' (Test-KnownIntact)

  # ---------------- the renumber race: A, then B in A's place ----------------
  $aBytes = 5MB
  $bBytes = 8MB
  $pa = New-Object byte[] $aBytes
  [Random]::new(4141).NextBytes($pa); $pa[510] = 0; $pa[511] = 0
  $pb = New-Object byte[] $bBytes
  [Random]::new(4242).NextBytes($pb); $pb[510] = 0; $pb[511] = 0
  $pbHash = Get-Hash $pb
  New-FixedVhd -Path $aVhd -Payload $pa | Out-Null
  New-FixedVhd -Path $bVhd -Payload $pb | Out-Null
  $imgA = Join-Path $tmp 'imageA.bin'
  $null = New-RandomImage $imgA 4343 $aBytes

  $ma = Mount-TestVhd -Path $aVhd -ReadWrite
  $na = $ma.Number
  Set-FixtureWritable -Path $aVhd -Number $na -SizeBytes $aBytes
  $da = Get-Disk -Number $na
  Write-Host "A: PhysicalDrive$na, $aBytes bytes, serial '$($da.SerialNumber)'"
  # A's token, from the prompt of a wrong-token run.
  $r = Invoke-WinddPty 'A wrong token' @('--answer', 'wrong') @("if=$imgA", "of=disk:$na", '--allow-fixed')
  $prompt = Get-PromptToken $r.Output
  Vector "A: a wrong token is exit 1, not confirmed, and the prompt names disk $na" `
    ($r.Code -eq 1 -and $r.Output.Contains('not confirmed') -and $null -ne $prompt -and $prompt.Disk -eq $na) "code=$($r.Code) output=$($r.Output.Trim())"
  if ($null -eq $prompt) { throw 'no prompt line was printed for A; the race cannot run' }
  $tokenA = $prompt.Token
  Write-Host "A: token '$tokenA'"

  # ptyrun pauses at A's prompt; the script swaps the disks; then the token.
  $resume = Join-Path $tmp 'go'
  Assert-VhdDisk -Path $aVhd -DiskNumber $na -SizeBytes $aBytes
  $pty = Start-Run 'race' $ptyrun @('--answer', $tokenA, '--pause-at', 'to write disk', '--resume-file', $resume,
                                   '--timeout', "$runSeconds", '--', $exe, "if=$imgA", "of=disk:$na", '--allow-fixed')
  $deadline = [DateTime]::UtcNow.AddSeconds(60)
  while (-not (Test-Path -LiteralPath "$resume.paused") -and -not $pty.Process.HasExited -and [DateTime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 100 }
  Vector 'race: windd is paused at the prompt for A' (Test-Path -LiteralPath "$resume.paused") "exited=$($pty.Process.HasExited)"
  if (-not (Test-Path -LiteralPath "$resume.paused")) {
    $r = Wait-Run $pty 10
    $pty = $null
    throw "the race run never reached the prompt: code=$($r.Code) output=$($r.Output.Trim()) trace=$($r.Trace -join ' | ')"
  }

  Dismount-TestVhd -Path $aVhd
  $mb = Mount-TestVhd -Path $bVhd -ReadWrite
  $nb = $mb.Number
  Set-FixtureWritable -Path $bVhd -Number $nb -SizeBytes $bBytes
  $db = Get-Disk -Number $nb
  Write-Host "B: PhysicalDrive$nb, $bBytes bytes, serial '$($db.SerialNumber)' (A was PhysicalDrive$na)"
  Vector 'race: B reads back its payload before the answer' ((Get-Hash (Read-PhysicalDisk $nb $bBytes)) -eq $pbHash)
  $reproduced = ($nb -eq $na)
  $raceNote = if ($reproduced) { "race reproduced (B got A's number $na; the pin vector ran)" } else { "race NOT reproduced (A $na, B $nb; the pin vector did not run)" }
  New-Item -ItemType File -Path $resume | Out-Null
  $r = Wait-Run $pty
  $pty = $null
  if ($reproduced) {
    $detail = "code=$($r.Code) output=$($r.Output.Trim()) trace=$($r.Trace -join ' | ')"
    Vector 'race: exit 1, target changed while opening' ($r.Code -eq 1 -and $r.Output.Contains('target changed while opening')) $detail
    Vector 'race: the write handle was opened and the pin re-read, nothing locked, no xfer' `
      ((Get-TraceLine $r 'open role=dst').Count -eq 1 -and (Get-TraceLine $r 'lock ').Count -eq 0 -and (Get-TraceLine $r 'xfer ').Count -eq 0) $detail
  } else {
    Skip 'race: exit 1, target changed while opening' "race not reproduced (B got number $nb, A had $na)"
    Write-Host "note: the run against the vanished disk $na ended with code=$($r.Code): $($r.Output.Trim())"
  }
  Vector "race: B's bytes are unchanged (PhysicalDrive$nb)" ((Get-Hash (Read-PhysicalDisk $nb $bBytes)) -eq $pbHash)
  Dismount-TestVhd -Path $bVhd
  Vector "race: B's bytes are unchanged (the VHD file after detach)" ((Get-Hash (Read-VhdSlice -Path $bVhd -Offset 0 -Length $bBytes)) -eq $pbHash)

  # ---------------- a second writer during a copy: C ----------------
  # 16 MiB at 512-byte writes runs about 40-60 s on a hosted runner (64 MiB took
  # 157-243 s across four runs, past the 240 s wait), still far longer than the
  # second writer's refusal needs.
  $cBytes = 16MB
  New-FixedVhd -Path $cVhd -ZeroBytes $cBytes | Out-Null
  $zeros = Join-Path $tmp 'zeros.bin'
  New-ZeroFile $zeros $cBytes
  $mc = Mount-TestVhd -Path $cVhd -ReadWrite
  $nc = $mc.Number
  Set-FixtureWritable -Path $cVhd -Number $nc -SizeBytes $cBytes
  Write-Host "C: PhysicalDrive$nc, $cBytes bytes"
  # 512-byte unbuffered writes keep the first copy on the disk for seconds.
  $first = Start-Run 'first copy on C' $exe @("if=$zeros", "of=disk:$nc", '--allow-fixed', '--yes', 'bs=512', '--transfer-size=512')
  $deadline = [DateTime]::UtcNow.AddSeconds(60)
  $copying = $false
  while (-not $copying -and -not $first.Process.HasExited -and [DateTime]::UtcNow -lt $deadline) {
    if ((Test-Path -LiteralPath $first.T.Path) -and @(Get-Content -LiteralPath $first.T.Path -ErrorAction SilentlyContinue | Where-Object { $_.StartsWith('xfer ') }).Count -gt 0) { $copying = $true }
    else { Start-Sleep -Milliseconds 50 }
  }
  Vector 'second writer: the first copy has opened the disk and is copying' $copying "exited=$($first.Process.HasExited)"
  $r = Invoke-Windd 'second writer on C' @("if=$small", "of=disk:$nc", '--allow-fixed', '--yes')
  $firstStillRunning = -not $first.Process.HasExited
  $detail = "code=$($r.Code) firstStillRunning=$firstStillRunning output=$($r.Output.Trim()) trace=$($r.Trace -join ' | ')"
  Vector 'second writer: exit 2, sharing violation (error 32)' ($r.Code -eq 2 -and $r.Output.Contains('(error 32)')) $detail
  Vector 'second writer: the probe saw the disk; no xfer, no flush' `
    ((Test-ProbeOf $r $nc) -and (Get-TraceLine $r 'xfer ').Count -eq 0 -and (Get-TraceLine $r 'flush ').Count -eq 0) $detail
  Vector 'second writer: the first copy was still running when the second was refused' $firstStillRunning $detail
  $r1 = Wait-Run $first 240
  $first = $null
  Write-Host ("second writer: the first copy took {0:N1} s" -f $r1.Seconds)
  Vector 'second writer: the first copy exits 0 with flush and update' `
    ($r1.Code -eq 0 -and (Get-TraceLine $r1 'flush role=dst').Count -eq 1 -and (Get-TraceLine $r1 "update disk=$nc").Count -eq 1) "code=$($r1.Code) stderr=$($r1.StdErr.Trim()) trace=$($r1.Trace -join ' | ')"
  Dismount-TestVhd -Path $cVhd
  Remove-Item -LiteralPath $zeros -Force

  # ---------------- Ctrl+C mid-copy on F ----------------
  # The last vector on F: the image's first sectors replace the partition table.
  $imgF = Join-Path $tmp 'imageF.bin'
  $null = New-RandomImage $imgF 5151 $fBytes
  Assert-VhdDisk -Path $fVhd -DiskNumber $nf -SizeBytes $fBytes
  Vector 'Ctrl+C: known.bin reads back before the copy' (Test-KnownIntact)
  $env:WINDD_PROGRESS_INTERVAL_MS = '1'
  try {
    $r = Invoke-WinddPty 'ctrl-c mid-copy' @('--ctrl-c-after', "$(4MB)") @("if=$imgF", "of=disk:$nf", '--allow-fixed', '--yes', 'bs=512', '--transfer-size=512', 'status=progress')
  } finally {
    if ($null -eq $savedInterval) { Remove-Item Env:\WINDD_PROGRESS_INTERVAL_MS -ErrorAction SilentlyContinue } else { $env:WINDD_PROGRESS_INTERVAL_MS = $savedInterval }
  }
  $detail = "code=$($r.Code) output=$($r.Output.Trim()) trace=$($r.Trace -join ' | ')"
  # A stop mid-copy prints only the summary (as t_interrupt's file vectors show:
  # exit 4 carries the meaning, `windd: interrupted` is only for a stop before
  # the copy starts), so the vector asks for exit 4 and a partial record count.
  $outRecs = -1
  if ($r.Output -match '(\d+)\+0 records out') { $outRecs = [long]$Matches[1] }
  Vector 'Ctrl+C mid-copy: exit 4 with a partial copy in the summary' `
    ($r.Code -eq 4 -and $outRecs -gt 0 -and $outRecs -lt ($fBytes / 512)) "records out=$outRecs $detail"
  $t = @($r.Trace)
  $iXfer = Get-TraceIndex $t 'xfer '
  $iLock = Get-TraceIndex $t 'lock '
  $iDis = Get-TraceIndex $t 'dismount '
  $iFlush = Get-TraceIndex $t 'flush role=dst'
  $iUpd = Get-TraceIndex $t "update disk=$nf"
  $iUnl = Get-TraceIndex $t 'unlock '
  $shape = $iXfer.Count -eq 1 -and $iLock.Count -ge 1 -and $iDis.Count -eq 1 -and $iFlush.Count -eq 1 -and $iUpd.Count -eq 1 -and $iUnl.Count -eq 1
  Vector 'Ctrl+C mid-copy: trace has xfer, a lock, one dismount, one flush, one update and one unlock' $shape $detail
  if ($shape) {
    $lockMax = ($iLock | Measure-Object -Maximum).Maximum
    Vector 'Ctrl+C mid-copy: lock and dismount before flush; flush before update (the volume table re-read); update before unlock' `
      ($iXfer[0] -lt $iLock[0] -and $lockMax -lt $iDis[0] -and $iDis[0] -lt $iFlush[0] -and $iFlush[0] -lt $iUpd[0] -and $iUpd[0] -lt $iUnl[0]) $detail
    $volsOk = $true
    foreach ($i in @($iLock + $iDis + $iUnl)) { if ((Get-Field $t[$i] 'vol') -notmatch [regex]::Escape($fv.Guid)) { $volsOk = $false } }
    Vector "Ctrl+C mid-copy: the lock, dismount and unlock lines name F's volume" $volsOk $detail
  }
  Dismount-TestVhd -Path $fVhd

  # ---------------- opt-in: a real USB stick, d1's default-allow branch ----------------
  $usb = $env:WINDD_E2E_USB_DISK
  if (-not $usb) {
    Skip 'USB stick without --allow-fixed' 'WINDD_E2E_USB_DISK not set; opt-in, run locally before a release with a stick whose contents can go'
  } elseif ($usb -notmatch '^\d+$') {
    Vector 'USB stick without --allow-fixed' $false "WINDD_E2E_USB_DISK='$usb' is not a disk number"
  } else {
    $nu = [int] $usb
    $du = Get-Disk -Number $nu
    $usbOk = $du.BusType -eq 'USB' -and -not $du.IsSystem -and -not $du.IsBoot
    Vector "USB stick: disk $nu is a USB disk that is neither system nor boot" $usbOk "bus=$($du.BusType) system=$($du.IsSystem) boot=$($du.IsBoot) model='$($du.FriendlyName)'"
    if ($usbOk) {
      $usbBytes = 4MB
      $imgU = Join-Path $tmp 'imageU.bin'
      $imgUBytes = New-RandomImage $imgU 6161 $usbBytes
      Write-Host "USB stick: writing $usbBytes bytes of a random image to PhysicalDrive$nu ($($du.FriendlyName)); its partition table is gone afterwards"
      $r = Invoke-Windd 'USB stick' @("if=$imgU", "of=disk:$nu", '--yes')
      $detail = "code=$($r.Code) output=$($r.Output.Trim()) trace=$($r.Trace -join ' | ')"
      Vector 'USB stick without --allow-fixed: exit 0' ($r.Code -eq 0) $detail
      Vector 'USB stick without --allow-fixed: open role=dst, flush and update traced' `
        ((Get-TraceLine $r 'open role=dst').Count -eq 1 -and (Get-TraceLine $r 'flush role=dst').Count -eq 1 -and (Get-TraceLine $r "update disk=$nu").Count -eq 1) $detail
      Vector 'USB stick without --allow-fixed: the image reads back' ((Get-Hash (Read-PhysicalDisk $nu $usbBytes)) -eq (Get-Hash $imgUBytes))
    }
  }
} catch {
  Write-Host "FAIL exception: $($_.Exception.Message)"
  Write-Host $_.ScriptStackTrace
  $failures++
} finally {
  Remove-Item Env:\WINDD_TRACE -ErrorAction SilentlyContinue
  if ($null -eq $savedInterval) { Remove-Item Env:\WINDD_PROGRESS_INTERVAL_MS -ErrorAction SilentlyContinue } else { $env:WINDD_PROGRESS_INTERVAL_MS = $savedInterval }
  foreach ($h in @($pty, $first)) {
    if ($h -and -not $h.Process.HasExited) {
      try { & taskkill.exe /T /F /PID $h.Process.Id | Out-Null } catch { }
    }
  }
  foreach ($v in @($fVhd, $aVhd, $bVhd, $cVhd)) {
    try { Dismount-TestVhd -Path $v } catch { Write-Host "warning: could not detach ${v}: $($_.Exception.Message)" }
  }
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

if ($failures -gt 0) { Write-Host "DEVICE-GUARD-E2E: FAIL ($failures)"; exit 1 }
Write-Host "DEVICE-GUARD-E2E: PASS ($skips skipped; $raceNote)"
