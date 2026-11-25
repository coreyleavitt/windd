# factorial_selftest.ps1 - unelevated check of bench\Factorial.psm1, the
# analysis of bench\factorial.ps1. Canned rows only: no device, no diskspd, no
# windd, no elevation.
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\..\bench\Factorial.psm1') -Force

$failures = 0
function Check([string] $what, $got, $want) {
  if ("$got" -ne "$want") { Write-Host "FAIL $what : got $got, want $want"; $script:failures++ }
  else { Write-Host "ok   $what" }
}

# ---- cell stats ----
$s = Get-CellStats 1, 2, 3, 4, 10
Check 'stats: n' $s.N 5
Check 'stats: mean' $s.Mean 4
Check 'stats: median (odd)' $s.Median 3
Check 'stats: min' $s.Min 1
Check 'stats: max' $s.Max 10
Check 'stats: median (even)' (Get-CellStats 4, 1, 3, 2).Median 2.5

# ---- the bootstrap ----
$a = 110, 112, 108, 111, 109, 113, 107, 110
$b = 100, 102, 98, 101, 99, 103, 97, 100
$ci = Get-BootstrapDiffCi -A $a -B $b
Check 'clear case: the difference is 10' $ci.Diff 10
Check 'clear case: the CI contains the true difference' ($ci.Lo -le 10 -and $ci.Hi -ge 10) True
Check 'clear case: the CI excludes 0' ($ci.Lo -gt 0) True
$same = 100, 102, 98, 101, 99, 103, 97, 100
$ci = Get-BootstrapDiffCi -A $same -B $same
Check 'identical samples: difference 0' $ci.Diff 0
Check 'identical samples: the CI contains 0' ($ci.Lo -le 0 -and $ci.Hi -ge 0) True
$c1 = Get-BootstrapDiffCi -A $a -B $b -Seed 7
$c2 = Get-BootstrapDiffCi -A $a -B $b -Seed 7
Check 'same seed: same interval' "$($c1.Lo) $($c1.Hi)" "$($c2.Lo) $($c2.Hi)"
$v1 = 101.3, 118.9, 96.2, 123.4, 109.7, 130.1, 99.8, 115.5
$v2 = 100.2, 91.7, 108.4, 97.3, 112.6, 94.1, 103.9, 89.5
$c3 = Get-BootstrapDiffCi -A $v1 -B $v2 -Seed 7
$c4 = Get-BootstrapDiffCi -A $v1 -B $v2 -Seed 8
Check 'another seed: another interval' ("$($c3.Lo) $($c3.Hi)" -ne "$($c4.Lo) $($c4.Hi)") True
$refused = 'ok'
try { Get-BootstrapDiffCi -A 1 -B 2 | Out-Null } catch { $refused = 'threw' }
Check 'one value per sample is refused' $refused threw

# ---- percentile indexes: exact, 0-based ----
Check 'quantile index: lower, B=4000' (Get-QuantileIndex -Q 0.025 -Resamples 4000) 100
Check 'quantile index: upper, B=4000' (Get-QuantileIndex -Q 0.975 -Resamples 4000) 3899
Check 'quantile index: upper, B=40' (Get-QuantileIndex -Q 0.975 -Resamples 40) 38
Check 'quantile index: clamped low' (Get-QuantileIndex -Q 0.0001 -Resamples 40) 0
Check 'quantile index: clamped high' (Get-QuantileIndex -Q 0.9999 -Resamples 40) 39

# ---- the cluster (block) bootstrap ----
# two blocks per side that drift apart: the interval must reflect the block
# means, not the eight runs as if independent
$blkA = @(, [double[]](100, 101, 99, 100)) + @(, [double[]](120, 121, 119, 120))
$blkB = @(, [double[]](100, 101, 99, 100)) + @(, [double[]](100, 101, 99, 100))
$cl = Get-ClusterBootstrapDiffCi -A $blkA -B $blkB
$iid = Get-BootstrapDiffCi -A (100, 101, 99, 100, 120, 121, 119, 120) -B (100, 101, 99, 100, 100, 101, 99, 100)
Check 'cluster: difference is the pooled mean difference' $cl.Diff 10
Check 'cluster: wider than the iid interval when blocks drift' (($cl.Hi - $cl.Lo) -gt ($iid.Hi - $iid.Lo)) True
Check 'cluster: unit is stated' $cl.N '2 vs 2 blocks'
$blkC = @(, [double[]](90, 91, 89, 90)) + @(, [double[]](110, 111, 109, 110))
$pa = Get-ClusterBootstrapDiffCi -A $blkA -B $blkC -Paired
Check 'paired: a shared block drift cancels (Lo = Hi = 10)' "$($pa.Lo) $($pa.Hi)" '10 10'
$upa = Get-ClusterBootstrapDiffCi -A $blkA -B $blkC
Check 'unpaired: the same drift does not cancel' ($upa.Hi - $upa.Lo -gt 0) True
Check 'adjusted interval is no narrower' (($cl.AdjHi - $cl.AdjLo) -ge ($cl.Hi - $cl.Lo)) True
$one = 'ok'
try { Get-ClusterBootstrapDiffCi -A @(, [double[]](1, 2)) -B $blkB | Out-Null } catch { $one = 'threw' }
Check 'one block per side is refused' $one threw
$cs1 = Get-ClusterBootstrapDiffCi -A $blkA -B $blkB -Seed 3
$cs2 = Get-ClusterBootstrapDiffCi -A $blkA -B $blkB -Seed 3
Check 'cluster: same seed, same interval' "$($cs1.Lo) $($cs1.Hi)" "$($cs2.Lo) $($cs2.Hi)"

