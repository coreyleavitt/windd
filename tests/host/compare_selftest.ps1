# compare_selftest.ps1 - unelevated check of bench\Compare.psm1, the verdict
# logic of bench\compare.ps1 (RFC-0003 D-protocol). Canned rows only: no
# device, no diskspd, no windd, no elevation.
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\..\bench\Compare.psm1') -Force

$failures = 0
function Check([string] $what, $got, $want) {
  if ("$got" -ne "$want") { Write-Host "FAIL $what : got $got, want $want"; $script:failures++ }
  else { Write-Host "ok   $what" }
}
function Outcome([scriptblock] $b) { try { & $b | Out-Null; 'ok' } catch { 'threw' } }
function Rnd([double] $x) { [math]::Round($x, 4) }

# ---- the interval test ----
$ds = 2000, 2010, 1990, 2005, 1995
$v = Get-CellVerdict -Windd 1990, 2000, 2010, 1995, 2005 -Diskspd $ds
Check 'pass: verdict' $v.Verdict pass
Check 'pass: min ratio (windd min / diskspd max)' (Rnd $v.MinRatio) (Rnd (1990 / 2010))
Check 'pass: max ratio (windd max / diskspd min)' (Rnd $v.MaxRatio) (Rnd (2010 / 1990))

$v = Get-CellVerdict -Windd 800, 820, 810, 805, 815 -Diskspd $ds
Check 'fail: verdict' $v.Verdict fail
Check 'fail: min ratio' (Rnd $v.MinRatio) (Rnd (800 / 2010))
Check 'fail: max ratio (windd max / diskspd min)' (Rnd $v.MaxRatio) (Rnd (820 / 1990))

# windd's range straddles 0.95: min/max < 0.95 and max/min >= 0.95
$v = Get-CellVerdict -Windd 1700, 1900, 1950, 2000, 1800 -Diskspd 1950, 2000, 2050, 1980, 2020
Check 'straddle: verdict' $v.Verdict inconclusive
Check 'straddle: min ratio' (Rnd $v.MinRatio) (Rnd (1700 / 2050))
Check 'straddle: max ratio' (Rnd $v.MaxRatio) (Rnd (2000 / 1950))

# the 0.95 edge is inclusive for pass and exclusive for fail
$v = Get-CellVerdict -Windd 95, 95, 95, 95, 95 -Diskspd 100, 100, 100, 100, 100
Check 'exactly 0.95 passes' $v.Verdict pass
$v = Get-CellVerdict -Windd 94.9, 94.9, 94.9, 94.9, 94.9 -Diskspd 100, 100, 100, 100, 100
Check 'just under 0.95 fails' $v.Verdict fail

Check 'fewer than 5 repeats is refused' (Outcome { Get-CellVerdict -Windd 1, 2, 3, 4 -Diskspd 1, 2, 3, 4 }) threw
Check 'unequal repeat counts are refused' (Outcome { Get-CellVerdict -Windd 1, 2, 3, 4, 5 -Diskspd 1, 2, 3, 4, 5, 6 }) threw
Check 'a zero rate is refused' (Outcome { Get-CellVerdict -Windd 0, 2, 3, 4, 5 -Diskspd 1, 2, 3, 4, 5 }) threw

# ---- the rerun cap ----
Check 'rerun: a pass is final' (Get-RerunAction -Verdict pass -Reruns 0) final
Check 'rerun: a fail is final' (Get-RerunAction -Verdict fail -Reruns 2) final
Check 'rerun: inconclusive, none yet' (Get-RerunAction -Verdict inconclusive -Reruns 0) rerun
Check 'rerun: inconclusive, 2 reruns' (Get-RerunAction -Verdict inconclusive -Reruns 2) rerun
Check 'rerun: inconclusive after 3 reruns becomes a task' (Get-RerunAction -Verdict inconclusive -Reruns 3) task

