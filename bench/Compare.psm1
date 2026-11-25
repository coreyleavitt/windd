# Compare.psm1 - the pure verdict logic of bench\compare.ps1 (RFC-0003
# D-protocol). No process is launched and no device is touched here, so
# tests\host\compare_selftest.ps1 feeds it canned rows unelevated.
#
# Rates are MB/s (1e6 bytes per second) throughout.
#
#   Get-CellVerdict       windd and diskspd rates of one cell, at least 5 interleaved
#                         repeats -> pass | fail | inconclusive, with both ratios
#   Get-RerunAction       final | rerun | task, inconclusive up to 3 reruns
#   Get-CopyReference     a copy's reference: per repeat, the slower of diskspd
#                         reading the source and writing the target
#   Get-GridCells         the grid's (transfer, depth) cells; -Flat stops at 1M, depth 1..4
#   Select-GridCell       the best-median cell: the grid only nominates it
#   Select-DefaultShape   the smallest depth at windd's default transfer within a tolerance (2%) of the best
#   Get-Extent            windd's count, sized to the bytes diskspd covered from offset 0
#   ConvertFrom-WinddTrace  size, depths, bytes and the loop's rate from the trace
#   ConvertFrom-DiskSpdXml  bytes and rate from diskspd -Rxml
#   Test-WinddVersion     a version string naming a commit, and not -dirty
#   Get-QuiesceWarning    what is not quiet on the host
#   Test-WriteTargetDisk  a copy cell may write only a USB disk that is not system or boot
#   Test-ScratchSpace     free space for a copy cell's scratch file plus headroom
#   Get-FigureSummary     an ungated cell: median, range and ratio to a recorded baseline
#   Test-DefaultCopyGrid  a copy cell's default-target is allowed only on a cached -Flat grid
#   Test-WinddRunShape    a timed windd run's size, depths and bytesOut against the probe and extent
#   Test-StepExpectation  a session step's result against its Expect (unknown Expect = mismatch)
#   Get-SessionVerdict    the session's SESSION: PASS / FAIL line and exit code (a noisy host is never PASS)
#   Get-DiskIdentityKey, Test-DiskIdentity   the confirmed stick's identity and its recheck
#   Get-TimedRunAction    a timed run under Seconds: grow windd's extent, or invalidate the batch
#   Get-SearchQuietPlan, Get-SearchRestorePlan, ConvertTo/From-QuiesceRecordJson   -Quiesce's restore

Set-StrictMode -Version Latest

$script:Threshold = 0.95
$script:MinRepeats = 5
$script:RerunCap = 3
$script:MinIos = 64

function Get-Median {
  param([Parameter(Mandatory, Position = 0)][double[]] $Values)
  $s = @($Values | Sort-Object)
  if ($s.Count -eq 0) { throw 'median of no values' }
  if ($s.Count % 2) { $s[($s.Count - 1) / 2] } else { ($s[$s.Count / 2 - 1] + $s[$s.Count / 2]) / 2 }
}

function Get-CellVerdict {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][double[]] $Windd,
    [Parameter(Mandatory)][double[]] $Diskspd,
    [double] $Threshold = $script:Threshold
  )
  if ($Windd.Count -ne $Diskspd.Count) { throw "windd has $($Windd.Count) repeats and diskspd $($Diskspd.Count): they are interleaved, so the counts match" }
  if ($Windd.Count -lt $script:MinRepeats) { throw "$($Windd.Count) repeats: a verdict needs at least $($script:MinRepeats)" }
  foreach ($r in $Windd + $Diskspd) { if ($r -le 0) { throw "a rate of $r is not a measurement" } }
  $wMin = ($Windd | Measure-Object -Minimum).Minimum
  $wMax = ($Windd | Measure-Object -Maximum).Maximum
  $dMin = ($Diskspd | Measure-Object -Minimum).Minimum
  $dMax = ($Diskspd | Measure-Object -Maximum).Maximum
  $minRatio = $wMin / $dMax      # windd's worst against diskspd's best
  $maxRatio = $wMax / $dMin      # windd's best against diskspd's worst
  $verdict = if ($minRatio -ge $Threshold) { 'pass' }
             elseif ($maxRatio -lt $Threshold) { 'fail' }
             else { 'inconclusive' }
  [pscustomobject]@{
    Verdict = $verdict; MinRatio = $minRatio; MaxRatio = $maxRatio
    WinddMedian = Get-Median $Windd; DiskspdMedian = Get-Median $Diskspd
    Repeats = $Windd.Count
  }
}

