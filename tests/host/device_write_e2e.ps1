# device_write_e2e.ps1 - RFC-0002 s10 and s11 gate: the confirmation through
# windd.exe on the host (s10), and the load-bearing property end to end: a disk
# with a mounted NTFS volume, imaged byte-exact (s11). Requires elevation,
# bin\windd.exe and bin\ptyrun.exe (dev.ps1 build).
#
# The fixtures are fixed VHDs attached READ-WRITE: the only disks in this
# repository's tests that windd writes. Their bus is BusTypeFileBackedVirtual,
# so the guard ranks them fixed disks (decision d1): without --allow-fixed the
# write is refused, and every other vector passes the flag.
#   s10  a raw 5 MiB VHD (no partition table, no volume). The console vectors
#        run through ptyrun.exe, which types the answer into the pseudo console
#        once the prompt appears; the --yes vector runs the exe directly with
#        stderr captured apart from stdout, since the block must be on stderr.
#   s11  New-FormattedVhd's 64 MiB NTFS VHD (label WINDDFIX, known.bin),
#        mounted with a letter, a background job reading known.bin in a loop
#        while windd (--yes, stderr apart) writes the raw bytes of a second
#        64 MiB VHD formatted at a different partition offset with the label
#        WINDDNEW and image.bin. Asserted: exit 0; the `locked and dismounted`
#        line on stderr; the trace order (xfer, then every lock, then the
#        dismount, then flush, update, unlock: the writes happen between the
#        dismount and the flush, so every lock and dismount line precedes the
#        first write); Windows re-read the table in place (the WINDDNEW volume
#        mounts on the same disk, image.bin reads back, the partition starts
#        at the image's offset, and the WINDDFIX volume and known.bin are
#        gone); then, after detach, Read-VhdSlice reads the disk back and
#        every byte a mount cannot touch is asserted equal to the image: the
#        bytes ahead of the partition (the table), the bytes past its end, and
#        image.bin's data extents (40 MiB of the 64, at the clusters fsutil
#        recorded when the image was made). The whole-disk hash is printed,
#        not asserted: Windows mounted WINDDNEW the moment the table was
#        re-read, and NTFS rewrites its own metadata on a mount.
#   s13a the s11 VHD attached again: its WINDDNEW volume written as a VOLUME
#        target (vol:X, or the GUID path) with a random pattern the size of the
#        partition, through ptyrun (the wrong token first, whose prompt names
#        the volume and its disk; then the right one). Asserted: exit 0; the
#        `locked and dismounted` line; the trace order open, xfer, lock,
#        dismount, flush, unlock with no `update` line (a volume changes no
#        table), the lock on the volume's GUID with disk=N and the dst open as
#        kind=volume; then, after detach, the partition reads back byte-exact
#        (its trailing sectors included) and the bytes ahead of it unchanged.
# Every fixture is detached in `finally`. One line per vector; ends with
# DEVICE-WRITE-E2E: PASS.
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
#   * the lock set removed (RFC-0002 mutation table, s11 row; the cause behind
#     property 1): Windows refuses a direct write inside a mounted volume, so
#     the first write that lands inside the partition fails with
#     ERROR_ACCESS_DENIED and windd exits 3 with `(error 5)`. Measured against
#     a mutant exe from a throwaway branch: in src/windd/devicewrite.nim
#     `steps`, delete step 4 (the `lockSet` call through `s.holding = true`),
#     commit, `dev.ps1 build`, run this script elevated. The s11 vectors go
#     red; the `s11: exit 0` FAIL line prints the code, stderr and trace that
#     are the measurement (code=3, `(error 5)`, no `lock` or `dismount` line).
#     The measured results are in the RFC's Mutation table; the rows run in
#     CI through .github/workflows/mutation.yml.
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