# a capped cell end to end: the loop the driver runs, over canned straddling rows
$reruns = 0; $action = 'rerun'
while ($action -eq 'rerun') {
  $v = Get-CellVerdict -Windd 1700, 1900, 1950, 2000, 1800 -Diskspd 1950, 2000, 2050, 1980, 2020
  $action = Get-RerunAction -Verdict $v.Verdict -Reruns $reruns
  if ($action -eq 'rerun') { $reruns++ }
}
Check 'capped cell: reruns used' $reruns 3
Check 'capped cell: ends as a task' $action task

# ---- a copy's reference ----
$ref = Get-CopyReference -Read 3000, 2500, 3100, 2900, 3000 -Write 2800, 2600, 2400, 3500, 2900
Check 'copy reference: min of the two per repeat' ($ref -join ',') '2800,2500,2400,2900,2900'
Check 'copy reference: lengths must match' (Outcome { Get-CopyReference -Read 1, 2 -Write 1 }) threw
$v = Get-CellVerdict -Windd 2100, 2150, 2200, 2080, 2120 -Diskspd $ref
Check 'copy reference feeds the verdict: min ratio' (Rnd $v.MinRatio) (Rnd (2080 / 2900))
Check 'copy reference feeds the verdict: fail' $v.Verdict fail

# ---- the grid, its nomination and the default shape ----
$grid = @(
  [pscustomobject]@{ Transfer = 64KB; Depth = 1; Mbps = 900 }
  [pscustomobject]@{ Transfer = 1MB; Depth = 1; Mbps = 2122 }
  [pscustomobject]@{ Transfer = 1MB; Depth = 2; Mbps = 3900 }
  [pscustomobject]@{ Transfer = 1MB; Depth = 4; Mbps = 5100 }
  [pscustomobject]@{ Transfer = 1MB; Depth = 16; Mbps = 5190 }
  [pscustomobject]@{ Transfer = 4MB; Depth = 4; Mbps = 5160 }
  [pscustomobject]@{ Transfer = 16MB; Depth = 16; Mbps = 5000 }
)
$best = Select-GridCell -Grid $grid
Check 'nominated cell: transfer' $best.Transfer 1MB
Check 'nominated cell: depth' $best.Depth 16
Check 'nominated cell: rate' $best.Mbps 5190
# 5100 is 98.3% of 5190, inside 2%; 4M x 4 is also inside but is another transfer
$d = Select-DefaultShape -Grid $grid -Transfer 1MB
Check 'default shape within 2% of best: transfer' $d.Transfer 1MB
Check 'default shape within 2% of best: depth' $d.Depth 4
$d = Select-DefaultShape -Grid $grid -Transfer 1MB -Tolerance 0.01
Check 'a tighter band picks the best depth at the transfer: depth' $d.Depth 16
Check 'a transfer the grid has no row for selects nothing' (Select-DefaultShape -Grid $grid -Transfer 512KB) $null
# s2's disk:0 read grid at 512K (the transfer the NVMe clamps the default to):
# depths 1,2,4,8,16 at 28.4/52.6/84.1/98.8/99.9% of the best (4M x 8, 5083.5)
$nvme = @(
  [pscustomobject]@{ Transfer = 512KB; Depth = 1; Mbps = 1445.0 }
  [pscustomobject]@{ Transfer = 512KB; Depth = 2; Mbps = 2675.2 }
  [pscustomobject]@{ Transfer = 512KB; Depth = 4; Mbps = 4275.9 }
  [pscustomobject]@{ Transfer = 512KB; Depth = 8; Mbps = 5020.7 }
  [pscustomobject]@{ Transfer = 512KB; Depth = 16; Mbps = 5077.8 }
  [pscustomobject]@{ Transfer = 4MB; Depth = 8; Mbps = 5083.5 }
  [pscustomobject]@{ Transfer = 256KB; Depth = 16; Mbps = 4988.3 }
)
$d = Select-DefaultShape -Grid $nvme -Transfer 512KB
Check 'default shape at the clamped 512K: depth' $d.Depth 8
Check 'default shape at the clamped 512K: transfer' $d.Transfer 512KB
Check 'default shape at 256K is not the free-pair pick for another transfer' (Select-DefaultShape -Grid $nvme -Transfer 256KB).Depth 16
Check 'an empty grid is refused' (Outcome { Select-GridCell -Grid @() }) threw

