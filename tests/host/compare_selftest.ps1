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

# ---- a timed run re-asserts the probe's shape (W8) ----
$probeShape = [pscustomobject]@{ Size = 524288; RDepth = 8; WDepth = 4 }
$sameRun = [pscustomobject]@{ Size = 524288; RDepth = 8; WDepth = 4; BytesOut = 1073741824 }
$sh = Test-WinddRunShape -Probe $probeShape -Run $sameRun -ExpectedBytes 1073741824
Check 'run shape: an identical run is accepted' $sh.Ok True
$sh = Test-WinddRunShape -Probe $probeShape -Run ([pscustomobject]@{ Size = 1048576; RDepth = 8; WDepth = 4; BytesOut = 1073741824 }) -ExpectedBytes 1073741824
Check 'run shape: a different size is refused' $sh.Ok False
Check 'run shape: the refusal names size, probe and run values' ($sh.Reason -like '*size 1048576*probe*524288*') True
$sh = Test-WinddRunShape -Probe $probeShape -Run ([pscustomobject]@{ Size = 524288; RDepth = 2; WDepth = 4; BytesOut = 1073741824 }) -ExpectedBytes 1073741824
Check 'run shape: a different rdepth is refused' $sh.Ok False
Check 'run shape: the refusal names rdepth' ($sh.Reason -like '*rdepth 2*probe*8*') True
$sh = Test-WinddRunShape -Probe $probeShape -Run ([pscustomobject]@{ Size = 524288; RDepth = 8; WDepth = 1; BytesOut = 1073741824 }) -ExpectedBytes 1073741824
Check 'run shape: a different wdepth is refused' $sh.Ok False
Check 'run shape: the refusal names wdepth' ($sh.Reason -like '*wdepth 1*probe*4*') True
$sh = Test-WinddRunShape -Probe $probeShape -Run ([pscustomobject]@{ Size = 524288; RDepth = 8; WDepth = 4; BytesOut = 1073741824 - 524288 }) -ExpectedBytes 1073741824
Check 'run shape: a short bytesOut is refused' $sh.Ok False
Check 'run shape: the refusal names bytesOut' ($sh.Reason -like '*bytesOut 1073217536*1073741824*') True
$sh = Test-WinddRunShape -Probe $probeShape -Run ([pscustomobject]@{ Size = 1; RDepth = 1; WDepth = 1; BytesOut = 1 }) -ExpectedBytes 1073741824
Check 'run shape: every mismatch is listed' (($sh.Reason -split ';').Count) 4

# ---- the session's verdict (W7): each step against its Expect ----
function Step($expect, $result, $code) { Test-StepExpectation -Expect $expect -Result $result -Code $code }
Check 'expect pass: PASS at exit 0' (Step 'pass' 'PASS' 0).Ok True
Check 'expect pass: FAIL is a mismatch' (Step 'pass' 'FAIL' 1).Ok False
Check 'expect pass: INCONCLUSIVE is a mismatch' (Step 'pass' 'INCONCLUSIVE' 0).Ok False
Check 'expect pass: a TASK is a mismatch' (Step 'pass' 'TASK for Corey: inconclusive after 3 reruns' 2).Ok False
Check 'expect pass: ERROR is a mismatch' (Step 'pass' 'ERROR' -1).Ok False
Check 'expect pass: PASS with a nonzero exit is a mismatch' (Step 'pass' 'PASS' 1).Ok False
Check 'expect exit 0: a grid at exit 0' (Step 'exit 0' 'GRID' 0).Ok True
Check 'expect exit 0: the build with no outcome (RECORDED-less) at exit 0' (Step 'exit 0' 'ERROR' 0).Ok False
Check 'expect exit 0: nonzero is a mismatch' (Step 'exit 0' 'GRID' 3).Ok False
Check 'expect figure only: a figure at exit 0' (Step 'figure only' 'FIGURE (ungated, no verdict)' 0).Ok True
Check 'expect figure only: ERROR is a mismatch' (Step 'figure only' 'ERROR' 0).Ok False
Check 'expect figure only: a verdict is a mismatch' (Step 'figure only' 'PASS' 0).Ok False
Check 'expect recorded: RECORDED' (Step 'recorded' 'RECORDED' 0).Ok True
Check 'expect recorded: ERROR is a mismatch' (Step 'recorded' 'ERROR' 1).Ok False
Check 'expect a gate marker: PASS' (Step 'AWAKE-E2E: PASS' 'PASS' 0).Ok True
Check 'expect a gate marker: FAIL is a mismatch' (Step 'AWAKE-E2E: PASS' 'FAIL' 1).Ok False
$un = Step 'something new' 'PASS' 0
Check 'an unknown Expect is a mismatch, not a pass' $un.Ok False
Check 'the unknown-Expect reason says so' ($un.Reason -like "*unknown expectation 'something new'*") True
Check 'a mismatch reason names expected and got' ((Step 'pass' 'FAIL' 1).Reason -like '*expected pass*FAIL*exit 1*') True