# The exe in ptyrun's pseudo console, $Answer typed once $AnswerOn ("to write
# disk"; a volume target's prompt says "to write volume") has appeared. The
# console merges the two streams; Output is that stream.
function Invoke-WinddPty([string] $label, [string] $Answer, [string[]] $WinddArgs, [string] $AnswerOn = 'to write disk') {
  $trace = New-TracePath $label
  try {
    $out = & $ptyrun '--answer' $Answer '--answer-on' $AnswerOn '--timeout' "$runSeconds" '--' $exe @WinddArgs | Out-String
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

# `Type <token> to write volume V on disk N:` (s13a: V is a letter such as E:, or
# the GUID path when the volume has no letter) from an output; $null when absent.
function Get-VolumePromptToken([string] $text) {
  if ($text -match 'Type (?<tok>\S+(?: \S+)*?) to write volume (?<vol>\S+) on disk (?<n>\d+):') {
    return [pscustomobject]@{ Token = $Matches.tok; Volume = $Matches.vol; Disk = [int] $Matches.n }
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

# The index of the first trace line with the prefix, or -1; and every index.
function Get-TraceIndex([string[]] $trace, [string] $prefix) {
  $all = @()
  for ($i = 0; $i -lt $trace.Count; $i++) { if ($trace[$i].StartsWith($prefix)) { $all += $i } }
  , $all
}

$rawVhd = Join-Path $tmp 'raw.vhd'
$tgtVhd = Join-Path $tmp 'target.vhd'
$imgVhd = Join-Path $tmp 'image.vhd'
$reader = $null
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

  # RFC-0002 s25: an image larger than the target, its length known (a file), is
  # refused before the prompt: exit 1 with the planner's size words, no prompt
  # block, nothing opened for write. No --yes and no console: had the prompt run,
  # the refusal would have been the no-terminal one, after the prompt block.
  $bigPath = Join-Path $tmp 'image_big.bin'
  $big = New-RandomImage $bigPath 2003 ($rawBytes + 1MB)
  $r = Invoke-Windd 'image larger than the target' @("if=$bigPath", "of=disk:$n", '--allow-fixed')
  Vector 'image larger than the target: refused before the prompt' `
    ($r.Code -eq 1 -and $r.Output -match 'the write needs \d+ bytes of the target but it holds \d+' -and
     $null -eq (Get-PromptToken $r.Output) -and $r.Output -notmatch 'Type .* to write' -and
     (Get-TraceLine $r 'open role=dst').Count -eq 0) "code=$($r.Code) output=$($r.Output.Trim()) trace=$($r.Trace -join ' | ')"
  Vector 'image larger than the target: the disk is unchanged' ((Get-Hash (Read-PhysicalDisk $n $rawBytes)) -eq $payloadHash)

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

  # The raw fixture is done; s11 wants only its own disk attached.
  Dismount-TestVhd -Path $rawVhd

  # ---------------- s11: the property on a disk with a mounted NTFS volume ----------------
  $tgtBytes = 64MB
  $tgt = New-FormattedVhd -Path $tgtVhd -SizeBytes $tgtBytes
  # image.bin is large (40 MiB of the 61 MiB volume) so that its data extents,
  # the bytes the readback below can assert after a mount, cover most of the
  # disk; a random pattern, so no sector of it repeats another.
  $imgKnown = New-Object byte[] 40MB
  [Random]::new(1111).NextBytes($imgKnown)
  $img = New-FormattedVhd -Path $imgVhd -SizeBytes $tgtBytes -PartitionOffset 2MB -Label 'WINDDNEW' -KnownFile 'image.bin' -KnownBytes $imgKnown
  Write-Host "s11 target: partition offset $($tgt.PartitionOffset) size $($tgt.PartitionSize), label $($tgt.Label)"
  Write-Host "s11 image: partition offset $($img.PartitionOffset) size $($img.PartitionSize), label $($img.Label), cluster $($img.ClusterBytes), image.bin in $(@($img.KnownExtents).Count) extent(s)"
  if (@($img.KnownExtents).Count -eq 0) { throw "s11: fsutil file queryExtents gave no extents for image.bin: $($img.KnownExtentsText -join ' | ')" }
  Vector 's11: the image''s partition offset differs from the target''s' ($img.PartitionOffset -ne $tgt.PartitionOffset) "image=$($img.PartitionOffset) target=$($tgt.PartitionOffset)"
  # The image: the second VHD's raw bytes, which is the file less its footer.
  $image = Read-VhdSlice -Path $imgVhd -Offset 0 -Length $tgtBytes
  $imagePath = Join-Path $tmp 'image.bin'
  [IO.File]::WriteAllBytes($imagePath, $image)
  $imageHash = Get-Hash $image

  # Attached read-write, made online and writable first (a volume cannot mount
  # on an offline disk), then the volume is waited for.
  $mt = Mount-TestVhd -Path $tgtVhd -ReadWrite
  $tn = $mt.Number
  Set-FixtureWritable -Path $tgtVhd -Number $tn -SizeBytes $tgtBytes
  $letter = $null
  $deadline = [DateTime]::UtcNow.AddSeconds(30)
  while ([DateTime]::UtcNow -lt $deadline) {
    $v = Get-Partition -DiskNumber $tn -ErrorAction SilentlyContinue | Get-Volume -ErrorAction SilentlyContinue |
      Where-Object { $_.Path } | Select-Object -First 1
    if ($v) { if ($v.DriveLetter) { $letter = "$($v.DriveLetter):" }; break }
    Start-Sleep -Milliseconds 250
  }
  if (-not $v) { throw "timed out waiting for a volume on disk $tn" }
  if (-not $letter) {
    # An attach can come up without the letter the format used (list_e2e).
    try {
      Get-Partition -DiskNumber $tn | Where-Object { $_.Type -ne 'Reserved' } |
        Add-PartitionAccessPath -AssignDriveLetter -ErrorAction Stop
    } catch { Write-Host "note: could not assign a drive letter: $($_.Exception.Message)" }
    $v = Get-Partition -DiskNumber $tn | Get-Volume | Where-Object { $_.DriveLetter } | Select-Object -First 1
    if ($v) { $letter = "$($v.DriveLetter):" }
  }
  $oldVol = Get-Partition -DiskNumber $tn | Get-Volume | Where-Object { $_.Path } | Select-Object -First 1
  $oldPath = $oldVol.Path
  $oldGuid = [regex]::Match($oldPath, '\{[0-9a-fA-F-]+\}').Value
  $oldRoot = if ($letter) { "$letter\" } else { $oldPath }
  Write-Host "s11 target: PhysicalDrive$tn, volume $oldPath letter '$letter' label '$($oldVol.FileSystemLabel)'"
  Vector 's11: the target volume is mounted with a drive letter' ([bool] $letter) "volume=$oldPath"
  $before = [IO.File]::ReadAllBytes(($oldRoot + $tgt.KnownFile))
  Vector 's11: known.bin reads back before the write' `
    ($before.Length -eq $tgt.KnownBytes.Length -and (Test-BytesEqual $before 0 ([byte[]]$tgt.KnownBytes) 0 $before.Length) -and $oldVol.FileSystemLabel -eq $tgt.Label)
  # Test-VhdDiskIdentity: disk $tn is the VHD just attached, before anything is written.
  $dimg = Get-DiskImage -ImagePath $tgtVhd
  $bad = @(Test-VhdDiskIdentity -Disk (Get-Disk -Number $tn) -ImageNumber $dimg.Number -DiskNumber $tn -SizeBytes $tgtBytes)
  Vector "s11: Test-VhdDiskIdentity agrees disk $tn is the target VHD" ($bad.Count -eq 0) ($bad -join '; ')
  if ($bad.Count -gt 0) { throw "disk $tn is not the target VHD; not writing it" }

  # A reader on the volume for the whole copy: known.bin, opened and closed on
  # every pass (an open handle held across the lock is s14's contention case).
  # It reports its counts when the stop file appears.
  $readerFile = $oldRoot + $tgt.KnownFile
  $readerStarted = Join-Path $tmp 'reader.started'
  $readerStop = Join-Path $tmp 'reader.stop'
  $reader = Start-Job -ScriptBlock {
    param($file, $started, $stop)
    $ok = 0; $failed = 0
    while (-not (Test-Path -LiteralPath $stop)) {
      try {
        $null = [IO.File]::ReadAllBytes($file)
        $ok++
        if ($ok -eq 1) { New-Item -ItemType File -Path $started -Force | Out-Null }
      } catch { $failed++ }
      Start-Sleep -Milliseconds 10
    }
    [pscustomobject]@{ Ok = $ok; Failed = $failed }
  } -ArgumentList $readerFile, $readerStarted, $readerStop
  $deadline = [DateTime]::UtcNow.AddSeconds(60)
  while (-not (Test-Path -LiteralPath $readerStarted) -and [DateTime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 100 }
  Vector 's11: the background reader is reading known.bin' (Test-Path -LiteralPath $readerStarted) "job state $($reader.State)"

  Assert-VhdDisk -Path $tgtVhd -DiskNumber $tn -SizeBytes $tgtBytes
  $r = Invoke-WinddSplit 's11 image onto the mounted volume' @("if=$imagePath", "of=disk:$tn", '--allow-fixed', '--yes')
  New-Item -ItemType File -Path $readerStop -Force | Out-Null
  $null = Wait-Job $reader -Timeout 60
  $counts = Receive-Job $reader | Select-Object -Last 1
  Remove-Job $reader -Force -ErrorAction SilentlyContinue
  $reader = $null
  Write-Host "s11 background reader: $($counts.Ok) reads succeeded, $($counts.Failed) failed"
  $detail = "code=$($r.Code) stderr=$($r.StdErr.Trim()) trace=$($r.Trace -join ' | ')"

  Vector 's11: exit 0' ($r.Code -eq 0) $detail
  Vector 's11: nothing on stdout' ($r.StdOut.Trim().Length -eq 0) "stdout=$($r.StdOut.Trim())"
  $lockedRe = if ($letter) { "locked and dismounted $([regex]::Escape($letter)) on disk $tn" }
              else { "locked and dismounted \S*$([regex]::Escape($oldGuid))\S* on disk $tn" }
  Vector "s11: the 'locked and dismounted' line is on stderr" ($r.StdErr -match $lockedRe) "want /$lockedRe/ stderr=$($r.StdErr.Trim())"

  # The trace order. There is no per-write line: the writes happen after the
  # dismount and before the flush, so "every lock and dismount before the first
  # write" is every lock and dismount line between xfer and flush, with every
  # lock before the dismount (s6: lock all, then dismount all).
  $t = @($r.Trace)
  $iOpen = Get-TraceIndex $t 'open role=dst '
  $iXfer = Get-TraceIndex $t 'xfer '
  $iLock = Get-TraceIndex $t 'lock '
  $iDis = Get-TraceIndex $t 'dismount '
  $iFlush = Get-TraceIndex $t 'flush role=dst'
  $iUpd = Get-TraceIndex $t "update disk=$tn"
  $iUnl = Get-TraceIndex $t 'unlock '
  Vector 's11: trace has one open role=dst, one xfer, a lock, one dismount, one flush, one update and one unlock' `
    ($iOpen.Count -eq 1 -and $iXfer.Count -eq 1 -and $iLock.Count -ge 1 -and $iDis.Count -eq 1 -and $iFlush.Count -eq 1 -and $iUpd.Count -eq 1 -and $iUnl.Count -eq 1) $detail
  if ($iOpen.Count -eq 1 -and $iXfer.Count -eq 1 -and $iLock.Count -ge 1 -and $iDis.Count -eq 1 -and $iFlush.Count -eq 1 -and $iUpd.Count -eq 1 -and $iUnl.Count -eq 1) {
    $lockMax = ($iLock | Measure-Object -Maximum).Maximum
    Vector 's11: every lock and dismount line comes after xfer and before flush (before the first write)' `
      ($iOpen[0] -lt $iXfer[0] -and $iXfer[0] -lt $iLock[0] -and $lockMax -lt $iDis[0] -and $iDis[0] -lt $iFlush[0]) $detail
    Vector 's11: flush comes before update, which comes before every unlock' ($iFlush[0] -lt $iUpd[0] -and $iUpd[0] -lt $iUnl[0]) $detail
    $volsOk = $true
    foreach ($i in @($iLock + $iDis + $iUnl)) { if ((Get-Field $t[$i] 'vol') -notmatch [regex]::Escape($oldGuid)) { $volsOk = $false } }
    foreach ($i in $iLock) { if ((Get-Field $t[$i] 'disk') -ne [string]$tn) { $volsOk = $false } }
    Vector "s11: the lock, dismount and unlock lines name the mounted volume on disk $tn" $volsOk $detail
    Write-Host "s11 lock attempts: $($iLock.Count)"
    Vector 's11: dst opened as an unbuffered disk' (Test-DstDiskOpen $r) $detail
  }

  # Afterward, in place: Windows re-read the table the IOCTL told it about. The
  # kernel-level evidence is the file read through the new volume's path; the
  # storage provider's cache is refreshed so Get-Partition and Get-Volume can
  # show what the kernel already has.
  $new = $null
  $deadline = [DateTime]::UtcNow.AddSeconds(90)
  while ([DateTime]::UtcNow -lt $deadline) {
    try { Update-HostStorageCache } catch { Write-Host "note: Update-HostStorageCache: $($_.Exception.Message)" }
    $vols = @(Get-Partition -DiskNumber $tn -ErrorAction SilentlyContinue | Get-Volume -ErrorAction SilentlyContinue)
    $new = $vols | Where-Object { $_.FileSystemLabel -eq $img.Label -and $_.Path } | Select-Object -First 1
    if ($new) { break }
    Start-Sleep -Milliseconds 500
  }
  Vector "s11: afterward the new volume ($($img.Label)) is mounted on disk $tn" ($null -ne $new) "volumes: $(@(Get-Partition -DiskNumber $tn -ErrorAction SilentlyContinue | Get-Volume -ErrorAction SilentlyContinue | ForEach-Object { "$($_.Path) '$($_.FileSystemLabel)'" }) -join ', ')"
  if ($new) {
    $newRoot = if ($new.DriveLetter) { "$($new.DriveLetter):\" } else { $new.Path }
    Write-Host "s11 new volume: $($new.Path) letter '$($new.DriveLetter)'"
    $got = [IO.File]::ReadAllBytes(($newRoot + $img.KnownFile))
    Vector "s11: the new volume's $($img.KnownFile) reads back" `
      ($got.Length -eq $imgKnown.Length -and (Test-BytesEqual $got 0 $imgKnown 0 $got.Length)) "bytes=$($got.Length)"
    Vector "s11: $($tgt.KnownFile) is gone from the new volume" (-not (Test-Path -LiteralPath ($newRoot + $tgt.KnownFile)))
    $part = @(Get-Partition -DiskNumber $tn | Where-Object { $_.Type -ne 'Reserved' })
    Vector "s11: the partition now starts at the image's offset $($img.PartitionOffset)" `
      ($part.Count -eq 1 -and [uint64]$part[0].Offset -eq $img.PartitionOffset) "partitions: $(@($part | ForEach-Object { $_.Offset }) -join ', ')"
  }
  $oldLeft = @(Get-Volume -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $oldPath }) +
    @(Get-Partition -DiskNumber $tn -ErrorAction SilentlyContinue | Get-Volume -ErrorAction SilentlyContinue | Where-Object { $_.FileSystemLabel -eq $tgt.Label })
  Vector "s11: the old volume ($($tgt.Label), $oldGuid) is gone" ($oldLeft.Count -eq 0) "left: $(@($oldLeft | ForEach-Object { "$($_.Path) '$($_.FileSystemLabel)'" }) -join ', ')"
  if ($letter) {
    Vector "s11: $letter\$($tgt.KnownFile) no longer exists" (-not (Test-Path -LiteralPath ("$letter\" + $tgt.KnownFile)))
  }

  # Byte-exact, through the VHD file after detach: the oracle shares nothing
  # with the disk stack the write went through. The whole disk cannot be
  # compared: Windows mounted WINDDNEW as soon as windd's update made it
  # re-read the table, and an NTFS mount writes its own metadata ($LogFile's
  # restart area, the $Volume record, access times, System Volume Information
  # on a fresh volume). What a mount can never touch is asserted instead: the
  # bytes ahead of the partition (the table and the gap), the bytes past the
  # partition's end, and image.bin's data clusters, whose places fsutil
  # recorded when the image was made and which NTFS does not move. Together
  # they are most of the disk; the coverage is printed, the whole-disk hash
  # too, as a note.
  Dismount-TestVhd -Path $tgtVhd
  $back = Read-VhdSlice -Path $tgtVhd -Offset 0 -Length $tgtBytes
  $headLen = [int] $img.PartitionOffset
  $partEnd = [int] ($img.PartitionOffset + $img.PartitionSize)
  Vector "s11: byte-exact readback ahead of the partition (the table, bytes 0..$headLen)" `
    (Test-BytesEqual $back 0 $image 0 $headLen) "bytes=$headLen"
  Vector "s11: byte-exact readback past the partition's end (bytes $partEnd..$tgtBytes)" `
    (Test-BytesEqual $back $partEnd $image $partEnd ($tgtBytes - $partEnd)) "bytes=$($tgtBytes - $partEnd)"
  $extents = @($img.KnownExtents)
  [long] $covered = 0
  $extentsInside = $true
  $extentsEqual = $true
  foreach ($e in $extents) {
    if ($e.Offset -lt $img.PartitionOffset -or $e.Offset + $e.Length -gt [uint64] $partEnd) { $extentsInside = $false; continue }
    if (-not (Test-BytesEqual $back ([int] $e.Offset) $image ([int] $e.Offset) ([int] $e.Length))) { $extentsEqual = $false }
    $covered += [long] $e.Length
  }
  $extentWords = @($extents | ForEach-Object { "$($_.Offset)+$($_.Length)" }) -join ', '
  Vector "s11: image.bin's data extents lie inside the partition and cover its $($imgKnown.Length) bytes" `
    ($extents.Count -gt 0 -and $extentsInside -and $covered -ge $imgKnown.Length) "extents=$extentWords fsutil=$($img.KnownExtentsText -join ' | ')"
  Vector "s11: byte-exact readback of image.bin's data extents ($covered bytes at the clusters the image put them)" `
    ($extents.Count -gt 0 -and $extentsEqual) "extents=$extentWords"
  $asserted = $headLen + ($tgtBytes - $partEnd) + $covered
  Write-Host ("s11 byte-exact coverage: {0} of {1} bytes ({2:P1}); the rest is the file system's own clusters, which the mount rewrote" -f $asserted, $tgtBytes, ($asserted / $tgtBytes))
  Write-Host ('s11 note: whole-disk hash equal to the image: ' + ((Get-Hash $back) -eq $imageHash) + ' (not asserted: NTFS writes $LogFile, $Volume and System Volume Information when Windows mounts the new volume)')

  # ---------------- s13a: a volume target, byte-exact over the whole partition ----------------
  # The s11 target VHD now carries the image's WINDDNEW volume at 2 MiB. It is
  # attached again, and a random pattern the size of the partition is written
  # over the VOLUME (vol:X, or the GUID path when no letter comes): the lock and
  # the dismount go on the write handle itself, the trailing sectors past the
  # file system's end are written too (FSCTL_ALLOW_EXTENDED_DASD_IO), and the
  # bytes ahead of the partition (the table) are untouched.
  $mv = Mount-TestVhd -Path $tgtVhd -ReadWrite
  $vn = $mv.Number
  Set-FixtureWritable -Path $tgtVhd -Number $vn -SizeBytes $tgtBytes
  $vv = $null
  $deadline = [DateTime]::UtcNow.AddSeconds(30)
  while ([DateTime]::UtcNow -lt $deadline) {
    $vv = Get-Partition -DiskNumber $vn -ErrorAction SilentlyContinue | Get-Volume -ErrorAction SilentlyContinue |
      Where-Object { $_.Path } | Select-Object -First 1
    if ($vv) { break }
    Start-Sleep -Milliseconds 250
  }
  if (-not $vv) { throw "s13a: timed out waiting for a volume on disk $vn" }
  if (-not $vv.DriveLetter) {
    try {
      Get-Partition -DiskNumber $vn | Where-Object { $_.Type -ne 'Reserved' } |
        Add-PartitionAccessPath -AssignDriveLetter -ErrorAction Stop
      $vv = Get-Partition -DiskNumber $vn | Get-Volume | Where-Object { $_.Path } | Select-Object -First 1
    } catch { Write-Host "note: s13a: could not assign a drive letter: $($_.Exception.Message)" }
  }
  $vPart = @(Get-Partition -DiskNumber $vn | Where-Object { $_.Type -ne 'Reserved' })
  if ($vPart.Count -ne 1) { throw "s13a: expected one partition on disk $vn, found $($vPart.Count)" }
  $volOff = [uint64] $vPart[0].Offset
  $volLen = [uint64] $vPart[0].Size
  $volGuid = [regex]::Match($vv.Path, '\{[0-9a-fA-F-]+\}').Value
  $volLetter = if ($vv.DriveLetter) { "$($vv.DriveLetter):" } else { $null }
  $volSpelling = if ($volLetter) { "vol:$($vv.DriveLetter)" } else { $vv.Path.TrimEnd('\') }
  $volName = if ($volLetter) { $volLetter } else { $vv.Path }
  Write-Host "s13a target: $volSpelling ($($vv.Path)) on PhysicalDrive$vn, partition at $volOff, $volLen bytes"
  Vector 's13a: the volume target is the one non-reserved partition, past the table' ($volOff -gt 0 -and $volLen -gt 0 -and $volOff + $volLen -le $tgtBytes) "offset=$volOff size=$volLen"
  $volImagePath = Join-Path $tmp 'volume.bin'
  $volImage = New-RandomImage $volImagePath 4242 ([int] $volLen)
  $volImageHash = Get-Hash $volImage
  $headBefore = Get-Hash (Read-PhysicalDisk $vn ([long] $volOff))
  Assert-VhdDisk -Path $tgtVhd -DiskNumber $vn -SizeBytes $tgtBytes

  # The wrong token: the prompt names the volume and its disk; nothing is opened for write.
  $r = Invoke-WinddPty 's13a wrong token' 'nope' @("if=$volImagePath", "of=$volSpelling", '--allow-fixed') -AnswerOn 'to write volume'
  $vp = Get-VolumePromptToken $r.Output
  Vector "s13a wrong token: the prompt names volume $volName on disk $vn" ($null -ne $vp -and $vp.Disk -eq $vn -and $vp.Volume -eq $volName) "output=$($r.Output.Trim())"
  Vector 's13a wrong token: exit 1, not confirmed' ($r.Code -eq 1 -and $r.Output -match 'not confirmed') "code=$($r.Code) output=$($r.Output.Trim())"
  Vector 's13a wrong token: probe role=dst saw the volume on its disk, no open role=dst, no lock' `
    ((Get-TraceLine $r 'probe role=dst').Count -eq 1 -and (Get-Field (Get-TraceLine $r 'probe role=dst')[0] 'devnum') -eq [string]$vn -and
     (Get-TraceLine $r 'open role=dst').Count -eq 0 -and (Get-TraceLine $r 'lock ').Count -eq 0) "trace=$($r.Trace -join ' | ')"
  if ($null -eq $vp) { throw 's13a: no volume prompt line was printed; the token vectors cannot run' }
  $vtok = $vp.Token
  $vlt = Get-ListToken $vn
  if (-not $vlt.Clipped) {
    Vector "s13a: the volume prompt's token is disk $vn's token from the listing (d3)" ($vlt.Token -eq $vtok) "list='$($vlt.Token)' prompt='$vtok'"
  } else { Write-Host "note: s13a: the listing clipped disk $vn's row; the token derivation is not asserted" }

  # The right token: the volume is written through the handle it is locked on.
  Assert-VhdDisk -Path $tgtVhd -DiskNumber $vn -SizeBytes $tgtBytes
  $r = Invoke-WinddPty 's13a right token' $vtok @("if=$volImagePath", "of=$volSpelling", '--allow-fixed') -AnswerOn 'to write volume'
  $detail = "code=$($r.Code) output=$($r.Output.Trim()) trace=$($r.Trace -join ' | ')"
  Vector 's13a: exit 0' ($r.Code -eq 0) $detail
  Vector "s13a: the 'locked and dismounted $volName on disk $vn' line" ($r.Output -match "locked and dismounted $([regex]::Escape($volName)) on disk $vn") $detail
  $t = @($r.Trace)
  $iOpen = Get-TraceIndex $t 'open role=dst '
  $iXfer = Get-TraceIndex $t 'xfer '
  $iLock = Get-TraceIndex $t 'lock '
  $iDis = Get-TraceIndex $t 'dismount '
  $iFlush = Get-TraceIndex $t 'flush role=dst'
  $iUpd = Get-TraceIndex $t 'update '
  $iUnl = Get-TraceIndex $t 'unlock '
  Vector 's13a: trace has one open role=dst, one xfer, a lock, one dismount, one flush, one unlock and no update (a volume changes no table)' `
    ($iOpen.Count -eq 1 -and $iXfer.Count -eq 1 -and $iLock.Count -ge 1 -and $iDis.Count -eq 1 -and $iFlush.Count -eq 1 -and $iUnl.Count -eq 1 -and $iUpd.Count -eq 0) $detail
  if ($iOpen.Count -eq 1 -and $iXfer.Count -eq 1 -and $iLock.Count -ge 1 -and $iDis.Count -eq 1 -and $iFlush.Count -eq 1 -and $iUnl.Count -eq 1) {
    $lockMax = ($iLock | Measure-Object -Maximum).Maximum
    Vector 's13a: open < xfer < every lock < dismount < flush < unlock' `
      ($iOpen[0] -lt $iXfer[0] -and $iXfer[0] -lt $iLock[0] -and $lockMax -lt $iDis[0] -and $iDis[0] -lt $iFlush[0] -and $iFlush[0] -lt $iUnl[0]) $detail
    $volsOk = $true
    foreach ($i in @($iLock + $iDis + $iUnl)) { if ((Get-Field $t[$i] 'vol') -notmatch [regex]::Escape($volGuid)) { $volsOk = $false } }
    foreach ($i in $iLock) { if ((Get-Field $t[$i] 'disk') -ne [string]$vn) { $volsOk = $false } }
    Vector "s13a: the lock, dismount and unlock lines name the volume $volGuid on disk $vn" $volsOk $detail
    $o = $t[$iOpen[0]]
    Vector 's13a: dst opened as an unbuffered volume (kind=volume, mode bit 8, buffered=0)' `
      ((Get-Field $o 'kind') -eq 'volume' -and (([Convert]::ToUInt32((Get-Field $o 'mode'), 16) -band 8) -ne 0) -and (Get-Field $o 'buffered') -eq '0') $o
    Write-Host "s13a lock attempts: $($iLock.Count)"
  }

  # Byte-exact over the whole partition, through the VHD file after detach, and
  # the bytes ahead of it untouched.
  Dismount-TestVhd -Path $tgtVhd
  $vback = Read-VhdSlice -Path $tgtVhd -Offset ([long] $volOff) -Length ([long] $volLen)
  Vector 's13a: byte-exact readback of the pattern over the whole partition, trailing sectors included' ((Get-Hash $vback) -eq $volImageHash) "bytes=$($vback.Length)"
  $head = Read-VhdSlice -Path $tgtVhd -Offset 0 -Length ([long] $volOff)
  Vector 's13a: the bytes ahead of the partition are unchanged' ((Get-Hash $head) -eq $headBefore) "bytes=$($head.Length)"
} catch {
  Write-Host "FAIL exception: $($_.Exception.Message)"
  Write-Host $_.ScriptStackTrace
  $failures++
} finally {
  Remove-Item Env:\WINDD_TRACE -ErrorAction SilentlyContinue
  if ($reader) {
    try { Stop-Job $reader -ErrorAction SilentlyContinue; Remove-Job $reader -Force -ErrorAction SilentlyContinue } catch { }
  }
  foreach ($v in @($rawVhd, $tgtVhd, $imgVhd)) {
    try { Dismount-TestVhd -Path $v } catch { Write-Host "warning: could not detach ${v}: $($_.Exception.Message)" }
  }
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

if ($failures -gt 0) { Write-Host "DEVICE-WRITE-E2E: FAIL ($failures)"; exit 1 }
Write-Host 'DEVICE-WRITE-E2E: PASS'