function Get-RerunAction {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][ValidateSet('pass', 'fail', 'inconclusive')][string] $Verdict,
    [Parameter(Mandatory)][int] $Reruns
  )
  if ($Verdict -ne 'inconclusive') { return 'final' }
  if ($Reruns -lt $script:RerunCap) { 'rerun' } else { 'task' }
}

function Get-CopyReference {
  [CmdletBinding()]
  param([Parameter(Mandatory)][double[]] $Read, [Parameter(Mandatory)][double[]] $Write)
  if ($Read.Count -ne $Write.Count) { throw "read has $($Read.Count) repeats and write $($Write.Count)" }
  for ($i = 0; $i -lt $Read.Count; $i++) { [math]::Min($Read[$i], $Write[$i]) }
}

function Get-GridCells {
  [CmdletBinding()]
  param([switch] $Flat)
  if ($Flat) { foreach ($d in 1, 2, 4) { [pscustomobject]@{ Transfer = 1MB; Depth = $d } }; return }
  foreach ($t in 64KB, 128KB, 256KB, 512KB, 1MB, 2MB, 4MB, 8MB, 16MB) {
    foreach ($d in 1, 2, 4, 8, 16) { [pscustomobject]@{ Transfer = [int]$t; Depth = $d } }
  }
}

function Select-GridCell {
  [CmdletBinding()]
  param([Parameter(Mandatory)][AllowEmptyCollection()][object[]] $Grid)
  if ($Grid.Count -eq 0) { throw 'an empty grid nominates nothing' }
  $Grid | Sort-Object { [double]$_.Mbps } -Descending | Select-Object -First 1
}

function Select-DefaultShape {
  # s20 sets the default depth only, at the transfer windd actually runs at by
  # default (Transfer: the default after plan.nim's clamp to the endpoints'
  # maximum, read from the -Default probe's trace). The smallest depth at that
  # transfer within Tolerance of the best cell of the whole grid; $null when the
  # grid has no row at that transfer.
  [CmdletBinding()]
  param([Parameter(Mandatory)][object[]] $Grid, [Parameter(Mandatory)][int64] $Transfer,
        [double] $Tolerance = 0.02)
  $best = (Select-GridCell -Grid $Grid).Mbps
  $Grid | Where-Object { [int64]$_.Transfer -eq $Transfer -and [double]$_.Mbps -ge $best * (1 - $Tolerance) } |
    Sort-Object { [int]$_.Depth } | Select-Object -First 1
}

function Get-Extent {
  # windd's count, in blocks of Size, over the bytes diskspd covered from offset 0.
  [CmdletBinding()]
  param([Parameter(Mandatory)][int64] $Bytes, [Parameter(Mandatory)][int64] $Size)
  $count = [int64][math]::Floor($Bytes / $Size)
  if ($count -lt $script:MinIos) { throw "$count I/Os of $Size bytes: a run needs at least $($script:MinIos)" }
  $count
}

function Get-TraceFields([string] $Line) {
  $f = @{}
  foreach ($m in [regex]::Matches($Line, '(?<k>\w+)=(?<v>\S+)')) { $f[$m.Groups['k'].Value] = $m.Groups['v'].Value }
  $f
}