$sv = Get-SessionVerdict -Mismatches 0 -Aborted '' -Version '0.0.0-755-gabc1234'
Check 'session verdict: clean is PASS' $sv.Ok True
Check 'session verdict: the PASS line names the version' $sv.Line 'SESSION: PASS windd 0.0.0-755-gabc1234'
Check 'session verdict: clean exits 0' $sv.ExitCode 0
$sv = Get-SessionVerdict -Mismatches 2 -Aborted '' -Version '0.0.0-755-gabc1234'
Check 'session verdict: mismatches fail' $sv.Ok False
Check 'session verdict: the FAIL line counts them' $sv.Line 'SESSION: FAIL 2 mismatches windd 0.0.0-755-gabc1234'
Check 'session verdict: a mismatch exits 1' $sv.ExitCode 1
Check 'session verdict: one mismatch is singular' (Get-SessionVerdict -Mismatches 1 -Aborted '' -Version v).Line 'SESSION: FAIL 1 mismatch windd v'
$sv = Get-SessionVerdict -Mismatches 0 -Aborted 'host not quiet' -Version v
Check 'session verdict: an aborted run fails with no mismatches' $sv.Ok False
Check 'session verdict: the aborted line says aborted and why' $sv.Line 'SESSION: FAIL aborted (host not quiet) windd v'
$sv = Get-SessionVerdict -Mismatches 3 -Aborted 'x' -Version v
Check 'session verdict: aborted and mismatched says both' $sv.Line 'SESSION: FAIL 3 mismatches, aborted (x) windd v'
Check 'session verdict: aborted exits 1' $sv.ExitCode 1

# ---- F1: the confirmed stick's identity ----
$k1 = Get-DiskIdentityKey -UniqueId 'USBSTOR\DISK&VEN_X\ABC&0' -SerialNumber 'S1' -Size 15523119104
Check 'disk id: a UniqueId is the identity' $k1 'uid=USBSTOR\DISK&VEN_X\ABC&0'
$k2 = Get-DiskIdentityKey -UniqueId '' -SerialNumber ' S1 ' -Size 15523119104
Check 'disk id: no UniqueId falls back to serial and size' $k2 'ser=S1;size=15523119104'
Check 'disk id: neither UniqueId nor serial is refused' (Outcome { Get-DiskIdentityKey -UniqueId '' -SerialNumber '' -Size 1 }) threw
Check 'disk id: same disk is accepted' (Test-DiskIdentity -Expected $k1 -UniqueId 'USBSTOR\DISK&VEN_X\ABC&0' -SerialNumber 'S1' -Size 15523119104).Ok True
$di = Test-DiskIdentity -Expected $k1 -UniqueId 'USBSTOR\DISK&VEN_X\OTHER&0' -SerialNumber 'S2' -Size 15523119104
Check 'disk id: another disk at the number is refused' $di.Ok False
Check 'disk id: the refusal names both identities' ($di.Reason -like '*OTHER*ABC*') True
Check 'disk id: fallback composite matches' (Test-DiskIdentity -Expected $k2 -UniqueId $null -SerialNumber 'S1' -Size 15523119104).Ok True
Check 'disk id: fallback with another size is refused' (Test-DiskIdentity -Expected $k2 -UniqueId '' -SerialNumber 'S1' -Size 64).Ok False
Check 'disk id: a disk with no identity is refused' (Test-DiskIdentity -Expected $k1 -UniqueId '' -SerialNumber '' -Size 1).Ok False
Check 'disk id: an empty expectation is refused' (Test-DiskIdentity -Expected '' -UniqueId 'a' -SerialNumber 's' -Size 1).Ok False
Check 'disk id: a UniqueId expectation does not match the fallback' (Test-DiskIdentity -Expected $k1 -UniqueId '' -SerialNumber 'S1' -Size 15523119104).Ok False