# ---- blocked rows: effects resample sub-blocks; DefenderSeen is honoured ----
# per power: sub-blocks 1 and 4 Defender on, 2 and 3 off; block drift +20 in
# sub-block 4 and 3, the same for both tools (so windd - diskspd is exactly 10)
$brows = foreach ($p in 'ac', 'battery') { foreach ($sb in 1..4) {
    $d = if ($sb -in 1, 4) { 'on' } else { 'off' }
    $drift = if ($sb -ge 3) { 20 } else { 0 }
    foreach ($t in 'windd', 'diskspd') { foreach ($f in 'cpu0', 'float') { foreach ($r in 1..2) {
          [pscustomobject]@{ Power = $p; Defender = $d; DefenderSeen = $(if ($d -eq 'on') { 'True' } else { 'False' }); SubBlock = "$sb"; Round = "$r"
            Position = "$r"; Tool = $t; Affinity = $f; Mbps = "$(5000 + $drift + $(if ($t -eq 'windd') { 10 } else { 0 }) + $r)" }
        } } } } }
$bfx = @(Get-SimpleEffects -Rows $brows)
$e = $bfx | Where-Object { $_.Family -eq 'windd - diskspd' -and $_.Label -eq 'float, Defender on, ac' }
Check 'blocked: windd - diskspd is 10 with a degenerate paired interval' "$($e.Diff) $($e.Lo) $($e.Hi)" '10 10 10'
Check 'blocked: n is runs' $e.N '4 vs 4'
Check 'blocked: blocks are the unit' $e.Blocks '2 vs 2'
$e = $bfx | Where-Object { $_.Family -eq 'Defender on - off' -and $_.Label -eq 'windd, float, ac' }
Check 'blocked: Defender on - off is not degenerate (blocks differ)' ($e.Hi -gt $e.Lo) True
$mis = @($brows | ForEach-Object { $_.PSObject.Copy() })
foreach ($m in $mis) { if ($m.Power -eq 'ac' -and $m.SubBlock -eq '1' -and $m.Tool -eq 'windd' -and $m.Affinity -eq 'float') { $m.DefenderSeen = 'False' } }
Check 'mismatch: counted' @(Get-DefenderMismatch -Rows $mis).Count 2
$mc = Get-FactorialCells -Rows $mis | Where-Object { $_.Power -eq 'ac' -and $_.Defender -eq 'on' -and $_.Tool -eq 'windd' -and $_.Affinity -eq 'float' }
Check 'mismatch: excluded from its cell (4 runs become 2)' $mc.N 2
$unk = @($brows | ForEach-Object { $_.PSObject.Copy() })
foreach ($m in $unk) { $m.DefenderSeen = '' }
Check 'unverified (blank DefenderSeen) is not a mismatch' @(Get-DefenderMismatch -Rows $unk).Count 0
$mmd = New-FactorialReport -Rows $mis -Title 'Mis' -Sources 'canned'
Check 'report: excluded rows counted' ($mmd -match 'excluded: 2 runs') True
Check 'report: interval count and no adjustment stated' ($mmd -match '\d+ intervals are reported' -and $mmd -match 'unadjusted') True
Check 'report: coarse-interval caveat stated' ($mmd.Contains('adjusted interval cannot be wider')) True
Check 'report: unit stated'($mmd -match 'sub-blocks') True
Check 'report: adjusted column' ($mmd.Contains('adjusted')) True

# ---- R2-10: a dry run never toggles Defender, so it records DefenderSeen as unverified ----
Check 'dry run: DefenderSeen is blank whatever Get-Rt read' (Get-DefenderSeenValue -DryRun -Read $true) ''
Check 'real run: DefenderSeen is what was read (True)' (Get-DefenderSeenValue -Read $true) 'True'
Check 'real run: DefenderSeen is what was read (null stays blank)' (Get-DefenderSeenValue -Read $null) ''
$dry = @($brows | ForEach-Object { $c = $_.PSObject.Copy(); $c.DefenderSeen = (Get-DefenderSeenValue -DryRun -Read $true); $c })
$dryOff = @($dry | Where-Object Defender -eq 'off')
Check 'dry run: rows set off but read on are not mismatches' @(Get-DefenderMismatch -Rows $dry).Count 0
Check 'dry run: no cell is short for want of excluded rows' @(Get-ShortCells -Rows $dry -Rounds 2 -Powers 'ac', 'battery').Count 0
$live = @($brows | ForEach-Object { $c = $_.PSObject.Copy(); if ($c.Defender -eq 'off') { $c.DefenderSeen = 'True' }; $c })
Check 'without the blank, the same rows are mismatches (the old dry-run failure)' (@(Get-DefenderMismatch -Rows $live).Count -gt 0 -and @(Get-ShortCells -Rows $live -Rounds 2 -Powers 'ac', 'battery').Count -gt 0) True

