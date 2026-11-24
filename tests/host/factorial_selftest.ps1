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
Check 'report: an effect row' ($md.Contains('| diskspd, cpu0, Defender on | 4 vs 4 | -300 |')) True
Check 'report: position section' ($md.Contains('## Position in the round')) True
Check 'report: source line' ($md.Contains('- source: canned')) True

if ($failures -gt 0) { Write-Host "FACTORIAL-SELFTEST: FAIL ($failures)"; exit 1 }
Write-Host 'FACTORIAL-SELFTEST: PASS'
