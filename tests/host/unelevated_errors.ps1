# unelevated_errors.ps1 - s17 gate, rewritten for RFC-0009 (s1b-ii): a device
# run under a NON-ELEVATED token is denied before any open, with the verdict:
# exit 2, `needs administrator rights; elevation is turned off for this run`,
# the sudo advice for this host, and the trace line
# `elevate verdict=denied why=switch`; never `(error 5)`. The same copies under
# an elevated token carry none of those words. A plain file is not a device, so
# a demoted file whose probe is refused stays an `opening source` error 5 with
# no advice.
# The rule: a demoted device run passes `--no-elevate` (the verdict is about
# the switch, not a session), unless the vector is about the session itself
# (s4b's no-desktop vector is the one exception: a scheduled task, below). The demoted file copies
# (the S-denied file block) do not, being no device. No demoted vector here
# expects a dialog: none starts a relaunch that waits on a person. The advice oracle quotes
# the run's own argument list, `--no-elevate` included.
# Requires elevation (to attach the fixture and to start the demoted process)
# and bin\windd.exe (dev.ps1 build).
#
# Fixture: a 1 MiB raw fixed VHD attached read-only, and a formatted 64 MiB
# VHD for the volume spellings, both detached in `finally`. windd runs through
# Invoke-Demoted (the token ci_probe selected: UAC linked, SAFER, or a
# standard local user), first proven not to carry the high integrity label,
# with WINDD_TRACE set for the child alone (Invoke-Demoted -Env) so the trace
# lines of the verdict can be read back. Then the same copies run elevated.
#
# The sudo advice is an oracle computed here, from the contract (RFC-0009
# B7, src/windd/sudoadvice.nim) and the same host facts the product reads:
# sudo.exe under the system directory, and the registry value `Enabled` under
# HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Sudo (the setting) and under
# HKLM\SOFTWARE\Policies\Microsoft\Windows\Sudo (the policy, a cap): the mode
# is the minimum of the two, each clamped to 3; a policy of 0 or one unreadable
# for a reason other than absence is `disabled by policy`; an absent policy is
# 3; an absent or unreadable setting is disabled. Rows of that table:
#   ssAbsent      no sudo.exe. This is the windows-2025 runner's row (Server
#                 has no sudo.exe); the dev host's row is whatever its state
#                 is, and the script prints the state it computed.
#   ssPolicyOff, ssDisabled, ssNewWindow, ssInputClosed, ssInline: as B7.
# The advice prints the invocation as a pasteable command only when the
# product's raw command line passes an allowlist (letters, digits and
# `- _ . : \ / = +` and space). Invoke-Demoted starts the exe as
# `"<exe>" "<arg>" ...` (every token quoted), so a demoted run's invocation
# always holds a double quote and always takes the plain-words branch
# (`run the same command with `sudo` in front`); the oracle applies the
# allowlist to that reconstructed line, it does not assume the outcome. The
# vector with a path holding a space shows the same branch for the reason B7
# names.
#
# What catches what (mutation record):
#   * a verdict that lets a demoted device run reach the open (the old
#     behaviour): the `(error 5)` and exit-2 vectors of every demoted device
#     block go red, as does the trace vector (a `probe role=src` line that
#     should be absent, or an `open` line that should not exist).
#   * a denial that prints the old hint (`run from an elevated prompt`) in
#     place of the advice, or the advice of another sudo state: the advice
#     vectors go red on any host whose state differs from the substituted one,
#     and the ssPolicyOff vector moves the state to a second row on every host
#     with sudo.exe.
#   * a decision that never denies the reason `switch` (another word): the
#     deny-words and the `elevate verdict=denied why=switch` vectors go red.
#   * a verdict that skips the probe of the volume spellings (vol:X, \\.\X:,
#     \\?\Volume{GUID}), whose image-file DACL refuses the probe itself with
#     error 5 (s20): the volume source and target blocks go red, and the
#     parity vector (vol:X against disk:N on one VHD) goes red when the two
#     spellings stop giving the same words.
#   * an admission that drops the admitted side's probe line when the other
#     side is denied (RFC-0009 B8): the `probe role=dst` / `probe role=src`
#     vectors go red.
#   * hinting a plain file (a decision that adds advice to every error 5): the
#     demoted S-denied file vectors go red (no advice, still error 5).
#     Mutation: passing true for isDeviceEndpoint in the source complainProbe
#     (src/windd/cli.nim) does the same.
#   * a sudo state computed from the setting alone (ignoring the Policies
#     cap): only the ssPolicyOff vector catches it on a host whose setting is
#     on; it is also what the unit vectors of tests/unit/t_sudo_advice.nim hold.
#   * advice that quotes an invocation holding a double quote (a path with a
#     space): the quoted-path vector goes red.
$ErrorActionPreference = 'Stop'

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  [Console]::Error.WriteLine('unelevated_errors: this script must run from an elevated shell')
  exit 1
}
. "$PSScriptRoot\New-FixedVhd.ps1"
Import-Module "$PSScriptRoot\Demote.psm1" -Force

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$exe = Join-Path $repo 'bin\windd.exe'
Import-Module "$PSScriptRoot\WinddBuild.psm1" -Force
Assert-WinddBuild -Exe $exe -Repo $repo | Out-Null
$results = Join-Path $repo 'testresults'
[IO.Directory]::CreateDirectory($results) | Out-Null

