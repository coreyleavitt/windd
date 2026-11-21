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
#             (D-default-target). Run -Regrid first. The default shape s20
#             would pick (the smallest cell within 2% of the best) is printed.
#
# Cells: disk:N to null (windd if=\\.\PhysicalDriveN of=nul, diskspd #N -w0).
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
[CmdletBinding()]
param(
  [switch] $Regrid,
  [switch] $Shape,
  [switch] $Default,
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
if ($Cell -notmatch '^disk:(?<n>\d+)$') { throw "-Cell '$Cell' is not supported: only disk:N to null so far" }
$disk = [int]$Matches['n']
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
$d = Get-Disk -Number $disk -ErrorAction Stop
if ($d.IsOffline) { throw "disk $disk is offline" }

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

function Invoke-DiskSpd([int64] $bs, [int] $qd, [double] $secs, [int64] $extent = 0) {
  $argv = @("-b$bs", "-o$qd", '-t1', '-s', '-Su', '-w0', "-d$([int][math]::Ceiling($secs))", '-W0', '-C0', '-Rxml')
  if ($extent -gt 0) { $argv += "-f$extent" }
  $argv += "#$disk"
  $merged = & $diskspdExe @argv 2>&1
  $code = $LASTEXITCODE
  $out = $merged | Where-Object { $_ -is [string] } | Out-String
  if ($code -ne 0) { throw "diskspd exit ${code}: $((($out + ($merged | Where-Object { $_ -isnot [string] } | Out-String))).Trim())" }
  ConvertFrom-DiskSpdXml -Xml $out
}

function Invoke-Windd([int64] $blocks, [int64] $bs, [bool] $explicitShape) {
  $trace = Join-Path $env:TEMP "compare-trace-$PID.txt"
  Remove-Item -LiteralPath $trace -ErrorAction SilentlyContinue
  $argv = @("if=\\.\PhysicalDrive$disk", 'of=nul', "bs=$bs", "count=$blocks", 'status=none')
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

$stamp = Get-Date -Format 'yyyyMMdd-HHmm'
$resultsDir = Join-Path $repo 'bench\results'
New-Item -ItemType Directory -Force $resultsDir | Out-Null
$rows = [Collections.Generic.List[object]]::new()
$header = @("# compare: $(if ($Regrid) { 'regrid' } elseif ($Shape) { 'shape' } else { 'default' }) $Cell", '',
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
          Transfer = $c.Transfer; Depth = $c.Depth; Mbps = [math]::Round($r.Mbps, 1); Seconds = $r.Seconds; Bytes = $r.Bytes })
      Write-Host ("rep {0}/{1}  {2,9} x {3,2}  {4,8:N1} MB/s" -f $rep, $GridRepeats, $c.Transfer, $c.Depth, $r.Mbps)
    }
  }
  $grid = foreach ($c in $cells) {
    [pscustomobject]@{ Transfer = $c.Transfer; Depth = $c.Depth; Mbps = [math]::Round((Get-Median $runs["$($c.Transfer)x$($c.Depth)"].ToArray()), 1) }
  }
  $best = Select-GridCell -Grid $grid
  $pick = Select-DefaultShape -Grid $grid
  $cache = Join-Path $resultsDir "grid-disk$disk.json"
  [ordered]@{
    cell = $Cell; date = (Get-Date -Format 'yyyy-MM-dd'); diskspd = $diskspdVersion
    flat = [bool]$Flat; seconds = $GridSeconds; repeats = $GridRepeats; grid = @($grid)
  } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $cache -Encoding utf8
  $md = $header + @('## Read grid, median MB/s', '', '| transfer | depth | MB/s | of best |', '|---|---|---|---|') +
    ($grid | ForEach-Object { "| $($_.Transfer) | $($_.Depth) | $($_.Mbps) | $([math]::Round(100 * $_.Mbps / $best.Mbps, 1))% |" }) +
    @('', "Best: $($best.Transfer) x $($best.Depth) at $($best.Mbps) MB/s.",
      "Smallest cell within 2% of the best (s20's rule, by bytes in flight): $($pick.Transfer) x $($pick.Depth) at $($pick.Mbps) MB/s.")
  $csv = Join-Path $resultsDir "compare-$stamp-regrid-disk$disk.csv"
  $mdPath = [IO.Path]::ChangeExtension($csv, '.md')
  $rows | Export-Csv -LiteralPath $csv -NoTypeInformation
  $md | Set-Content -LiteralPath $mdPath -Encoding utf8
  Write-Host "best $($best.Transfer) x $($best.Depth) at $($best.Mbps) MB/s; default shape $($pick.Transfer) x $($pick.Depth)"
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
  $ref = Select-GridCell -Grid $g.grid
  $pick = Select-DefaultShape -Grid $g.grid
  Write-Host "nominated: $($ref.Transfer) x $($ref.Depth) at $($ref.Mbps) MB/s (default shape by s20's rule: $($pick.Transfer) x $($pick.Depth))"
}

# windd's shape: a short run of the cell's operands, read from its trace.
$probeBs = if ($Default) { 512 } else { $size }
$probeBlocks = if ($Default) { 64MB / 512 } else { 64 }
$probe = Invoke-Windd $probeBlocks $probeBs ([bool]$Shape)
if ($Shape -and $probe.Size -ne $size) { throw "windd traced transfer size $($probe.Size), not the $size asked for" }
if ($Shape -and $QueueDepth -gt 0 -and $probe.RDepth -ne $QueueDepth) {
  throw "windd traced rdepth $($probe.RDepth), not the --queue-depth $QueueDepth asked for"
}
Write-Host "windd shape: size $($probe.Size) rdepth $($probe.RDepth) wdepth $($probe.WDepth)"
$refSize = if ($Default) { [int64]$ref.Transfer } else { $probe.Size }
$refDepth = if ($Default) { [int]$ref.Depth } else { $probe.RDepth }

