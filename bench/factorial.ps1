# factorial.ps1 - the full-factorial throughput bench: does windd keep pace with
# diskspd across the host states that moved earlier cells? Four two-level
# factors on disk:0 to null at 512 KiB x depth 8 (the s20 cell):
#
#   power     battery, AC
#   Defender  real-time protection on, off
#   affinity  pinned to CPU 0, floating
#   tool      windd, diskspd
#
#   pwsh -NoProfile -File bench\factorial.ps1                 (from an ELEVATED shell)
#   pwsh -NoProfile -File bench\factorial.ps1 -PowerBlocks battery -Rounds 4
#   pwsh -NoProfile -File bench\factorial.ps1 -DryRun         (unelevated flow check)
#   pwsh -NoProfile -File bench\factorial.ps1 -Analyze run1.csv,rerun.csv
#   pwsh -NoProfile -File bench\factorial.ps1 -AcFrom run1.csv -BatteryFrom rerun.csv
#
# Design:
#  - power is the outer block, because the charger has to be moved by hand: the
#    script waits for the change and verifies it before each block;
#  - Defender is toggled within each power block in ABBA order (on, off, off,
#    on), so a drift across the block lands equally on both states;
#  - within a sub-block, each round runs the four tool x affinity cells in a
#    fresh random order. The order comes from a seeded System.Random and the
#    seed is recorded in the log, so a run's order can be replayed;
#  - -Rounds rounds per sub-block, two sub-blocks per Defender state, so
#    2 x Rounds runs per cell (8 at the default of 4);
#  - every run is a row of factorial.csv: its power, Defender state (set and
#    seen), sub-block, round, position in the round, tool, affinity, rate, battery
#    percent, MsMpEng CPU seconds and start time.
#
# Why it exists. diskspd pins its thread to CPU 0 unless told otherwise, and
# windd floats, so compare.ps1's cells compare a pinned reader to a floating
# one. Here both tools run both ways (windd's pin is a process affinity mask of
# 1 set right after start, diskspd's is -a0; floating is no affinity, diskspd
# -n), and Defender and power are varied on purpose. The figure is MB/s (10^6
# bytes per second): windd's trace "done" clock, which is what compare.ps1 gates
# on, and diskspd's own bytes over seconds.
#
# Modern Standby. The first battery block of 2026-11-22 entered Modern Standby
# when the display timed out and one copy stalled for about 30 minutes. The run
# now holds a system and display power request (SetThreadExecutionState) for
# its whole length and counts Kernel-Power standby events (506, 507) at the
# end; a nonzero count means the run's battery rows are suspect.
#
# Host changes and their restore. Windows Search is stopped for the run and
# started again at the end if it was running before; Defender real-time is toggled by Set-MpPreference
# and is turned back on in the finally, whatever the ending. Defender may keep
# reporting real-time off for some minutes after that (see docs\perf\README.md).
#
# -Analyze takes one or more CSVs written by this script (a comma list is
# accepted, as -File passes it as one string) and writes report.md from them
# with bench\Factorial.psm1; -AcFrom and -BatteryFrom take the AC rows from one
# CSV and the battery rows from another, for a run whose battery block was
# redone. Neither runs a copy, so neither needs elevation or a clean tree.
#
# Output: bench\results\factorial-<stamp>[-<Tag>]\ holds factorial.csv,
# factorial.log and report.md.
#
# PowerShell variable names are case-insensitive: never name a variable the same
# as a parameter in another case ($blocks against $Blocks bit an earlier draft).
[CmdletBinding()]
param(
  [int] $Rounds = 4,          # rounds per Defender sub-block; ABBA gives 2 sub-blocks per state, so 2*Rounds reps per cell
  [ValidateSet('battery-first', 'ac-first')] [string] $PowerOrder = 'battery-first',
  [int] $MinBatteryPct = 30,  # stop the battery block below this (battery saver engages at 20% by default)
  [ValidateSet('both', 'battery', 'ac')] [string] $PowerBlocks = 'both',  # which power blocks to run
  [string] $Tag = '',         # a suffix for the output directory
  [switch] $DryRun,           # unelevated flow check: a small file, no Defender toggle (DefenderSeen recorded blank, unverified), no power wait, no build check
  [string[]] $Analyze,        # analysis only: the CSV(s) to report on
  [string] $AcFrom,           # analysis only: take the AC rows from this CSV ...
  [string] $BatteryFrom       # ... and the battery rows from this one
)
$ErrorActionPreference = 'Stop'

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$windd = Join-Path $repo 'bin\windd.exe'
$diskspd = Join-Path $repo 'bench\tools\diskspd\amd64\diskspd.exe'
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$dirName = "factorial-$stamp"
if ($Tag) { $dirName += "-$Tag" } elseif ($DryRun) { $dirName += '-dry' }
$outDir = Join-Path $repo "bench\results\$dirName"
$csv = Join-Path $outDir 'factorial.csv'
$log = Join-Path $outDir 'factorial.log'
$reportPath = Join-Path $outDir 'report.md'

