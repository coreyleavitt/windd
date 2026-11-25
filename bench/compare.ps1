# compare.ps1 - RFC-0003 s2: the cost-target verdicts (D-cost-target,
# D-default-target, D-protocol). Drives bin\windd.exe and diskspd; every
# decision (the interval test, the rerun cap, the grid's nomination, the same
# extent) is in Compare.psm1, which tests\host\compare_selftest.ps1 checks.
#
# Modes (exactly one):
#   -Regrid   Run diskspd's read grid on the device, transfer 64K..16M x depth
#             1..16 (-Flat: 1M, depth 1..2..4, for a device flat within its own
#             spread, the BOT stick), GridRepeats interleaved rotated repeats of
#             GridSeconds each, and cache the medians in
#             bench\results\grid-disk<N>.json with diskspd's version and the
#             date. The grid only nominates; it is never the reference.
#   -Shape    The same-shape cell (D-cost-target): windd at the --transfer-size
#             it is given (-Transfer, default 1M) and --queue-depth (only passed
#             when -QueueDepth is given), against diskspd at the shape windd's
#             trace reports, over the same LBA extent from offset 0. At least 5
#             interleaved rotated repeats of windd and diskspd, each at least
#             Seconds and 64 I/Os. Verdict: pass, fail or inconclusive,
#             inconclusive rerun up to 3 times then a task for Corey.
#   -Default  windd at default operands (no --transfer-size, no --queue-depth)
#             against the cached grid's best cell, rerun interleaved with it
#             (D-default-target). Run -Regrid first. The default depth s20 sets
#             (the smallest depth within 2% of the best at the transfer windd
#             runs at by default, after its clamp) is printed from the probe.
#             With -ToFile or -FromFile (the copy cells) the device's cached grid
#             must be a -Regrid -Flat grid (its `flat` field; a cache without the
#             field counts as not flat and is refused with the regrid command; a
#             non-flat grid is refused, a copy's default-target there needs a
#             write grid, t-fast-drive). On a flat device every cell is the best
#             within noise, so the reference is the copy reference of -Shape
#             (per repeat the slower of diskspd reading the source and writing
#             the target) at windd's traced default shape; the .md states it.
#
# Cells: disk:N to null (windd if=\\.\PhysicalDriveN of=nul, diskspd #N -w0).
# -Shape and -Default also take the copy cells (D-cost-target: a copy's reference is, per
# repeat, the slower of diskspd reading the source and writing the target at
# windd's traced read and write depths over the same extent):
#   -ToFile    disk:N to a file under bench\results\scratch-<pid> (on the repo's
#              drive, deleted afterwards): reference = min(diskspd read of #N,
#              diskspd write of the file). With -Figure the cell is ungated: windd
#              alone, -Repeats runs, median against -FigureBaseline (s0's 348 MB/s
#              for disk:0 to a file), no verdict.
#   -FromFile  a file to disk:N: a WRITE to the device, so N must be a USB disk
#              that is neither system nor boot (refused otherwise), and windd
#              writes it through its normal device-write path (--yes). diskspd
#              cannot write into a mounted volume, so a disk that has partitions
#              is refused unless -ClearTarget wipes it (Clear-Disk -RemoveData:
#              the stick's contents are destroyed). Reference = min(diskspd read
#              of the file, diskspd write of #N).
# windd's rate is the done line's bytesOut over its loop nanoseconds, from
# WINDD_TRACE; windd's shape is the xfer line's size, rdepth and wdepth.
#
# Needs elevation (raw disk reads), bin\windd.exe built from a clean HEAD
# (`windd --version` is printed; a -dirty build is refused, so every verdict
# names a sha) and diskspd 2.3 or later (bench\tools\diskspd, PATH or -DiskSpd).
# The quiesce state (Windows Search, Defender, mains power) is recorded in the
# output; a host that is not quiet is warned about, not stopped. Reads only.
#
# Results: bench\results\compare-<stamp>.csv (one row per run) and .md.
#
#   pwsh -NoProfile -File bench\compare.ps1 -Regrid -Cell disk:0               # the read grid
#   pwsh -NoProfile -File bench\compare.ps1 -Regrid -Cell disk:2 -Flat         # a flat device (stick)
#   pwsh -NoProfile -File bench\compare.ps1 -Shape -Cell disk:0 -Transfer 1M   # same shape
#   pwsh -NoProfile -File bench\compare.ps1 -Default -Cell disk:0              # default-target
#   pwsh -NoProfile -File bench\compare.ps1 -Shape -Cell disk:1 -FromFile -ClearTarget   # file to the stick
#   pwsh -NoProfile -File bench\compare.ps1 -Shape -Cell disk:1 -ToFile        # the stick to a file
#   pwsh -NoProfile -File bench\compare.ps1 -Shape -Cell disk:0 -ToFile -Figure   # ungated, against 348
#   pwsh -NoProfile -File bench\compare.ps1 -Default -Cell disk:1 -FromFile -ClearTarget   # default-target, file to a flat stick
#   pwsh -NoProfile -File bench\compare.ps1 -Default -Cell disk:1 -ToFile      # default-target, a flat stick to a file
[CmdletBinding()]
param(
  [switch] $Regrid,
  [switch] $Shape,
  [switch] $Default,
  [switch] $ToFile,
  [switch] $FromFile,
  [switch] $Figure,
  [switch] $ClearTarget,
  # The identity session.ps1 recorded when the stick was confirmed (Get-DiskIdentityKey).
  # -FromFile needs it: the disk at -Cell must have it before Clear-Disk and before
  # every windd and diskspd write to it, or compare.ps1 throws.
  [string] $ExpectDiskId = '',
  [double] $FigureBaseline = 348,
  [string] $Cell = 'disk:0',
  [switch] $Flat,
  [string] $Transfer = '1M',
  [int] $QueueDepth = 0,
  [int] $Repeats = 5,
  [double] $Seconds = 10,
  [int] $GridRepeats = 3,
  [double] $GridSeconds = 5,
  [string] $DiskSpd = ''
)
$ErrorActionPreference = 'Stop'

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$windd = Join-Path $repo 'bin\windd.exe'
Import-Module (Join-Path $PSScriptRoot 'Compare.psm1') -Force
Import-Module (Join-Path $repo 'tests\host\WinddBuild.psm1') -Force

