# Factorial.psm1 - the pure analysis of bench\factorial.ps1's rows. No process
# is launched, no file is read or written and no device is touched here: the
# caller passes rows (objects with Power, Defender, Tool, Affinity, Position and
# Mbps, and SubBlock and DefenderSeen where the CSV has them, as Import-Csv
# gives them) and gets objects or markdown back, so
# tests\host\factorial_selftest.ps1 feeds it canned rows unelevated.
#
# Rates are MB/s (1e6 bytes per second) throughout.
#
# The unit of resampling is the sub-block (power x Defender state x SubBlock),
# the unit the design randomises and the host drifts within, not the single run.
#
#   Get-CellStats          n, mean, median, min and max of a list of rates
#   Get-QuantileIndex      the exact 0-based percentile index into B sorted values
#   Get-BootstrapDiffCi    the difference of two means with a seeded percentile
#                          bootstrap interval over independent runs (kept for
#                          reference and for rows that carry no SubBlock)
#   Get-ClusterBootstrapDiffCi  the same over whole sub-blocks, paired or not,
#                          with a Bonferroni-adjusted interval alongside
#   Get-DefenderMismatch   rows whose seen Defender state disagrees with the set one
#   Get-FactorialCells     the stats of every power x Defender x tool x affinity cell
#   Get-SimpleEffects      the four families of simple effects, each within the
#                          other factors' levels: battery - ac, Defender on - off,
#                          float - cpu0, and windd - diskspd
#   Get-ShortCells         the cells with fewer runs than the design called for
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

# The 0-based index into Resamples sorted values for quantile Q: the lower
# quantile takes floor(Q*B), the upper ceil(Q*B)-1, so a 95% interval leaves
# exactly 2.5% of the resamples below it and above it.
function Get-QuantileIndex {
  [CmdletBinding()]
  param([Parameter(Mandatory)][double] $Q, [Parameter(Mandatory)][int] $Resamples)
  $x = [math]::Round($Q * $Resamples, 9)
  $i = if ($Q -lt 0.5) { [int][math]::Floor($x) } else { [int][math]::Ceiling($x) - 1 }
  [math]::Max(0, [math]::Min($Resamples - 1, $i))
}

# The difference mean(A) - mean(B) and the percentile interval of Resamples
# resampled differences (each sample drawn with replacement at its own size).
# The runs are treated as independent. The same Seed on the same inputs gives
# the same interval.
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
    Lo = $d[(Get-QuantileIndex -Q 0.025 -Resamples $Resamples)]
    Hi = $d[(Get-QuantileIndex -Q 0.975 -Resamples $Resamples)]
    N = "$na vs $nb"
  }
}