Import-Module (Join-Path $PSScriptRoot 'Factorial.psm1') -Force

function Stop-Factorial([string] $msg) {
  [Console]::Error.WriteLine("factorial: $msg")
  exit 1
}

function Write-Report([object[]] $rows, [string[]] $sources) {
  New-FactorialReport -Rows $rows -Title "Factorial bench report $stamp" -Sources $sources |
    Set-Content -LiteralPath $reportPath -Encoding utf8
  Write-Host "report: $reportPath"
}

# ---- analysis only ----
if ($Analyze -or $AcFrom -or $BatteryFrom) {
  if ([bool]$AcFrom -ne [bool]$BatteryFrom) { Stop-Factorial '-AcFrom and -BatteryFrom go together' }
  if ($AcFrom -and $Analyze) { Stop-Factorial '-Analyze and -AcFrom/-BatteryFrom are alternatives' }
  $rows = @()
  $sources = @()
  if ($Analyze) {
    foreach ($f in @($Analyze | ForEach-Object { $_ -split ',' } | Where-Object { $_ })) {
      if (-not (Test-Path -LiteralPath $f)) { Stop-Factorial "no such file: $f" }
      $rows += @(Import-Csv -LiteralPath $f)
      $sources += (Resolve-Path -LiteralPath $f).Path
    }
  } else {
    foreach ($pair in @(@('ac', $AcFrom), @('battery', $BatteryFrom))) {
      if (-not (Test-Path -LiteralPath $pair[1])) { Stop-Factorial "no such file: $($pair[1])" }
      $rows += @(Import-Csv -LiteralPath $pair[1] | Where-Object { $_.Power -eq $pair[0] })
      $sources += "$($pair[0]) rows from $((Resolve-Path -LiteralPath $pair[1]).Path)"
    }
  }
  if ($rows.Count -eq 0) { Stop-Factorial 'no rows to analyze' }
  New-Item -ItemType Directory -Force $outDir | Out-Null
  Write-Report $rows $sources
  exit 0
}

# ---- preflight ----
if (-not $DryRun) {
  $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
  if (-not $admin) { Stop-Factorial 'this bench reads \\.\PhysicalDrive0 and must run from an ELEVATED shell' }
  $dirty = (& git -C $repo status --porcelain 2>&1 | Out-String).Trim()
  if ($LASTEXITCODE -ne 0) { Stop-Factorial "cannot read the git status of ${repo}: $dirty" }
  if ($dirty) { Stop-Factorial "the working tree is not clean; commit or stash first, so the run names one sha:`n$dirty" }
  Import-Module (Join-Path $repo 'tests\host\WinddBuild.psm1') -Force
  try { $null = Assert-WinddBuild -Exe $windd -Repo $repo } catch { Stop-Factorial $_.Exception.Message }
}
if (-not (Test-Path -LiteralPath $windd)) { Stop-Factorial "$windd not found; build it with dev.ps1 build" }
if (-not (Test-Path -LiteralPath $diskspd)) { Stop-Factorial "$diskspd not found" }
New-Item -ItemType Directory -Force $outDir | Out-Null

# Keep the system and the display awake for the whole run: the first battery block
# entered Modern Standby when the display timed out, and one copy stalled ~30 min.
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class Awake {
  [DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint f);
  public const uint Continuous = 0x80000000, System = 0x1, Display = 0x2;
}
'@

$bs = 524288
if ($DryRun) {
  $src = Join-Path $env:TEMP 'factorial-dry.bin'
  if (-not (Test-Path $src)) { $f = [IO.File]::Create($src); $f.SetLength(64MB); $f.Dispose() }
  $copyBlocks = 128; $dsTarget = $src; $dsSecs = 1; $Rounds = 1
} else {
  $src = '\\.\PhysicalDrive0'; $copyBlocks = 104556; $dsTarget = '#0'; $dsSecs = 11
}
$seed = [int](Get-Date -UFormat %s) % 1000000
$rng = [Random]::new($seed)