$modes = @($Regrid, $Shape, $Default) | Where-Object { $_ }
if ($modes.Count -ne 1) { throw 'name exactly one of -Regrid, -Shape, -Default' }
if ($Cell -notmatch '^disk:(?<n>\d+)$') { throw "-Cell '$Cell' is not supported: name the device as disk:N (-ToFile and -FromFile pick the file side)" }
$disk = [int]$Matches['n']
if ($ToFile -and $FromFile) { throw 'name at most one of -ToFile and -FromFile' }
$copy = [bool]($ToFile -or $FromFile)
if ($copy -and -not ($Shape -or $Default)) { throw '-ToFile and -FromFile are -Shape or -Default cells' }
if ($Figure -and -not $ToFile) { throw '-Figure is for -ToFile (the ungated disk to file figure)' }
if ($ClearTarget -and -not $FromFile) { throw '-ClearTarget is for -FromFile' }
if ($FromFile -and -not $ExpectDiskId) { throw '-FromFile writes a disk and needs -ExpectDiskId (the identity of the confirmed stick; bench\session.ps1 passes it)' }
if ($Repeats -lt 5) { throw '-Repeats below 5 cannot give a verdict' }
if ($Seconds -lt 10) { throw '-Seconds below 10 breaks the protocol (each run lasts at least 10 s)' }
if ($QueueDepth -lt 0) { throw '-QueueDepth must be positive' }
function ConvertTo-Bytes([string] $s) {
  if ($s -notmatch '^(?<n>\d+)(?<u>[KMG]?)$') { throw "'$s' is not a size (for example 64K, 1M)" }
  [int64]$Matches['n'] * @{ '' = 1; K = 1KB; M = 1MB; G = 1GB }[$Matches['u']]
}
$size = ConvertTo-Bytes $Transfer
if ($size % 4096) { throw "-Transfer $Transfer is not sector-aligned" }

# ---- preconditions ----

$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
  [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) { throw 'compare.ps1 reads raw disks: run it from an elevated shell' }
function Assert-ConfirmedDisk([switch] $Write) {
  # A fresh look at the disk now at this number: its identity is the confirmed
  # stick's (when -ExpectDiskId is given; required for a write), and for a write
  # it is still USB, not system, not boot. Called immediately before Clear-Disk
  # and before each write, so a replug or a second USB disk cannot be wiped.
  $cur = Get-Disk -Number $disk -ErrorAction Stop
  if ($Write -or $ExpectDiskId) {
    $id = Test-DiskIdentity -Expected $ExpectDiskId -UniqueId "$($cur.UniqueId)" -SerialNumber "$($cur.SerialNumber)" -Size ([int64]$cur.Size)
    if (-not $id.Ok) { throw "refusing to touch disk ${disk}: $($id.Reason)" }
  }
  if ($Write) {
    $wt = Test-WriteTargetDisk -BusType "$($cur.BusType)" -IsSystem ([bool]$cur.IsSystem) -IsBoot ([bool]$cur.IsBoot)
    if (-not $wt.Ok) { throw "refusing to write disk ${disk}: $($wt.Reason)" }
  }
  $cur
}
$d = Get-Disk -Number $disk -ErrorAction Stop
if ($d.IsOffline) { throw "disk $disk is offline" }
if ($ExpectDiskId -and -not $FromFile) { $null = Assert-ConfirmedDisk }
if ($FromFile) {
  $d = Assert-ConfirmedDisk -Write
  if (@(Get-Partition -DiskNumber $disk -ErrorAction SilentlyContinue).Count -gt 0) {
    if (-not $ClearTarget) {
      throw "disk $disk has partitions and diskspd cannot write into a mounted volume: pass -ClearTarget to wipe the disk ($($d.FriendlyName), $([math]::Round($d.Size / 1GB, 1)) GiB)"
    }
    Write-Host "clearing disk $disk ($($d.FriendlyName)): its contents are destroyed"
    $null = Assert-ConfirmedDisk -Write
    Clear-Disk -Number $disk -RemoveData -RemoveOEM -Confirm:$false
  }
}