function ConvertFrom-WinddTrace {
  [CmdletBinding()]
  param([Parameter(Mandatory)][string[]] $Lines)
  $xferLine = @($Lines | Where-Object { $_ -match '^xfer ' }) | Select-Object -Last 1
  $doneLine = @($Lines | Where-Object { $_ -match '^done ' }) | Select-Object -Last 1
  if (-not $xferLine) { throw 'the trace has no xfer line' }
  if (-not $doneLine) { throw 'the trace has no done line (windd did not finish its loop)' }
  $x = Get-TraceFields $xferLine
  $d = Get-TraceFields $doneLine
  foreach ($k in 'size', 'rdepth', 'wdepth') { if (-not $x.ContainsKey($k)) { throw "the xfer line has no $k=" } }
  foreach ($k in 'bytesIn', 'bytesOut', 'ns') { if (-not $d.ContainsKey($k)) { throw "the done line has no $k=" } }
  $ns = [int64]$d['ns']
  if ($ns -le 0) { throw "the done line's ns=$ns is not a duration" }
  $out = [int64]$d['bytesOut']
  [pscustomobject]@{
    Size = [int64]$x['size']; RDepth = [int]$x['rdepth']; WDepth = [int]$x['wdepth']
    BytesIn = [int64]$d['bytesIn']; BytesOut = $out; Ns = $ns
    Mbps = [double]$out / $ns * 1e3         # bytes per ns x 1e9 / 1e6
  }
}

function ConvertFrom-DiskSpdXml {
  [CmdletBinding()]
  param([Parameter(Mandatory)][string] $Xml)
  try { $x = [xml]$Xml } catch { throw "diskspd output is not XML: $($Xml.Substring(0, [math]::Min(200, $Xml.Length)))" }
  $secs = $x.SelectSingleNode('//TimeSpan/TestTimeSeconds')
  $nodes = $x.SelectNodes('//TimeSpan/Thread/Target/BytesCount')
  if (-not $secs -or $nodes.Count -eq 0) { throw 'diskspd XML has no TimeSpan/TestTimeSeconds or Thread/Target/BytesCount' }
  $total = 0.0
  foreach ($n in $nodes) { $total += [double]$n.InnerText }
  $s = [double]$secs.InnerText
  if ($s -le 0) { throw "diskspd reports $s seconds" }
  [pscustomobject]@{ Bytes = [int64]$total; Seconds = $s; Mbps = $total / $s / 1e6 }
}

function Test-WriteTargetDisk {
  # A copy cell writes to a device: only a USB disk that is neither the system
  # nor the boot disk (windd refuses those itself; this refuses first, so a
  # bench never reaches the write path against the wrong disk).
  [CmdletBinding()]
  param([Parameter(Mandatory)][AllowEmptyString()][string] $BusType, [bool] $IsSystem, [bool] $IsBoot)
  $reason = if ($IsSystem) { 'it is the system disk' }
            elseif ($IsBoot) { 'it is the boot disk' }
            elseif ($BusType -ne 'USB') { "its bus type is '$BusType', not USB" }
            else { '' }
  [pscustomobject]@{ Ok = (-not $reason); Reason = $reason }
}

function Test-ScratchSpace {
  # The scratch file a copy cell makes is at most one extent; keep Headroom free after it.
  [CmdletBinding()]
  param([Parameter(Mandatory)][int64] $ExtentBytes, [Parameter(Mandatory)][int64] $FreeBytes, [int64] $Headroom = 2GB)
  $need = $ExtentBytes + $Headroom
  [pscustomobject]@{
    Ok = ($FreeBytes -ge $need); NeedBytes = $need
    Reason = $(if ($FreeBytes -ge $need) { '' } else { "$ExtentBytes bytes plus $Headroom headroom needs $need free, $FreeBytes is" })
  }
}

function Get-FigureSummary {
  # An ungated cell: windd's repeats against a recorded baseline, no verdict.
  [CmdletBinding()]
  param([Parameter(Mandatory)][double[]] $Windd, [Parameter(Mandatory)][double] $Baseline)
  if ($Windd.Count -eq 0) { throw 'a figure needs at least one run' }
  if ($Baseline -le 0) { throw "a baseline of $Baseline is not a measurement" }
  foreach ($r in $Windd) { if ($r -le 0) { throw "a rate of $r is not a measurement" } }
  $m = Get-Median $Windd
  [pscustomobject]@{
    Median = $m; Min = ($Windd | Measure-Object -Minimum).Minimum; Max = ($Windd | Measure-Object -Maximum).Maximum
    Baseline = $Baseline; Ratio = $m / $Baseline; Repeats = $Windd.Count
  }
}