# ---- an incomplete run ----
$short = @(Get-ShortCells -Rows $brows -Rounds 2 -Powers 'ac', 'battery')
Check 'complete design: no short cells' $short.Count 0
$partial = @($brows | Where-Object { -not ($_.Power -eq 'battery' -and $_.SubBlock -eq '4') })
$short = @(Get-ShortCells -Rows $partial -Rounds 2 -Powers 'ac', 'battery')
Check 'partial design: the battery on cells are short' ($short.Count -eq 4 -and $short[0].Contains('battery') -and $short[0].Contains('2 of 4')) True
$inc = New-FactorialReport -Rows $partial -Title 'Inc' -Incomplete 'boom'
Check 'incomplete report: marked at the top' ($inc -match '(?s)^# Inc\r?\n\r?\nINCOMPLETE') True
Check 'incomplete report: error named' ($inc.Contains('boom')) True

# ---- the report, over a full 2x2x2x2 design with known cell means ----
# base 5000; battery -300; Defender on -20; float +100 on ac and +10 on battery;
# no tool effect. Four values per cell around the mean, one per position.
$rows = foreach ($p in 'ac', 'battery') { foreach ($d in 'on', 'off') { foreach ($t in 'windd', 'diskspd') { foreach ($f in 'cpu0', 'float') {
        $m = 5000 + $(if ($p -eq 'battery') { -300 } else { 0 }) + $(if ($d -eq 'on') { -20 } else { 0 }) +
        $(if ($f -eq 'float') { if ($p -eq 'ac') { 100 } else { 10 } } else { 0 })
        $pos = 0
        foreach ($delta in -2, 2, -1, 1) {
          $pos++
          [pscustomobject]@{ Power = $p; Defender = $d; Tool = $t; Affinity = $f; Position = "$pos"; Mbps = "$($m + $delta)" }
        }
      } } } }
$cells = @(Get-FactorialCells -Rows $rows)
Check 'cells: 16' $cells.Count 16
$c = $cells | Where-Object { $_.Power -eq 'battery' -and $_.Defender -eq 'on' -and $_.Tool -eq 'windd' -and $_.Affinity -eq 'float' }
Check 'cell mean: battery on windd float' $c.Mean 4690
Check 'cell n' $c.N 4
$fx = @(Get-SimpleEffects -Rows $rows)
Check 'effects: 4 families of 8' $fx.Count 32
$e = $fx | Where-Object { $_.Family -eq 'float - cpu0' -and $_.Label -eq 'windd, Defender off, ac' }
Check 'effect: float - cpu0 on ac is 100' $e.Diff 100
$e = $fx | Where-Object { $_.Family -eq 'windd - diskspd' -and $_.Label -eq 'float, Defender on, battery' }
Check 'effect: windd - diskspd is 0 and its CI contains 0' "$($e.Diff) $($e.Lo -le 0 -and $e.Hi -ge 0)" '0 True'
$e = $fx | Where-Object { $_.Family -eq 'battery - ac' -and $_.Label -eq 'diskspd, cpu0, Defender on' }
Check 'effect: battery - ac is -300' $e.Diff -300
Check 'positions: 4' @(Get-PositionMeans -Rows $rows).Count 4
$md = New-FactorialReport -Rows $rows -Title 'Selftest' -Sources 'canned'
Check 'report: title' ($md -match '(?m)^# Selftest\r?$') True
Check 'report: a cell row' ($md.Contains('| battery | on | windd | float | 4 | 4690 |')) True
foreach ($fam in 'battery - ac', 'Defender on - off', 'float - cpu0', 'windd - diskspd') {
  Check "report: section $fam" ($md.Contains("## Simple effects: $fam")) True
}
Check 'report: an effect row' ($md.Contains('| diskspd, cpu0, Defender on | 4 vs 4 | 4 vs 4 | -300 |')) True
Check 'report: position section' ($md.Contains('## Position in the round')) True
Check 'report: 32 intervals stated for the full design' ($md.Contains('32 intervals are reported')) True
Check 'report: source line'($md.Contains('- source: canned')) True

if ($failures -gt 0) { Write-Host "FACTORIAL-SELFTEST: FAIL ($failures)"; exit 1 }
Write-Host 'FACTORIAL-SELFTEST: PASS'