$version = $null
if (-not $Regrid) {
  # Assert-WinddBuild also refuses a -dirty exe and one that is not HEAD's.
  $null = Assert-WinddBuild -Exe $windd -Repo $repo
  $vt = Test-WinddVersion ((& $windd --version | Out-String).Trim())
  if (-not $vt.Ok) { throw "windd --version: $($vt.Reason); commit and rebuild" }
  $version = $vt.Version
  Write-Host "windd $version"
}

function Resolve-DiskSpd {
  if ($DiskSpd) {
    if (-not (Test-Path -LiteralPath $DiskSpd)) { throw "-DiskSpd $DiskSpd not found" }
    return (Resolve-Path -LiteralPath $DiskSpd).Path
  }
  $local = Join-Path $repo 'bench\tools\diskspd\amd64\diskspd.exe'
  if (Test-Path -LiteralPath $local) { return $local }
  $onPath = Get-Command diskspd.exe -ErrorAction SilentlyContinue
  if ($onPath) { return $onPath.Source }
  throw 'diskspd not found: pass -DiskSpd PATH, put it on PATH, or fetch it with bench\spike.ps1 -FetchDiskSpd'
}
$diskspdExe = Resolve-DiskSpd
$diskspdVersion = ((& $diskspdExe 2>&1 | Out-String) -split "`n" | Where-Object { $_ -match 'version' } | Select-Object -First 1)
$diskspdVersion = if ($diskspdVersion) { $diskspdVersion.Trim() } else { 'unknown' }
Write-Host "diskspd: $diskspdVersion"

# ---- the quiesce record ----

$search = (Get-Service WSearch -ErrorAction SilentlyContinue).Status
$mp = $null; try { $mp = Get-MpComputerStatus -ErrorAction Stop } catch { }
$defRt = if ($mp) { [bool]$mp.RealTimeProtectionEnabled } else { $null }
$defScan = if ($mp) { [bool](Get-Process MpCmdRun -ErrorAction SilentlyContinue) } else { $null }
$battery = Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue
$onAc = if (-not $battery) { $true } else { @($battery)[0].BatteryStatus -ne 1 }
$quiesce = @(
  "WSearch: $(if ($null -eq $search) { 'not installed' } else { $search })",
  "Defender real-time: $(if ($null -eq $defRt) { 'unknown' } else { $defRt })",
  "Defender scan running: $(if ($null -eq $defScan) { 'unknown' } else { $defScan })",
  "AC power: $onAc")
$quiesceWarnings = @(Get-QuiesceWarning -SearchStatus $search -DefenderRealTime $defRt -DefenderScanning $defScan -OnAc $onAc)
$quiesce | ForEach-Object { Write-Host "quiesce: $_" }
$quiesceWarnings | ForEach-Object { Write-Warning "host not quiet: $_" }

# ---- runners ----

function Invoke-DiskSpd([int64] $bs, [int] $qd, [double] $secs, [int64] $extent = 0, [string] $Target = "#$disk", [switch] $Write) {
  if ($Write -and $Target -like '#*') { $null = Assert-ConfirmedDisk -Write }
  $argv = @("-b$bs", "-o$qd", '-t1', '-n', '-s', '-Su', $(if ($Write) { '-w100' } else { '-w0' }), "-d$([int][math]::Ceiling($secs))", '-W0', '-C0', '-Rxml')
  if ($extent -gt 0) { $argv += "-f$extent" }
  if ($Write -and $Target -notlike '#*') {
    # a file target is made fresh (as windd's is) at the extent, or 1 GiB for the calibration
    Remove-Item -LiteralPath $Target -ErrorAction SilentlyContinue
    $argv += "-c$(if ($extent -gt 0) { $extent } else { 1GB })"
  }
  $argv += $Target
  $merged = & $diskspdExe @argv 2>&1
  $code = $LASTEXITCODE
  $out = $merged | Where-Object { $_ -is [string] } | Out-String
  if ($code -ne 0) { throw "diskspd exit ${code}: $((($out + ($merged | Where-Object { $_ -isnot [string] } | Out-String))).Trim())" }
  ConvertFrom-DiskSpdXml -Xml $out
}