# The words of the contract (src/windd/sudoadvice.nim, RFC-0009 B7).
$needsAdmin = 'needs administrator rights'
$denyWords = 'elevation is turned off for this run'
$elevateLine = 'elevate verdict=denied why=switch'
$sudoUnavailable = 'run windd from an elevated prompt'
$enableOnce = 'from an elevated prompt run "sudo config --enable normal" once'
$sudoInFront = 'run the same command with `sudo` in front'

$sudoSettingKey = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Sudo'
$sudoPolicyKey = 'SOFTWARE\Policies\Microsoft\Windows\Sudo'

# One registry value as the product reads it: Absent, a DWORD (Value), or
# Failed for any other outcome (a value of another type, an unreadable key).
function Read-SudoReg([string] $SubKey) {
  $hklm = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64')
  try {
    $k = $null
    try { $k = $hklm.OpenSubKey($SubKey) } catch { return @{ Kind = 'Failed' } }
    if (-not $k) { return @{ Kind = 'Absent' } }
    try {
      if ($k.GetValueNames() -notcontains 'Enabled') { return @{ Kind = 'Absent' } }
      if ($k.GetValueKind('Enabled') -ne 'DWord') { return @{ Kind = 'Failed' } }
      $raw = [int] $k.GetValue('Enabled')
      return @{ Kind = 'Value'; Value = [BitConverter]::ToUInt32([BitConverter]::GetBytes($raw), 0) }
    } catch { return @{ Kind = 'Failed' } }
    finally { $k.Dispose() }
  } finally { $hklm.Dispose() }
}

function Get-SudoState {
  $sys = [Environment]::SystemDirectory
  if (-not (Test-Path -LiteralPath (Join-Path $sys 'sudo.exe'))) { return 'ssAbsent' }
  $policy = Read-SudoReg $sudoPolicyKey
  $setting = Read-SudoReg $sudoSettingKey
  $cap = [uint32] 3
  switch ($policy.Kind) {
    'Failed' { return 'ssPolicyOff' }
    'Value' { $cap = [Math]::Min([uint32] $policy.Value, [uint32] 3) }
  }
  if ($cap -eq 0) { return 'ssPolicyOff' }
  $chosen = [uint32] 0
  if ($setting.Kind -eq 'Value') { $chosen = [Math]::Min([uint32] $setting.Value, [uint32] 3) }
  switch ([Math]::Min($chosen, $cap)) {
    0 { 'ssDisabled' }
    1 { 'ssNewWindow' }
    2 { 'ssInputClosed' }
    default { 'ssInline' }
  }
}

# The allowlist of B7: a pasteable command only when every character is on it.
function Test-Pasteable([string] $Invocation) {
  $Invocation -match '\A[A-Za-z0-9_.:\\/=+ -]+\z'
}

# The raw command line a demoted run presents to windd: Invoke-Demoted quotes
# the program and every argument (ConvertTo-CmdArg's rule, trailing
# backslashes doubled).
function Get-DemotedInvocation([string[]] $ArgumentList) {
  $q = { param($a) '"' + $a + [regex]::Match($a, '\\+$').Value + '"' }
  (& $q $exe) + (($ArgumentList | ForEach-Object { ' ' + (& $q $_) }) -join '')
}