function Test-WinddVersion {
  # `windd --version` output (or the bare version): Ok when it names a commit
  # and is not a dirty build, so every verdict names a sha.
  [CmdletBinding()]
  param([Parameter(Mandatory)][string] $Text)
  $v = $Text.Trim() -replace '^windd\s+', ''
  $dirty = $v -match '-dirty$'
  $sha = if ($v -match '-g(?<sha>[0-9a-f]{7,40})(-dirty)?$') { $Matches['sha'] } else { $null }
  $reason = if ($dirty) { "dirty build ($v)" } elseif (-not $sha) { "no commit in '$v'" } else { '' }
  [pscustomobject]@{ Ok = (-not $reason); Version = $v; Sha = $sha; Dirty = $dirty; Reason = $reason }
}

function Get-QuiesceWarning {
  # One message per state that is not quiet; $null is unknown and warns too.
  [CmdletBinding()]
  param($SearchStatus, $DefenderRealTime, $DefenderScanning, $OnAc)
  if ($null -eq $SearchStatus) { 'Windows Search status unknown' }
  elseif ("$SearchStatus" -eq 'Running') { 'Windows Search is running (stop WSearch)' }
  if ($null -eq $DefenderRealTime) { 'Defender real-time status unknown' }
  elseif ($DefenderRealTime) { 'Defender real-time protection is on' }
  if ($null -eq $DefenderScanning) { 'Defender scan status unknown' }
  elseif ($DefenderScanning) { 'a Defender scan is running' }
  if ($null -eq $OnAc) { 'power source unknown' }
  elseif (-not $OnAc) { 'on battery power' }
}

function ConvertTo-StartupType {
  # A service's start type, from its registry values (Services\<name>\Start and
  # DelayedAutostart), as Set-Service -StartupType names it; $null when unknown.
  # session.ps1 -Quiesce restores Windows Search's start type with it: Get-Service
  # reports a delayed start as plain Automatic.
  [CmdletBinding()]
  param($Start, $DelayedAutostart)
  switch ("$Start") {
    '2' { if ("$DelayedAutostart" -eq '1') { 'AutomaticDelayedStart' } else { 'Automatic' } }
    '3' { 'Manual' }
    '4' { 'Disabled' }
    default { $null }
  }
}

function Test-DefaultCopyGrid {
  # A copy cell's default-target compares windd at defaults against the best
  # cell. On a flat device (the -Regrid -Flat grid: every cell within its own
  # spread) every cell is the best within noise, so the reference is the copy
  # reference at windd's traced default shape. That is sound only when the
  # cached grid was a -Flat grid; $Flat is the cache's flat field, $null when
  # an older cache has none (treated as not flat).
  [CmdletBinding()]
  param([Parameter(Mandatory)][string] $Cell, $Flat)
  $reason = ''
  if ($null -eq $Flat) {
    $reason = "the cached grid for $Cell predates the flat field, so it is treated as not flat; regrid it: pwsh -NoProfile -File bench\compare.ps1 -Regrid -Cell $Cell -Flat"
  } elseif ($Flat -isnot [bool] -or -not $Flat) {
    $reason = "the cached grid for $Cell is not flat: a copy's default-target on a non-flat device needs a write grid (t-fast-drive)"
  }
  [pscustomobject]@{ Ok = (-not $reason); Reason = $reason }
}

