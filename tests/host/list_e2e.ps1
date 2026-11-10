# list_e2e.ps1 - s15 gate: `windd list` run under a NON-ELEVATED token shows
# the disks and volumes of two fixtures (RFC-0001 s15). Requires elevation
# (to attach the fixtures and to start the demoted process) and bin\windd.exe
# (dev.ps1 build).
#
# Fixtures, fixed VHDs detached in `finally`; the first two attached read-only:
#   raw        5 MiB, no partition table
#   formatted  64 MiB, one NTFS volume with a drive letter
#   writable   5 MiB, no partition table, attached read-write, online and
#              writable: the one disk whose GUARD cell is 'fixed' (s29)
# `windd list` runs through Invoke-Demoted (the token ci_probe selected: UAC
# linked, SAFER, or a standard local user), which is first proven not to carry
# the high integrity label. The listing must show each fixture's disk:N with
# its exact size in bytes, and the formatted fixture's vol:X with its extent
# offset and length under that disk. The spellings it printed are then pasted
# into real copies. One line per vector; ends with LIST-E2E: PASS.
#
# Each fixture disk's BUS, REM, LOG, PHYS and MAXXFER columns are checked
# against independent oracles (Get-Disk; DiskOracle.psm1's raw IOCTLs), and an
# elevated listing must put vol:C under the disk Get-Partition names.
#
# Mutation record (host only; nothing in the container sees a real disk):
#   * a wrong or dropped BUS/REM/LOG/PHYS/MAXXFER cell in win32inventory.nim
#     or the renderer (for example logical and physical sector swapped, bus
#     not mapped, maxTransfer left 0): the matching column vector goes red.
#   * windd list judging with GuardFlags(allowFixed: true) (cli.nim, aList):
#     the writable fixture's GUARD reads ok, and its 'fixed' vector goes red
#     (mutation branch mut/s29-fixed).
#   * diskExtents returning no extents or the wrong disk: the vol:C and
#     fixture-volume placement vectors go red (the volume lands in the
#     "not mapped" section or under another disk).
$ErrorActionPreference = 'Stop'

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  [Console]::Error.WriteLine('list_e2e: this script must run from an elevated shell')
  exit 1
}
. "$PSScriptRoot\New-FixedVhd.ps1"
Import-Module "$PSScriptRoot\Demote.psm1" -Force
Import-Module "$PSScriptRoot\DiskOracle.psm1" -Force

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