# ---- F4: each timed run lasts at least Seconds ----
$ra = Get-TimedRunAction -Tool windd -Seconds 12 -MinSeconds 10 -Extent 1000MB -Size 1MB -Grown 0
Check 'timed run: long enough is ok' $ra.Action ok
Check 'timed run: exactly the minimum is ok' (Get-TimedRunAction -Tool windd -Seconds 10 -MinSeconds 10 -Extent 1000MB -Size 1MB -Grown 0).Action ok
$ra = Get-TimedRunAction -Tool windd -Seconds 5 -MinSeconds 10 -Extent 1000MB -Size 1MB -Grown 0
Check 'timed run: a short windd run grows the extent' $ra.Action grow
Check 'timed run: the grown extent covers the minimum with margin' ($ra.NewExtent -ge 1000MB * 2.2) True
Check 'timed run: the grown extent is block aligned' ($ra.NewExtent % 1MB) 0
Check 'timed run: growth is capped' (Get-TimedRunAction -Tool windd -Seconds 5 -MinSeconds 10 -Extent 1000MB -Size 1MB -Grown 3).Action invalid
Check 'timed run: a short diskspd run is invalid, never grown' (Get-TimedRunAction -Tool diskspd -Seconds 9 -MinSeconds 10 -Extent 1000MB -Size 1MB -Grown 0).Action invalid
Check 'timed run: a long diskspd run is ok' (Get-TimedRunAction -Tool diskspd -Seconds 10.2 -MinSeconds 10 -Extent 1000MB -Size 1MB -Grown 0).Action ok
Check 'timed run: a near-zero windd run still grows finitely' ((Get-TimedRunAction -Tool windd -Seconds 0 -MinSeconds 10 -Extent 100MB -Size 1MB -Grown 0).Action) grow

# ---- F2: the Windows Search quiet and restore plans, the restore record ----
$qp = Get-SearchQuietPlan -OrigStart 'Automatic'
Check 'search quiet: a known start type may be disabled' $qp.SetDisabled True
$qp = Get-SearchQuietPlan -OrigStart $null
Check 'search quiet: an unknown start type is never set to Disabled' $qp.SetDisabled False
Check 'search quiet: the unknown case says so' ($qp.Note -like '*unknown*') True
$rp = Get-SearchRestorePlan -StartType 'AutomaticDelayedStart' -WasRunning $true
Check 'search restore: known type is set' $rp.SetStartType 'AutomaticDelayedStart'
Check 'search restore: running is restarted' $rp.StartService True
Check 'search restore: message says restored with the type' $rp.Message 'restored Windows Search: start type AutomaticDelayedStart, started'
$rp = Get-SearchRestorePlan -StartType $null -WasRunning $false
Check 'search restore: unknown type sets nothing' ($null -eq $rp.SetStartType) True
Check 'search restore: unknown type never claims restored' ($rp.Message -like 'restored*') False
Check 'search restore: unknown type message says it was not changed' ($rp.Message -like '*not changed*') True
$rec = [pscustomobject]@{ SearchExists = $true; SearchRunning = $true; SearchStart = $null; SearchDisabledByUs = $false
  PolicyValue = $null; PolicyKeyWas = $false; RtWasOn = $true }
$back = ConvertFrom-QuiesceRecordJson (ConvertTo-QuiesceRecordJson $rec)
Check 'restore record: null start type survives' ($null -eq $back.SearchStart) True
Check 'restore record: null policy survives' ($null -eq $back.PolicyValue) True
Check 'restore record: booleans survive' "$($back.SearchRunning)/$($back.PolicyKeyWas)/$($back.RtWasOn)" 'True/False/True'
$rec2 = [pscustomobject]@{ SearchExists = $true; SearchRunning = $false; SearchStart = 'Manual'; SearchDisabledByUs = $true
  PolicyValue = 0; PolicyKeyWas = $true; RtWasOn = $false }
$back = ConvertFrom-QuiesceRecordJson (ConvertTo-QuiesceRecordJson $rec2)
Check 'restore record: start type survives' $back.SearchStart Manual
Check 'restore record: a policy value of 0 is not null' ($null -ne $back.PolicyValue -and [int]$back.PolicyValue -eq 0) True
Check 'restore record: garbage is refused' (Outcome { ConvertFrom-QuiesceRecordJson 'not json' }) threw
Check 'restore record: a record missing fields is refused' (Outcome { ConvertFrom-QuiesceRecordJson '{"SearchExists":true}' }) threw