function Test-WinddRunShape {
  # A timed windd run against the probe the cell's shape was read from: the same
  # size, read depth and write depth, and the requested extent in bytesOut. A
  # run at another shape is not the run the reference was sized for.
  [CmdletBinding()]
  param([Parameter(Mandatory)] $Probe, [Parameter(Mandatory)] $Run, [Parameter(Mandatory)][int64] $ExpectedBytes)
  $bad = [Collections.Generic.List[string]]::new()
  if ([int64]$Run.Size -ne [int64]$Probe.Size) { $bad.Add("size $($Run.Size) (probe $($Probe.Size))") }
  if ([int]$Run.RDepth -ne [int]$Probe.RDepth) { $bad.Add("rdepth $($Run.RDepth) (probe $($Probe.RDepth))") }
  if ([int]$Run.WDepth -ne [int]$Probe.WDepth) { $bad.Add("wdepth $($Run.WDepth) (probe $($Probe.WDepth))") }
  if ([int64]$Run.BytesOut -ne $ExpectedBytes) { $bad.Add("bytesOut $($Run.BytesOut) (expected $ExpectedBytes)") }
  [pscustomobject]@{ Ok = ($bad.Count -eq 0); Reason = ($bad -join '; ') }
}

function Test-StepExpectation {
  # One session step's result (Get-StepResult's Result and the exit code) against
  # its Expect. An Expect this does not know is a mismatch: a new kind of step
  # cannot pass by being unclassified.
  [CmdletBinding()]
  param([Parameter(Mandatory)][string] $Expect, [Parameter(Mandatory)][string] $Result, [Parameter(Mandatory)][int] $Code)
  $ok = switch -Regex ($Expect) {
    '^pass$' { $Result -eq 'PASS' -and $Code -eq 0; break }
    '^exit 0$' { $Result -ne 'ERROR' -and $Code -eq 0; break }
    '^figure only$' { $Result -like 'FIGURE*' -and $Code -eq 0; break }
    '^recorded$' { $Result -eq 'RECORDED'; break }
    ': PASS$' { $Result -eq 'PASS' -and $Code -eq 0; break }
    default { return [pscustomobject]@{ Ok = $false; Reason = "unknown expectation '$Expect' (result $Result, exit $Code)" } }
  }
  [pscustomobject]@{ Ok = [bool]$ok; Reason = $(if ($ok) { '' } else { "expected $Expect, got $Result (exit $Code)" }) }
}

function Get-DiskIdentityKey {
  # A disk's identity, recorded when the stick is confirmed and compared before
  # every write to it: Get-Disk's UniqueId, or when that is empty the composite
  # of SerialNumber and Size. A disk with neither has no identity to confirm.
  [CmdletBinding()]
  param([AllowEmptyString()][AllowNull()][string] $UniqueId, [AllowEmptyString()][AllowNull()][string] $SerialNumber, [int64] $Size)
  if ($UniqueId -and $UniqueId.Trim()) { return "uid=$($UniqueId.Trim())" }
  if ($SerialNumber -and $SerialNumber.Trim()) { return "ser=$($SerialNumber.Trim());size=$Size" }
  throw 'the disk reports neither a UniqueId nor a SerialNumber: its identity cannot be confirmed'
}

function Test-DiskIdentity {
  # The disk now at the confirmed number against the identity confirmed.
  [CmdletBinding()]
  param([AllowEmptyString()][AllowNull()][string] $Expected, [AllowEmptyString()][AllowNull()][string] $UniqueId,
        [AllowEmptyString()][AllowNull()][string] $SerialNumber, [int64] $Size)
  if (-not $Expected) { return [pscustomobject]@{ Ok = $false; Reason = 'no expected disk identity (-ExpectDiskId) was given' } }
  try { $actual = Get-DiskIdentityKey -UniqueId $UniqueId -SerialNumber $SerialNumber -Size $Size }
  catch { return [pscustomobject]@{ Ok = $false; Reason = $_.Exception.Message } }
  if ($actual -ieq $Expected) { return [pscustomobject]@{ Ok = $true; Reason = '' } }
  [pscustomobject]@{ Ok = $false; Reason = "the disk is not the one confirmed: it is $actual, the confirmed stick was $Expected" }
}