# The listing as rows, each tagged with the disk it sits under. The leading
# comma keeps a one-row listing an array.
function Get-ListRows([string] $text) {
  $rows = New-Object System.Collections.Generic.List[object]
  $disk = $null
  foreach ($l in ($text -split "`r?`n")) {
    if ($l -match '^disk:(\d+)\s') {
      $disk = [int] $Matches[1]
      $rows.Add([pscustomobject]@{ Kind = 'disk'; Disk = $disk; Line = $l })
    } elseif ($l -match '^  vol:') {
      $rows.Add([pscustomobject]@{ Kind = 'vol'; Disk = $disk; Line = $l })
    } elseif ($l -match '^  ! ') {
      $rows.Add([pscustomobject]@{ Kind = 'err'; Disk = $disk; Line = $l })
    } elseif ($l -match '^(volumes not mapped to a disk|disk interfaces that could not be read):') {
      $disk = $null
      $rows.Add([pscustomobject]@{ Kind = 'section'; Disk = $null; Line = $l })
    } elseif ($l -match '^  \S' -and $null -eq $disk -and $rows.Count -gt 0 -and
              @($rows | Where-Object Kind -eq 'section').Count -gt 0) {
      $rows.Add([pscustomobject]@{ Kind = 'trailing'; Disk = $null; Line = $l })
    }
  }
  , $rows.ToArray()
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

# The columns of a disk row: DISK SIZE BYTES BUS REM LOG PHYS MAXXFER GUARD then the
# free text. SIZE and MAXXFER are IEC text ("64 MiB", "512 B"; MAXXFER "-" when
# unknown). $null when the row does not have the shape.
function Get-DiskColumns([string] $line) {
  $iec = '\d+(?:\.\d+)? [A-Za-z]+'
  if ($line -notmatch ('^disk:(?<n>\d+)\s+(?<size>' + $iec + ')\s+(?<bytes>\d+)\s+(?<bus>\S+)\s+(?<rem>yes|no)\s+(?<log>\d+)\s+(?<phys>\d+)\s+(?<max>-|' + $iec + ')\s+(?<guard>[a-z-]+)(\s|$)')) { return $null }
  [pscustomobject]@{
    Number = [int] $Matches.n; Size = $Matches.size; Bytes = [uint64] $Matches.bytes
    Bus = $Matches.bus; Rem = $Matches.rem; Log = [int] $Matches.log
    Phys = [int] $Matches.phys; MaxXfer = $Matches.max; Guard = $Matches.guard
  }
}

# True when an IEC display ("1.0 MiB", "256 KiB", "512 B") can stand for the
# exact byte count: same unit, and within half of the last digit shown (windd
# rounds to nearest: 0.05 of a unit when the text has one decimal, 0.5 of a
# unit when it has none), so a value one digit off is not accepted.
function Test-IecMatches([string] $text, [int64] $bytes) {
  if ($text -notmatch '^(?<v>\d+(?:\.\d+)?) (?<u>[A-Za-z]+)$') { return $false }
  $mult = switch ($Matches.u) {
    'B' { 1L } 'KiB' { 1KB } 'MiB' { 1MB } 'GiB' { 1GB } 'TiB' { 1TB } 'PiB' { 1PB } default { return $false }
  }
  $tol = if ($Matches.v.Contains('.')) { $mult / 20.0 } else { $mult / 2.0 }
  [Math]::Abs(([double] $Matches.v) * $mult - $bytes) -le ($tol + 1e-6 * $mult)
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('windd-list-' + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($tmp) | Out-Null
$rawVhd = Join-Path $tmp 'raw.vhd'
$fmtVhd = Join-Path $tmp 'fmt.vhd'
$rwVhd = Join-Path $tmp 'rw.vhd'

# Online and writable, or the guard's verdict is offline/read-only, which it
# ranks ahead of fixed. The identity is checked before and after (as in
# device_guard_e2e).
function Set-FixtureWritable([string] $Path, [int] $Number, [uint64] $SizeBytes) {
  Assert-VhdDisk -Path $Path -DiskNumber $Number -SizeBytes $SizeBytes
  $d = Get-Disk -Number $Number
  if ($d.IsOffline) { Set-Disk -Number $Number -IsOffline $false }
  if ($d.IsReadOnly) { Set-Disk -Number $Number -IsReadOnly $false }
  Assert-VhdDisk -Path $Path -DiskNumber $Number -SizeBytes $SizeBytes
  $d = Get-Disk -Number $Number
  if ($d.IsOffline -or $d.IsReadOnly) { throw "disk $Number is still offline=$($d.IsOffline) readonly=$($d.IsReadOnly)" }
}

try {
  # ---------------- fixtures ----------------
  $rawBytes = 5MB
  $payload = New-Object byte[] $rawBytes
  [Random]::new(1515).NextBytes($payload)
  $payload[510] = 0; $payload[511] = 0
  New-FixedVhd -Path $rawVhd -Payload $payload | Out-Null
  $raw = Mount-TestVhd -Path $rawVhd
  $rawN = $raw.Number
  Write-Host "raw fixture: PhysicalDrive$rawN, $rawBytes bytes"

  # Mount-DiskImage attaches with no security descriptor, so the volume device
  # inherits the image file's ACL: in this elevated TEMP that is SYSTEM,
  # Administrators and the admin only, and the demoted run cannot open the
  # volume at all (error 5 even for FILE_READ_ATTRIBUTES; the disk opens).
  # That is deliberate: this fixture is the vector for mapping a volume to its
  # disk without opening it. Do not grant the demotion user access to the image.
  $fmtBytes = 64MB
  $fmt = New-FormattedVhd -Path $fmtVhd -SizeBytes $fmtBytes
  $mf = Mount-TestVhd -Path $fmtVhd -WaitForVolume
  $fmtN = $mf.Number
  $letter = $mf.Volume.DriveLetter
  if (-not $letter) {
    # A read-only attach can come up without the letter the format used.
    try {
      Get-Partition -DiskNumber $fmtN | Where-Object { $_.Type -ne 'Reserved' } |
        Add-PartitionAccessPath -AssignDriveLetter -ErrorAction Stop
    } catch { Write-Host "note: could not assign a drive letter: $($_.Exception.Message)" }
    $v = Get-Partition -DiskNumber $fmtN | Get-Volume | Where-Object { $_.DriveLetter } | Select-Object -First 1
    if ($v) { $letter = "$($v.DriveLetter):" }
  }
  if ($letter) {
    $volSpell = 'vol:' + $letter.TrimEnd(':').ToUpperInvariant()
  } else {
    $volSpell = 'vol:' + $mf.Volume.Path.TrimEnd('\').Substring('\\?\Volume'.Length)
  }
  Write-Host "formatted fixture: PhysicalDrive$fmtN, $fmtBytes bytes, $volSpell, partition offset $($fmt.PartitionOffset) size $($fmt.PartitionSize)"

  # The writable fixture: read-write, then online and writable. Nothing in the
  # verdict outranks 'fixed' for it: it is not read-only or offline, hosts no
  # role, has no volume and is no pool member; FileVirt is neither removable nor
  # USB or SD. So guard.nim's verdict ends at gkFixed, whose word is 'fixed'.
  $rwBytes = 5MB
  $rwPayload = New-Object byte[] $rwBytes
  [Random]::new(2929).NextBytes($rwPayload)
  $rwPayload[510] = 0; $rwPayload[511] = 0
  New-FixedVhd -Path $rwVhd -Payload $rwPayload | Out-Null
  $rw = Mount-TestVhd -Path $rwVhd -ReadWrite
  $rwN = $rw.Number
  Set-FixtureWritable -Path $rwVhd -Number $rwN -SizeBytes $rwBytes
  Write-Host "writable fixture: PhysicalDrive$rwN, $rwBytes bytes"

  # ---------------- the demoted run ----------------
  $who = Invoke-Demoted -FilePath 'whoami.exe' -ArgumentList '/groups'
  [IO.File]::WriteAllText((Join-Path $results 'list_e2e_whoami.txt'), $who.StdOut)
  Vector "demoted process ($($who.TokenKind) via $($who.Method)) lacks the high integrity label" `
    ($who.ExitCode -eq 0 -and $who.StdOut -notmatch 'S-1-16-12288') "exit=$($who.ExitCode) $($who.StdErr)"

  $run = Invoke-Demoted -FilePath $exe -ArgumentList @('list')
  [IO.File]::WriteAllText((Join-Path $results 'list_e2e_list.txt'), $run.StdOut)
  [IO.File]::WriteAllText((Join-Path $results 'list_e2e_list_stderr.txt'), $run.StdErr)
  Write-Host '--- windd list (demoted) ---'
  Write-Host $run.StdOut
  Write-Host '----------------------------'

  Vector 'demoted windd list exits 0 with nothing on stderr' `
    ($run.ExitCode -eq 0 -and $run.StdErr.Trim().Length -eq 0) "exit=$($run.ExitCode) stderr=$($run.StdErr.Trim())"
  Vector 'listing starts with the header' ($run.StdOut -match '^DISK\s+SIZE\s+BYTES\s+BUS\s') $run.StdOut

  $rows = Get-ListRows $run.StdOut

  # raw fixture
  $rawRow = @($rows | Where-Object { $_.Kind -eq 'disk' -and $_.Disk -eq $rawN })
  Vector "raw fixture: disk:$rawN is listed once" ($rawRow.Count -eq 1) "rows=$($rawRow.Count)"
  Vector "raw fixture: disk:$rawN shows its exact size $rawBytes" `
    ($rawRow.Count -eq 1 -and $rawRow[0].Line -match "^disk:$rawN\s+.*\b$rawBytes\b") ($rawRow | ForEach-Object Line)
  Vector "raw fixture: disk:$rawN has no volume rows" `
    (@($rows | Where-Object { $_.Kind -eq 'vol' -and $_.Disk -eq $rawN }).Count -eq 0)

  # formatted fixture
  $fmtRow = @($rows | Where-Object { $_.Kind -eq 'disk' -and $_.Disk -eq $fmtN })
  Vector "formatted fixture: disk:$fmtN is listed once" ($fmtRow.Count -eq 1) "rows=$($fmtRow.Count)"
  Vector "formatted fixture: disk:$fmtN shows its exact size $fmtBytes" `
    ($fmtRow.Count -eq 1 -and $fmtRow[0].Line -match "^disk:$fmtN\s+.*\b$fmtBytes\b") ($fmtRow | ForEach-Object Line)

  $off = [uint64] $fmt.PartitionOffset
  $len = [uint64] $fmt.PartitionSize
  $volRows = @($rows | Where-Object { $_.Kind -eq 'vol' -and $_.Disk -eq $fmtN })
  $mine = @($volRows | Where-Object { $_.Line -match ('^  ' + [regex]::Escape($volSpell) + '\s') })
  Vector "formatted fixture: $volSpell is listed under disk:$fmtN" ($mine.Count -eq 1) "volume rows: $($volRows | ForEach-Object Line)"
  Vector "formatted fixture: $volSpell shows extent offset $off" `
    ($mine.Count -eq 1 -and $mine[0].Line -match "\boff\s+$off\b") ($mine | ForEach-Object Line)
  Vector "formatted fixture: $volSpell shows extent length $len" `
    ($mine.Count -eq 1 -and $mine[0].Line -match "\blen\s+$len\b") ($mine | ForEach-Object Line)
  if ($letter) {
    Vector "formatted fixture: $volSpell lists its mount point $($letter.TrimEnd(':')):\" `
      ($mine.Count -eq 1 -and $mine[0].Line.Contains($letter.TrimEnd(':') + ':\')) ($mine | ForEach-Object Line)
  }

  # The fixture disk's columns against independent oracles (s15): Get-Disk
  # (the storage CIM provider) for bus, sector sizes; raw IOCTLs
  # (DiskOracle) for removability and the adapter transfer cap. Literal
  # expectations are the file-backed fixture's: FileVirt, 512 and 512.
  foreach ($fx in @(@{ Tag = 'raw'; N = $rawN; Row = $rawRow }, @{ Tag = 'formatted'; N = $fmtN; Row = $fmtRow })) {
    $n = $fx.N
    $c = if ($fx.Row.Count -eq 1) { Get-DiskColumns $fx.Row[0].Line } else { $null }
    Vector "$($fx.Tag) fixture: disk:$n row has the column shape" ($null -ne $c) ($fx.Row | ForEach-Object Line)
    if ($null -eq $c) { continue }
    $gd = Get-Disk -Number $n
    Vector "$($fx.Tag) fixture: Get-Disk agrees the bus is file-backed virtual" ("$($gd.BusType)" -eq 'File Backed Virtual') "BusType=$($gd.BusType)"
    Vector "$($fx.Tag) fixture: disk:$n BUS is FileVirt" ($c.Bus -eq 'FileVirt') "BUS=$($c.Bus)"
    $remWant = if (Get-DeviceRemovable -Number $n) { 'yes' } else { 'no' }
    Vector "$($fx.Tag) fixture: disk:$n REM is $remWant (RemovableMedia oracle)" ($c.Rem -eq $remWant) "REM=$($c.Rem)"
    Vector "$($fx.Tag) fixture: disk:$n LOG is 512 and Get-Disk's $($gd.LogicalSectorSize)" `
      ($c.Log -eq 512 -and $c.Log -eq $gd.LogicalSectorSize) "LOG=$($c.Log)"
    Vector "$($fx.Tag) fixture: disk:$n PHYS is 512 and Get-Disk's $($gd.PhysicalSectorSize)" `
      ($c.Phys -eq 512 -and $c.Phys -eq $gd.PhysicalSectorSize) "PHYS=$($c.Phys)"
    $unit = [Math]::Max([int64] $c.Log, 512)
    $cap = Get-AdapterCap -Number $n -Unit $unit
    Vector "$($fx.Tag) fixture: disk:$n MAXXFER shows the adapter cap $cap" `
      ($c.MaxXfer -ne '-' -and (Test-IecMatches $c.MaxXfer $cap)) "MAXXFER=$($c.MaxXfer)"
  }

  # A reported failure is still a failure of this gate: nothing about either
  # fixture may be listed with an error, under its disk or in a trailing section.
  $errRows = @($rows | Where-Object { $_.Kind -eq 'err' -and ($_.Disk -eq $rawN -or $_.Disk -eq $fmtN) })
  Vector 'no error rows under either fixture disk' ($errRows.Count -eq 0) ($errRows | ForEach-Object Line)
  $volGuid = [regex]::Match($mf.Volume.Path, '\{[0-9a-fA-F-]+\}').Value
  $trail = @($rows | Where-Object { $_.Kind -in 'vol', 'trailing' -and $null -eq $_.Disk -and
      ($_.Line.Contains($volSpell) -or ($volGuid -and $_.Line.Contains($volGuid)) -or $_.Line -match "PhysicalDrive($rawN|$fmtN)") })
  Vector 'neither fixture appears in a trailing (unmapped or unreadable) section' ($trail.Count -eq 0) ($trail | ForEach-Object Line)

  # ---------------- diskExtents on a volume that opens ----------------
  # The demoted token cannot open the fixture volume, so the mapping through
  # volume extents is pinned here by an ELEVATED listing: vol:C must sit under
  # the disk Get-Partition says C: lives on.
  $cDisk = (Get-Partition -DriveLetter C -ErrorAction Stop).DiskNumber
  $elev = & $exe list 2>&1 | Out-String
  [IO.File]::WriteAllText((Join-Path $results 'list_e2e_list_elevated.txt'), $elev)
  $erows = Get-ListRows $elev
  $cRows = @($erows | Where-Object { $_.Kind -eq 'vol' -and $_.Line -match '^  vol:C\s' })
  Vector "elevated listing: vol:C is listed once" ($cRows.Count -eq 1) ($cRows | ForEach-Object Line)
  Vector "elevated listing: vol:C is under disk:$cDisk (where Get-Partition says C: lives)" `
    ($cRows.Count -eq 1 -and $cRows[0].Disk -eq $cDisk) "rows: $($cRows | ForEach-Object { "disk=$($_.Disk) $($_.Line)" })"
  $ef = @($erows | Where-Object { $_.Kind -eq 'vol' -and $_.Disk -eq $fmtN -and $_.Line -match ('^  ' + [regex]::Escape($volSpell) + '\s') })
  Vector "elevated listing: $volSpell is under disk:$fmtN with offset $off" `
    ($ef.Count -eq 1 -and $ef[0].Line -match "\boff\s+$off\b") ($ef | ForEach-Object Line)

  # ---------------- the GUARD column (RFC-0002 s2b, s2c) ----------------
  # Read from the ELEVATED listing, where every property is readable. The
  # fixtures are file-backed virtual disks, attached read-only, so the medium is
  # write-protected: vhdmp answers IOCTL_DISK_IS_WRITABLE with error 19, which
  # the guard reads as read-only (s2c) whether or not partmgr's attribute is
  # set. The oracle is that disjunction, the attribute word (IOCTL_DISK_GET_
  # DISK_ATTRIBUTES through DiskOracle) or Get-Disk's IsReadOnly (which
  # reports a write-protected medium): read-only ranks first, then offline,
  # then 'fixed' (the --allow-fixed word). Both inputs are printed. The
  # disk that hosts a role reads the first of its roles (Get-HostedRoles).
  foreach ($fx in @(@{ Tag = 'raw'; N = $rawN }, @{ Tag = 'formatted'; N = $fmtN })) {
    $gd = Get-Disk -Number $fx.N
    $at = Get-DiskAttributes $fx.N
    $ro = $at.ReadOnly -or $gd.IsReadOnly
    $want = if ($ro) { 'read-only' } elseif ($at.Offline) { 'offline' } else { 'fixed' }
    $grow = @($erows | Where-Object { $_.Kind -eq 'disk' -and $_.Disk -eq $fx.N })
    $gc = if ($grow.Count -eq 1) { Get-DiskColumns $grow[0].Line } else { $null }
    Vector "$($fx.Tag) fixture: disk:$($fx.N) GUARD is $want (disk attributes 0x$($at.Attributes.ToString('X')): offline=$($at.Offline) read-only=$($at.ReadOnly); Get-Disk IsOffline=$($gd.IsOffline) IsReadOnly=$($gd.IsReadOnly))" `
      ($null -ne $gc -and $gc.Guard -eq $want) ($grow | ForEach-Object Line)
  }
  # A writable fixed disk hosting no role is 'fixed': the one cell where list's
  # GuardFlags() (no --allow-fixed) shows. A list that passed allowFixed would
  # print ok here.
  $at = Get-DiskAttributes $rwN
  $gd = Get-Disk -Number $rwN
  Vector "writable fixture: disk:$rwN hosts no role, is online and writable (attributes 0x$($at.Attributes.ToString('X')); IsOffline=$($gd.IsOffline) IsReadOnly=$($gd.IsReadOnly))" `
    (@(Get-HostedRoles $rwN).Count -eq 0 -and -not $at.Offline -and -not $at.ReadOnly -and -not $gd.IsOffline -and -not $gd.IsReadOnly)
  $wrow = @($erows | Where-Object { $_.Kind -eq 'disk' -and $_.Disk -eq $rwN })
  $wc = if ($wrow.Count -eq 1) { Get-DiskColumns $wrow[0].Line } else { $null }
  Vector "writable fixture: disk:$rwN GUARD is fixed" ($null -ne $wc -and $wc.Guard -eq 'fixed') ($wrow | ForEach-Object Line)
  # The expected word is the first role the disk hosts, in guard.nim's order.
  $roleDiskCount = 0
  foreach ($sd in @(Get-Disk | Sort-Object Number)) {
    $roles = @(Get-HostedRoles $sd.Number)
    if ($roles.Count -eq 0) { continue }
    $roleDiskCount++
    $srow = @($erows | Where-Object { $_.Kind -eq 'disk' -and $_.Disk -eq $sd.Number })
    $sc = if ($srow.Count -eq 1) { Get-DiskColumns $srow[0].Line } else { $null }
    Vector "role disk:$($sd.Number) (hosts $($roles -join ', ')) GUARD is $($roles[0])" `
      ($null -ne $sc -and $sc.Guard -eq $roles[0]) ($srow | ForEach-Object Line)
  }
  if ($roleDiskCount -eq 0) {
    # The windows-2025 runner always has a system disk: there a miss is a failure.
    if ($env:GITHUB_ACTIONS) { Vector 'role disk GUARD vectors ran' $false 'no disk hosts the system, boot or pagefile role (Get-Disk IsBoot, IsSystem, Win32_PageFileUsage)' }
    else { Write-Host 'skip role disk GUARD vectors (no disk hosts the system, boot or pagefile role)' }
  }

  # ---------------- the spellings are pasteable ----------------
  # Elevated, read-only: one block from each listed source into nul.
  foreach ($spell in @("disk:$rawN", "disk:$fmtN", $volSpell)) {
    $o = & $exe "if=$spell" 'of=nul' 'count=1' 2>&1 | Out-String
    Vector "pasting $spell into a copy reads" ($LASTEXITCODE -eq 0) "exit=$LASTEXITCODE $($o.Trim())"
  }
} catch {
  Write-Host "FAIL exception: $($_.Exception.Message)"
  Write-Host $_.ScriptStackTrace
  $failures++
} finally {
  try { Remove-DemotionUser } catch { Write-Host "warning: Remove-DemotionUser: $($_.Exception.Message)" }
  foreach ($v in @($rawVhd, $fmtVhd, $rwVhd)) {
    try { Dismount-TestVhd -Path $v } catch { Write-Host "warning: could not detach ${v}: $($_.Exception.Message)" }
  }
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

if ($failures -gt 0) {
  # The artifact has these too; the log should carry them without a download.
  if ($run) {
    Write-Host '--- windd list (demoted), full, for the failure above ---'
    Write-Host $run.StdOut
    if ($run.StdErr.Trim().Length -gt 0) { Write-Host "stderr: $($run.StdErr)" }
    Write-Host '----------------------------------------------------------'
  }
  Write-Host "LIST-E2E: FAIL ($failures)"; exit 1
}
Write-Host 'LIST-E2E: PASS'
