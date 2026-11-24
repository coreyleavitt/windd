# Factorial.psm1 - the pure analysis of bench\factorial.ps1's rows. No process
# is launched, no file is read or written and no device is touched here: the
# caller passes rows (objects with Power, Defender, Tool, Affinity, Position and
# Mbps, as Import-Csv gives them) and gets objects or markdown back, so
# tests\host\factorial_selftest.ps1 feeds it canned rows unelevated.
#
# Rates are MB/s (1e6 bytes per second) throughout.
#
#   Get-CellStats          n, mean, median, min and max of a list of rates
#   Get-BootstrapDiffCi    the difference of two means with a seeded percentile
#                          bootstrap interval (System.Random with a fixed seed)
#   Get-FactorialCells     the stats of every power x Defender x tool x affinity cell
#   Get-SimpleEffects      the four families of simple effects, each within the
#                          other factors' levels: battery - ac, Defender on - off,
#                          float - cpu0, and windd - diskspd
#   Get-PositionMeans      mean rate by position in the round (a warm-up check)
#   New-FactorialReport    the markdown report: cell table, effects, positions

Set-StrictMode -Version Latest

$script:Levels = [ordered]@{
  Power    = 'battery', 'ac'
  Defender = 'on', 'off'
  Tool     = 'windd', 'diskspd'
  Affinity = 'cpu0', 'float'
}

function Get-CellStats {
  [CmdletBinding()]
  param([Parameter(Mandatory)][double[]] $Values)
  if ($Values.Count -lt 1) { throw 'Get-CellStats: no values' }
  $s = @($Values | Sort-Object)
  $n = $s.Count
  $median = if ($n % 2) { $s[($n - 1) / 2] } else { ($s[$n / 2 - 1] + $s[$n / 2]) / 2 }
  [pscustomobject]@{
    N = $n; Mean = ($s | Measure-Object -Average).Average
    Median = $median; Min = $s[0]; Max = $s[$n - 1]
  }
}

# The difference mean(A) - mean(B) and the percentile interval of Resamples
# resampled differences (each sample drawn with replacement at its own size).
# The same Seed on the same inputs gives the same interval.
function Get-BootstrapDiffCi {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][double[]] $A,
    [Parameter(Mandatory)][double[]] $B,
    [int] $Resamples = 4000,
    [int] $Seed = 1
  )
  if ($A.Count -lt 2 -or $B.Count -lt 2) { throw 'Get-BootstrapDiffCi: each sample needs at least 2 values' }
  $rng = [Random]::new($Seed)
  $na = $A.Count
  $nb = $B.Count
  $d = [double[]]::new($Resamples)
  for ($k = 0; $k -lt $Resamples; $k++) {
    $ta = 0.0
    for ($i = 0; $i -lt $na; $i++) { $ta += $A[$rng.Next($na)] }
    $tb = 0.0
    for ($i = 0; $i -lt $nb; $i++) { $tb += $B[$rng.Next($nb)] }
    $d[$k] = $ta / $na - $tb / $nb
  }
  [Array]::Sort($d)
  $mA = ($A | Measure-Object -Average).Average
  $mB = ($B | Measure-Object -Average).Average
  [pscustomobject]@{
    Diff = $mA - $mB
    Lo = $d[[int][math]::Floor(0.025 * $Resamples)]
    Hi = $d[[int][math]::Floor(0.975 * $Resamples)]
    N = "$na vs $nb"
  }
}

function Select-Rates($Rows, [hashtable] $Filter) {
  @($Rows | Where-Object {
      $r = $_
      -not ($Filter.Keys | Where-Object { "$($r.$_)" -ne $Filter[$_] })
    } | ForEach-Object { [double] $_.Mbps })
}

function Get-FactorialCells {
  [CmdletBinding()]
  param([Parameter(Mandatory)] $Rows)
  foreach ($p in $script:Levels.Power) { foreach ($d in $script:Levels.Defender) {
      foreach ($t in $script:Levels.Tool) { foreach ($a in $script:Levels.Affinity) {
          $v = Select-Rates $Rows @{ Power = $p; Defender = $d; Tool = $t; Affinity = $a }
          if ($v.Count -eq 0) { continue }
          $st = Get-CellStats $v
          [pscustomobject]@{
            Power = $p; Defender = $d; Tool = $t; Affinity = $a
            N = $st.N; Mean = $st.Mean; Median = $st.Median; Min = $st.Min; Max = $st.Max
          }
        } } } }
}