function Get-TimedRunAction {
  # A timed run (either tool) must last at least MinSeconds. A windd run that is
  # short means the extent, sized from diskspd's calibration, is too small for a
  # faster windd: grow it (by the shortfall with 10% margin, block-aligned) and
  # restart the batch, at most MaxGrowths times. A short diskspd run, or one
  # that outlives the growth cap, is invalid: it never contributes to a verdict.
  [CmdletBinding()]
  param([Parameter(Mandatory)][ValidateSet('windd', 'diskspd')][string] $Tool, [Parameter(Mandatory)][double] $Seconds,
        [Parameter(Mandatory)][double] $MinSeconds, [Parameter(Mandatory)][int64] $Extent, [Parameter(Mandatory)][int64] $Size,
        [Parameter(Mandatory)][int] $Grown, [int] $MaxGrowths = 3)
  if ($Seconds -ge $MinSeconds) { return [pscustomobject]@{ Action = 'ok'; NewExtent = $Extent; Reason = '' } }
  $short = "$Tool run lasted $([math]::Round($Seconds, 2)) s, under the $MinSeconds s minimum"
  if ($Tool -eq 'diskspd') { return [pscustomobject]@{ Action = 'invalid'; NewExtent = $Extent; Reason = $short } }
  if ($Grown -ge $MaxGrowths) { return [pscustomobject]@{ Action = 'invalid'; NewExtent = $Extent; Reason = "$short, after growing the extent $Grown times" } }
  $factor = ($MinSeconds * 1.1) / [math]::Max($Seconds, 0.1)
  $blocks = [int64][math]::Ceiling([double]$Extent * $factor / $Size)
  [pscustomobject]@{ Action = 'grow'; NewExtent = $blocks * $Size; Reason = $short }
}

function Get-SearchQuietPlan {
  # Windows Search is disabled for a session only when its original start type is
  # known, so it can be put back; unknown, it is only stopped.
  [CmdletBinding()]
  param([AllowNull()][AllowEmptyString()][string] $OrigStart)
  if ($OrigStart) { return [pscustomobject]@{ SetDisabled = $true; Note = 'Windows Search disabled and stopped' } }
  [pscustomobject]@{ SetDisabled = $false; Note = 'Windows Search stopped; its start type is unknown, so it is not set to Disabled and is left as found' }
}

function Get-SearchRestorePlan {
  [CmdletBinding()]
  param([AllowNull()][AllowEmptyString()][string] $StartType, [Parameter(Mandatory)][bool] $WasRunning)
  $run = if ($WasRunning) { 'started' } else { 'left stopped' }
  if ($StartType) {
    return [pscustomobject]@{ SetStartType = $StartType; StartService = $WasRunning; Message = "restored Windows Search: start type $StartType, $run" }
  }
  [pscustomobject]@{ SetStartType = $null; StartService = $WasRunning
    Message = "Windows Search start type not changed (the original was unknown, so it was never disabled); service $run" }
}

$script:QuiesceRecordFields = 'SearchExists', 'SearchRunning', 'SearchStart', 'SearchDisabledByUs', 'PolicyValue', 'PolicyKeyWas', 'RtWasOn'

function ConvertTo-QuiesceRecordJson {
  # The host's original state, written before -Quiesce changes anything. It
  # carries its owner (OwnerPid, OwnerStartTicks) when the record has them: the
  # session that wrote it, so another session can tell a live owner from a dead one.
  [CmdletBinding()]
  param([Parameter(Mandatory)] $Record)
  $o = [ordered]@{}
  foreach ($f in $script:QuiesceRecordFields) { $o[$f] = $Record.$f }
  foreach ($f in 'OwnerPid', 'OwnerStartTicks') {
    if ($Record.PSObject.Properties[$f]) { $o[$f] = $Record.$f }
  }
  $o['Written'] = (Get-Date -Format s)
  $o | ConvertTo-Json
}