# The extent: the bytes diskspd covers from offset 0 in one timed run at the
# reference shape; windd's count is sized to it. A 10% pad keeps windd's run
# at or above Seconds when it is a little faster.
$runSeconds = [math]::Ceiling($Seconds * 1.1)
$cal = Invoke-DiskSpd $refSize $refDepth $runSeconds
$extent = (Get-Extent -Bytes $cal.Bytes -Size $refSize) * $refSize
$winddBs = if ($Default) { 512 } else { $probe.Size }
$winddBlocks = [int64]($extent / $winddBs)
Write-Host "extent $extent bytes from offset 0 ($($cal.Seconds) s of diskspd at $refSize x $refDepth)"

$batch = 0
$reruns = 0
$action = 'rerun'
$final = $null
while ($action -eq 'rerun') {
  $batch++
  $w = [Collections.Generic.List[double]]::new()
  $s = [Collections.Generic.List[double]]::new()
  for ($rep = 1; $rep -le $Repeats; $rep++) {
    # Interleaved and rotated: the first tool alternates each repeat.
    $order = if ($rep % 2) { 'windd', 'diskspd' } else { 'diskspd', 'windd' }
    foreach ($tool in $order) {
      if ($tool -eq 'windd') {
        $r = Invoke-Windd $winddBlocks $winddBs ([bool]$Shape)
        $secs = $r.Ns / 1e9
        if ($secs -lt $Seconds) { Write-Warning "windd's run was $([math]::Round($secs, 2)) s, under $Seconds s" }
        $w.Add($r.Mbps)
        $rows.Add([pscustomobject]@{ Mode = $(if ($Shape) { 'shape' } else { 'default' }); Cell = $Cell; Batch = $batch; Repeat = $rep; Tool = 'windd'
            Transfer = $r.Size; Depth = $r.RDepth; Mbps = [math]::Round($r.Mbps, 1); Seconds = [math]::Round($secs, 2); Bytes = $r.BytesOut })
        Write-Host ("batch {0} rep {1}  windd   {2,8:N1} MB/s ({3:N1} s)" -f $batch, $rep, $r.Mbps, $secs)
      } else {
        $r = Invoke-DiskSpd $refSize $refDepth $runSeconds $extent
        $s.Add($r.Mbps)
        $rows.Add([pscustomobject]@{ Mode = $(if ($Shape) { 'shape' } else { 'default' }); Cell = $Cell; Batch = $batch; Repeat = $rep; Tool = 'diskspd'
            Transfer = $refSize; Depth = $refDepth; Mbps = [math]::Round($r.Mbps, 1); Seconds = $r.Seconds; Bytes = $r.Bytes })
        Write-Host ("batch {0} rep {1}  diskspd {2,8:N1} MB/s ({3:N1} s)" -f $batch, $rep, $r.Mbps, $r.Seconds)
      }
    }
  }
  $final = Get-CellVerdict -Windd $w.ToArray() -Diskspd $s.ToArray()
  $action = Get-RerunAction -Verdict $final.Verdict -Reruns $reruns
  Write-Host ("batch {0}: {1} (windd min / diskspd max {2:N3}, windd max / diskspd min {3:N3})" -f $batch, $final.Verdict, $final.MinRatio, $final.MaxRatio)
  if ($action -eq 'rerun') { $reruns++; Write-Host "inconclusive: rerun $reruns of 3" }
}
$outcome = if ($action -eq 'task') { 'TASK for Corey: inconclusive after 3 reruns' } else { $final.Verdict.ToUpper() }

$kind = if ($Shape) { 'shape' } else { 'default' }
$md = $header + @('## Verdict', '',
  "- cell: $Cell, $kind",
  "- windd shape: size $($probe.Size), rdepth $($probe.RDepth), wdepth $($probe.WDepth)",
  "- reference: diskspd -b$refSize -o$refDepth -s -Su -t1 -w0 over the first $extent bytes",
  "- extent: $extent bytes from offset 0 ($winddBlocks blocks of $winddBs for windd)",
  "- batches: $batch ($reruns reruns), the verdict is the last batch's",
  "- windd median: $([math]::Round($final.WinddMedian, 1)) MB/s; diskspd median: $([math]::Round($final.DiskspdMedian, 1)) MB/s",
  "- windd min / diskspd max: $([math]::Round($final.MinRatio, 3)) (pass at 0.95 or more)",
  "- windd max / diskspd min: $([math]::Round($final.MaxRatio, 3)) (fail below 0.95)",
  "- outcome: **$outcome**", '')
$csv = Join-Path $resultsDir "compare-$stamp-$kind-disk$disk.csv"
$mdPath = [IO.Path]::ChangeExtension($csv, '.md')
$rows | Export-Csv -LiteralPath $csv -NoTypeInformation
$md | Set-Content -LiteralPath $mdPath -Encoding utf8
Write-Host "outcome: $outcome"
Write-Host "wrote $csv and $mdPath"
if ($action -eq 'task') { exit 2 }
if ($final.Verdict -eq 'fail') { exit 1 }