# a per-cell median over the grid's repeats
Check 'median, odd' (Get-Median 3, 1, 2) 2
Check 'median, even' (Get-Median 4, 1, 2, 3) 2.5

# the grid's shape: full, and the flat device's
$full = @(Get-GridCells)
Check 'full grid: transfers x depths' $full.Count (9 * 5)
Check 'full grid: smallest transfer' (($full | Measure-Object Transfer -Minimum).Minimum) 64KB
Check 'full grid: largest transfer' (($full | Measure-Object Transfer -Maximum).Maximum) 16MB
Check 'full grid: deepest' (($full | Measure-Object Depth -Maximum).Maximum) 16
$flat = @(Get-GridCells -Flat)
Check 'flat grid: 1M only' (($flat | ForEach-Object Transfer | Select-Object -Unique) -join ',') 1MB
Check 'flat grid: depth 1..4' (($flat | ForEach-Object Depth) -join ',') '1,2,4'

# ---- the same extent ----
Check 'extent: windd count sized to diskspd bytes' (Get-Extent -Bytes 21474836480 -Size 1MB) 20480
Check 'extent: a partial block is dropped' (Get-Extent -Bytes (100MB + 5) -Size 1MB) 100
Check 'extent: fewer than 64 I/Os is refused' (Outcome { Get-Extent -Bytes 63MB -Size 1MB }) threw

# ---- the trace ----
$trace = @(
  'open role=src path=\\.\PhysicalDrive0 mode=00000001',
  'xfer size=1048576 rdepth=4 wdepth=2 asked=none slots=1 exec=step prep=null',
  'done bytesIn=2000000000 bytesOut=2000000000 ns=1000000000 srcmode=none dstmode=none')
$t = ConvertFrom-WinddTrace -Lines $trace
Check 'trace: size' $t.Size 1048576
Check 'trace: rdepth' $t.RDepth 4
Check 'trace: wdepth' $t.WDepth 2
Check 'trace: bytesOut' $t.BytesOut 2000000000
Check 'trace: rate is bytesOut over loop ns, in MB/s' $t.Mbps 2000
Check 'trace: no done line is refused' (Outcome { ConvertFrom-WinddTrace -Lines $trace[0..1] }) threw
Check 'trace: no xfer line is refused' (Outcome { ConvertFrom-WinddTrace -Lines @($trace[2]) }) threw
Check 'trace: zero ns is refused' (Outcome { ConvertFrom-WinddTrace -Lines @($trace[1], 'done bytesIn=1 bytesOut=1 ns=0') }) threw

# ---- diskspd's XML ----
$xml = '<Results><TimeSpan><TestTimeSeconds>10.00</TestTimeSeconds><Thread><Target><BytesCount>20000000000</BytesCount></Target></Thread></TimeSpan></Results>'
$x = ConvertFrom-DiskSpdXml -Xml $xml
Check 'diskspd xml: bytes' $x.Bytes 20000000000
Check 'diskspd xml: MB/s' $x.Mbps 2000
Check 'diskspd xml: garbage is refused' (Outcome { ConvertFrom-DiskSpdXml -Xml 'not xml' }) threw

# ---- the build ----
Check 'version: a clean build' (Test-WinddVersion 'windd 0.0.0-77-gfc4a7d9').Ok True
Check 'version: names the sha' (Test-WinddVersion 'windd 0.0.0-77-gfc4a7d9').Version '0.0.0-77-gfc4a7d9'
Check 'version: -dirty is refused' (Test-WinddVersion 'windd 0.0.0-77-gfc4a7d9-dirty').Ok False
Check 'version: no commit is refused' (Test-WinddVersion 'windd 0.0.0').Ok False