function ConvertFrom-QuiesceRecordJson {
  # Parses and validates the record; anything else is refused with the reason,
  # before any of it is replayed on the host.
  [CmdletBinding()]
  param([Parameter(Mandatory)][string] $Json)
  try { $r = $Json | ConvertFrom-Json -ErrorAction Stop } catch { throw "the quiesce restore record is not JSON: $($_.Exception.Message)" }
  if ($r -isnot [pscustomobject]) { throw 'the quiesce restore record is not a JSON object' }
  foreach ($f in $script:QuiesceRecordFields) {
    if (-not $r.PSObject.Properties[$f]) { throw "the quiesce restore record has no $f" }
  }
  foreach ($f in 'SearchExists', 'SearchRunning', 'SearchDisabledByUs', 'PolicyKeyWas') {
    if ($r.$f -isnot [bool]) { throw "the quiesce restore record: $f must be true or false, not '$($r.$f)'" }
  }
  # unknown at the time of writing is null
  if ($null -ne $r.RtWasOn -and $r.RtWasOn -isnot [bool]) { throw "the quiesce restore record: RtWasOn must be true, false or null, not '$($r.RtWasOn)'" }
  if ($null -ne $r.PolicyValue -and -not (($r.PolicyValue -is [int] -or $r.PolicyValue -is [long]) -and $r.PolicyValue -in 0, 1)) {
    throw "the quiesce restore record: PolicyValue must be 0, 1 or null, not '$($r.PolicyValue)'"
  }
  # the names ConvertTo-StartupType writes (null when the start type was unknown)
  if ($null -ne $r.SearchStart -and ($r.SearchStart -isnot [string] -or $r.SearchStart -cnotin 'Automatic', 'AutomaticDelayedStart', 'Manual', 'Disabled')) {
    throw "the quiesce restore record: SearchStart must be Automatic, AutomaticDelayedStart, Manual, Disabled or null, not '$($r.SearchStart)'"
  }
  $hasPid = $r.PSObject.Properties['OwnerPid']; $hasTicks = $r.PSObject.Properties['OwnerStartTicks']
  if ([bool]$hasPid -ne [bool]$hasTicks) { throw 'the quiesce restore record has one of OwnerPid and OwnerStartTicks but not both' }
  if ($hasPid) {
    if (-not (($r.OwnerPid -is [int] -or $r.OwnerPid -is [long]) -and $r.OwnerPid -gt 0 -and $r.OwnerPid -le [int]::MaxValue)) { throw "the quiesce restore record: OwnerPid must be a positive integer that fits an int, not '$($r.OwnerPid)'" }
    if (-not (($r.OwnerStartTicks -is [int] -or $r.OwnerStartTicks -is [long]) -and $r.OwnerStartTicks -gt 0)) { throw "the quiesce restore record: OwnerStartTicks must be a positive integer, not '$($r.OwnerStartTicks)'" }
  }
  $r
}

function Test-RecordOwnerAlive {
  # True when the session that wrote the record is still running: a process with
  # its pid exists and started when it did (a reused pid starts at another time).
  # $ProcessStartTicks is the start (UTC ticks) of the live process with the
  # record's pid, $null when there is none. A record without an owner (written
  # before records had one) is never owned.
  [CmdletBinding()]
  param([Parameter(Mandatory)] $Record, [AllowNull()] $ProcessStartTicks)
  if (-not $Record.PSObject.Properties['OwnerPid']) { return $false }
  if ($null -eq $ProcessStartTicks) { return $false }
  [int64]$ProcessStartTicks -eq [int64]$Record.OwnerStartTicks
}

function Remove-RecordOwner {
  # The record without its owner fields: what a session leaves behind when its
  # own restore failed, so no other window reads it as a running session's.
  [CmdletBinding()]
  param([Parameter(Mandatory)] $Record)
  $Record | Select-Object -Property * -ExcludeProperty OwnerPid, OwnerStartTicks
}