# ---- R2-11: a record is validated before any of it is replayed ----
function Get-BadRecord([string] $field, $value) {
  $o = ConvertTo-QuiesceRecordJson $rec2 | ConvertFrom-Json
  $o.$field = $value
  $o | ConvertTo-Json
}
Check 'restore record: a string where a boolean belongs is refused' (Outcome { ConvertFrom-QuiesceRecordJson (Get-BadRecord 'SearchExists' 'yes') }) threw
Check 'restore record: a number where a boolean belongs is refused' (Outcome { ConvertFrom-QuiesceRecordJson (Get-BadRecord 'PolicyKeyWas' 1) }) threw
Check 'restore record: null where a boolean belongs is refused' (Outcome { ConvertFrom-QuiesceRecordJson (Get-BadRecord 'SearchRunning' $null) }) threw
Check 'restore record: RtWasOn as a string is refused' (Outcome { ConvertFrom-QuiesceRecordJson (Get-BadRecord 'RtWasOn' 'True') }) threw
Check 'restore record: PolicyValue 2 is refused' (Outcome { ConvertFrom-QuiesceRecordJson (Get-BadRecord 'PolicyValue' 2) }) threw
Check 'restore record: PolicyValue as a string is refused' (Outcome { ConvertFrom-QuiesceRecordJson (Get-BadRecord 'PolicyValue' '1') }) threw
Check 'restore record: PolicyValue true is refused' (Outcome { ConvertFrom-QuiesceRecordJson (Get-BadRecord 'PolicyValue' $true) }) threw
Check 'restore record: an unknown start type is refused' (Outcome { ConvertFrom-QuiesceRecordJson (Get-BadRecord 'SearchStart' 'Sometimes') }) threw
Check 'restore record: a start type of another case is refused' (Outcome { ConvertFrom-QuiesceRecordJson (Get-BadRecord 'SearchStart' 'manual') }) threw
Check 'restore record: a non-string start type is refused' (Outcome { ConvertFrom-QuiesceRecordJson (Get-BadRecord 'SearchStart' 3) }) threw
Check 'restore record: a non-object is refused' (Outcome { ConvertFrom-QuiesceRecordJson '[1,2]' }) threw
foreach ($st in 'Automatic', 'AutomaticDelayedStart', 'Manual', 'Disabled') {
  Check "restore record: start type $st is accepted" (Outcome { ConvertFrom-QuiesceRecordJson (Get-BadRecord 'SearchStart' $st) }) ok
}
foreach ($pv in 0, 1) { Check "restore record: PolicyValue $pv is accepted" (Outcome { ConvertFrom-QuiesceRecordJson (Get-BadRecord 'PolicyValue' $pv) }) ok }

# ---- R2-18: the record names its owner; a live owner's record is not replayed ----
$own = [pscustomobject]@{ SearchExists = $true; SearchRunning = $false; SearchStart = 'Manual'; SearchDisabledByUs = $true
  PolicyValue = 0; PolicyKeyWas = $true; RtWasOn = $false; OwnerPid = 4242; OwnerStartTicks = [int64]638000000000000000 }