# The block (cluster) bootstrap of mean(A) - mean(B). A and B are lists of
# blocks, each block the rates of one sub-block. The design randomises and the
# host drifts at the sub-block, so the sub-block is the resampling unit.
# Resampled blocks are pooled (a run-weighted mean), not averaged per block.
#   -Paired       both sides have the same blocks in the same order (a factor
#                 varied within a sub-block): one block draw serves both sides,
#                 so a drift the two sides share cancels, as it does in the design.
#   -Comparisons  the number of intervals reported together; Adj* is the
#                 Bonferroni interval at level 1 - 0.05/Comparisons.
function Get-ClusterBootstrapDiffCi {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][double[][]] $A,
    [Parameter(Mandatory)][double[][]] $B,
    [switch] $Paired,
    [int] $Resamples = 4000,
    [int] $Seed = 1,
    [int] $Comparisons = 1
  )
  $na = $A.Count
  $nb = $B.Count
  if ($na -lt 2 -or $nb -lt 2) { throw 'Get-ClusterBootstrapDiffCi: each side needs at least 2 blocks' }
  if ($Paired -and $na -ne $nb) { throw 'Get-ClusterBootstrapDiffCi: paired sides need the same number of blocks' }
  $sumA = [double[]]::new($na); $cntA = [int[]]::new($na)
  for ($i = 0; $i -lt $na; $i++) { foreach ($v in $A[$i]) { $sumA[$i] += $v }; $cntA[$i] = $A[$i].Count }
  $sumB = [double[]]::new($nb); $cntB = [int[]]::new($nb)
  for ($i = 0; $i -lt $nb; $i++) { foreach ($v in $B[$i]) { $sumB[$i] += $v }; $cntB[$i] = $B[$i].Count }
  $rng = [Random]::new($Seed)
  $d = [double[]]::new($Resamples)
  for ($k = 0; $k -lt $Resamples; $k++) {
    $sa = 0.0; $ca = 0; $sb = 0.0; $cb = 0
    for ($i = 0; $i -lt $na; $i++) {
      $j = $rng.Next($na); $sa += $sumA[$j]; $ca += $cntA[$j]
      if ($Paired) { $sb += $sumB[$j]; $cb += $cntB[$j] }
    }
    if (-not $Paired) { for ($i = 0; $i -lt $nb; $i++) { $j = $rng.Next($nb); $sb += $sumB[$j]; $cb += $cntB[$j] } }
    $d[$k] = $sa / $ca - $sb / $cb
  }
  [Array]::Sort($d)
  $ta = 0.0; $ca = 0; for ($i = 0; $i -lt $na; $i++) { $ta += $sumA[$i]; $ca += $cntA[$i] }
  $tb = 0.0; $cb = 0; for ($i = 0; $i -lt $nb; $i++) { $tb += $sumB[$i]; $cb += $cntB[$i] }
  $half = 0.05 / $Comparisons / 2
  [pscustomobject]@{
    Diff = $ta / $ca - $tb / $cb
    Lo = $d[(Get-QuantileIndex -Q 0.025 -Resamples $Resamples)]
    Hi = $d[(Get-QuantileIndex -Q 0.975 -Resamples $Resamples)]
    AdjLo = $d[(Get-QuantileIndex -Q $half -Resamples $Resamples)]
    AdjHi = $d[(Get-QuantileIndex -Q (1 - $half) -Resamples $Resamples)]
    N = "$na vs $nb blocks"
  }
}

# A row where the Defender state the script set and the state it read back
# disagree was not measured in the state its Defender column says (Windows can
# revert the preference). A blank or absent DefenderSeen (Get-Rt failed, or an
# older CSV) is unverified, not a disagreement.
function Get-DefenderSeenValue {
  # The DefenderSeen column of a run's row: what Get-Rt read back, or blank
  # (unverified, which Test-DefenderMismatch never counts) in a -DryRun, where
  # Defender is never toggled and so what it reads says nothing of the state set.
  [CmdletBinding()]
  param([switch] $DryRun, [AllowNull()] $Read)
  if ($DryRun) { return '' }
  $Read
}

function Test-DefenderMismatch($r) {
  $p = $r.PSObject.Properties['DefenderSeen']
  if (-not $p) { return $false }
  $seen = "$($p.Value)"
  if ($seen -eq '') { return $false }
  ($seen -eq 'True') -ne ("$($r.Defender)" -eq 'on')
}

function Get-DefenderMismatch {
  [CmdletBinding()]
  param([Parameter(Mandatory)] $Rows)
  @(@($Rows) | Where-Object { Test-DefenderMismatch $_ })
}

# Rows matching the filter, mismatched-Defender rows left out.
function Select-Rows($Rows, [hashtable] $Filter) {
  @(@($Rows) | Where-Object {
      $r = $_
      -not (Test-DefenderMismatch $r) -and -not ($Filter.Keys | Where-Object { "$($r.$_)" -ne $Filter[$_] })
    })
}

function Select-Rates($Rows, [hashtable] $Filter) {
  @(Select-Rows $Rows $Filter | ForEach-Object { [double] $_.Mbps })
}