function Write-Log([string] $m) { $m | Tee-Object -Append -FilePath $log }
function Get-Power {
  $b = @(Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue)
  if (-not $b) { return [pscustomobject]@{ OnBattery = $false; Pct = 100 } }
  [pscustomobject]@{ OnBattery = ($b[0].BatteryStatus -eq 1); Pct = [int]$b[0].EstimatedChargeRemaining }
}
function Get-MpCpu { (Get-Process MsMpEng -ErrorAction SilentlyContinue | Measure-Object -Property CPU -Sum).Sum }
function Get-Rt { try { [bool](Get-MpComputerStatus).RealTimeProtectionEnabled } catch { $null } }
function Set-Rt([bool] $on) {
  if ($DryRun) { return }
  Set-MpPreference -DisableRealtimeMonitoring (-not $on)
  for ($i = 0; $i -lt 30; $i++) { if ((Get-Rt) -eq $on) { return }; Start-Sleep -Milliseconds 500 }
  throw "Defender real-time did not become $on"
}
function Wait-Power([bool] $battery) {
  if ($DryRun) { return }
  while ((Get-Power).OnBattery -ne $battery) {
    $want = if ($battery) { 'UNPLUG the charger' } else { 'PLUG IN the charger' }
    Read-Host "Next block runs on $(if ($battery) { 'battery' } else { 'AC' }): $want and press Enter" | Out-Null
  }
  if ($battery -and (Get-Power).Pct -lt $MinBatteryPct) { throw "battery at $((Get-Power).Pct)%, below $MinBatteryPct%: charge first" }
}
function Invoke-Windd([bool] $pin) {
  $trace = Join-Path $env:TEMP 'factorial-trace.txt'; Remove-Item $trace -ErrorAction SilentlyContinue
  $psi = [Diagnostics.ProcessStartInfo]::new($windd)
  foreach ($x in @("if=$src", 'of=nul', "bs=$bs", "count=$copyBlocks", 'status=none', "--transfer-size=$bs", '--queue-depth=8')) { $psi.ArgumentList.Add($x) }
  $psi.UseShellExecute = $false; $psi.RedirectStandardError = $true; $psi.Environment['WINDD_TRACE'] = $trace
  $p = [Diagnostics.Process]::Start($psi)
  if ($pin) { $p.ProcessorAffinity = [IntPtr]1 }
  $err = $p.StandardError.ReadToEnd(); $p.WaitForExit()
  if ($p.ExitCode -ne 0) { throw "windd exit $($p.ExitCode): $err" }
  $d = Get-Content $trace | Where-Object { $_ -match '^done ' } | Select-Object -Last 1
  $ns = [int64]([regex]::Match($d, ' ns=(\d+)').Groups[1].Value)
  if ($ns -le 0) { throw "no done ns in the trace: $d" }
  [double]$bs * $copyBlocks / $ns * 1e3
}
function Invoke-DiskSpd([bool] $pin) {
  $aff = if ($pin) { '-a0' } else { '-n' }
  $x = [xml](& $diskspd "-b$bs" -o8 -t1 -s -Su -w0 "-d$dsSecs" -W0 -C0 $aff -Rxml $dsTarget | Out-String)
  $secs = [double]$x.SelectSingleNode('//TimeSpan/TestTimeSeconds').InnerText
  $tot = 0.0; foreach ($n in $x.SelectNodes('//TimeSpan/Thread/Target/BytesCount')) { $tot += [double]$n.InnerText }
  $tot / $secs / 1e6
}
$cells = @(
  @{ Tool = 'windd';   Pin = $true }, @{ Tool = 'windd';   Pin = $false },
  @{ Tool = 'diskspd'; Pin = $true }, @{ Tool = 'diskspd'; Pin = $false })
