# device_write_e2e.ps1 - RFC-0002 s10 gate: the confirmation through windd.exe
# on the host. Requires elevation, bin\windd.exe and bin\ptyrun.exe (dev.ps1
# build).
#
# The fixture is a raw fixed VHD (no partition table, no volume) attached
# READ-WRITE: the one disk in this repository's tests that windd writes. Its bus
# is BusTypeFileBackedVirtual, so the guard ranks it a fixed disk (decision d1):
# without --allow-fixed it is refused, and every other vector passes the flag.
# The console vectors run through ptyrun.exe, which types the answer into the
# pseudo console once the prompt appears; the --yes vector runs the exe
# directly with stderr captured apart from stdout, since the block must be on
# stderr. Every fixture is detached in `finally`. One line per vector; ends
# with DEVICE-WRITE-E2E: PASS.
#
# The token: windd prints `Type <token> to write disk N:` and the token is the
# last four characters of the disk's SERIAL cell as `windd list` prints it, or
# the SIZE cell when the serial is "-" (s5). The script takes the token from
# the prompt line of the wrong-token run (the first run that reaches the
# prompt), which is what a user reads, and checks it against the `windd list`
# derivation as a vector when the listing's serial cell is not clipped (a
# narrow table ends a clipped cell in `~`, and the token is cut from the
# unclipped cell).
#
# Mutation record (host only; the container has no physical disk):
#   * `answer` accepting any typed line, or the typed line never compared:
#     the wrong-token vector goes red (exit 0, the disk written).
#   * the prompt read not refusing a non-console stdin (wNoTerminal dropped):
#     the redirected-stdin vector goes red (the exe blocks or proceeds).
#   * the prompt block printed to stdout, or not printed under --yes: the
#     --yes vector goes red.
#   * the guard's fixed verdict waved through without --allow-fixed: the
#     refusal vector goes red (exit 0, `open role=dst` present).
$ErrorActionPreference = 'Stop'

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  [Console]::Error.WriteLine('device_write_e2e: this script must run from an elevated shell')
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
function Vector([string] $name, [bool] $ok, [string] $detail = '') {
  if ($ok) { Write-Host "ok   $name" }
  else {
    Write-Host "FAIL $name $detail"
    $script:failures++
  }
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('windd-devwrite-' + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($tmp) | Out-Null
$seq = 0
$runSeconds = 120

# ---------------- running windd ----------------
# Each runner sets WINDD_TRACE to a fresh file, keeps the trace for the CI
# artifact, and returns Code, Output (everything the exe printed, merged),
# StdErr (only the split runner separates it) and Trace (the lines).

function New-TracePath([string] $label) {
  $script:seq++
  $script:traceLabel = $label
  $trace = Join-Path $tmp ("trace{0}.txt" -f $script:seq)
  $env:WINDD_TRACE = $trace
  $trace
}

function Complete-Run([string] $trace, [int] $code, [string] $output, [string] $stderr) {
  Remove-Item Env:\WINDD_TRACE -ErrorAction SilentlyContinue
  $lines = @()
  if (Test-Path -LiteralPath $trace) {
    $lines = @(Get-Content -LiteralPath $trace | Where-Object { $_ })
    $safe = ($script:traceLabel -replace '[^A-Za-z0-9._-]', '_')
    Copy-Item -LiteralPath $trace -Destination (Join-Path $results ("device_write_e2e_{0:D2}_{1}.trace" -f $script:seq, $safe)) -Force
  }
  [pscustomobject]@{ Code = $code; Output = $output; StdErr = $stderr; Trace = $lines }
}

# The exe itself, stdout and stderr merged. Stdin is the pipe the empty string
# arrives on, never a console: a prompt that is reached is refused (wNoTerminal),
# so no vector can block waiting for a typist.
function Invoke-Windd([string] $label, [string[]] $WinddArgs) {
  $trace = New-TracePath $label
  try {
    $out = '' | & $exe @WinddArgs 2>&1 | Out-String
    $code = $LASTEXITCODE
  } finally { $r = Complete-Run $trace $code $out '' }
  $r
}

# The exe in ptyrun's pseudo console, $Answer typed once "to write disk" has
# appeared. The console merges the two streams; Output is that stream.
function Invoke-WinddPty([string] $label, [string] $Answer, [string[]] $WinddArgs) {
  $trace = New-TracePath $label
  try {
    $out = & $ptyrun '--answer' $Answer '--timeout' "$runSeconds" '--' $exe @WinddArgs | Out-String
    $code = $LASTEXITCODE
  } finally { $r = Complete-Run $trace $code $out '' }
  $r
}

function Format-ProcessArg([string] $a) {
  if ($a.Length -gt 0 -and $a.IndexOfAny([char[]](' ', "`t", '"')) -lt 0) { return $a }
  '"' + ($a -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
}

# The exe as its own process with stdout and stderr in separate files: the
# runner for assertions about WHICH stream a line went to. Stdin is inherited
# and never read: only --yes runs come here.
function Invoke-WinddSplit([string] $label, [string[]] $WinddArgs) {
  $trace = New-TracePath $label
  $outFile = Join-Path $tmp ("out{0}.txt" -f $script:seq)
  $errFile = Join-Path $tmp ("err{0}.txt" -f $script:seq)
  $code = -1
  try {
    $p = Start-Process -FilePath $exe -NoNewWindow -PassThru -RedirectStandardOutput $outFile -RedirectStandardError $errFile `
      -ArgumentList @($WinddArgs | ForEach-Object { Format-ProcessArg $_ })
    $null = $p.Handle
    if (-not $p.WaitForExit($runSeconds * 1000)) {
      & taskkill.exe /T /F /PID $p.Id | Out-Null
      $p.WaitForExit(30000) | Out-Null
      $code = -2
    } else { $code = $p.ExitCode }
    $so = if (Test-Path -LiteralPath $outFile) { Get-Content -LiteralPath $outFile -Raw } else { '' }
    $se = if (Test-Path -LiteralPath $errFile) { Get-Content -LiteralPath $errFile -Raw } else { '' }
  } finally { $r = Complete-Run $trace $code ("$so$se") "$se" }
  $r | Add-Member -NotePropertyName StdOut -NotePropertyValue "$so" -PassThru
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

# True when the dst open line is the disk opened unbuffered: kind=disk, mode bit
# 0x8 (FILE_NO_INTERMEDIATE_BUFFERING, read back from the kernel), buffered=0.
function Test-DstDiskOpen($run) {
  $o = Get-TraceLine $run 'open role=dst '
  if ($o.Count -ne 1) { return $false }
  $mode = [Convert]::ToUInt32((Get-Field $o[0] 'mode'), 16)
  (Get-Field $o[0] 'kind') -eq 'disk' -and ($mode -band 8) -eq 8 -and (Get-Field $o[0] 'buffered') -eq '0'
}

function Get-Hash([byte[]] $b) {
  [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($b))
}

# The first $Length bytes of \\.\PhysicalDriveN, by plain ReadFile on the disk
# device (the disk class driver has no cache: this is what is on the media
# after windd's flush). An oracle that shares no code with windd.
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
# ranks ahead of fixed. The identity is checked before and after, as
# New-FormattedVhd does: the number came from a query made earlier.
function Set-FixtureWritable([string] $Path, [int] $Number, [uint64] $SizeBytes) {
  Assert-VhdDisk -Path $Path -DiskNumber $Number -SizeBytes $SizeBytes
  $d = Get-Disk -Number $Number
  if ($d.IsOffline) { Set-Disk -Number $Number -IsOffline $false }
  if ($d.IsReadOnly) { Set-Disk -Number $Number -IsReadOnly $false }
  Assert-VhdDisk -Path $Path -DiskNumber $Number -SizeBytes $SizeBytes
  $d = Get-Disk -Number $Number
  if ($d.IsOffline -or $d.IsReadOnly) { throw "disk $Number is still offline=$($d.IsOffline) readonly=$($d.IsReadOnly)" }
}

# `Type <token> to write disk N:` from an output; $null when absent. The token
# may hold a space (a SIZE cell such as "5.0 MiB").
function Get-PromptToken([string] $text) {
  if ($text -match 'Type (?<tok>\S+(?: \S+)*?) to write disk (?<n>\d+):') {
    return [pscustomobject]@{ Token = $Matches.tok; Disk = [int] $Matches.n }
  }
  $null
}

# The token as s5 defines it, from `windd list`: the disk row's last cell is the
# SERIAL (its free text ends VENDOR PRODUCT SERIAL); "-" means the SIZE cell.
# Clipped is true when the table clipped that cell (it ends in `~`), in which
# case the derivation cannot be exact and is not asserted.
function Get-ListToken([int] $Number) {
  $text = & $exe list 2>&1 | Out-String
  $row = @($text -split "`r?`n" | Where-Object { $_ -match "^disk:$Number\s" })
  if ($row.Count -ne 1) { return [pscustomobject]@{ Token = $null; Clipped = $true; Row = ($row -join ' | ') } }
  $cells = @($row[0].Trim() -split '\s+')
  $serial = $cells[-1]
  $size = if ($row[0] -match '^disk:\d+\s+(?<size>\d+(?:\.\d+)? [A-Za-z]+)\s') { $Matches.size } else { '-' }
  $token = if ($serial -eq '-') { $size } elseif ($serial.Length -le 4) { $serial } else { $serial.Substring($serial.Length - 4) }
  [pscustomobject]@{ Token = $token; Clipped = $serial.EndsWith('~') -or $row[0].EndsWith('~'); Row = $row[0] }
}

function New-RandomImage([string] $path, [int] $seed, [int] $length) {
  $b = New-Object byte[] $length
  [Random]::new($seed).NextBytes($b)
  $b[510] = 0; $b[511] = 0        # never an MBR signature: Windows must keep seeing a raw disk
  [IO.File]::WriteAllBytes($path, $b)
  , $b
}

$rawVhd = Join-Path $tmp 'raw.vhd'
try {
  # ---------------- s10: the confirmation on a raw fixture ----------------
  $rawBytes = 5MB
  $payload = New-Object byte[] $rawBytes
  [Random]::new(8181).NextBytes($payload)
  $payload[510] = 0; $payload[511] = 0
  New-FixedVhd -Path $rawVhd -Payload $payload | Out-Null
  $m = Mount-TestVhd -Path $rawVhd -ReadWrite
  $n = $m.Number
  Set-FixtureWritable -Path $rawVhd -Number $n -SizeBytes $rawBytes
  Write-Host "raw fixture: PhysicalDrive$n, $rawBytes bytes, attached read-write"
  $payloadHash = Get-Hash $payload
  Vector "raw fixture: PhysicalDrive$n reads back the payload before any run" ((Get-Hash (Read-PhysicalDisk $n $rawBytes)) -eq $payloadHash)

  $img1Path = Join-Path $tmp 'image1.bin'
  $img2Path = Join-Path $tmp 'image2.bin'
  $img1 = New-RandomImage $img1Path 2001 $rawBytes
  $img2 = New-RandomImage $img2Path 2002 $rawBytes

  # Without --allow-fixed: the guard refuses the fixed disk (d1) before any
  # prompt. The zero-access probe saw the disk; nothing opened it for write.
  $r = Invoke-Windd 'refused without --allow-fixed' @("if=$img1Path", "of=disk:$n")
  $probe = Get-TraceLine $r 'probe role=dst '
  $probeOk = $probe.Count -eq 1 -and (Get-Field $probe[0] 'kind') -eq 'device' -and (Get-Field $probe[0] 'devnum') -eq [string]$n
  Vector 'without --allow-fixed: exit 1 with the guard''s fixed words' `
    ($r.Code -eq 1 -and $r.Output.Contains('pass --allow-fixed')) "code=$($r.Code) output=$($r.Output.Trim())"
  Vector 'without --allow-fixed: probe role=dst saw the disk, no open role=dst, no lock' `
    ($probeOk -and (Get-TraceLine $r 'open role=dst').Count -eq 0 -and (Get-TraceLine $r 'lock ').Count -eq 0) "trace=$($r.Trace -join ' | ')"
  Vector 'without --allow-fixed: the disk is unchanged' ((Get-Hash (Read-PhysicalDisk $n $rawBytes)) -eq $payloadHash)

  # A wrong token, typed at the real prompt through ptyrun.
  Assert-VhdDisk -Path $rawVhd -DiskNumber $n -SizeBytes $rawBytes
  $r = Invoke-WinddPty 'wrong token' 'wrong' @("if=$img1Path", "of=disk:$n", '--allow-fixed')
  $prompt = Get-PromptToken $r.Output
  Vector "wrong token: the prompt names disk $n" ($null -ne $prompt -and $prompt.Disk -eq $n) "output=$($r.Output.Trim())"
  Vector 'wrong token: exit 1, not confirmed' `
    ($r.Code -eq 1 -and $r.Output.Contains('not confirmed')) "code=$($r.Code) output=$($r.Output.Trim())"
  Vector 'wrong token: no open role=dst and no lock line' `
    ((Get-TraceLine $r 'open role=dst').Count -eq 0 -and (Get-TraceLine $r 'lock ').Count -eq 0) "trace=$($r.Trace -join ' | ')"
  Vector 'wrong token: the disk is unchanged' ((Get-Hash (Read-PhysicalDisk $n $rawBytes)) -eq $payloadHash)
  if ($null -eq $prompt) { throw 'no prompt line was printed; the token vectors cannot run' }
  $token = $prompt.Token
  Write-Host "prompt token: '$token'"

  # The same token as s5 derives it from the listing: SERIAL's last four, or
  # SIZE when the serial is "-".
  $lt = Get-ListToken $n
  Write-Host "list row: $($lt.Row)"
  Write-Host "list-derived token: '$($lt.Token)' clipped=$($lt.Clipped)"
  if (-not $lt.Clipped) {
    Vector 'the prompt token is the listing''s SERIAL tail (or SIZE when the serial is -)' ($lt.Token -eq $token) "list='$($lt.Token)' prompt='$token'"
  } else {
    Write-Host 'note: the listing clipped the serial cell; the derivation is not asserted'
  }

  # Redirected stdin, no --yes: refused before any write-open (wNoTerminal).
  $r = Invoke-Windd 'redirected stdin without --yes' @("if=$img1Path", "of=disk:$n", '--allow-fixed')
  Vector 'redirected stdin without --yes: exit 1, needs a console' `
    ($r.Code -eq 1 -and $r.Output.Contains('needs a console')) "code=$($r.Code) output=$($r.Output.Trim())"
  Vector 'redirected stdin without --yes: the prompt block was shown first' ($null -ne (Get-PromptToken $r.Output)) "output=$($r.Output.Trim())"
  Vector 'redirected stdin without --yes: no open role=dst and no lock line' `
    ((Get-TraceLine $r 'open role=dst').Count -eq 0 -and (Get-TraceLine $r 'lock ').Count -eq 0) "trace=$($r.Trace -join ' | ')"
  Vector 'redirected stdin without --yes: the disk is unchanged' ((Get-Hash (Read-PhysicalDisk $n $rawBytes)) -eq $payloadHash)

  # --yes: no question, the block on stderr, the disk written.
  Assert-VhdDisk -Path $rawVhd -DiskNumber $n -SizeBytes $rawBytes
  $r = Invoke-WinddSplit '--yes' @("if=$img1Path", "of=disk:$n", '--allow-fixed', '--yes')
  $errPrompt = Get-PromptToken $r.StdErr
  Vector '--yes: exit 0' ($r.Code -eq 0) "code=$($r.Code) stderr=$($r.StdErr.Trim())"
  Vector '--yes: the prompt block is on stderr, with the table header and the token line' `
    ($null -ne $errPrompt -and $errPrompt.Token -eq $token -and $errPrompt.Disk -eq $n -and $r.StdErr -match '(?m)^DISK\s+SIZE\s') "stderr=$($r.StdErr.Trim())"
  Vector '--yes: nothing on stdout' ($r.StdOut.Trim().Length -eq 0) "stdout=$($r.StdOut.Trim())"
  Vector '--yes: dst opened as an unbuffered disk; xfer, flush and update traced; nothing locked (no volume)' `
    ((Test-DstDiskOpen $r) -and (Get-TraceLine $r 'xfer ').Count -eq 1 -and (Get-TraceLine $r 'flush role=dst').Count -eq 1 -and
     (Get-TraceLine $r "update disk=$n").Count -eq 1 -and (Get-TraceLine $r 'lock ').Count -eq 0 -and (Get-TraceLine $r 'unlock ').Count -eq 0) `
    "trace=$($r.Trace -join ' | ')"
  Vector '--yes: the disk holds the image' ((Get-Hash (Read-PhysicalDisk $n $rawBytes)) -eq (Get-Hash $img1))

  # The right token, typed through ptyrun: the second image lands.
  Assert-VhdDisk -Path $rawVhd -DiskNumber $n -SizeBytes $rawBytes
  $r = Invoke-WinddPty 'right token' $token @("if=$img2Path", "of=disk:$n", '--allow-fixed')
  Vector 'right token: exit 0' ($r.Code -eq 0) "code=$($r.Code) output=$($r.Output.Trim())"
  Vector 'right token: dst opened as an unbuffered disk; xfer, flush and update traced; nothing locked' `
    ((Test-DstDiskOpen $r) -and (Get-TraceLine $r 'xfer ').Count -eq 1 -and (Get-TraceLine $r 'flush role=dst').Count -eq 1 -and
     (Get-TraceLine $r "update disk=$n").Count -eq 1 -and (Get-TraceLine $r 'lock ').Count -eq 0) "trace=$($r.Trace -join ' | ')"
  Vector 'right token: the disk holds the second image' ((Get-Hash (Read-PhysicalDisk $n $rawBytes)) -eq (Get-Hash $img2))
} catch {
  Write-Host "FAIL exception: $($_.Exception.Message)"
  Write-Host $_.ScriptStackTrace
  $failures++
} finally {
  Remove-Item Env:\WINDD_TRACE -ErrorAction SilentlyContinue
  foreach ($v in @($rawVhd)) {
    try { Dismount-TestVhd -Path $v } catch { Write-Host "warning: could not detach ${v}: $($_.Exception.Message)" }
  }
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

if ($failures -gt 0) { Write-Host "DEVICE-WRITE-E2E: FAIL ($failures)"; exit 1 }
Write-Host 'DEVICE-WRITE-E2E: PASS'