function Invoke-Windd([int64] $blocks, [int64] $bs, [bool] $explicitShape) {
  if ($FromFile) { $null = Assert-ConfirmedDisk -Write }
  $trace = Join-Path $env:TEMP "compare-trace-$PID.txt"
  Remove-Item -LiteralPath $trace -ErrorAction SilentlyContinue
  $argv = @("if=$srcArg", "of=$dstArg", "bs=$bs", "count=$blocks", 'status=none')
  if ($FromFile) { $argv += '--yes' }
  if ($ToFile) { Remove-Item -LiteralPath $scratchOut -ErrorAction SilentlyContinue }
  if ($explicitShape) { $argv += "--transfer-size=$bs" }
  if ($QueueDepth -gt 0 -and $explicitShape) { $argv += "--queue-depth=$QueueDepth" }
  $old = $env:WINDD_TRACE
  $env:WINDD_TRACE = $trace
  try { $out = & $windd @argv 2>&1 | Out-String; $code = $LASTEXITCODE } finally { $env:WINDD_TRACE = $old }
  if ($code -ne 0) { throw "windd exit ${code}: $($out.Trim())" }
  $t = ConvertFrom-WinddTrace -Lines (Get-Content -LiteralPath $trace)
  Remove-Item -LiteralPath $trace -ErrorAction SilentlyContinue
  $t
}

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$resultsDir = Join-Path $repo 'bench\results'
New-Item -ItemType Directory -Force $resultsDir | Out-Null
$rows = [Collections.Generic.List[object]]::new()
# The copy cells' files: scratch under the results dir, on the repo's drive.
$scratch = Join-Path $resultsDir "scratch-$PID"
$scratchSrc = Join-Path $scratch 'src.bin'     # FromFile: windd's source and diskspd's read target
$scratchOut = Join-Path $scratch 'out.bin'     # ToFile: windd's target
$scratchRef = Join-Path $scratch 'ref.bin'     # ToFile: diskspd's write target
$srcArg = if ($FromFile) { $scratchSrc } else { "\\.\PhysicalDrive$disk" }
$dstArg = if ($ToFile) { $scratchOut } elseif ($FromFile) { "\\.\PhysicalDrive$disk" } else { 'nul' }
$cellName = if ($ToFile) { "disk:$disk to file" } elseif ($FromFile) { "file to disk:$disk" } else { "disk:$disk to null" }
$cellSuffix = if ($ToFile) { '-tofile' } elseif ($FromFile) { '-fromfile' } else { '' }
function New-ScratchFile([string] $Path, [int64] $Bytes) {
  # Random bytes, in 4 MiB chunks: a file of zeros is a cheat on a controller that compresses.
  $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
  $buf = [byte[]]::new(4MB)
  $fs = [IO.File]::Create($Path)
  try {
    for ($left = $Bytes; $left -gt 0; $left -= $buf.Length) {
      $rng.GetBytes($buf)
      $fs.Write($buf, 0, [int][math]::Min($buf.Length, $left))
    }
  } finally { $fs.Dispose(); $rng.Dispose() }
}
$header = @("# compare: $(if ($Regrid) { 'regrid' } elseif ($Shape) { 'shape' } else { 'default' }) $cellName", '',
  "- date: $(Get-Date -Format 'yyyy-MM-dd HH:mm')",
  "- windd: $(if ($version) { $version } else { 'not run' })",
  "- diskspd: $diskspdVersion",
  "- disk: $($d.FriendlyName), $($d.BusType), $([math]::Round($d.Size / 1GB, 1)) GiB",
  '- quiesce:') + ($quiesce | ForEach-Object { "  - $_" }) +
  ($quiesceWarnings | ForEach-Object { "  - WARNING $_" }) + @('')

# ---- -Regrid ----