# Rows grouped into sub-blocks, keyed Power|Defender|SubBlock. Rows without a
# SubBlock (canned rows) are each their own block: independent runs.
function Group-Blocks($Rows) {
  $g = [Collections.Specialized.OrderedDictionary]::new()
  $i = 0
  foreach ($r in @($Rows)) {
    $i++
    $sbp = $r.PSObject.Properties['SubBlock']
    $key = if ($sbp -and "$($sbp.Value)" -ne '') { "$($r.Power)|$($r.Defender)|$($sbp.Value)" } else { "row$i" }
    if (-not $g.Contains($key)) { $g[$key] = [Collections.Generic.List[double]]::new() }
    $g[$key].Add([double] $r.Mbps)
  }
  $g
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

# The four families of simple effects (up to 32 intervals). Defender and power
# change between sub-blocks, so those two families resample each side's
# sub-blocks independently; tool and affinity change within a sub-block, so
# those two resample the shared sub-blocks jointly (paired) when both sides
# have the same ones. Each result carries the 95% interval and the Bonferroni
# interval over all the intervals returned.
function Get-SimpleEffects {
  [CmdletBinding()]
  param([Parameter(Mandatory)] $Rows, [int] $Resamples = 4000, [int] $Seed = 1)
  $pending = [Collections.Generic.List[object]]::new()
  $add = {
    param([string] $Family, [string] $Label, [hashtable] $HiSide, [hashtable] $LoSide, [bool] $Within)
    $xr = @(Select-Rows $Rows $HiSide)
    $yr = @(Select-Rows $Rows $LoSide)
    if ($xr.Count -lt 2 -or $yr.Count -lt 2) { return }
    $gx = Group-Blocks $xr
    $gy = Group-Blocks $yr
    if ($gx.Count -lt 2 -or $gy.Count -lt 2) { return }
    $kx = @($gx.Keys); $ky = @($gy.Keys)
    $paired = $false
    if ($Within -and $kx.Count -eq $ky.Count -and -not @($kx | Where-Object { -not $gy.Contains($_) })) {
      $paired = $true; $ky = $kx
    }
    $pending.Add([pscustomobject]@{
        Family = $Family; Label = $Label; Paired = $paired; Runs = "$($xr.Count) vs $($yr.Count)"
        A = [double[][]]@($kx | ForEach-Object { , [double[]]$gx[$_].ToArray() })
        B = [double[][]]@($ky | ForEach-Object { , [double[]]$gy[$_].ToArray() })
      })
  }
  $lv = $script:Levels
  foreach ($t in $lv.Tool) { foreach ($a in $lv.Affinity) { foreach ($d in $lv.Defender) {
        & $add 'battery - ac' "$t, $a, Defender $d" @{ Tool = $t; Affinity = $a; Defender = $d; Power = 'battery' } @{ Tool = $t; Affinity = $a; Defender = $d; Power = 'ac' } $false
      } } }
  foreach ($t in $lv.Tool) { foreach ($a in $lv.Affinity) { foreach ($p in 'ac', 'battery') {
        & $add 'Defender on - off' "$t, $a, $p" @{ Tool = $t; Affinity = $a; Power = $p; Defender = 'on' } @{ Tool = $t; Affinity = $a; Power = $p; Defender = 'off' } $false
      } } }
  foreach ($t in $lv.Tool) { foreach ($d in $lv.Defender) { foreach ($p in 'ac', 'battery') {
        & $add 'float - cpu0' "$t, Defender $d, $p" @{ Tool = $t; Defender = $d; Power = $p; Affinity = 'float' } @{ Tool = $t; Defender = $d; Power = $p; Affinity = 'cpu0' } $true
      } } }
  foreach ($a in $lv.Affinity) { foreach ($d in $lv.Defender) { foreach ($p in 'ac', 'battery') {
        & $add 'windd - diskspd' "$a, Defender $d, $p" @{ Tool = 'windd'; Affinity = $a; Defender = $d; Power = $p } @{ Tool = 'diskspd'; Affinity = $a; Defender = $d; Power = $p } $true
      } } }
  foreach ($c in $pending) {
    $ci = Get-ClusterBootstrapDiffCi -A $c.A -B $c.B -Paired:$c.Paired -Resamples $Resamples -Seed $Seed -Comparisons $pending.Count
    [pscustomobject]@{
      Family = $c.Family; Label = $c.Label; Diff = $ci.Diff; Lo = $ci.Lo; Hi = $ci.Hi
      AdjLo = $ci.AdjLo; AdjHi = $ci.AdjHi; N = $c.Runs; Blocks = ($ci.N -replace ' blocks$', ''); Paired = $c.Paired
    }
  }
}

# The cells of the listed power blocks with fewer than 2 x Rounds usable runs
# (a cell with none counts), as "cell: have of want" strings.
function Get-ShortCells {
  [CmdletBinding()]
  param([Parameter(Mandatory)] $Rows, [Parameter(Mandatory)][int] $Rounds, [string[]] $Powers = $script:Levels.Power)
  $want = 2 * $Rounds
  foreach ($p in $Powers) { foreach ($d in $script:Levels.Defender) {
      foreach ($t in $script:Levels.Tool) { foreach ($a in $script:Levels.Affinity) {
          $n = @(Select-Rows $Rows @{ Power = $p; Defender = $d; Tool = $t; Affinity = $a }).Count
          if ($n -lt $want) { "$p, Defender $d, $t, ${a}: $n of $want" }
        } } } }
}

function Get-PositionMeans {
  [CmdletBinding()]
  param([Parameter(Mandatory)] $Rows)
  $Rows = @(@($Rows) | Where-Object { -not (Test-DefenderMismatch $_) })
  foreach ($pos in @($Rows | ForEach-Object { [int] $_.Position } | Sort-Object -Unique)) {
    $v = @($Rows | Where-Object { [int] $_.Position -eq $pos } | ForEach-Object { [double] $_.Mbps })
    [pscustomobject]@{ Position = $pos; N = $v.Count; Mean = ($v | Measure-Object -Average).Average }
  }
}

# -Incomplete: the error that ended the run early. The report then opens with
# an INCOMPLETE notice naming it and, when -ExpectedRounds is given, the cells
# that are short of 2 x ExpectedRounds runs (in -ExpectedPowers).
function New-FactorialReport {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)] $Rows,
    [string] $Title = 'Factorial bench report',
    [string[]] $Sources = @(),
    [int] $Resamples = 4000,
    [int] $Seed = 1,
    [string] $Incomplete = '',
    [int] $ExpectedRounds = 0,
    [string[]] $ExpectedPowers = @()
  )
  $Rows = @($Rows)
  $mis = @(Get-DefenderMismatch -Rows $Rows)
  $sb = [Text.StringBuilder]::new()
  $null = $sb.AppendLine("# $Title").AppendLine()
  if ($Incomplete) {
    $null = $sb.AppendLine("INCOMPLETE: the run ended early ($Incomplete). The design is unbalanced; do not read these cells as a full factorial.").AppendLine()
    if ($ExpectedRounds -gt 0) {
      $short = @(Get-ShortCells -Rows $Rows -Rounds $ExpectedRounds -Powers $ExpectedPowers)
      if ($short.Count) {
        $null = $sb.AppendLine("Cells short of $(2 * $ExpectedRounds) runs:")
        foreach ($s in $short) { $null = $sb.AppendLine("- $s") }
        $null = $sb.AppendLine()
      }
    }
  }
  $null = $sb.AppendLine("- runs: $($Rows.Count)")
  $null = $sb.AppendLine("- excluded: $($mis.Count) runs where the Defender state read back disagreed with the one set (left out of every cell and interval below)")
  foreach ($s in $Sources) { $null = $sb.AppendLine("- source: $s") }
  $null = $sb.AppendLine("- MB/s is 10^6 bytes per second. Intervals are 95% percentile block-bootstrap intervals of the mean difference ($Resamples resamples, seed $Seed), each within the other factors' levels. The resampling unit is the sub-block (power x Defender state x sub-block), the unit the design randomises; Defender and power effects resample each side's sub-blocks independently, tool and affinity effects resample the shared sub-blocks jointly. With 2 sub-blocks per Defender state an interval can take only a few distinct values and is a coarse statement of the block-to-block spread, not a precise one: with 2 blocks per side it is close to the range of the block-mean combinations, so the adjusted interval cannot be wider than the 95% one.")
  $fx = @(Get-SimpleEffects -Rows $Rows -Resamples $Resamples -Seed $Seed)
  $level = [math]::Round(100 * (1 - 0.05 / [math]::Max(1, $fx.Count)), 2)
  $null = $sb.AppendLine("- multiplicity: $($fx.Count) intervals are reported and the 95% intervals are unadjusted, so about $([math]::Round(0.05 * $fx.Count, 1)) would exclude 0 by chance alone if no effect existed. The adjusted column is the Bonferroni interval at $level% across all $($fx.Count).")
  $null = $sb.AppendLine()
  $null = $sb.AppendLine('## Cells').AppendLine()
  $null = $sb.AppendLine('| power | Defender | tool | affinity | n | mean | median | min | max |').AppendLine('|---|---|---|---|---|---|---|---|---|')
  foreach ($c in Get-FactorialCells -Rows $Rows) {
    $null = $sb.AppendLine(('| {0} | {1} | {2} | {3} | {4} | {5:F0} | {6:F0} | {7:F0} | {8:F0} |' -f $c.Power, $c.Defender, $c.Tool, $c.Affinity, $c.N, $c.Mean, $c.Median, $c.Min, $c.Max))
  }
  $null = $sb.AppendLine()
  foreach ($fam in 'battery - ac', 'Defender on - off', 'float - cpu0', 'windd - diskspd') {
    $null = $sb.AppendLine("## Simple effects: $fam").AppendLine()
    $null = $sb.AppendLine('| within | n | blocks | difference | 95% CI | adjusted CI | CI includes 0 | adjusted includes 0 |').AppendLine('|---|---|---|---|---|---|---|---|')
    foreach ($e in $fx | Where-Object Family -eq $fam) {
      $inc = if ($e.Lo -le 0 -and $e.Hi -ge 0) { 'yes' } else { 'no' }
      $ainc = if ($e.AdjLo -le 0 -and $e.AdjHi -ge 0) { 'yes' } else { 'no' }
      $null = $sb.AppendLine(('| {0} | {1} | {2} | {3:F0} | [{4:F0}, {5:F0}] | [{6:F0}, {7:F0}] | {8} | {9} |' -f $e.Label, $e.N, $e.Blocks, $e.Diff, $e.Lo, $e.Hi, $e.AdjLo, $e.AdjHi, $inc, $ainc))
    }
    $null = $sb.AppendLine()
  }
  $null = $sb.AppendLine('## Position in the round (all cells)').AppendLine()
  $null = $sb.AppendLine('| position | n | mean |').AppendLine('|---|---|---|')
  foreach ($p in Get-PositionMeans -Rows $Rows) { $null = $sb.AppendLine(('| {0} | {1} | {2:F0} |' -f $p.Position, $p.N, $p.Mean)) }
  $sb.ToString()
}

Export-ModuleMember -Function Get-DefenderSeenValue, Get-CellStats, Get-QuantileIndex, Get-BootstrapDiffCi, Get-ClusterBootstrapDiffCi, Get-DefenderMismatch, Get-FactorialCells, Get-SimpleEffects, Get-ShortCells, Get-PositionMeans, New-FactorialReport