$script:runNo = 0
function Invoke-SubBlock([string] $power, [bool] $defOn, [int] $sub) {
  Set-Rt $defOn
  Write-Log "-- $power, Defender $(if ($defOn) { 'ON' } else { 'OFF' }), sub-block $sub  $(Get-Date -Format s)"
  for ($r = 1; $r -le $Rounds; $r++) {
    $order = $cells | Sort-Object { $rng.Next() }
    $pos = 0
    foreach ($c in $order) {
      $pos++; $script:runNo++
      $pw = Get-Power
      if (-not $DryRun -and ($pw.OnBattery -ne ($power -eq 'battery'))) { throw "power changed mid-block (expected $power)" }
      # battery saver engages at 20% and would be a fifth factor; stop short of it
      if (-not $DryRun -and $power -eq 'battery' -and $pw.Pct -lt 22) { throw "battery at $($pw.Pct)%, too close to battery saver's 20%" }
      $mp0 = Get-MpCpu; $t0 = Get-Date
      $mbps = if ($c.Tool -eq 'windd') { Invoke-Windd $c.Pin } else { Invoke-DiskSpd $c.Pin }
      $mp = [math]::Round((Get-MpCpu) - $mp0, 2)
      $row = [pscustomobject]@{
        Run = $script:runNo; Power = $power; Defender = $(if ($defOn) { 'on' } else { 'off' }); DefenderSeen = (Get-DefenderSeenValue -DryRun:$DryRun -Read (Get-Rt))
        SubBlock = $sub; Round = $r; Position = $pos; Tool = $c.Tool; Affinity = $(if ($c.Pin) { 'cpu0' } else { 'float' })
        Mbps = [math]::Round($mbps, 1); BatteryPct = $pw.Pct; MsMpEngCpu = $mp; Start = $t0.ToString('s') }
      $row | Export-Csv -Append -NoTypeInformation -LiteralPath $csv
      Write-Log ('{0,3} {1,-7} def-{2,-3} r{3} p{4} {5,-7} {6,-5} {7,7:N0} MB/s  batt {8}%  mp {9}' -f $row.Run, $power, $row.Defender, $r, $pos, $c.Tool, $row.Affinity, $mbps, $pw.Pct, $mp)
    }
  }
}

Write-Log "factorial $(Get-Date -Format s)  $((& $windd --version) -join ' ')  seed $seed  rounds $Rounds  order $PowerOrder  dry $([bool]$DryRun)"
Write-Log "scheme: $(powercfg /getactivescheme)"
$runError = ''
$wsearchWasRunning = $false
if (-not $DryRun) {
  $wsearchWasRunning = (Get-Service WSearch -ErrorAction SilentlyContinue).Status -eq 'Running'
  Stop-Service WSearch -ErrorAction SilentlyContinue
}
$powers = if ($PowerOrder -eq 'battery-first') { @('battery', 'ac') } else { @('ac', 'battery') }
if ($PowerBlocks -ne 'both') { $powers = @($PowerBlocks) }
$startTime = Get-Date
if ([Awake]::SetThreadExecutionState([Awake]::Continuous -bor [Awake]::System -bor [Awake]::Display) -eq 0) { throw 'SetThreadExecutionState failed' }
Write-Log "keep-awake held (system + display); blocks: $($powers -join ', ')"
try {
  foreach ($power in $powers) {
    Wait-Power ($power -eq 'battery')
    Write-Log "== $power block  $(Get-Date -Format s)  battery $((Get-Power).Pct)%"
    $sub = 0
    foreach ($defOn in @($true, $false, $false, $true)) { $sub++; Invoke-SubBlock $power $defOn $sub }
  }
} catch {
  $runError = "$_"
  Write-Log "error: $runError"
} finally {
  try { Set-Rt $true; Write-Log 'Defender real-time is back ON.' } catch { Write-Log "could not turn Defender back on: $_" }
  if ($wsearchWasRunning) { Start-Service WSearch -ErrorAction SilentlyContinue }
  [void][Awake]::SetThreadExecutionState([Awake]::Continuous)
  $ev = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 506, 507; StartTime = $startTime } -ErrorAction SilentlyContinue)
  Write-Log "standby events during the run: $($ev.Count)$(if ($ev) { ' (' + (($ev | Sort-Object TimeCreated | ForEach-Object { "$($_.Id)@$($_.TimeCreated.ToString('T'))" }) -join ', ') + ') - the battery rows are suspect' })"
  Write-Log "DONE  csv: $csv"
}
$exitCode = 0
if ($runError) { $exitCode = 1 }
if (Test-Path -LiteralPath $csv) {
  try {
    $allRows = @(Import-Csv -LiteralPath $csv)
    # a run that ended early, or that left a cell short, is marked at the top of its report
    $short = @(Get-ShortCells -Rows $allRows -Rounds $Rounds -Powers $powers)
    $why = $runError
    if (-not $why -and $short.Count) { $why = "$($short.Count) cells are short of the design's runs" }
    if ($why) { $exitCode = 1 }
    New-FactorialReport -Rows $allRows -Title "Factorial bench report $stamp" -Sources @($csv) `
      -Incomplete $why -ExpectedRounds $Rounds -ExpectedPowers $powers | Set-Content -LiteralPath $reportPath -Encoding utf8
    Write-Host "report: $reportPath"
  } catch { Write-Log "report failed: $_"; $exitCode = 1 }
} elseif ($runError) {
  Write-Log 'no rows were written'
}
if ($exitCode -ne 0) { [Console]::Error.WriteLine("factorial: the run is INCOMPLETE ($runError); see $log"); exit $exitCode }