if ($Regrid) {
  $cells = @(Get-GridCells -Flat:$Flat)
  $runs = @{}
  foreach ($c in $cells) { $runs["$($c.Transfer)x$($c.Depth)"] = [Collections.Generic.List[double]]::new() }
  for ($rep = 1; $rep -le $GridRepeats; $rep++) {
    $shift = (($rep - 1) * [math]::Max(1, [int]($cells.Count / $GridRepeats))) % $cells.Count
    $order = @($cells[$shift..($cells.Count - 1)]) + @(if ($shift) { $cells[0..($shift - 1)] })
    foreach ($c in $order) {
      $r = Invoke-DiskSpd $c.Transfer $c.Depth $GridSeconds
      $runs["$($c.Transfer)x$($c.Depth)"].Add($r.Mbps)
      $rows.Add([pscustomobject]@{ Mode = 'regrid'; Cell = $Cell; Batch = 1; Repeat = $rep; Tool = 'diskspd'
          Transfer = $c.Transfer; Depth = $c.Depth; WDepth = $null; Mbps = [math]::Round($r.Mbps, 1); Seconds = $r.Seconds; Bytes = $r.Bytes })
      Write-Host ("rep {0}/{1}  {2,9} x {3,2}  {4,8:N1} MB/s" -f $rep, $GridRepeats, $c.Transfer, $c.Depth, $r.Mbps)
    }
  }
  $grid = foreach ($c in $cells) {
    [pscustomobject]@{ Transfer = $c.Transfer; Depth = $c.Depth; Mbps = [math]::Round((Get-Median $runs["$($c.Transfer)x$($c.Depth)"].ToArray()), 1) }
  }
  $best = Select-GridCell -Grid $grid
  $pick = Select-DefaultShape -Grid $grid -Transfer 1MB
  $cache = Join-Path $resultsDir "grid-disk$disk.json"
  [ordered]@{
    cell = $Cell; date = (Get-Date -Format 'yyyy-MM-dd'); diskspd = $diskspdVersion
    flat = [bool]$Flat; seconds = $GridSeconds; repeats = $GridRepeats; grid = @($grid)
  } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $cache -Encoding utf8
  $md = $header + @('## Read grid, median MB/s', '', '| transfer | depth | MB/s | of best |', '|---|---|---|---|') +
    ($grid | ForEach-Object { "| $($_.Transfer) | $($_.Depth) | $($_.Mbps) | $([math]::Round(100 * $_.Mbps / $best.Mbps, 1))% |" }) +
    @('', "Best: $($best.Transfer) x $($best.Depth) at $($best.Mbps) MB/s.",
      "Smallest depth within 2% of the best at 1 MiB, the default transfer before the device's clamp (s20's rule; -Default applies it at the clamped transfer): $(if ($pick) { "$($pick.Transfer) x $($pick.Depth) at $($pick.Mbps) MB/s" } else { 'no row at 1 MiB' }).")
  $csv = Join-Path $resultsDir "compare-$stamp-regrid-disk$disk.csv"
  $mdPath = [IO.Path]::ChangeExtension($csv, '.md')
  $rows | Export-Csv -LiteralPath $csv -NoTypeInformation
  $md | Set-Content -LiteralPath $mdPath -Encoding utf8
  Write-Host "best $($best.Transfer) x $($best.Depth) at $($best.Mbps) MB/s; default depth at 1M: $(if ($pick) { $pick.Depth } else { 'no row' })"
  Write-Host "cache $cache"
  Write-Host "wrote $csv and $mdPath"
  return
}

# ---- -Shape and -Default ----

$ref = $null
if ($Default) {
  $cache = Join-Path $resultsDir "grid-disk$disk.json"
  if (-not (Test-Path -LiteralPath $cache)) { throw "no cached grid for $Cell; run: pwsh -NoProfile -File bench\compare.ps1 -Regrid -Cell $Cell" }
  $g = Get-Content -Raw -LiteralPath $cache | ConvertFrom-Json
  Write-Host "grid cached $($g.date) with $($g.diskspd)"
  $gridFlat = if ($g.PSObject.Properties['flat']) { $g.flat } else { $null }
  if ($copy) {
    # A flat device has no best cell to beat: the reference is the copy
    # reference at windd's traced default shape (see Test-DefaultCopyGrid).
    $fl = Test-DefaultCopyGrid -Cell $Cell -Flat $gridFlat
    if (-not $fl.Ok) { throw $fl.Reason }
  } else {
    $ref = Select-GridCell -Grid $g.grid
    Write-Host "nominated: $($ref.Transfer) x $($ref.Depth) at $($ref.Mbps) MB/s"
  }
}