# The advice lines (B7) for a state and an invocation, as the product prints
# them: the first follows the denial words, each is its own indented line.
function Get-SudoAdvice([string] $State, [string] $Invocation) {
  $ok = Test-Pasteable $Invocation
  switch ($State) {
    'ssInline' { if ($ok) { @("run: sudo $Invocation") } else { @('run the same command with `sudo` in front') } }
    { $_ -in 'ssNewWindow', 'ssInputClosed' } {
      $tail = if ($ok) { "`"sudo $Invocation`"" } else { $sudoInFront }
      @('sudo for Windows is on, but its mode cannot take the confirmation',
        "$enableOnce, then $tail, or pass --yes")
    }
    'ssDisabled' { @('sudo for Windows is installed but off', $enableOnce) }
    'ssPolicyOff' { @("sudo for Windows is disabled by policy; $sudoUnavailable") }
    'ssAbsent' { @($sudoUnavailable) }
    default { throw "unknown sudo state $State" }
  }
}

$failures = 0
function Vector([string] $name, [bool] $ok, [string] $detail = '') {
  if ($ok) { Write-Host "ok   $name" }
  else {
    Write-Host "FAIL $name $detail"
    $script:failures++
  }
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('windd-unelev-' + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($tmp) | Out-Null
$outDir = Join-Path $tmp 'out'
[IO.Directory]::CreateDirectory($outDir) | Out-Null
$vhd = Join-Path $tmp 'raw.vhd'
$fmtVhd = $null
$script:runNo = 0

# A demoted windd run with WINDD_TRACE set: the exit code, stderr with LF
# line ends, the trace lines, and the expected advice for the run's own
# invocation.
function Invoke-DemotedWindd([string[]] $ArgumentList, [string] $Tag) {
  $script:runNo++
  $trace = Join-Path $outDir ("trace$($script:runNo).txt")
  $run = Invoke-Demoted -FilePath $exe -ArgumentList $ArgumentList -Env @{ WINDD_TRACE = $trace }
  $err = ($run.StdErr -replace "`r`n", "`n").Trim()
  $lines = @()
  if (Test-Path -LiteralPath $trace) {
    $lines = @(Get-Content -LiteralPath $trace | Where-Object { $_ -ne '' })
  }
  [IO.File]::WriteAllText((Join-Path $results "unelevated_errors_demoted$Tag.txt"),
    "exit=$($run.ExitCode)`n--- stderr ---`n$($run.StdErr)`n--- trace ---`n$($lines -join "`n")`n")
  [pscustomobject]@{
    Exit = $run.ExitCode; Err = $err; Trace = $lines
    Advice = Get-SudoAdvice $sudoState (Get-DemotedInvocation $ArgumentList)
  }
}

# The verdict vectors common to every demoted device run: exit 2, the role and
# endpoint, the deny words, the advice (first line none of the denial's, each
# line on its own indented stderr line), the trace line, and no error 5.
function Test-Verdict($r, [string] $label, [string] $role, [string] $spell,
                      [string] $Words = $denyWords, [string] $VerdictLine = $elevateLine) {
  $err = $r.Err
  Vector "$label exits 2" ($r.Exit -eq 2) "exit=$($r.Exit) stderr=$err"
  Vector "$label names 'opening $role' and the endpoint" `
    ($err.Contains("opening $role") -and $err.Contains($spell)) $err
  Vector "$label says '$needsAdmin; $Words'" ($err.Contains("$needsAdmin; $Words")) $err
  $allAdvice = $true
  foreach ($line in $r.Advice) { if (-not $err.Contains("`n  $line")) { $allAdvice = $false } }
  Vector "$label carries the sudo advice ($sudoState)" $allAdvice "expected $($r.Advice -join ' / ') in: $err"
  Vector "$label carries no (error 5)" (-not $err.Contains('(error 5)')) $err
  Vector "$label traces '$VerdictLine' last" `
    ($r.Trace.Count -gt 0 -and $r.Trace[-1] -eq $VerdictLine) ($r.Trace -join ' | ')
  Vector "$label traces no open" (@($r.Trace | Where-Object { $_ -like 'open *' }).Count -eq 0) ($r.Trace -join ' | ')
}

function Get-RoleProbes($r, [string] $role) {
  @($r.Trace | Where-Object { $_ -like "probe role=$role *" })
}

# An elevated run carries none of the denial's words and none of the advice.
function Test-NoVerdict([string] $label, [string] $out) {
  Vector "$label carries no denial words" `
    (-not $out.Contains($needsAdmin) -and -not $out.Contains($denyWords)) $out
  $leak = $false
  foreach ($line in (Get-SudoAdvice $sudoState 'windd.exe')) { if ($out.Contains($line)) { $leak = $true } }
  Vector "$label carries no sudo advice" (-not $leak) $out
}

$sudoState = Get-SudoState
Write-Host "sudo state on this host (oracle): $sudoState"

try {
  $payload = New-Object byte[] (4MB)
  [Random]::new(1717).NextBytes($payload)
  New-FixedVhd -Path $vhd -Payload $payload | Out-Null
  $m = Mount-TestVhd -Path $vhd
  $n = $m.Number
  Write-Host "fixture: PhysicalDrive$n"

  # The demoted process writes its target (when it gets that far) and its
  # trace in $outDir.
  Grant-DemotionAccess -Path $outDir -Rights M

  $who = Invoke-Demoted -FilePath 'whoami.exe' -ArgumentList '/groups'
  Vector "demoted process ($($who.TokenKind) via $($who.Method)) lacks the high integrity label" `
    ($who.ExitCode -eq 0 -and $who.StdOut -notmatch 'S-1-16-12288') "exit=$($who.ExitCode) $($who.StdErr)"

  # ---- disk source spellings: the zero-access probe passes, the source does not open ----
  $spellings = @("\\.\PhysicalDrive$n", "disk:$n")
  foreach ($spell in $spellings) {
    $tag = ($spell -replace '[^A-Za-z0-9]', '_')
    $of = Join-Path $outDir ("demoted$tag.bin")

    # ---- demoted: the verdict ----
    $r = Invoke-DemotedWindd @('--no-elevate', "if=$spell", "of=$of") $tag
    Test-Verdict $r "demoted if=$spell" 'source' $spell
    Vector "demoted if=$spell traces its source probe" ((Get-RoleProbes $r 'src').Count -eq 1) ($r.Trace -join ' | ')

    # ---- elevated: no denial whatever happens ----
    $of2 = Join-Path $outDir ("elevated$tag.bin")
    $o = & $exe "if=$spell" "of=$of2" 2>&1 | Out-String
    $code = $LASTEXITCODE
    [IO.File]::WriteAllText((Join-Path $results "unelevated_errors_elevated$tag.txt"),
      "exit=$code`n--- output ---`n$o")
    Test-NoVerdict "elevated if=$spell (exit $code)" $o
    Vector "elevated if=$spell is not access denied" (-not $o.Contains('(error 5)')) $o
  }

  # ---- demoted if=<file> of=disk:N: the target is the device ----
  # The file source is probed and admitted (one `probe role=src` line); the
  # disk target's zero-access probe passes and its open is what is refused,
  # so nothing is opened and no disk block is written.
  $fileSrc = Join-Path $outDir 'filesrc.bin'
  [IO.File]::WriteAllBytes($fileSrc, (New-Object byte[] 4096))
  $r = Invoke-DemotedWindd @('--no-elevate', "if=$fileSrc", "of=disk:$n") 'file_to_disk'
  Test-Verdict $r 'demoted if=<file> of=disk:N' 'target' "disk:$n"
  Vector 'demoted if=<file> of=disk:N has one probe line for the file source' `
    ((Get-RoleProbes $r 'src').Count -eq 1) ($r.Trace -join ' | ')

  # ---- volume spellings (s20): the zero-access probe is refused, not the open ----
  # Mount-DiskImage attaches with no security descriptor, so the volume device
  # takes the image file's DACL (SYSTEM, Administrators, the admin) and a
  # demoted zero-access open of the volume is error 5 while the disk opens.
  # Do not grant the demotion user access to this image. A denied volume probe
  # emits no `probe` line (RFC-0009 B8); the file side is still probed.
  $script:fmtVhd = Join-Path $tmp 'fmt.vhd'
  $fmt = New-FormattedVhd -Path $fmtVhd -SizeBytes 64MB
  $mf = Mount-TestVhd -Path $fmtVhd -WaitForVolume
  $letter = $mf.Volume.DriveLetter
  if (-not $letter) {
    try {
      Get-Partition -DiskNumber $mf.Number | Where-Object { $_.Type -ne 'Reserved' } |
        Add-PartitionAccessPath -AssignDriveLetter -ErrorAction Stop
    } catch { Write-Host "note: could not assign a drive letter: $($_.Exception.Message)" }
    $v = Get-Partition -DiskNumber $mf.Number | Get-Volume | Where-Object { $_.DriveLetter } | Select-Object -First 1
    if ($v) { $letter = "$($v.DriveLetter):" }
  }
  $guid = [regex]::Match($mf.Volume.Path, '\{[0-9a-fA-F-]+\}').Value
  $volSpellings = @("\\?\Volume$guid")
  if ($letter) {
    $L = $letter.TrimEnd(':').ToUpperInvariant()
    $volSpellings = @("vol:$L", "\\.\${L}:") + $volSpellings
  } else {
    Write-Host 'note: no drive letter; only the Volume{GUID} spelling is exercised'
  }
  Write-Host "volume fixture: PhysicalDrive$($mf.Number), spellings: $($volSpellings -join ' ')"
  $imgBytes = Read-VhdSlice -Path $fmtVhd -Offset $fmt.PartitionOffset -Length 1MB

  foreach ($spell in $volSpellings) {
    $tag = 'vol_' + ($spell -replace '[^A-Za-z0-9]', '_')
    $of = Join-Path $outDir ("demoted$tag.bin")
    $r = Invoke-DemotedWindd @('--no-elevate', "if=$spell", "of=$of", 'bs=1M', 'count=1') $tag
    Test-Verdict $r "demoted if=$spell" 'source' $spell
    Vector "demoted if=$spell has no probe line for the denied source" `
      ((Get-RoleProbes $r 'src').Count -eq 0) ($r.Trace -join ' | ')
    Vector "demoted if=$spell still probes the target" `
      ((Get-RoleProbes $r 'dst').Count -eq 1) ($r.Trace -join ' | ')

    $of2 = Join-Path $outDir ("elevated$tag.bin")
    $o = & $exe "if=$spell" "of=$of2" 'bs=1M' 'count=1' 2>&1 | Out-String
    $code = $LASTEXITCODE
    [IO.File]::WriteAllText((Join-Path $results "unelevated_errors_elevated$tag.txt"),
      "exit=$code`n--- output ---`n$o")
    Vector "elevated if=$spell exits 0" ($code -eq 0) "exit=$code $o"
    Test-NoVerdict "elevated if=$spell" $o
    $same = $false
    if ($code -eq 0 -and (Test-Path $of2) -and (Get-Item $of2).Length -ge 1MB) {
      $got = [IO.File]::ReadAllBytes($of2)
      $same = Test-BytesEqual $got 0 $imgBytes 0 1MB
    }
    Vector "elevated if=$spell copies the first MiB of the partition" $same
  }

  # ---- parity: vol:X and disk:N on one VHD behave alike ----
  # The volume's probe is refused and the disk's is not, so the two reach the
  # verdict by different roads (a `probe role=src` line for the disk only), but
  # the words, the advice and the exit code are the same once the endpoint's
  # spelling is set aside.
  if ($letter) {
    $ofp = Join-Path $outDir 'parity.bin'
    $rv = Invoke-DemotedWindd @('--no-elevate', "if=vol:$L", "of=$ofp", 'bs=1M', 'count=1') 'parity_vol'
    $rd = Invoke-DemotedWindd @('--no-elevate', "if=disk:$($mf.Number)", "of=$ofp", 'bs=1M', 'count=1') 'parity_disk'
    $nv = $rv.Err.Replace("vol:$L", '<endpoint>')
    $nd = $rd.Err.Replace("disk:$($mf.Number)", '<endpoint>')
    Vector 'demoted if=vol:X and if=disk:N on one VHD exit alike (2)' ($rv.Exit -eq 2 -and $rd.Exit -eq 2) "vol=$($rv.Exit) disk=$($rd.Exit)"
    Vector 'demoted if=vol:X and if=disk:N on one VHD say the same words' ($nv -ceq $nd) "vol: $nv`ndisk: $nd"
    Vector 'demoted if=vol:X has no source probe line, if=disk:N has one' `
      ((Get-RoleProbes $rv 'src').Count -eq 0 -and (Get-RoleProbes $rd 'src').Count -eq 1) `
      "vol: $($rv.Trace -join ' | ') disk: $($rd.Trace -join ' | ')"
  } else {
    Write-Host 'note: no drive letter; the vol:X and disk:N parity vector is skipped'
  }

  # ---- demoted of= device (s28): the target-side probe is refused ----
  # Every device target spelling (\\.\X: and \\?\Volume{GUID} here) is probed
  # with zero access before anything else (RFC-0002 s9c, s13a). The demoted
  # token's probe is refused with error 5; the verdict names the target and
  # exits 2, and there is no `probe` line for the denied target while the
  # source file's line stays. The source is a plain file the demoted user can
  # read.
  # Mutation: dropping the verdict's advice for the target role turns the
  # advice vector red; the source-side vectors above stay green.
  $devSrc = Join-Path $outDir 'devtarget_src.bin'
  [IO.File]::WriteAllBytes($devSrc, (New-Object byte[] 4096))
  $devTargets = @("\\?\Volume$guid")
  if ($letter) { $devTargets = @("\\.\${L}:") + $devTargets }
  foreach ($spell in $devTargets) {
    $tag = 'of_' + ($spell -replace '[^A-Za-z0-9]', '_')
    $r = Invoke-DemotedWindd @('--no-elevate', "if=$devSrc", "of=$spell") $tag
    Test-Verdict $r "demoted of=$spell" 'target' $spell
    Vector "demoted of=$spell has no probe line for the denied target" `
      ((Get-RoleProbes $r 'dst').Count -eq 0) ($r.Trace -join ' | ')
    Vector "demoted of=$spell keeps the file source's probe line" `
      ((Get-RoleProbes $r 'src').Count -eq 1) ($r.Trace -join ' | ')
  }

  # ---- a quoted path with a space: the plain-words advice ----
  # The invocation holds a double quote (a path with a space needs quoting),
  # which is off the allowlist, so the advice never prints a command to paste
  # (B7): no `run: sudo ...` line and no quoted `"sudo <invocation>"` (the
  # `"sudo config ..."` of the enable-once advice is not an invocation).
  $spaced = Join-Path $outDir 'dir with space'
  [IO.Directory]::CreateDirectory($spaced) | Out-Null
  $spacedSrc = Join-Path $spaced 'in.bin'
  [IO.File]::WriteAllBytes($spacedSrc, (New-Object byte[] 4096))
  $r = Invoke-DemotedWindd @('--no-elevate', "if=$spacedSrc", "of=disk:$n") 'spaced_path'
  Test-Verdict $r 'demoted if=<path with a space> of=disk:N' 'target' "disk:$n"
  Vector 'the invocation with a quoted path is not pasteable' `
    (-not (Test-Pasteable (Get-DemotedInvocation @('--no-elevate', "if=$spacedSrc", "of=disk:$n"))))
  Vector 'the quoted-path advice prints no command to paste' `
    (-not $r.Err.Contains('run: sudo ') -and $r.Err -cnotmatch '"sudo (?!config )') $r.Err
  if ($sudoState -in 'ssInline', 'ssNewWindow', 'ssInputClosed') {
    Vector 'the quoted-path advice is the plain words' ($r.Err.Contains($sudoInFront)) $r.Err
  }

  # ---- the ssPolicyOff words: the Policies value is 0 ----
  # The Policies value is a cap on the setting: 0 is `disabled by policy`
  # whatever the setting says. The prior state (key and value present or not)
  # is restored in finally. Where sudo.exe is absent (the runner) the state is
  # ssAbsent whatever the policy says, and the vector asserts that row instead.
  $hklm = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64')
  $existed = @()      # which prefixes of the policy key existed before
  $parts = $sudoPolicyKey.Split('\')
  for ($i = 1; $i -le $parts.Count; $i++) {
    $pfx = ($parts[0..($i - 1)] -join '\')
    $k = $hklm.OpenSubKey($pfx)
    $existed += [bool] $k
    if ($k) { $k.Dispose() }
  }
  $priorValue = $null; $priorKind = $null
  if ($existed[-1]) {
    $k = $hklm.OpenSubKey($sudoPolicyKey)
    if ($k.GetValueNames() -contains 'Enabled') {
      $priorKind = $k.GetValueKind('Enabled'); $priorValue = $k.GetValue('Enabled')
    }
    $k.Dispose()
  }
  try {
    $k = $hklm.CreateSubKey($sudoPolicyKey)
    $k.SetValue('Enabled', 0, [Microsoft.Win32.RegistryValueKind]::DWord)
    $k.Dispose()
    $prior = $sudoState
    $sudoState = Get-SudoState
    $r = Invoke-DemotedWindd @('--no-elevate', "if=$fileSrc", "of=disk:$n") 'policyoff'
    Test-Verdict $r 'demoted if=<file> of=disk:N with the Policies value 0' 'target' "disk:$n"
    if (Test-Path -LiteralPath (Join-Path ([Environment]::SystemDirectory) 'sudo.exe')) {
      Vector "the Policies value 0 gives 'sudo for Windows is disabled by policy'" `
        ($sudoState -eq 'ssPolicyOff' -and $r.Err.Contains('sudo for Windows is disabled by policy')) "state=$sudoState $($r.Err)"
    } else {
      Vector 'no sudo.exe: the Policies value 0 changes nothing (ssAbsent)' `
        ($sudoState -eq 'ssAbsent' -and $r.Err.Contains($sudoUnavailable) -and -not $r.Err.Contains('disabled by policy')) "state=$sudoState $($r.Err)"
    }
  } finally {
    try {
      if ($existed[-1]) {
        $k = $hklm.OpenSubKey($sudoPolicyKey, $true)
        if ($null -eq $priorKind) { $k.DeleteValue('Enabled', $false) }
        else { $k.SetValue('Enabled', $priorValue, $priorKind) }
        $k.Dispose()
      } else {
        # Remove the topmost key this run created, and what is under it.
        $first = [Array]::IndexOf($existed, $false)
        $top = ($parts[0..$first] -join '\')
        $hklm.DeleteSubKeyTree($top, $false)
      }
    } catch { Write-Host "FAIL could not restore $sudoPolicyKey : $($_.Exception.Message)"; $failures++ }
    $hklm.Dispose()
    $sudoState = Get-SudoState
    Write-Host "sudo state restored (oracle): $sudoState"
  }

  # ---- demoted copy from a file whose zero-access probe is denied (s28) ----
  # CreateFile adds SYNCHRONIZE to even a zero-access synchronous open, so a
  # DACL denying (S) fails the probe with error 5. A plain file is not a
  # device endpoint, so the open stays an `opening source` error 5 with no
  # advice and no verdict. Everyone is denied: the demoted token may be the
  # caller's own user (linked, SAFER) or a local user, so no single account is
  # addressable. The control run, with the deny removed, proves the ACL alone
  # caused the failure.
  # Mutation: passing true for isDeviceEndpoint in the source complainProbe
  # (src/windd/cli.nim) turns the no-advice vector red.
  $denied = Join-Path $outDir 'probedenied.bin'
  [IO.File]::WriteAllBytes($denied, (New-Object byte[] 4096))
  $ofDenied = Join-Path $outDir 'probedenied_out.bin'
  & icacls.exe $denied /deny '*S-1-1-0:(S)' | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "icacls deny failed: $LASTEXITCODE" }
  try {
    $r = Invoke-DemotedWindd @("if=$denied", "of=$ofDenied") 'probedenied'
  } finally {
    & icacls.exe $denied /remove:d '*S-1-1-0' | Out-Null
  }
  $err = $r.Err
  Vector 'demoted if=<S-denied file> exits 2' ($r.Exit -eq 2) "exit=$($r.Exit) stderr=$err"
  Vector 'demoted if=<S-denied file> names opening source' ($err.Contains('opening source')) $err
  Vector 'demoted if=<S-denied file> carries (error 5)' ($err.Contains('(error 5)')) $err
  $leak = $false
  foreach ($line in (Get-SudoAdvice $sudoState 'windd.exe')) { if ($err.Contains($line)) { $leak = $true } }
  Vector 'demoted if=<S-denied file> carries no advice and no denial words' `
    (-not $leak -and -not $err.Contains($needsAdmin) -and -not $err.Contains($denyWords)) $err
  Vector 'demoted if=<S-denied file> traces no verdict' (@($r.Trace | Where-Object { $_ -like 'elevate *' }).Count -eq 0) ($r.Trace -join ' | ')
  $ctl = Invoke-Demoted -FilePath $exe -ArgumentList @("if=$denied", "of=$ofDenied")
  Vector 'demoted if=<same file, deny removed> exits 0' ($ctl.ExitCode -eq 0) "exit=$($ctl.ExitCode) stderr=$($ctl.StdErr.Trim())"


  # ---- the no-desktop vector (s4b, fact i) ----
  # A demoted device run started non-interactively: a scheduled task for the
  # demotion account (a local standard user, never the admin account, whose
  # task came out elevated in fact i) runs in session 0 with no visible window
  # station and a hidden console. It is the one demoted device run WITHOUT
  # --no-elevate (the switch would be denied first and the session predicate
  # never asked); it is safe because the no-desktop denial comes before any
  # launch. stdout and stderr go to files, so stdin is the console stream that
  # keeps the run seNoDesktop and not seNoConsole. No demoted vector here
  # expects a dialog: a run that raised one would hang until the task's 60 s
  # limit and fail the vectors below, never wait on a person.
  # The task needs the `Log on as a batch job` right, granted to the account
  # here and revoked in finally; the task is stopped and unregistered in finally.
  # Mutations: a predicate that answers seNoConsole for this run (stdin dropped
  # from the console test), or one that takes session 0 for interactive, turns
  # the words, the trace line and the exit vectors red.
  $du = Initialize-DemotionUser
  $taskName = 'windd-nodesk-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
  $ndTarget = "disk:$n"
  $nd = @{
    Trace = Join-Path $outDir 'nodesk_trace.txt'; Out = Join-Path $outDir 'nodesk_out.txt'
    Err = Join-Path $outDir 'nodesk_err.txt'; Exit = Join-Path $outDir 'nodesk_exit.txt'
    Groups = Join-Path $outDir 'nodesk_groups.txt'; Session = Join-Path $outDir 'nodesk_session.txt'
    Bat = Join-Path $outDir 'nodesk.cmd'
  }
  $ndArgs = @("if=$fileSrc", "of=$ndTarget")
  $batLines = @(
    '@echo off',
    "echo started> `"$(Join-Path $outDir 'nodesk_started.txt')`"",
    "set `"WINDD_TRACE=$($nd.Trace)`"",
    "whoami /groups > `"$($nd.Groups)`" 2>&1",
    # Parenthesized: in an array literal the comma binds tighter than +, so a bare
    # concatenation here split the command across three batch lines.
    ("`"$exe`" " + (($ndArgs | ForEach-Object { '"' + $_ + '"' }) -join ' ') + " 1> `"$($nd.Out)`" 2> `"$($nd.Err)`""),
    # Redirection first: `echo 4> file` reads as a redirect of handle 4.
    "> `"$($nd.Exit)`" echo %ERRORLEVEL%"
  )
  [IO.File]::WriteAllText($nd.Bat, ($batLines -join "`r`n") + "`r`n", [Text.Encoding]::ASCII)
  Grant-DemotionAccess -Path $exe -Rights RX
  $granted = $false
  $registered = $false
  try {
    Grant-DemotionBatchRight -Sid $du.Sid
    $granted = $true
    $action = New-ScheduledTaskAction -Execute $env:ComSpec -Argument "/d /c `"$($nd.Bat)`""
    $settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Seconds 60) `
      -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    Register-ScheduledTask -TaskName $taskName -Action $action -Settings $settings `
      -User "$env:COMPUTERNAME\$($du.Name)" -Password $du.Password -RunLevel Limited -ErrorAction Stop | Out-Null
    $registered = $true
    Start-ScheduledTask -TaskName $taskName -ErrorAction Stop
    $deadline = [DateTime]::UtcNow.AddSeconds(40)
    while (-not (Test-Path -LiteralPath $nd.Exit) -and [DateTime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 500 }
    $ran = Test-Path -LiteralPath $nd.Exit
    $info = Get-ScheduledTaskInfo -TaskName $taskName
    $why = if ($ran) { "" } else { "no exit file within 40 s; the batch started: $(Test-Path (Join-Path $outDir 'nodesk_started.txt'))" }
    Vector "no-desktop: the task ran (last result $($info.LastTaskResult))" $ran $why
    if ($ran) {
      $groups = Get-Content -Raw -LiteralPath $nd.Groups
      Vector 'no-desktop: the task run is not elevated (no high integrity label)' `
        ($groups -notmatch 'S-1-16-12288' -and $groups -match 'S-1-16-8192') $groups
      $ndErr = if (Test-Path -LiteralPath $nd.Err) { ((Get-Content -Raw -LiteralPath $nd.Err) -replace "`r`n", "`n").Trim() } else { '' }
      $ndTrace = @()
      if (Test-Path -LiteralPath $nd.Trace) { $ndTrace = @(Get-Content -LiteralPath $nd.Trace | Where-Object { $_ -ne '' }) }
      $ndExit = [int]((Get-Content -Raw -LiteralPath $nd.Exit).Trim())
      [IO.File]::WriteAllText((Join-Path $results 'unelevated_errors_nodesk.txt'),
        "exit=$ndExit`n--- stderr ---`n$ndErr`n--- trace ---`n$($ndTrace -join "`n")`n")
      $r = [pscustomobject]@{
        Exit = $ndExit; Err = $ndErr; Trace = $ndTrace
        Advice = Get-SudoAdvice $sudoState (Get-DemotedInvocation $ndArgs)
      }
      Test-Verdict $r 'no-desktop demoted if=<file> of=disk:N' 'target' $ndTarget `
        -Words 'this session has no visible desktop to show the approval prompt on' `
        -VerdictLine 'elevate verdict=denied why=no-desktop'
      Vector 'no-desktop: no relaunch was attempted' (@($ndTrace | Where-Object { $_ -like 'elevate via=*' }).Count -eq 0) ($ndTrace -join ' | ')
    }
  } finally {
    if ($registered) {
      try { Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue } catch { }
      try { Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction Stop }
      catch { Write-Host "warning: could not unregister task ${taskName}: $($_.Exception.Message)" }
    }
    if ($granted) { Revoke-DemotionBatchRight -Sid $du.Sid }
  }
} catch {
  Write-Host "FAIL exception: $($_.Exception.Message)"
  Write-Host $_.ScriptStackTrace
  $failures++
} finally {
  try { Remove-DemotionUser } catch { Write-Host "warning: Remove-DemotionUser: $($_.Exception.Message)" }
  if ($fmtVhd) {
    try { Dismount-TestVhd -Path $fmtVhd } catch { Write-Host "warning: could not detach ${fmtVhd}: $($_.Exception.Message)" }
  }
  try { Dismount-TestVhd -Path $vhd } catch { Write-Host "warning: could not detach ${vhd}: $($_.Exception.Message)" }
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

if ($failures -gt 0) { Write-Host "UNELEVATED-ERRORS: FAIL ($failures)"; exit 1 }
Write-Host 'UNELEVATED-ERRORS: PASS'