# ---- the quiesce record ----
$q = @(Get-QuiesceWarning -SearchStatus Running -DefenderRealTime $true -DefenderScanning $false -OnAc $true)
Check 'quiesce: search running and defender real-time warn' $q.Count 2
$q = @(Get-QuiesceWarning -SearchStatus Stopped -DefenderRealTime $false -DefenderScanning $false -OnAc $true)
Check 'quiesce: quiet host has no warnings' $q.Count 0
$q = @(Get-QuiesceWarning -SearchStatus Stopped -DefenderRealTime $false -DefenderScanning $true -OnAc $false)
Check 'quiesce: a scan and battery warn' $q.Count 2
$q = @(Get-QuiesceWarning -SearchStatus $null -DefenderRealTime $null -DefenderScanning $null -OnAc $null)
Check 'quiesce: unknown states warn once each' $q.Count 4
# session -Quiesce restores a service's start type from its registry values
Check 'start type: 2 with DelayedAutostart 1 is delayed' (ConvertTo-StartupType -Start 2 -DelayedAutostart 1) 'AutomaticDelayedStart'
Check 'start type: 2 without delay is automatic' (ConvertTo-StartupType -Start 2 -DelayedAutostart $null) 'Automatic'
Check 'start type: 3 is manual' (ConvertTo-StartupType -Start 3 -DelayedAutostart 1) 'Manual'
Check 'start type: 4 is disabled' (ConvertTo-StartupType -Start 4 -DelayedAutostart $null) 'Disabled'
Check 'start type: anything else is unknown ($null)' ($null -eq (ConvertTo-StartupType -Start 0 -DelayedAutostart $null)) $true

# ---- the copy cells' guards and the ungated figure ----
Check 'write target: a USB data disk is allowed' (Test-WriteTargetDisk -BusType USB -IsSystem $false -IsBoot $false).Ok True
Check 'write target: the system disk is refused' (Test-WriteTargetDisk -BusType USB -IsSystem $true -IsBoot $false).Ok False
Check 'write target: the boot disk is refused' (Test-WriteTargetDisk -BusType USB -IsSystem $false -IsBoot $true).Ok False
Check 'write target: NVMe is refused' (Test-WriteTargetDisk -BusType NVMe -IsSystem $false -IsBoot $false).Ok False
Check 'write target: a blank bus type is refused' (Test-WriteTargetDisk -BusType '' -IsSystem $false -IsBoot $false).Ok False
Check 'scratch: room for the extent and headroom' (Test-ScratchSpace -ExtentBytes 4GB -FreeBytes 7GB).Ok True
Check 'scratch: exactly the need fits' (Test-ScratchSpace -ExtentBytes 4GB -FreeBytes 6GB).Ok True
Check 'scratch: one byte short is refused' (Test-ScratchSpace -ExtentBytes 4GB -FreeBytes (6GB - 1)).Ok False
$f = Get-FigureSummary -Windd 340, 350, 360, 330, 345 -Baseline 348
Check 'figure: median' $f.Median 345
Check 'figure: range' "$($f.Min)-$($f.Max)" '330-360'
Check 'figure: ratio to the baseline' (Rnd $f.Ratio) (Rnd (345 / 348))
Check 'figure: no runs is refused' (Outcome { Get-FigureSummary -Windd @() -Baseline 348 }) threw
Check 'figure: a zero baseline is refused' (Outcome { Get-FigureSummary -Windd 1 -Baseline 0 }) threw

# ---- a copy cell's default-target needs a flat grid ----
Check 'default copy: a flat grid is accepted' (Test-DefaultCopyGrid -Cell disk:2 -Flat $true).Ok True
$nf = Test-DefaultCopyGrid -Cell disk:2 -Flat $false
Check 'default copy: a non-flat grid is refused' $nf.Ok False
Check 'default copy: the refusal names the write grid' ($nf.Reason -like '*needs a write grid (t-fast-drive)*') True
$old = Test-DefaultCopyGrid -Cell disk:2 -Flat $null
Check 'default copy: a cache without the field is refused' $old.Ok False
Check 'default copy: the refusal gives the regrid command' ($old.Reason -like '*bench\compare.ps1 -Regrid -Cell disk:2 -Flat*') True

if ($failures -gt 0) { Write-Host "COMPARE-SELFTEST: FAIL ($failures)"; exit 1 }
Write-Host 'COMPARE-SELFTEST: PASS'