function Write-QuiesceRecord {
  # The one writer of the restore record. It serializes, refuses a record the
  # reader would refuse, writes a temp file beside the target, then swaps it in
  # atomically (File.Replace when the record exists, else a same-volume move),
  # so a kill or a failure at any point leaves the existing record untouched.
  [CmdletBinding()]
  param([Parameter(Mandatory)] [string] $Path, [Parameter(Mandatory)] $Record)
  $json = ConvertTo-QuiesceRecordJson $Record
  $null = ConvertFrom-QuiesceRecordJson $json
  $tmp = "$Path.$PID.tmp"
  $bak = "$Path.$PID.bak"   # File.Replace wants a backup name on every runtime; it is removed below
  try {
    [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
    if (Test-Path -LiteralPath $Path) { [System.IO.File]::Replace($tmp, $Path, $bak) }
    else { Move-Item -LiteralPath $tmp -Destination $Path }
  }
  finally {
    foreach ($t in $tmp, $bak) { if (Test-Path -LiteralPath $t) { Remove-Item -LiteralPath $t -Force -ErrorAction SilentlyContinue } }
  }
}

function Get-QuietCheckAction {
  # What one check of the host does to the session. Every measured step runs
  # this before it. State: the session's quiet state after the check (any
  # noise merges to noisy, under -Quiesce too: the step before it ran on a
  # noisy host). Reapply: under -Quiesce, noise gets the settings once more.
  [CmdletBinding()]
  param([Parameter(Mandatory)][ValidateSet('quiet', 'noisy', 'noisy-override')][string] $Current,
        [string[]] $Warnings = @(), [bool] $Quiesce = $false)
  [pscustomobject]@{
    State   = Merge-QuietState -Current $Current -Warnings $Warnings
    Reapply = ($Quiesce -and @($Warnings).Count -gt 0)
  }
}

function Merge-QuietState {
  # The session's quiet state after one more check of the host: a check that
  # finds the host noisy makes the session noisy, and nothing a later check
  # finds quiet takes that back (the session ran, at least in part, on a noisy
  # host). A noisy-override (run on by choice) stays what it is.
  [CmdletBinding()]
  param([Parameter(Mandatory)][ValidateSet('quiet', 'noisy', 'noisy-override')][string] $Current, [string[]] $Warnings = @())
  if (@($Warnings).Count -eq 0) { return $Current }
  if ($Current -eq 'quiet') { return 'noisy' }
  $Current
}

function Get-SessionVerdict {
  # The session's one-line verdict, and the exit code that carries it. A host
  # that was not quiet (QuietState noisy, or noisy-override when the run went on
  # by choice) can never read as a plain PASS.
  [CmdletBinding()]
  param([Parameter(Mandatory)][int] $Mismatches, [string] $Aborted = '', [Parameter(Mandatory)][string] $Version,
        [ValidateSet('quiet', 'noisy', 'noisy-override')][string] $QuietState = 'quiet')
  $parts = @()
  if ($Mismatches -gt 0) { $parts += "$Mismatches mismatch$(if ($Mismatches -ne 1) { 'es' })" }
  if ($Aborted) { $parts += "aborted ($Aborted)" }
  if ($QuietState -eq 'noisy') { $parts += 'host not quiet' }
  if ($QuietState -eq 'noisy-override') { $parts += 'ran noisy by choice' }
  if ($parts.Count -eq 0) { return [pscustomobject]@{ Ok = $true; Line = "SESSION: PASS windd $Version"; ExitCode = 0 } }
  [pscustomobject]@{ Ok = $false; Line = "SESSION: FAIL $($parts -join ', ') windd $Version"; ExitCode = 1 }
}

Export-ModuleMember -Function Test-WinddRunShape, Test-StepExpectation, Get-SessionVerdict, Get-Median, Get-CellVerdict, Get-RerunAction, Get-CopyReference,
  Get-GridCells, Select-GridCell, Select-DefaultShape, Get-Extent, ConvertFrom-WinddTrace,
  ConvertFrom-DiskSpdXml, Test-WinddVersion, Get-QuiesceWarning, Test-WriteTargetDisk,
  Test-ScratchSpace, Get-FigureSummary, Test-DefaultCopyGrid, ConvertTo-StartupType,
  Get-DiskIdentityKey, Test-DiskIdentity, Get-TimedRunAction, Get-SearchQuietPlan, Get-SearchRestorePlan,
  ConvertTo-QuiesceRecordJson, ConvertFrom-QuiesceRecordJson, Test-RecordOwnerAlive, Merge-QuietState,
  Remove-RecordOwner, Get-QuietCheckAction, Write-QuiesceRecord
