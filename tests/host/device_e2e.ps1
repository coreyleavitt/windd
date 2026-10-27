# device_e2e.ps1 - s8 gate: windd.exe reads physical disks and volumes
# byte-exact against independent oracles, unbuffered by kernel readback
# (RFC-0001 s8). Requires elevation and bin\windd.exe (dev.ps1 build).
#
# Fixtures are fixed-format VHDs attached read-only, so no vector can modify
# anything even if a target refusal were broken. Every fixture is detached in
# `finally`. One line per vector; ends with DEVICE-E2E: PASS.
#
# Mutation note (host only): removing FSCTL_ALLOW_EXTENDED_DASD_IO from
# win32device.nim is caught by the vectors "vol:X last 64 KiB" and
# "\\.\X: last 64 KiB" (and the whole-volume vectors): the file system ends
# one sector before the partition does, so without the FSCTL the trailing
# sectors are unreadable and the copy fails or stops short.
#
# s24: an unhinted path is told volume from disk with a disk only on positive
# evidence (a volume taken for a disk loses its trailing sectors; a disk taken
# for a volume costs one harmless FSCTL): the volume-extents ioctl answered ->
# volume; else a whole-disk partition layout -> disk; else volume. The vectors
# "GLOBALROOT volume device" and "GLOBALROOT Partition0" prove a real volume
# handle answers the ioctl and a real disk handle does not. The superfloppy
# shape itself (a file system with no partition table, which the old partition-
# offset heuristic called a disk) cannot be produced cheaply on the runner,
# since Format-Volume needs a partition; the unit truth table for deviceKind
# (tests/unit/t_devicecap.nim) carries that case. Mutation: the fixture
# volume's partition does not start at 0, so extents-never-answered alone
# still yields volume; making the layout test always true as well turns the
# GLOBALROOT volume vector red (kind=disk, the FSCTL skipped).
#
# s28: the device open line names the signal that decided the kind
# (`evidence=`). The GLOBALROOT volume vector asserts `extents` and the
# Partition0 vector `layout`, so removing the extents signal alone is now red
# (the volume would be decided by `layout` or `none`), which the layout test
# used to cover for.
$ErrorActionPreference = 'Stop'

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  [Console]::Error.WriteLine('device_e2e: this script must run from an elevated shell')
  exit 1
}
. "$PSScriptRoot\New-FixedVhd.ps1"

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$exe = Join-Path $repo 'bin\windd.exe'
if (-not (Test-Path $exe)) {
  [Console]::Error.WriteLine("device_e2e: $exe not found; build it with dev.ps1 build")
  exit 1
}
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

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('windd-device-' + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($tmp) | Out-Null
$seq = 0

# Runs windd with WINDD_TRACE set; keeps the trace for the CI artifact.
function Invoke-Windd([string] $label, [string[]] $WinddArgs) {
  $script:seq++
  $trace = Join-Path $tmp ("trace{0}.txt" -f $script:seq)
  $env:WINDD_TRACE = $trace
  try {
    $out = & $exe @WinddArgs 2>&1 | Out-String
    $code = $LASTEXITCODE
  } finally { Remove-Item Env:\WINDD_TRACE -ErrorAction SilentlyContinue }
  $lines = @()
  if (Test-Path $trace) {
    $lines = @(Get-Content -LiteralPath $trace | Where-Object { $_ })
    $safe = ($label -replace '[^A-Za-z0-9._-]', '_')
    Copy-Item -LiteralPath $trace -Destination (Join-Path $results ("device_e2e_{0:D2}_{1}.trace" -f $script:seq, $safe)) -Force
  }
  [pscustomobject]@{ Code = $code; Output = $out; Trace = $lines }
}

function Get-Field([string] $line, [string] $key) {
  foreach ($part in $line -split '\s+') {
    if ($part.StartsWith("$key=")) { return $part.Substring($key.Length + 1) }
  }
  $null
}

# The leading comma keeps a one-line result an array: without it the
# pipeline unrolls it to a bare string, and [0] then indexes a character.
function Get-TraceLine($run, [string] $prefix) {
  , @($run.Trace | Where-Object { $_.StartsWith($prefix) })
}

# True when the src open line has the wanted kind, mode bit 0x8
# (FILE_NO_INTERMEDIATE_BUFFERING, read back from the kernel) and buffered=0.
function Test-SrcOpen($run, [string] $kind) {
  $o = Get-TraceLine $run 'open role=src '
  if ($o.Count -ne 1) { return $false }
  $mode = [Convert]::ToUInt32((Get-Field $o[0] 'mode'), 16)
  (Get-Field $o[0] 'kind') -eq $kind -and ($mode -band 8) -eq 8 -and (Get-Field $o[0] 'buffered') -eq '0'
}

# True when the dst open line is a file opened unbuffered: kind=file, mode bit
# 0x8 (FILE_NO_INTERMEDIATE_BUFFERING, read back from the kernel), buffered=0,
# and no 'opened buffered' notice on stderr (RFC-0001 definition of done: the
# bit on every handle).
function Test-DstOpen($run) {
  $o = Get-TraceLine $run 'open role=dst '
  if ($o.Count -ne 1) { return $false }
  $mode = [Convert]::ToUInt32((Get-Field $o[0] 'mode'), 16)
  (Get-Field $o[0] 'kind') -eq 'file' -and ($mode -band 8) -eq 8 -and
    (Get-Field $o[0] 'buffered') -eq '0' -and -not $run.Output.Contains('opened buffered')
}

# Independent adapter oracle: IOCTL_STORAGE_QUERY_PROPERTY with
# StorageAdapterProperty on the physical drive, then the RFC s8 cap (min of
# MaximumTransferLength and MaximumPhysicalPages * page size, 0 and 0xFFFFFFFF
# unbounded, the DWORD bound, rounded down to a unit multiple). Shares no code
# with windd.
function Get-AdapterCap([int] $number, [int64] $unit) {
  $path = '\\.\PhysicalDrive' + $number
  $h = [WinddTest.Adapter]::CreateFileW($path, 0, 3, [IntPtr]::Zero, 3, 0, [IntPtr]::Zero)
  if ($h -eq [IntPtr](-1)) { throw "oracle: cannot open $path" }
  try {
    $q = New-Object byte[] 12
    $q[0] = 1   # PropertyId = StorageAdapterProperty; QueryType 0 = standard
    $o = New-Object byte[] 64
    [uint32] $ret = 0
    if (-not [WinddTest.Adapter]::DeviceIoControl($h, 0x2D1400, $q, 12, $o, 64, [ref]$ret, [IntPtr]::Zero)) {
      throw "oracle: IOCTL_STORAGE_QUERY_PROPERTY failed on $path"
    }
  } finally { [void][WinddTest.Adapter]::CloseHandle($h) }
  $mtl = [BitConverter]::ToUInt32($o, 8)
  $mpp = [BitConverter]::ToUInt32($o, 12)
  $page = [int64][Environment]::SystemPageSize
  Write-Host "oracle: PhysicalDrive$number MaximumTransferLength=$mtl MaximumPhysicalPages=$mpp page=$page"
  [int64] $cap = 4294967295
  if ($mtl -ne 0 -and $mtl -ne 4294967295) { $cap = [Math]::Min($cap, [int64]$mtl) }
  if ($mpp -ne 0 -and $mpp -ne 4294967295) { $cap = [Math]::Min($cap, [int64]$mpp * $page) }
  $cap - ($cap % $unit)
}

function Get-Hash([byte[]] $b) {
  [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($b))
}

function Get-Slice([byte[]] $b, [long] $off, [long] $len) {
  $s = New-Object byte[] $len
  [Array]::Copy($b, $off, $s, 0, $len)
  , $s
}

# Runs windd, then compares the output file with the wanted bytes.
function Test-Image([string] $name, [string[]] $WinddArgs, [byte[]] $want, [string] $kind, [string] $evidence = '') {
  $out = Join-Path $tmp ("out{0}.bin" -f ($script:seq + 1))
  $r = Invoke-Windd $name (@($WinddArgs) + @("of=$out"))
  $got = if (Test-Path $out) { [IO.File]::ReadAllBytes($out) } else { [byte[]]@() }
  $same = $got.Length -eq $want.Length -and (Get-Hash $got) -eq (Get-Hash $want)
  $open = Test-SrcOpen $r $kind
  $dopen = Test-DstOpen $r
  # The signal that decided the device kind (s28), when the caller names one.
  $evOk = $true
  $evSeen = ''
  if ($evidence) {
    $so = Get-TraceLine $r 'open role=src '
    $evSeen = if ($so.Count -eq 1) { Get-Field $so[0] 'evidence' } else { '<no single src open line>' }
    $evOk = $evSeen -eq $evidence
  }
  Vector $name ($r.Code -eq 0 -and $same -and $open -and $dopen -and $evOk) `
    "code=$($r.Code) bytes=$($got.Length)/$($want.Length) equal=$same srcOpenOk=$open dstOpenOk=$dopen evidence=$evSeen(want '$evidence') output=$($r.Output.Trim()) trace=$($r.Trace -join ' | ')"
  Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue
  $r
}

# A refusal: exit 1, the zero-access probe saw a device, nothing opened it as
# a target.
function Test-Refused([string] $name, [string] $target, [string] $srcFile) {
  $r = Invoke-Windd $name @("if=$srcFile", "of=$target")
  $probe = Get-TraceLine $r 'probe role=dst '
  $kindOk = $probe.Count -eq 1 -and (Get-Field $probe[0] 'kind') -eq 'device'
  $noOpen = (Get-TraceLine $r 'open role=dst').Count -eq 0
  Vector $name ($r.Code -eq 1 -and $kindOk -and $noOpen) `
    "code=$($r.Code) probeDevice=$kindOk noDstOpen=$noOpen output=$($r.Output.Trim()) trace=$($r.Trace -join ' | ')"
}

Add-Type -Namespace WinddTest -Name Dos -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = true)]
public static extern uint QueryDosDevice(string name, System.Text.StringBuilder target, uint max);
'@