$ob = ConvertFrom-QuiesceRecordJson (ConvertTo-QuiesceRecordJson $own)
Check 'restore record: the owner survives' "$($ob.OwnerPid)/$($ob.OwnerStartTicks)" '4242/638000000000000000'
Check 'owner: same pid and start time is alive' (Test-RecordOwnerAlive -Record $ob -ProcessStartTicks 638000000000000000) True
Check 'owner: no such process is not alive' (Test-RecordOwnerAlive -Record $ob -ProcessStartTicks $null) False
Check 'owner: a reused pid (another start time) is not alive' (Test-RecordOwnerAlive -Record $ob -ProcessStartTicks 638000000000000001) False
Check 'owner: a record with no owner is never owned' (Test-RecordOwnerAlive -Record $back -ProcessStartTicks 638000000000000000) False
function Get-Without([string] $field) {
  $o = ConvertTo-QuiesceRecordJson $own | ConvertFrom-Json
  $o.PSObject.Properties.Remove($field)
  $o | ConvertTo-Json
}
function ThrowText([scriptblock] $b) { try { & $b | Out-Null; 'did not throw' } catch { $_.Exception.Message } }
# built from the record with both owner fields, so each case reaches the validator;
# the message names the both-or-neither guard: without it a pid alone would fail on
# the missing ticks with another message, and ticks alone would pass
Check 'restore record: the source record has both owner fields' ((Get-Without 'OwnerPid' | ConvertFrom-Json).PSObject.Properties.Name -contains 'OwnerStartTicks' -and (Get-Without 'OwnerStartTicks' | ConvertFrom-Json).PSObject.Properties.Name -contains 'OwnerPid') True
Check 'restore record: a pid without a start time is refused by the pairing guard' ((ThrowText { ConvertFrom-QuiesceRecordJson (Get-Without 'OwnerStartTicks') }) -like '*but not both*') True
Check 'restore record: a start time without a pid is refused by the pairing guard' ((ThrowText { ConvertFrom-QuiesceRecordJson (Get-Without 'OwnerPid') }) -like '*but not both*') True
Check 'restore record: an owner pid beyond int range is refused' (Outcome { $o = (ConvertTo-QuiesceRecordJson $own | ConvertFrom-Json); $o.OwnerPid = [int64]2147483648; ConvertFrom-QuiesceRecordJson ($o | ConvertTo-Json) }) threw
Check 'restore record: the largest int owner pid is accepted' (Outcome { $o = (ConvertTo-QuiesceRecordJson $own | ConvertFrom-Json); $o.OwnerPid = [int]::MaxValue; ConvertFrom-QuiesceRecordJson ($o | ConvertTo-Json) }) ok
$dropped = ConvertFrom-QuiesceRecordJson (ConvertTo-QuiesceRecordJson (Remove-RecordOwner $own))
Check 'owner dropped: the record has no owner fields' (($dropped.PSObject.Properties.Name -contains 'OwnerPid') -or ($dropped.PSObject.Properties.Name -contains 'OwnerStartTicks')) False
Check 'owner dropped: it is never owned, even by a process with the old start time' (Test-RecordOwnerAlive -Record $dropped -ProcessStartTicks 638000000000000000) False
Check 'owner dropped: the rest of the record survives' "$($dropped.SearchStart)/$($dropped.PolicyValue)/$($dropped.PolicyKeyWas)" 'Manual/0/True'
Check 'restore record: an owner pid of 0 is refused' (Outcome { $o = (ConvertTo-QuiesceRecordJson $own | ConvertFrom-Json); $o.OwnerPid = 0; ConvertFrom-QuiesceRecordJson ($o | ConvertTo-Json) }) threw

# ---- R4-1: the record is written atomically and validated ----
$wdir = Join-Path ([System.IO.Path]::GetTempPath()) "windd-wqr-$PID"
New-Item -ItemType Directory -Force $wdir | Out-Null
try {
  $wp = Join-Path $wdir 'restore.json'
  Write-QuiesceRecord -Path $wp -Record $own
  Check 'write record: a new record is written and reads back' (ConvertFrom-QuiesceRecordJson (Get-Content -Raw -LiteralPath $wp)).SearchStart 'Manual'
  $before = [System.IO.File]::ReadAllBytes($wp)
  $bad = $own | Select-Object -Property *; $bad.SearchExists = 'yes'
  Check 'write record: a record the validator refuses is not written' (Outcome { Write-QuiesceRecord -Path $wp -Record $bad }) threw
  Check 'write record: the existing file is byte-identical after a refusal' (([System.IO.File]::ReadAllBytes($wp) -join ',') -eq ($before -join ',')) True
  Check 'write record: no temp file is left after a refusal' @(Get-ChildItem -LiteralPath $wdir).Count 1
  Write-QuiesceRecord -Path $wp -Record (Remove-RecordOwner $own)
  Check 'write record: an existing record is replaced' ((ConvertFrom-QuiesceRecordJson (Get-Content -Raw -LiteralPath $wp)).PSObject.Properties.Name -contains 'OwnerPid') False
  Check 'write record: no temp file is left after a replace' @(Get-ChildItem -LiteralPath $wdir).Count 1
  # A failure at the swap itself (the record held open with no sharing) must
  # throw and leave the record byte-identical and no temp file behind. This
  # guards the property; it does not reproduce R5-1, whose failure was the
  # second rename of File.Replace and has no trigger a selftest can inject.
  $held = [System.IO.File]::ReadAllBytes($wp)
  $fs = [System.IO.File]::Open($wp, 'Open', 'Read', 'None')
  try { $swap = Outcome { Write-QuiesceRecord -Path $wp -Record $own } }
  finally { $fs.Dispose() }
  Check 'write record: a failed swap throws' $swap threw
  Check 'write record: a failed swap leaves the record byte-identical' (([System.IO.File]::ReadAllBytes($wp) -join ',') -eq ($held -join ',')) True
  Check 'write record: no temp or backup file is left after a failed swap' @(Get-ChildItem -LiteralPath $wdir).Count 1
  $np = Join-Path $wdir 'never.json'
  Check 'write record: a refused first write creates nothing' ((Outcome { Write-QuiesceRecord -Path $np -Record $bad }) + (Test-Path -LiteralPath $np)) 'threwFalse'
}
finally { Remove-Item -LiteralPath $wdir -Recurse -Force -ErrorAction SilentlyContinue }