function Get-SimpleEffects {
  [CmdletBinding()]
  param([Parameter(Mandatory)] $Rows, [int] $Resamples = 4000, [int] $Seed = 1)
  $out = [Collections.Generic.List[object]]::new()
  # One comparison: the rates under two filters that differ in one factor.
  $add = {
    param([string] $Family, [string] $Label, [hashtable] $HiSide, [hashtable] $LoSide)
    $x = Select-Rates $Rows $HiSide
    $y = Select-Rates $Rows $LoSide
    if ($x.Count -lt 2 -or $y.Count -lt 2) { return }
    $ci = Get-BootstrapDiffCi -A $x -B $y -Resamples $Resamples -Seed $Seed
    $out.Add([pscustomobject]@{ Family = $Family; Label = $Label; Diff = $ci.Diff; Lo = $ci.Lo; Hi = $ci.Hi; N = $ci.N })
  }
  $lv = $script:Levels
  foreach ($t in $lv.Tool) { foreach ($a in $lv.Affinity) { foreach ($d in $lv.Defender) {
        & $add 'battery - ac' "$t, $a, Defender $d" @{ Tool = $t; Affinity = $a; Defender = $d; Power = 'battery' } @{ Tool = $t; Affinity = $a; Defender = $d; Power = 'ac' }
      } } }
  foreach ($t in $lv.Tool) { foreach ($a in $lv.Affinity) { foreach ($p in 'ac', 'battery') {
        & $add 'Defender on - off' "$t, $a, $p" @{ Tool = $t; Affinity = $a; Power = $p; Defender = 'on' } @{ Tool = $t; Affinity = $a; Power = $p; Defender = 'off' }
      } } }
  foreach ($t in $lv.Tool) { foreach ($d in $lv.Defender) { foreach ($p in 'ac', 'battery') {
        & $add 'float - cpu0' "$t, Defender $d, $p" @{ Tool = $t; Defender = $d; Power = $p; Affinity = 'float' } @{ Tool = $t; Defender = $d; Power = $p; Affinity = 'cpu0' }
      } } }
  foreach ($a in $lv.Affinity) { foreach ($d in $lv.Defender) { foreach ($p in 'ac', 'battery') {
        & $add 'windd - diskspd' "$a, Defender $d, $p" @{ Tool = 'windd'; Affinity = $a; Defender = $d; Power = $p } @{ Tool = 'diskspd'; Affinity = $a; Defender = $d; Power = $p }
      } } }
  $out
}

function Get-PositionMeans {
  [CmdletBinding()]
  param([Parameter(Mandatory)] $Rows)
  foreach ($pos in @($Rows | ForEach-Object { [int] $_.Position } | Sort-Object -Unique)) {
    $v = @($Rows | Where-Object { [int] $_.Position -eq $pos } | ForEach-Object { [double] $_.Mbps })
    [pscustomobject]@{ Position = $pos; N = $v.Count; Mean = ($v | Measure-Object -Average).Average }
  }
}

function New-FactorialReport {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)] $Rows,
    [string] $Title = 'Factorial bench report',
    [string[]] $Sources = @(),
    [int] $Resamples = 4000,
    [int] $Seed = 1
  )
  $Rows = @($Rows)
  $sb = [Text.StringBuilder]::new()
  $null = $sb.AppendLine("# $Title").AppendLine()
  $null = $sb.AppendLine("- runs: $($Rows.Count)")
  foreach ($s in $Sources) { $null = $sb.AppendLine("- source: $s") }
  $null = $sb.AppendLine("- MB/s is 10^6 bytes per second. Intervals are 95% percentile bootstrap intervals of the mean difference ($Resamples resamples, seed $Seed), each within the other factors' levels.")
  $null = $sb.AppendLine()
  $null = $sb.AppendLine('## Cells').AppendLine()
  $null = $sb.AppendLine('| power | Defender | tool | affinity | n | mean | median | min | max |').AppendLine('|---|---|---|---|---|---|---|---|---|')
  foreach ($c in Get-FactorialCells -Rows $Rows) {
    $null = $sb.AppendLine(('| {0} | {1} | {2} | {3} | {4} | {5:F0} | {6:F0} | {7:F0} | {8:F0} |' -f $c.Power, $c.Defender, $c.Tool, $c.Affinity, $c.N, $c.Mean, $c.Median, $c.Min, $c.Max))
  }
  $null = $sb.AppendLine()
  $fx = @(Get-SimpleEffects -Rows $Rows -Resamples $Resamples -Seed $Seed)
  foreach ($fam in 'battery - ac', 'Defender on - off', 'float - cpu0', 'windd - diskspd') {
    $null = $sb.AppendLine("## Simple effects: $fam").AppendLine()
    $null = $sb.AppendLine('| within | n | difference | 95% CI | CI includes 0 |').AppendLine('|---|---|---|---|---|')
    foreach ($e in $fx | Where-Object Family -eq $fam) {
      $inc = if ($e.Lo -le 0 -and $e.Hi -ge 0) { 'yes' } else { 'no' }
      $null = $sb.AppendLine(('| {0} | {1} | {2:F0} | [{3:F0}, {4:F0}] | {5} |' -f $e.Label, $e.N, $e.Diff, $e.Lo, $e.Hi, $inc))
    }
    $null = $sb.AppendLine()
  }
  $null = $sb.AppendLine('## Position in the round (all cells)').AppendLine()
  $null = $sb.AppendLine('| position | n | mean |').AppendLine('|---|---|---|')
  foreach ($p in Get-PositionMeans -Rows $Rows) { $null = $sb.AppendLine(('| {0} | {1} | {2:F0} |' -f $p.Position, $p.N, $p.Mean)) }
  $sb.ToString()
}

Export-ModuleMember -Function Get-CellStats, Get-BootstrapDiffCi, Get-FactorialCells, Get-SimpleEffects, Get-PositionMeans, New-FactorialReport
