# HostRun.psm1 - the helpers the elevated device scripts share: running windd
# with a trace, reading the trace, reading the disk behind the driver's back,
# the fixture waits, the role derivation and the prompt token. They were copied
# into each script and drifted; this is the one copy.
#
#   Initialize-HostRun [-Exe e] [-Tmp d] [-Results d] [-Prefix p] [-AssertVhdDisk sb]
#       Sets the module's state: the windd.exe Invoke-Windd runs, the directory
#       trace files are made in, the directory kept traces are copied to, the
#       script name that prefixes a kept trace, and the scriptblock
#       Set-FixtureWritable calls as `& sb Path Number SizeBytes` (the caller's
#       Assert-VhdDisk lives in the caller's scope, which a module cannot see).
#       Resets the trace sequence number. Every parameter is optional.
#   New-TracePath label [dir]      sets WINDD_TRACE; returns @{Path; Seq; Label}
#   Complete-Run t code out err    clears WINDD_TRACE, keeps the trace, returns
#                                  @{Code; Output; StdErr; Trace}
#   Invoke-Windd label args [-Exe e] [-Cwd d] [-TraceDir d]
#       The exe, stdout and stderr merged, stdin the empty pipe.
#   Format-ProcessArg a            one argument quoted for Start-Process
#   Get-Field line key             the value of `key=value` in a trace line
#   Get-TraceLine run prefix       the run's trace lines with the prefix (an array)
#   Get-Hash bytes                 SHA-256, hex
#   Read-PhysicalDisk n length     the first bytes of \\.\PhysicalDriveN
#   Set-FixtureWritable p n size   fixture disk online and writable, identity checked
#   Wait-FixtureVolume n           the mounted volume of disk n
#   Get-DumpDisk / Get-HostedRoles n   the roles a disk hosts, in guard.nim's order
#   Write-PreconditionMiss name reason
#                                  on CI prints `PRECONDITION name: reason` and
#                                  returns $true (a failure); else prints a skip
#                                  and returns $false
#   Get-PromptToken text           `Type <token> to write disk N:` or `... volume V
#                                  on disk N:`; $null when absent
#
# HostRun_selftest.ps1 pins the pure ones.

Set-StrictMode -Version Latest

$script:Exe = ''
$script:Tmp = ''
$script:Results = ''
$script:Prefix = 'host'
$script:Seq = 0
$script:AssertVhdDisk = $null

function Initialize-HostRun {
  [CmdletBinding()]
  param([string] $Exe = '', [string] $Tmp = '', [string] $Results = '', [string] $Prefix = 'host', [scriptblock] $AssertVhdDisk = $null)
  $script:Exe = $Exe
  $script:Tmp = $Tmp
  $script:Results = $Results
  $script:Prefix = $Prefix
  $script:Seq = 0
  $script:AssertVhdDisk = $AssertVhdDisk
}

function New-TracePath([string] $label, [string] $dir = '') {
  $script:Seq++
  if (-not $dir) { $dir = $script:Tmp }
  $trace = Join-Path $dir ("trace{0}.txt" -f $script:Seq)
  $env:WINDD_TRACE = $trace
  [pscustomobject]@{ Path = $trace; Seq = $script:Seq; Label = $label }
}

function Complete-Run($t, [int] $code, [string] $output, [string] $stderr) {
  Remove-Item Env:\WINDD_TRACE -ErrorAction SilentlyContinue
  $lines = @()
  if (Test-Path -LiteralPath $t.Path) {
    $lines = @(Get-Content -LiteralPath $t.Path | Where-Object { $_ })
    if ($script:Results) {
      $safe = ($t.Label -replace '[^A-Za-z0-9._-]', '_')
      Copy-Item -LiteralPath $t.Path -Destination (Join-Path $script:Results ("{0}_{1:D2}_{2}.trace" -f $script:Prefix, $t.Seq, $safe)) -Force
    }
  }
  [pscustomobject]@{ Code = $code; Output = $output; StdErr = $stderr; Trace = $lines }
}