# ---- R2-9: the quiet state is the whole session's, not one snapshot ----
Check 'quiet state: quiet and a quiet check stays quiet' (Merge-QuietState -Current quiet -Warnings @()) quiet
Check 'quiet state: a noisy check later makes the session noisy' (Merge-QuietState -Current quiet -Warnings 'Windows Search is running (stop WSearch)') noisy
Check 'quiet state: a later quiet check does not clear noisy' (Merge-QuietState -Current noisy -Warnings @()) noisy
Check 'quiet state: an override stays an override' (Merge-QuietState -Current noisy-override -Warnings 'on battery power') noisy-override
$mq = 'quiet'; foreach ($w in @(@(), @('a Defender scan is running'), @())) { $mq = Merge-QuietState -Current $mq -Warnings $w }
Check 'quiet state: noise in the middle of a session fails its verdict' (Get-SessionVerdict -Mismatches 0 -Version v -QuietState $mq).Line 'SESSION: FAIL host not quiet windd v'

# ---- R3-5: every measured step's check records; -Quiesce records a re-apply ----
$ca = Get-QuietCheckAction -Current quiet -Warnings @('Windows Search is running') -Quiesce $true
Check 'quiet check: -Quiesce with noise re-applies' $ca.Reapply True
Check 'quiet check: -Quiesce with noise records noisy (the step before ran noisy)' $ca.State noisy
$ca = Get-QuietCheckAction -Current quiet -Warnings @() -Quiesce $true
Check 'quiet check: -Quiesce on a quiet host neither re-applies nor records' "$($ca.Reapply)/$($ca.State)" 'False/quiet'
$ca = Get-QuietCheckAction -Current quiet -Warnings @('on battery power') -Quiesce $false
Check 'quiet check: without -Quiesce noise records and never re-applies' "$($ca.Reapply)/$($ca.State)" 'False/noisy'
$ca = Get-QuietCheckAction -Current noisy-override -Warnings @('on battery power') -Quiesce $true
Check 'quiet check: an override stays an override' $ca.State noisy-override
$qs = 'quiet'; foreach ($w in @(@(), @(), @('a Defender scan is running'))) { $qs = (Get-QuietCheckAction -Current $qs -Warnings $w -Quiesce $true).State }
Check 'quiet check: noise at the last check (after the last step) fails the verdict' (Get-SessionVerdict -Mismatches 0 -Version v -QuietState $qs).Line 'SESSION: FAIL host not quiet windd v'

# ---- F5: a noisy host never reads as a plain PASS ----
$sv = Get-SessionVerdict -Mismatches 0 -Aborted '' -Version v -QuietState quiet
Check 'quiet state: quiet is PASS' $sv.Line 'SESSION: PASS windd v'
$sv = Get-SessionVerdict -Mismatches 0 -Aborted '' -Version v -QuietState noisy
Check 'quiet state: a noisy host fails' $sv.Ok False
Check 'quiet state: the noisy line says why' $sv.Line 'SESSION: FAIL host not quiet windd v'
Check 'quiet state: noisy exits 1' $sv.ExitCode 1
$sv = Get-SessionVerdict -Mismatches 0 -Aborted '' -Version v -QuietState noisy-override
Check 'quiet state: a noisy override is not a plain PASS' $sv.Line 'SESSION: FAIL ran noisy by choice windd v'
Check 'quiet state: a noisy override exits 1' $sv.ExitCode 1
$sv = Get-SessionVerdict -Mismatches 1 -Aborted '' -Version v -QuietState noisy
Check 'quiet state: noisy with mismatches lists both' $sv.Line 'SESSION: FAIL 1 mismatch, host not quiet windd v'

if ($failures -gt 0) { Write-Host "COMPARE-SELFTEST: FAIL ($failures)"; exit 1 }
Write-Host 'COMPARE-SELFTEST: PASS'