Add-Type -Namespace WinddTest -Name Adapter -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = true)]
public static extern System.IntPtr CreateFileW(string name, uint access, uint share, System.IntPtr sa, uint disp, uint flags, System.IntPtr tmpl);
[System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)]
public static extern bool DeviceIoControl(System.IntPtr h, uint code, byte[] inBuf, uint inSize, byte[] outBuf, uint outSize, ref uint returned, System.IntPtr ov);
[System.Runtime.InteropServices.DllImport("kernel32.dll")]
public static extern bool CloseHandle(System.IntPtr h);
'@

$rawVhd = Join-Path $tmp 'raw.vhd'
$fmtVhd = Join-Path $tmp 'fmt.vhd'
try {
  # ---------------- raw fixture ----------------
  $payload = New-Object byte[] (5MB)
  [Random]::new(8080).NextBytes($payload)
  if ($payload[510] -eq 0x55 -and $payload[511] -eq 0xAA) { $payload[511] = 0 }
  New-FixedVhd -Path $rawVhd -Payload $payload | Out-Null
  $m = Mount-TestVhd -Path $rawVhd
  $n = $m.Number
  Write-Host "raw fixture: PhysicalDrive$n, $($payload.Length) bytes"

  $r = Test-Image "disk:$n whole payload" @("if=disk:$n") $payload 'disk'
  $maxxfer = [int64](Get-Field (Get-TraceLine $r 'open role=src ')[0] 'maxxfer')
  $unit = [int64](Get-Field (Get-TraceLine $r 'open role=src ')[0] 'unit')
  Write-Host "raw fixture: unit=$unit maxxfer=$maxxfer"
  Vector 'disk unit is 512' ($unit -eq 512) "unit=$unit"

  Test-Image "\\.\PhysicalDrive$n whole payload" @("if=\\.\PhysicalDrive$n") $payload 'disk' | Out-Null

  Test-Image 'disk skip=3 count=5' @("if=disk:$n", 'skip=3', 'count=5') (Get-Slice $payload 1536 2560) 'disk' | Out-Null

  Test-Image 'disk skip=17 count=100000 iflag=skip_bytes,count_bytes' `
    @("if=disk:$n", 'skip=17', 'count=100000', 'iflag=skip_bytes,count_bytes') (Get-Slice $payload 17 100000) 'disk' | Out-Null

  # --transfer-size=16M: the clamped size, from the same trace.
  $r = Test-Image 'disk --transfer-size=16M' @("if=disk:$n", '--transfer-size=16M') $payload 'disk'
  $x = Get-TraceLine $r 'xfer '
  $cap = Get-AdapterCap $n $unit
  Write-Host "oracle: adapter cap=$cap windd maxxfer=$maxxfer"
  Vector 'maxxfer equals the independent adapter cap' ($maxxfer -eq $cap) "maxxfer=$maxxfer oracle=$cap"
  $want = [Math]::Min(16MB, $cap)
  $want = $want - ($want % $unit)
  $got = if ($x.Count -eq 1) { [int64](Get-Field $x[0] 'size') } else { -1 }
  Vector 'transfer-size=16M clamps to min(16M, maxxfer) rounded to the unit' ($got -eq $want) "xfer=$got want=$want maxxfer=$maxxfer"

  $r = Invoke-Windd 'disk to nul' @("if=disk:$n", 'of=nul')
  $nulOpen = Get-TraceLine $r 'open role=dst '
  $nulOk = $nulOpen.Count -eq 1 -and (Get-Field $nulOpen[0] 'kind') -eq 'null'
  Vector 'of=nul from disk exits 0, dst is kind=null' ($r.Code -eq 0 -and (Test-SrcOpen $r 'disk') -and $nulOk) "code=$($r.Code) $($r.Output.Trim())"

  # ---------------- formatted fixture ----------------
  $fmt = New-FormattedVhd -Path $fmtVhd -SizeBytes 64MB
  $oracle = Read-VhdSlice -Path $fmtVhd -Offset $fmt.PartitionOffset -Length $fmt.PartitionSize
  $mf = Mount-TestVhd -Path $fmtVhd -WaitForVolume
  $letter = $mf.Volume.DriveLetter
  if ($letter) {
    $volSpell = "vol:" + $letter.TrimEnd(':')
    $dotSpell = "\\.\" + $letter
    Write-Host "formatted fixture: volume addressed via drive letter $letter"
  } else {
    $guid = $mf.Volume.Path.TrimEnd('\')
    $volSpell = "vol:" + $guid.Substring('\\?\Volume'.Length)
    $dotSpell = $guid
    Write-Host "formatted fixture: no drive letter; volume addressed via GUID $guid"
  }
  Write-Host "formatted fixture: partition offset $($fmt.PartitionOffset) size $($fmt.PartitionSize)"

  $r = Test-Image "$volSpell whole volume" @("if=$volSpell") $oracle 'volume'
  # The adapter is the disk's: the volume handle must report the same cap.
  $volSrc = (Get-TraceLine $r 'open role=src ')[0]
  $volMax = [int64](Get-Field $volSrc 'maxxfer')
  $volCap = Get-AdapterCap $mf.Number ([int64](Get-Field $volSrc 'unit'))
  Write-Host "oracle: volume adapter cap=$volCap windd maxxfer=$volMax"
  Vector 'volume maxxfer equals the independent adapter cap' ($volMax -eq $volCap) "maxxfer=$volMax oracle=$volCap"
  $r = Test-Image "$dotSpell whole volume" @("if=$dotSpell") $oracle 'volume'

  # The extended-DASD check: the file system ends before the partition does.
  # Without FSCTL_ALLOW_EXTENDED_DASD_IO these trailing sectors cannot be read.
  $tailOff = $oracle.Length - 64KB
  $tail = Get-Slice $oracle $tailOff 64KB
  Test-Image "vol:X last 64 KiB" @("if=$volSpell", "skip=$tailOff", 'iflag=skip_bytes') $tail 'volume' | Out-Null
  Test-Image "\\.\X: last 64 KiB" @("if=$dotSpell", "skip=$tailOff", 'iflag=skip_bytes') $tail 'volume' | Out-Null

  # ---------------- classification by handle, not by spelling (s24) ----------------
  # Object-namespace spellings carry no hint, so openDevice must tell volume
  # from disk by the volume-extents ioctl.
  $volName = $mf.Volume.Path.TrimEnd('\').Substring('\\?\'.Length)
  $sbv = New-Object Text.StringBuilder 1024
  if ([WinddTest.Dos]::QueryDosDevice($volName, $sbv, 1024) -le 0) { throw "QueryDosDevice($volName) failed" }
  $volDev = $sbv.ToString().Split("`0")[0]
  Write-Host "formatted fixture: $volName is $volDev"
  Test-Image 'GLOBALROOT volume device is kind=volume, whole volume' `
    @("if=\\?\GLOBALROOT$volDev") $oracle 'volume' 'extents' | Out-Null

  $diskDev = "\Device\Harddisk$($mf.Number)\Partition0"
  $headLen = 4MB
  $head = Read-VhdSlice -Path $fmtVhd -Offset 0 -Length $headLen
  Test-Image 'GLOBALROOT Partition0 is kind=disk, first 4 MiB' `
    @("if=\\?\GLOBALROOT$diskDev", "count=$($headLen / 512)") $head 'disk' 'layout' | Out-Null

  # ---------------- target refusals on real disks ----------------
  $srcFile = Join-Path $tmp 'small.bin'
  [IO.File]::WriteAllBytes($srcFile, (Get-Slice $payload 0 65536))
  $sb = New-Object Text.StringBuilder 1024
  $dos = if ([WinddTest.Dos]::QueryDosDevice("PhysicalDrive$n", $sb, 1024) -gt 0) { $sb.ToString() }
         else { "\Device\Harddisk$n\DR$n" }
  Write-Host "PhysicalDrive$n is $dos"

  Test-Refused "of=\\.\PhysicalDrive$n is refused" "\\.\PhysicalDrive$n" $srcFile
  Test-Refused "of=\\.\GLOBALROOT$dos is refused" "\\.\GLOBALROOT$dos" $srcFile
  Test-Refused "of=disk:$n is refused" "disk:$n" $srcFile
  Test-Refused "of=$volSpell is refused" $volSpell $srcFile
  Test-Refused "of=$dotSpell is refused" $dotSpell $srcFile

  # Still readable and unchanged afterwards.
  Test-Image "disk:$n unchanged after the refusals" @("if=disk:$n") $payload 'disk' | Out-Null
  Test-Image "$volSpell unchanged after the refusals" @("if=$volSpell") $oracle 'volume' | Out-Null
} catch {
  Write-Host "FAIL exception: $($_.Exception.Message)"
  Write-Host $_.ScriptStackTrace
  $failures++
} finally {
  foreach ($v in @($rawVhd, $fmtVhd)) {
    try { Dismount-TestVhd -Path $v } catch { Write-Host "warning: could not detach ${v}: $($_.Exception.Message)" }
  }
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

if ($failures -gt 0) { Write-Host "DEVICE-E2E: FAIL ($failures)"; exit 1 }
Write-Host 'DEVICE-E2E: PASS'