# The exe itself, stdout and stderr merged. Stdin is the pipe the empty string
# arrives on, never a console: a prompt that is reached is refused (wNoTerminal),
# so no vector can block waiting for a typist. -Exe runs another copy of the
# exe, -Cwd runs it from that directory, -TraceDir puts the trace file there.
function Invoke-Windd([string] $label, [string[]] $WinddArgs, [string] $Exe = '', [string] $Cwd = '', [string] $TraceDir = '') {
  if (-not $Exe) { $Exe = $script:Exe }
  $t = New-TracePath $label $TraceDir
  if ($Cwd) { Push-Location -LiteralPath $Cwd }
  $out = ''
  $code = -1
  try {
    $out = '' | & $Exe @WinddArgs 2>&1 | Out-String
    $code = $LASTEXITCODE
  } finally {
    if ($Cwd) { Pop-Location }
    $r = Complete-Run $t $code $out ''
  }
  $r
}

function Format-ProcessArg([string] $a) {
  if ($a.Length -gt 0 -and $a.IndexOfAny([char[]](' ', "`t", '"')) -lt 0) { return $a }
  '"' + ($a -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
}

function Get-Field([string] $line, [string] $key) {
  foreach ($part in $line -split '\s+') {
    if ($part.StartsWith("$key=")) { return $part.Substring($key.Length + 1) }
  }
  $null
}

# The leading comma keeps a one-line result an array.
function Get-TraceLine($run, [string] $prefix) {
  , @($run.Trace | Where-Object { $_.StartsWith($prefix) })
}

function Get-Hash([byte[]] $b) {
  [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($b))
}

# The first $Length bytes of \\.\PhysicalDriveN, by plain ReadFile on the disk
# device (the disk class driver has no cache: this is what is on the media
# after windd's flush). An oracle that shares no code with windd.
function Read-PhysicalDisk([int] $Number, [long] $Length) {
  $buf = New-Object byte[] $Length
  $fs = New-Object IO.FileStream("\\.\PhysicalDrive$Number", [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite, 1)
  try {
    $got = 0
    while ($got -lt $Length) {
      $n = $fs.Read($buf, $got, [Math]::Min(1MB, $Length - $got))
      if ($n -le 0) { throw "short read from PhysicalDrive$Number at $got" }
      $got += $n
    }
  } finally { $fs.Dispose() }
  , $buf
}

# Online and writable, or the guard's verdict is offline/read-only, which it
# ranks ahead of fixed. The identity is checked before and after, as
# New-FormattedVhd does: the number came from a query made earlier.
function Set-FixtureWritable([string] $Path, [int] $Number, [uint64] $SizeBytes) {
  if (-not $script:AssertVhdDisk) { throw 'Set-FixtureWritable: Initialize-HostRun -AssertVhdDisk was not called' }
  & $script:AssertVhdDisk $Path $Number $SizeBytes
  $d = Get-Disk -Number $Number
  if ($d.IsOffline) { Set-Disk -Number $Number -IsOffline $false }
  if ($d.IsReadOnly) { Set-Disk -Number $Number -IsReadOnly $false }
  & $script:AssertVhdDisk $Path $Number $SizeBytes
  $d = Get-Disk -Number $Number
  if ($d.IsOffline -or $d.IsReadOnly) { throw "disk $Number is still offline=$($d.IsOffline) readonly=$($d.IsReadOnly)" }
}

# The mounted volume on disk $Number: Path, GUID, DriveLetter ("E:" or $null),
# Root ("E:\" or the GUID path). Waits up to 30 s and assigns a letter when the
# attach lost it.
function Wait-FixtureVolume([int] $Number) {
  $deadline = [DateTime]::UtcNow.AddSeconds(30)
  $v = $null
  while ([DateTime]::UtcNow -lt $deadline) {
    $v = Get-Partition -DiskNumber $Number -ErrorAction SilentlyContinue | Get-Volume -ErrorAction SilentlyContinue |
      Where-Object { $_.Path } | Select-Object -First 1
    if ($v) { break }
    Start-Sleep -Milliseconds 250
  }
  if (-not $v) { throw "timed out waiting for a volume on disk $Number" }
  if (-not $v.DriveLetter) {
    try {
      Get-Partition -DiskNumber $Number | Where-Object { $_.Type -ne 'Reserved' } |
        Add-PartitionAccessPath -AssignDriveLetter -ErrorAction Stop
    } catch { Write-Host "note: could not assign a drive letter: $($_.Exception.Message)" }
    $v = Get-Partition -DiskNumber $Number | Get-Volume | Where-Object { $_.Path } | Select-Object -First 1
  }
  $letter = if ($v.DriveLetter) { "$($v.DriveLetter):" } else { $null }
  [pscustomobject]@{
    Path = $v.Path
    Guid = [regex]::Match($v.Path, '\{[0-9a-fA-F-]+\}').Value
    DriveLetter = $letter
    Root = if ($letter) { "$letter\" } else { $v.Path }
    Label = $v.FileSystemLabel
  }
}

# The roles disk $Number hosts, in guard.nim's order, as the guard's words.
# IsBoot is the Windows volume's disk (the RFC's system role); IsSystem is the
# firmware system partition's disk (the RFC's boot role); the pagefile is the
# disk of each Win32_PageFileUsage drive; dump is the disk of the volume named by
# CrashControl DedicatedDumpFile, read as win32system.nim dumpVolume reads it (see
# ConvertTo-DumpVolumeRef). host is not derived: a runner is not booted from a VHD.
#
# ConvertTo-DumpVolumeRef is the pure parse of the value RegistryKey.GetValue
# answers (a REG_EXPAND_SZ already expanded, as dumpVolume's RegGetValue expands
# it; $null for an absent value). It follows dumpVolume step by step:
#   - absent ($null), or empty once cut at the first NUL (parseRegSz stops
#     there): Kind None, no dedicated dump;
#   - not a string (dumpVolume asks for REG_SZ only, so a DWORD, binary or
#     REG_MULTI_SZ value is unread): Kind Unread;
#   - winPath: `\??\Volume{G}\x` becomes `\\?\Volume{G}\x`, any other `\??\`
#     prefix is stripped;
#   - resolvablePath: `X:\...` is Kind Letter (Letter set); `\\?\Volume{G}\...`
#     (a non-empty brace group, then a backslash) is Kind Guid (Guid set, without
#     braces). Anything else (`\\?\E:\x`, the drive-relative `E:foo`, a UNC or
#     relative path, an `%VAR%` left unexpanded) is Kind Unread: windd reads no
#     volume from it, and the guard then refuses every disk as unread.
function ConvertTo-DumpVolumeRef($Value) {
  $none = [pscustomobject]@{ Kind = 'None'; Letter = $null; Guid = $null }
  if ($null -eq $Value) { return $none }
  $unread = [pscustomobject]@{ Kind = 'Unread'; Letter = $null; Guid = $null }
  if ($Value -isnot [string]) { return $unread }
  $p = $Value
  $nul = $p.IndexOf([char]0)
  if ($nul -ge 0) { $p = $p.Substring(0, $nul) }
  if ($p.StartsWith('\??\Volume{', [StringComparison]::OrdinalIgnoreCase)) { $p = '\\?\' + $p.Substring(4) }
  elseif ($p.StartsWith('\??\', [StringComparison]::Ordinal)) { $p = $p.Substring(4) }
  if ($p -eq '') { return $none }
  if ($p -cmatch '^(?<l>[A-Za-z]):\\') { return [pscustomobject]@{ Kind = 'Letter'; Letter = $Matches.l; Guid = $null } }
  if ($p -match '^\\\\\?\\Volume\{(?<g>[^}]+)\}\\') { return [pscustomobject]@{ Kind = 'Guid'; Letter = $null; Guid = $Matches.g } }
  $unread
}

# The disks of the volume DedicatedDumpFile names; nothing for no dedicated dump.
# An unread value throws: windd refuses every disk as unread (not as a dump), so
# no role can be derived and a caller must not take "no dump" from it.
function Get-DumpDisk {
  # RegistryKey.GetValue answers $null for an absent value (expanded, as
  # Get-ItemProperty reads it); a property read on Get-ItemProperty's $null
  # throws under this module's strict mode.
  $key = Get-Item -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\CrashControl' -ErrorAction SilentlyContinue
  $v = if ($key) { $key.GetValue('DedicatedDumpFile') } else { $null }
  $ref = ConvertTo-DumpVolumeRef $v
  switch ($ref.Kind) {
    'Letter' { Get-Partition -DriveLetter $ref.Letter -ErrorAction SilentlyContinue | ForEach-Object DiskNumber }
    'Guid' {
      $path = "\\?\Volume{$($ref.Guid)}\"
      Get-Partition -ErrorAction SilentlyContinue | Where-Object { @($_.AccessPaths) -contains $path } | ForEach-Object DiskNumber
    }
    'Unread' { throw "DedicatedDumpFile '$v' names no volume windd reads; windd refuses every disk as unread, so the dump role cannot be derived" }
  }
}

function Get-HostedRoles([int] $Number) {
  $d = Get-Disk -Number $Number
  if ($d.IsBoot) { 'system' }
  if ($d.IsSystem) { 'boot' }
  $pf = @(Get-CimInstance Win32_PageFileUsage -ErrorAction SilentlyContinue | ForEach-Object {
    if ($_.Name -match '^(?<l>[A-Za-z]):') {
      Get-Partition -DriveLetter $Matches.l -ErrorAction SilentlyContinue | ForEach-Object DiskNumber
    }
  })
  if ($pf -contains $Number) { 'pagefile' }
  if (@(Get-DumpDisk) -contains $Number) { 'dump' }
}

# A precondition the GitHub windows-2025 runner always meets: there a miss is a
# failure, off CI a skip. Prints the line and returns $true when the miss is a
# failure (the caller counts it in its own failure counter, which a module
# cannot see), $false when it was only a skip (the caller counts a skip). The CI
# line is `PRECONDITION <name>: <reason>`, never `FAIL <name>`: the vector did
# not run, so mutation.yml must not read it as the vector going red
# (MutationVerdict.psm1 treats a PRECONDITION line as stopping a SURVIVED).
function Write-PreconditionMiss([string] $name, [string] $reason) {
  if ($env:GITHUB_ACTIONS) {
    Write-Host "PRECONDITION $name`: $reason"
    return $true
  }
  Write-Host "skip $name ($reason)"
  $false
}

# `Type <token> to write disk N:` or `Type <token> to write volume V on disk N:`
# (guard.nim) from an output; $null when absent. The token may hold a space (a
# SIZE cell such as "5.0 MiB").
function Get-PromptToken([string] $text) {
  if ($text -match 'Type (?<tok>\S+(?: \S+)*?) to write (?:disk|volume \S+ on disk) (?<n>\d+):') {
    return [pscustomobject]@{ Token = $Matches.tok; Disk = [int] $Matches.n }
  }
  $null
}


# ---- the DedicatedDumpFile sidecar: pure state helpers (no registry, no I/O) ----

function Test-DumpFileStateEqual($a, $b) {
  if ($a.Existed -ne $b.Existed) { return $false }
  if (-not $a.Existed) { return $true }
  $a.Kind -eq $b.Kind -and (@($a.Value) -join "`0") -ceq (@($b.Value) -join "`0")
}

# One state (Existed, Kind, Value) is checked before it is believed: the sidecar
# content goes to HKLM. Returns the problem, or $null.
function Test-DumpFileState($s) {
  if ($null -eq $s -or $s -isnot [pscustomobject]) { return 'not a JSON object' }
  $names = @($s.PSObject.Properties.Name)
  foreach ($n in 'Existed', 'Kind', 'Value') { if ($names -notcontains $n) { return "no $n" } }
  if ($s.Existed -isnot [bool]) { return 'Existed is not a bool' }
  if (-not $s.Existed) { return $null }
  $kinds = @('String', 'ExpandString', 'MultiString', 'Binary', 'DWord', 'QWord')
  if ($s.Kind -isnot [string] -or $s.Kind -cnotin $kinds) { return "Kind '$($s.Kind)' is not one of $($kinds -join ', ')" }
  switch ($s.Kind) {
    { $_ -in 'String', 'ExpandString', 'MultiString' } {
      foreach ($v in @($s.Value)) {
        if ($v -isnot [string] -or ($v -ne '' -and $v -notmatch '^(?:[A-Za-z]:\\|\\\?\?\\[A-Za-z]:\\|%[A-Za-z_][A-Za-z0-9_()]*%\\|(?:\\\?\?|\\\\\?)\\Volume\{[0-9A-Fa-f-]+\}\\)[^\x00-\x1f]*\z')) { return "Value '$v' is neither empty nor a drive-absolute, \??\X:\, %VAR%\ or Volume{GUID} path" }
      }
    }
    'Binary' {
      try { $null = [Convert]::FromBase64String([string]$s.Value) } catch { return 'Value is not base64' }
    }
    'DWord' {
      # Set-DumpFileState casts it with [int]: only an Int32 survives that.
      if ($s.Value -isnot [int] -and ($s.Value -isnot [long] -or $s.Value -lt [int]::MinValue -or $s.Value -gt [int]::MaxValue)) { return 'Value is not a 32-bit integer' }
    }
    default {
      if ($s.Value -isnot [int] -and $s.Value -isnot [long]) { return 'Value is not a number' }
    }
  }
  $null
}

# The sidecar is {Original: state, Set: state}: Original is what the registry held
# before the run, Set is the value the run writes. Both are shape-checked.
# Returns the problem, or $null.
function Test-DumpFileSidecar($s) {
  if ($null -eq $s -or $s -isnot [pscustomobject]) { return 'not a JSON object' }
  $names = @($s.PSObject.Properties.Name)
  foreach ($n in 'Original', 'Set') {
    if ($names -notcontains $n) { return "no $n" }
    $p = Test-DumpFileState $s.$n
    if ($p) { return "${n}: $p" }
  }
  $null
}

# What a start-up does with a valid sidecar, given the registry's current state:
# 'RemoveOnly' (it already holds the original: nothing to restore), 'Restore' (it
# holds the value the run set: the run was killed mid-change), or 'Refuse'
# (anything else: the operator changed it since, so reverting would clobber that).
function Get-DumpRestoreDecision($sidecar, $current) {
  if (Test-DumpFileStateEqual $sidecar.Original $current) { return 'RemoveOnly' }
  if (Test-DumpFileStateEqual $sidecar.Set $current) { return 'Restore' }
  'Refuse'
}

# Parses sidecar text and shape-checks it. Kind 'Ok' (State is the parsed
# {Original, Set}) or 'Invalid' (bad JSON or shape; Problem says which).
function ConvertFrom-DumpSidecarText([string] $text) {
  try { $s = $text | ConvertFrom-Json } catch { return [pscustomobject]@{ Kind = 'Invalid'; Problem = 'not valid JSON'; State = $null } }
  $bad = Test-DumpFileSidecar $s
  if ($bad) { return [pscustomobject]@{ Kind = 'Invalid'; Problem = $bad; State = $null } }
  [pscustomobject]@{ Kind = 'Ok'; Problem = $null; State = $s }
}

# What a start-up does with the sidecar, from the typed read ($kind: Ok,
# NotAdminOnly, Unreadable, Invalid) and, for Ok, the restore decision. Returns
# 'Act' (Ok with RemoveOnly or Restore), 'InPlace' (Unreadable: its state is
# unknown, so it is neither judged nor moved) or 'Aside' (NotAdminOnly, Invalid,
# or an Ok that decides Refuse: renamed so nothing overwrites or deletes it).
function Get-DumpSidecarDisposition([string] $kind, [string] $decision = '') {
  switch ($kind) {
    'Ok' {
      if ($decision -in 'RemoveOnly', 'Restore') { return 'Act' }
      if ($decision -eq 'Refuse') { return 'Aside' }
      throw "Get-DumpSidecarDisposition: Ok needs a decision, got '$decision'"
    }
    'Unreadable' { return 'InPlace' }
    { $_ -in 'NotAdminOnly', 'Invalid' } { return 'Aside' }
    default { throw "Get-DumpSidecarDisposition: unknown kind '$kind'" }
  }
}

# ---- small pure decisions the elevated scripts and the selftest share ----

# Whether a trace line's `vol=` field names the volume with GUID $guid. An empty
# GUID matches nothing: `-match ''` is true of every string, so a fixture whose
# GUID was not read would pass every check built on it.
function Test-VolFieldMatches($field, [string] $guid) {
  if ($guid -eq '' -or $field -isnot [string]) { return $false }
  $field.IndexOf($guid, [StringComparison]::OrdinalIgnoreCase) -ge 0
}

# Whether a `.part` temp file is stale (a killed write's) rather than a concurrent
# writer's: last written at least $MaxAge before $NowUtc.
function Test-StaleTemp([datetime] $LastWriteUtc, [datetime] $NowUtc, [timespan] $MaxAge) {
  ($NowUtc - $LastWriteUtc) -ge $MaxAge
}

# What the renumber race does after attempt $Attempt of $Max: 'Reproduced' (stop,
# run the pin vectors), 'Retry' (the swap missed, or the attempt failed in setup:
# try again) or 'Exhausted' (no attempt left).
function Get-RaceAttemptNext([bool] $Reproduced, [int] $Attempt, [int] $Max) {
  if ($Reproduced) { return 'Reproduced' }
  if ($Attempt -lt $Max) { return 'Retry' }
  'Exhausted'
}

# Whether an error record is the host refusing an unelevated query (an access
# denial from the OS or CIM), as opposed to a defect in the module such as a
# strict-mode throw, which must never be excused.
function Test-ElevationRefusal($ErrorRecord) {
  $e = $ErrorRecord.Exception
  while ($e) {
    if ($e -is [UnauthorizedAccessException] -or $e.GetType().FullName -eq 'Microsoft.Management.Infrastructure.CimException') { return $true }
    # E_ACCESSDENIED (0x80070005), however the exception is typed.
    if ($e.HResult -eq -2147024891) { return $true }
    # ERROR_ACCESS_DENIED (5) from a native call.
    if ($e -is [ComponentModel.Win32Exception] -and $e.NativeErrorCode -eq 5) { return $true }
    $e = $e.InnerException
  }
  # The OS's own wording only ("Access is denied" / "Access denied"), not any
  # message that mentions an administrator or elevation.
  $ErrorRecord.Exception.Message -match '(?i)\baccess (is )?denied\b'
}

Export-ModuleMember -Function Initialize-HostRun, New-TracePath, Complete-Run, Invoke-Windd, Format-ProcessArg,
  Get-Field, Get-TraceLine, Get-Hash, Read-PhysicalDisk, Set-FixtureWritable, Wait-FixtureVolume,
  ConvertTo-DumpVolumeRef, Get-DumpDisk, Get-HostedRoles, Get-PromptToken, Write-PreconditionMiss,
  Test-DumpFileStateEqual, Test-DumpFileState, Test-DumpFileSidecar, Get-DumpRestoreDecision,
  ConvertFrom-DumpSidecarText, Get-DumpSidecarDisposition,
  Test-VolFieldMatches, Test-StaleTemp, Get-RaceAttemptNext, Test-ElevationRefusal