$exitCode = 0
if ($copy) { New-Item -ItemType Directory -Force $scratch | Out-Null }
try {

# windd's shape: a short run of the cell's operands, read from its trace.
$probeBs = if ($Default) { 512 } else { $size }
$probeBlocks = if ($Default) { 64MB / 512 } else { 64 }
if ($FromFile) { New-ScratchFile $scratchSrc ($probeBlocks * $probeBs) }   # the probe writes 64 blocks to the device
$probe =Invoke-Windd $probeBlocks $probeBs ([bool]$Shape)
# plan.nim clamps the transfer to the smaller endpoint maxTransfer (the
# adapter's MaximumTransferLength: 512 KiB on the bench NVMe), so a smaller
# traced size is the clamp, and diskspd runs at the shape windd traced
# (D-cost-target). A larger one, or no clamp to explain it, is an error.
$clampNote = ''
if ($Shape -and $probe.Size -gt $size) { throw "windd traced transfer size $($probe.Size), larger than the $size asked for" }
if ($Shape -and $probe.Size -lt $size) {
  $clampNote = "- windd clamped --transfer-size=$size to $($probe.Size) (the device's maximum transfer); diskspd runs at the traced shape"
  Write-Warning $clampNote.Substring(2)
}
if ($Shape -and $QueueDepth -gt 0 -and $probe.RDepth -ne $QueueDepth) {
  throw "windd traced rdepth $($probe.RDepth), not the --queue-depth $QueueDepth asked for"
}
Write-Host "windd shape: size $($probe.Size) rdepth $($probe.RDepth) wdepth $($probe.WDepth)"
if ($Default -and -not $copy) {
  # s20's rule at the transfer windd actually ran at by default (the traced,
  # clamped size), not over free (transfer, depth) pairs s20 cannot set.
  $pick = Select-DefaultShape -Grid $g.grid -Transfer $probe.Size
  if ($pick) {
    Write-Host "default depth by s20's rule at $($probe.Size): $($pick.Depth) ($($pick.Mbps) MB/s); windd traced rdepth $($probe.RDepth)"
    if ([int]$pick.Depth -ne $probe.RDepth) { Write-Warning "windd's default depth $($probe.RDepth) is not s20's pick $($pick.Depth) at $($probe.Size)" }
  } else { Write-Host "the cached grid has no row at $($probe.Size): s20's rule has nothing to pick from" }
}
$refSize = if ($Default -and -not $copy) { [int64]$ref.Transfer } else { $probe.Size }
$refDepth = if ($Default -and -not $copy) { [int]$ref.Depth } else { $probe.RDepth }

# The extent: the bytes diskspd covers from offset 0 in one timed run at the
# reference shape; windd's count is sized to it. A 10% pad keeps windd's run
# at or above Seconds when it is a little faster.
$runSeconds = [math]::Ceiling($Seconds * 1.1)
$calNote = ''
if ($copy) {
  # A copy runs at its slower side: the extent is what the slower diskspd side
  # covers in one timed run, each side at windd's own depth. The ungated
  # figure has no diskspd side; its extent is twice Seconds at the baseline rate.
  $readDepth = $probe.RDepth
  $writeDepth = $probe.WDepth
  if ($Figure) {
    $extent = [int64][math]::Ceiling(2 * $Seconds * $FigureBaseline * 1e6 / $refSize) * $refSize
    $calNote = "twice $Seconds s at the $FigureBaseline MB/s baseline"
  } elseif ($ToFile) {
    $calR = Invoke-DiskSpd $refSize $readDepth $runSeconds
    $calW = Invoke-DiskSpd $refSize $writeDepth $runSeconds -Target $scratchRef -Write
    Remove-Item -LiteralPath $scratchRef -ErrorAction SilentlyContinue
    $extent = (Get-Extent -Bytes ([math]::Min($calR.Bytes, $calW.Bytes)) -Size $refSize) * $refSize
    $calNote = "the slower of diskspd's read ($($calR.Bytes) bytes) and file write ($($calW.Bytes) bytes) in $runSeconds s"
  } else {
    $calW = Invoke-DiskSpd $refSize $writeDepth $runSeconds -Target "#$disk" -Write
    $extent = (Get-Extent -Bytes $calW.Bytes -Size $refSize) * $refSize
    $calNote = "diskspd's write of the device ($($calW.Bytes) bytes) in $runSeconds s; the file read side is faster"
  }
  $free = (Get-PSDrive -Name ([IO.Path]::GetPathRoot($resultsDir).Substring(0, 1))).Free
  $sp = Test-ScratchSpace -ExtentBytes $extent -FreeBytes $free
  if (-not $sp.Ok) { throw "scratch space: $($sp.Reason)" }
  if ($FromFile) { New-ScratchFile $scratchSrc $extent }
} else {
  $cal = Invoke-DiskSpd $refSize $refDepth $runSeconds
  $extent = (Get-Extent -Bytes $cal.Bytes -Size $refSize) * $refSize
  $calNote = "$($cal.Seconds) s of diskspd at $refSize x $refDepth"
}
$winddBs = if ($Default) { 512 } else { $probe.Size }
$winddBlocks = [int64]($extent / $winddBs)
Write-Host "extent $extent bytes from offset 0 ($calNote)"
$batch = 0
$growths = 0
$growNotes = @()
$growWhy = ''
$reruns = 0
$action = 'rerun'
$final = $null
$refRates = @()
$mode = if ($Shape) { 'shape' } else { 'default' }
while ($action -eq 'rerun') {
  $batch++
  $w = [Collections.Generic.List[double]]::new()
  $s = [Collections.Generic.List[double]]::new()
  $sr = [Collections.Generic.List[double]]::new()
  $sw = [Collections.Generic.List[double]]::new()
  $rowsStart = $rows.Count
  $growTo = [int64]0
  for ($rep = 1; $rep -le $Repeats -and -not $growTo; $rep++) {
    # Interleaved and rotated: the first tool alternates each repeat.
    $order = if ($Figure) { @('windd') } elseif ($rep % 2) { 'windd', 'diskspd' } else { 'diskspd', 'windd' }
    foreach ($tool in $order) {
      if ($growTo) { break }
      if ($tool -eq 'windd') {
        $r = Invoke-Windd $winddBlocks $winddBs ([bool]$Shape)
        $secs = $r.Ns / 1e9
        $shapeCheck = Test-WinddRunShape -Probe $probe -Run $r -ExpectedBytes ($winddBlocks * $winddBs)
        if (-not $shapeCheck.Ok) { throw "windd timed run (batch $batch rep $rep) differs from the probe: $($shapeCheck.Reason)" }
        # D-protocol: each run lasts at least Seconds. A windd run that is short means
        # the extent (from diskspd's calibration) is too small for it: grow it and
        # restart the batch; nothing from a short batch reaches a verdict.
        $ta = Get-TimedRunAction -Tool windd -Seconds $secs -MinSeconds $Seconds -Extent $extent -Size $refSize -Grown $growths
        if ($ta.Action -eq 'invalid') { throw "batch $batch is invalid: $($ta.Reason)" }
        if ($ta.Action -eq 'grow') { $growTo = $ta.NewExtent; $growWhy = $ta.Reason; break }
        $w.Add($r.Mbps)
        $rows.Add([pscustomobject]@{ Mode = $mode; Cell = $cellName; Batch = $batch; Repeat = $rep; Tool = 'windd'
            Transfer = $r.Size; Depth = $r.RDepth; WDepth = $r.WDepth; Mbps = [math]::Round($r.Mbps, 1); Seconds = [math]::Round($secs, 2); Bytes = $r.BytesOut })
        Write-Host ("batch {0} rep {1}  windd   {2,8:N1} MB/s ({3:N1} s)" -f $batch, $rep, $r.Mbps, $secs)
      } elseif ($copy) {
        # the copy's two diskspd sides, each at windd's depth for it, over the same extent
        if ($ToFile) {
          $rr = Invoke-DiskSpd $refSize $readDepth $runSeconds $extent
          $rw = Invoke-DiskSpd $refSize $writeDepth $runSeconds $extent -Target $scratchRef -Write
          Remove-Item -LiteralPath $scratchRef -ErrorAction SilentlyContinue
        } else {
          $rr = Invoke-DiskSpd $refSize $readDepth $runSeconds $extent -Target $scratchSrc
          $rw = Invoke-DiskSpd $refSize $writeDepth $runSeconds $extent -Target "#$disk" -Write
        }
        foreach ($dr in $rr, $rw) {
          $ta = Get-TimedRunAction -Tool diskspd -Seconds $dr.Seconds -MinSeconds $Seconds -Extent $extent -Size $refSize -Grown $growths
          if ($ta.Action -ne 'ok') { throw "batch $batch is invalid: $($ta.Reason)" }
        }
        $sr.Add($rr.Mbps)
        $sw.Add($rw.Mbps)
        $rows.Add([pscustomobject]@{ Mode = $mode; Cell = $cellName; Batch = $batch; Repeat = $rep; Tool = 'diskspd-read'
            Transfer = $refSize; Depth = $readDepth; WDepth = $null; Mbps = [math]::Round($rr.Mbps, 1); Seconds = $rr.Seconds; Bytes = $rr.Bytes })
        $rows.Add([pscustomobject]@{ Mode = $mode; Cell = $cellName; Batch = $batch; Repeat = $rep; Tool = 'diskspd-write'
            Transfer = $refSize; Depth = $writeDepth; WDepth = $writeDepth; Mbps = [math]::Round($rw.Mbps, 1); Seconds = $rw.Seconds; Bytes = $rw.Bytes })
        Write-Host ("batch {0} rep {1}  diskspd read {2,8:N1} MB/s, write {3,8:N1} MB/s (reference: the slower)" -f $batch, $rep, $rr.Mbps, $rw.Mbps)
      } else {
        $r = Invoke-DiskSpd $refSize $refDepth $runSeconds $extent
        $ta = Get-TimedRunAction -Tool diskspd -Seconds $r.Seconds -MinSeconds $Seconds -Extent $extent -Size $refSize -Grown $growths
        if ($ta.Action -ne 'ok') { throw "batch $batch is invalid: $($ta.Reason)" }
        $s.Add($r.Mbps)
        $rows.Add([pscustomobject]@{ Mode = $mode; Cell = $cellName; Batch = $batch; Repeat = $rep; Tool = 'diskspd'
            Transfer = $refSize; Depth = $refDepth; WDepth = $null; Mbps = [math]::Round($r.Mbps, 1); Seconds = $r.Seconds; Bytes = $r.Bytes })
        Write-Host ("batch {0} rep {1}  diskspd {2,8:N1} MB/s ({3:N1} s)" -f $batch, $rep, $r.Mbps, $r.Seconds)
      }
    }
  }
  if ($growTo) {
    $growths++
    $rows.RemoveRange($rowsStart, $rows.Count - $rowsStart)
    $extent = $growTo
    $winddBlocks = [int64]($extent / $winddBs)
    $sp = Test-ScratchSpace -ExtentBytes $extent -FreeBytes (Get-PSDrive -Name ([IO.Path]::GetPathRoot($resultsDir).Substring(0, 1))).Free
    if ($copy -and -not $sp.Ok) { throw "scratch space for the grown extent: $($sp.Reason)" }
    if ($FromFile) { New-ScratchFile $scratchSrc $extent }
    $growNotes += "- extent grown to $extent bytes (growth $growths): $growWhy"
    Write-Warning "$growWhy; extent grown to $extent bytes and batch $batch restarted"
    continue
  }
  if ($Figure) { $action = 'figure'; break }
  $refRates = if ($copy) { @(Get-CopyReference -Read $sr.ToArray() -Write $sw.ToArray()) } else { $s.ToArray() }
  $final = Get-CellVerdict -Windd $w.ToArray() -Diskspd $refRates
  $action = Get-RerunAction -Verdict $final.Verdict -Reruns $reruns
  Write-Host ("batch {0}: {1} (windd min / diskspd max {2:N3}, windd max / diskspd min {3:N3})" -f $batch, $final.Verdict, $final.MinRatio, $final.MaxRatio)
  if ($action -eq 'rerun') { $reruns++; Write-Host "inconclusive: rerun $reruns of 3" }
}

$kind = if ($Figure) { 'figure' } else { $mode }
$shapeLine = "- windd shape: size $($probe.Size), rdepth $($probe.RDepth), wdepth $($probe.WDepth)"
if ($clampNote) { $shapeLine += "`n$clampNote" }
$extentLine = "- extent: $extent bytes from offset 0 ($winddBlocks blocks of $winddBs for windd)"
if ($growNotes) { $extentLine += "`n" + ($growNotes -join "`n") }
if ($Figure) {
  $fig = Get-FigureSummary -Windd $w.ToArray() -Baseline $FigureBaseline
  $outcome = 'FIGURE (ungated, no verdict)'
  $md = $header + @('## Figure', '',
    "- cell: $cellName, $kind",
    $shapeLine, $extentLine,
    "- windd: median $([math]::Round($fig.Median, 1)) MB/s, range $([math]::Round($fig.Min, 1))-$([math]::Round($fig.Max, 1)) over $($fig.Repeats) runs",
    "- baseline: $($fig.Baseline) MB/s (s0, windd today); median / baseline: $([math]::Round($fig.Ratio, 3))",
    "- outcome: **$outcome**", '')
  Write-Host ("figure: median {0:N1} MB/s over {1} runs against {2} ({3:N3})" -f $fig.Median, $fig.Repeats, $fig.Baseline, $fig.Ratio)
} else {
  $outcome = if ($action -eq 'task') { 'TASK for Corey: inconclusive after 3 reruns' } else { $final.Verdict.ToUpper() }
  $refLine = if ($copy) {
    "- reference: per repeat the slower of diskspd -b$refSize -o$readDepth reading the source and -o$writeDepth writing the target (-s -Su -t1 -n), over the first $extent bytes"
  } else {
    "- reference: diskspd -b$refSize -o$refDepth -s -Su -t1 -n -w0 over the first $extent bytes"
  }
  $ruleLine = if ($Default -and $copy) {
    "- reference rule: the cached grid (disk $disk, $($g.date)) is flat, so every cell is the best within noise and the reference is the copy reference at windd's traced default shape, not a nominated cell"
  } elseif ($Default) {
    "- reference rule: the best-median cell of the cached grid ($($g.date)), $($ref.Transfer) x $($ref.Depth)"
  } else { $null }
  $md = $header + @('## Verdict', '',
    "- cell: $cellName, $kind",
    $shapeLine, $refLine) + @($ruleLine | Where-Object { $_ }) + @($extentLine,
    "- batches: $batch ($reruns reruns), the verdict is the last batch's",
    "- windd median: $([math]::Round($final.WinddMedian, 1)) MB/s; diskspd median: $([math]::Round($final.DiskspdMedian, 1)) MB/s",
    "- windd min / diskspd max: $([math]::Round($final.MinRatio, 3)) (pass at 0.95 or more)",
    "- windd max / diskspd min: $([math]::Round($final.MaxRatio, 3)) (fail below 0.95)",
    "- outcome: **$outcome**", '')
  if ($action -eq 'task') { $exitCode = 2 } elseif ($final.Verdict -eq 'fail') { $exitCode = 1 }
}
$csv = Join-Path $resultsDir "compare-$stamp-$kind-disk$disk$cellSuffix.csv"
$mdPath = [IO.Path]::ChangeExtension($csv, '.md')
$rows | Export-Csv -LiteralPath $csv -NoTypeInformation
$md | Set-Content -LiteralPath $mdPath -Encoding utf8
Write-Host "outcome: $outcome"
Write-Host "wrote $csv and $mdPath"

} finally {
  if ($copy) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}
exit $exitCode
