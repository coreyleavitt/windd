# relaunch_operator.ps1 - RFC-0009 s5c: the operator run, with a durable record.
#
# Walks the DoD 4 rows of docs\rfc\0009-elevation.md against the RELEASE exe, from an
# UNELEVATED shell (the relaunch only happens from a limited token), prompting the
# operator, and APPENDS to docs\rfc\0009-operator\<sha>-<host>.md: what the operator
# said, verbatim, and what the script measured itself (exit codes, trace lines, the
# byte-exact readback hash). It decides no row: every row ends with the operator's own
# verdict, and a row that was not run is not in the record.
#
# Three parts, in this order (the record is opened in append mode, so one file spans them):
#
#  1. ELEVATED shell, once: the fixture service (attaching a VHD and reading a physical
#     disk need administrator rights; the walk itself must not be elevated):
#        pwsh -NoProfile -File bench\relaunch_operator_fixture.ps1
#     (this script offers to start it with a UAC prompt, and prints the command.)
#     Disks are ONLY fixed VHDs that service made; it refuses any other number. Every
#     write is preceded by its identity check; no real disk is ever named.
#
#  2. UNELEVATED shell of the administrator account (split token), once per terminal:
#        pwsh -NoProfile -File bench\relaunch_operator.ps1 -Exe bin\windd.exe
#        conhost.exe pwsh -NoProfile -File bench\relaunch_operator.ps1 -Exe bin\windd.exe
#     The first line from a Windows Terminal tab, the second from a conhost window. The
#     terminal in the record is detected by the console window's class, not WT_SESSION.
#     Rows: the `core` group (dialog, Ctrl+C, declined, stderr, window close) in each
#     terminal, and the `once` group (MOTW copy, session drives, launch failures, sudo
#     modes, Administrator protection, notes) on the first run only.
#
#  3. UNELEVATED shell of a LOCAL STANDARD-USER account, with the SAME -Out file (grant that
#     account modify rights: -ShareRecord on the first run does it) and a checkout or copy
#     of this repo and the exe that account can read:
#        pwsh -NoProfile -File bench\relaunch_operator.ps1 -Exe <exe> -Out <same file>
#     Rows: the `standard` group (over the shoulder, ConsentPromptBehaviorUser=0, the
#     explicit-credential share). The group is chosen by the account: a member of
#     Administrators gets core,once; anyone else gets standard. -Rows overrides it.
#
# -Rows takes row ids or group names (core, once, standard, all); -List prints them.
# -HeaderOnly writes the record header and the run section and stops (no operator, no
# fixture). Every wait is bounded; a run that outlives its bound is killed (its elevated
# child then ends itself through parent-death) and the row says so.
[CmdletBinding()]
param(
  [string] $Exe = '',
  [string] $Out = '',
  [string] $Sha = '',
  [string] $HostRunUrl = '',
  [string[]] $Rows = @(),
  [string] $Channel = (Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'windd-operator'),
  [switch] $List,
  [switch] $HeaderOnly,
  [switch] $ShareRecord,
  [switch] $StopFixture
)
$ErrorActionPreference = 'Stop'

if (-not $Exe -and -not $List) { throw '-Exe is required (the release build, bin\windd.exe)' }
$RowTable = [ordered]@{
  'dialog'               = @{ Group = 'core';     Title = 'the consent dialog, the token typed in this console, the trace order, the byte-exact readback' }
  'ctrlc-prompt'         = @{ Group = 'core';     Title = 'Ctrl+C at the confirmation prompt (exit 4, no lock line)' }
  'ctrlc-mid'            = @{ Group = 'core';     Title = 'Ctrl+C mid-copy (exit 4, a clean trace tail)' }
  'ctrlc-dialog-approve' = @{ Group = 'core';     Title = 'Ctrl+C while the dialog is pending, then approve (exit 4, no lock line)' }
  'ctrlc-dialog-decline' = @{ Group = 'core';     Title = 'Ctrl+C while the dialog is pending, then decline (exit 4)' }
  'declined'             = @{ Group = 'core';     Title = 'a declined dialog (exit 2 with the words)' }
  'stderr'               = @{ Group = 'core';     Title = 'stderr redirected to a file' }
  'closewin'             = @{ Group = 'core';     Title = 'closing the window mid-copy (fact r)' }
  'motw'                 = @{ Group = 'once';     Title = 'a MOTW-tagged copy: is there a dialog beyond UAC (fact j)' }
  'mapped-operand'       = @{ Group = 'once';     Title = 'an operand on a session-local drive letter (ldSessionDrive words, exit 2)' }
  'mapped-cwd'           = @{ Group = 'once';     Title = 'a session-local drive cwd with a relative operand (copy lands or ldCwdMismatch)' }
  'failure-codes'        = @{ Group = 'once';     Title = 'launch-failure codes 1260, 225, 8235, best effort' }
  'sudo'                 = @{ Group = 'once';     Title = 'the sudo advice for each `sudo config` mode, through --no-elevate' }
  'adminprot'            = @{ Group = 'once';     Title = 'Administrator protection, where the host offers it (fact p)' }
  'notes'                = @{ Group = 'once';     Title = 'rows this run does not walk, with the RFC rows that say why (fact f, s4b)' }
  'other'                = @{ Group = 'standard'; Title = 'over the shoulder: user=other, the note, byte-exact (fact o)' }
  'uzero'                = @{ Group = 'standard'; Title = 'ConsentPromptBehaviorUser=0 (fact u)' }
  'share'                = @{ Group = 'standard'; Title = 'an explicit-credential share named by its UNC spelling (fact k)' }
}
if ($List) {
  foreach ($k in $RowTable.Keys) { '{0,-22} {1,-9} {2}' -f $k, $RowTable[$k].Group, $RowTable[$k].Title }
  exit 0
}

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class OperatorWin {
  [DllImport("kernel32.dll")] static extern IntPtr GetConsoleWindow();
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassNameW(IntPtr h, StringBuilder b, int n);
  public delegate bool Handler(uint t);
  [DllImport("kernel32.dll")] static extern bool SetConsoleCtrlHandler(Handler h, bool add);
  static Handler keep;
  public static int Swallowed;
  static bool OnCtrl(uint t) { Swallowed++; return true; }
  // While a windd run is in this console, Ctrl+C and Ctrl+Break reach windd; this script must not end.
  public static void Swallow(bool on) {
    if (keep == null) keep = OnCtrl;
    SetConsoleCtrlHandler(keep, on);
  }
  public static string ConsoleClass() {
    var h = GetConsoleWindow();
    if (h == IntPtr.Zero) return "none";
    var b = new StringBuilder(256); GetClassNameW(h, b, 256); return b.ToString();
  }
}
'@

# ---------------------------------------------------------------- environment helpers
function Test-Elevated {
  ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
function Test-AdminAccount {
  # Membership of the Administrators group in the token's groups, enabled or deny-only
  # (a split-token administrator's limited token carries it deny-only).
  $sys32 = [Environment]::GetFolderPath('System')
  $g = (& (Join-Path $sys32 'whoami.exe') /groups 2>&1 | Out-String)
  $g -match 'S-1-5-32-544'
}
function Get-Terminal {
  switch ([OperatorWin]::ConsoleClass()) {
    'PseudoConsoleWindow' { 'Windows Terminal (ConPTY)' }
    'ConsoleWindowClass' { 'conhost' }
    default { "other ($_)" }
  }
}
function Get-PolicyReg([string] $name) {
  $v = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' -Name $name -ErrorAction SilentlyContinue
  if ($null -eq $v) { 'absent' } else { [string]$v.$name }
}
function Get-SudoReg([string] $kind) {
  $p = if ($kind -eq 'policy') { 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Sudo' } else { 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Sudo' }
  $v = Get-ItemProperty -LiteralPath $p -Name Enabled -ErrorAction SilentlyContinue
  if ($null -eq $v) { 'absent' } else { [string]$v.Enabled }
}
function Get-OsBuild {
  $ub = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').UBR
  "$([Environment]::OSVersion.Version.Build).$ub"
}
function Format-Arg([string] $a) {
  if ($a.Length -gt 0 -and $a.IndexOfAny([char[]](' ', "`t", '"')) -lt 0) { return $a }
  '"' + ($a -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
}
function Get-Sha256Hex([string] $path) { (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() }
function Get-BytesHash([byte[]] $b) { [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($b)).ToLowerInvariant() }

# ---------------------------------------------------------------- refusals and build identity
if (Test-Elevated) {
  [Console]::Error.WriteLine('relaunch_operator: REFUSED: this shell is elevated. The relaunch happens only from a limited token; run it unelevated.')
  exit 1
}
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$Exe = (Resolve-Path -LiteralPath $Exe -ErrorAction Stop).Path
if ((Split-Path -Parent $Exe) -match '\\seam$' -or $Exe -match '\\bench\\') {
  [Console]::Error.WriteLine("relaunch_operator: REFUSED: $Exe is not the release exe (the seam and bench builds carry fault hooks); give bin\windd.exe")
  exit 1
}
$buildModule = Join-Path $repo 'tests\host\WinddBuild.psm1'
if (-not (Test-Path -LiteralPath $buildModule)) {
  [Console]::Error.WriteLine("relaunch_operator: REFUSED: $buildModule is not readable by this account; run from a checkout of the certified sha that this account can read")
  exit 1
}
Import-Module $buildModule -Force
$versionOut = (& $Exe --version 2>&1 | Out-String).Trim()
$version = if ($versionOut -match '^windd (?<v>\S+)$') { $Matches['v'] } else { '' }
if ($version -notmatch '-g(?<sha>[0-9a-f]{7,40})(?<dirty>-dirty)?$') {
  [Console]::Error.WriteLine("relaunch_operator: REFUSED: '$versionOut' is not a windd release build version (expected windd <tag>-<n>-g<sha>)")
  exit 1
}
$exeSha = $Matches['sha']
if ($Matches['dirty']) {
  [Console]::Error.WriteLine("relaunch_operator: REFUSED: $version is a dirty build; the record certifies a commit")
  exit 1
}
if ($Sha -and -not ($exeSha.StartsWith($Sha) -or $Sha.StartsWith($exeSha))) {
  [Console]::Error.WriteLine("relaunch_operator: REFUSED: -Sha $Sha but $Exe is version $version (sha $exeSha)")
  exit 1
}
# Assert-WinddBuild also compares the version with this checkout's HEAD. An account whose git
# refuses the checkout (ownership) can still run it by naming -Sha: then only the version
# and -Sha are compared, and the record says so.
$identity = ''
try {
  Assert-WinddBuild -Exe $Exe -Repo $repo | Out-Null
  $identity = "Assert-WinddBuild: windd $version matches HEAD of $repo"
} catch {
  $m = $_.Exception.Message
  if ($m -like 'build check: cannot read HEAD*' -and $Sha) {
    $identity = "git could not read $repo ($m); identity is the version string against -Sha $Sha only"
    Write-Host "WARNING: $identity"
  } else {
    [Console]::Error.WriteLine("relaunch_operator: REFUSED: $m")
    exit 1
  }
}
$fullSha = $exeSha
$g = (& git -C $repo rev-parse HEAD 2>$null | Out-String).Trim()
if ($LASTEXITCODE -eq 0 -and $g -match '^[0-9a-f]{40}$' -and $g.StartsWith($exeSha)) { $fullSha = $g }
$exeHash = Get-Sha256Hex $Exe
$hostName = $env:COMPUTERNAME
if (-not $Out) { $Out = Join-Path $repo "docs\rfc\0009-operator\$exeSha-$hostName.md" }
elseif (Test-Path -LiteralPath $Out -PathType Container) { $Out = Join-Path $Out "$exeSha-$hostName.md" }
$Out = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Out)
New-Item -ItemType Directory -Force (Split-Path -Parent $Out) | Out-Null

# One record, one exe: appending a run for another binary would key it wrongly.
if (Test-Path -LiteralPath $Out) {
  $prior = @(Select-String -LiteralPath $Out -Pattern '^- exe-sha256: ([0-9a-f]{64})' | ForEach-Object { $_.Matches[0].Groups[1].Value } | Select-Object -Unique)
  if ($prior.Count -gt 0 -and ($prior | Where-Object { $_ -ne $exeHash })) {
    [Console]::Error.WriteLine("relaunch_operator: REFUSED: $Out already records exe SHA-256 $($prior -join ', '); this exe is $exeHash. One record per exe.")
    exit 1
  }
}

# ---------------------------------------------------------------- the record
$stream = [IO.File]::Open($Out, [IO.FileMode]::Append, [IO.FileAccess]::Write, [IO.FileShare]::Read)
$writer = New-Object IO.StreamWriter($stream, (New-Object Text.UTF8Encoding($false)))
$writer.AutoFlush = $true
function Rec([string] $line) { $writer.WriteLine($line) }
function Say([string] $line) { Write-Host $line }
if ($ShareRecord) {
  $icacls = Join-Path ([Environment]::GetFolderPath('System')) 'icacls.exe'
  $r = (& $icacls $Out /grant '*S-1-5-11:M' 2>&1 | Out-String).Trim() -replace '\s+', ' '
  Say "share: record $Out granted modify to Authenticated Users: $r (the directory is not shared; grant the standard-user account the directory too if its write fails)"
}

$terminal = Get-Terminal
$isAdminAccount = Test-AdminAccount
$account = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$uac = [ordered]@{
  EnableLUA = Get-PolicyReg 'EnableLUA'
  ConsentPromptBehaviorAdmin = Get-PolicyReg 'ConsentPromptBehaviorAdmin'
  ConsentPromptBehaviorUser = Get-PolicyReg 'ConsentPromptBehaviorUser'
  PromptOnSecureDesktop = Get-PolicyReg 'PromptOnSecureDesktop'
}

# DoD 3: the host.yml dispatch at the certified sha.
function Find-HostRun {
  if ($HostRunUrl) { return "$HostRunUrl (given with -HostRunUrl)" }
  $gh = Get-Command gh -ErrorAction SilentlyContinue
  if ($gh) {
    try {
      Push-Location $repo
      try { $j = & gh run list --workflow host.yml --json url,headSha,status,conclusion,event,createdAt --limit 60 2>$null | Out-String } finally { Pop-Location }
      if ($LASTEXITCODE -eq 0 -and $j.Trim()) {
        $hit = @($j | ConvertFrom-Json | Where-Object { $_.headSha -and ($_.headSha.StartsWith($exeSha) -or $_.headSha.StartsWith($fullSha)) } |
          Sort-Object createdAt -Descending)
        if ($hit.Count -gt 0) {
          $h = $hit[0]
          return "$($h.url) (gh run list --workflow host.yml, headSha $($h.headSha), event $($h.event), status $($h.status), conclusion $($h.conclusion), created $($h.createdAt); $($hit.Count) run(s) at this sha, newest shown)"
        }
      }
    } catch { }
  }
  $null
}
$hostRun = Find-HostRun
if (-not $hostRun -and -not $HeaderOnly) {
  if ([Console]::IsInputRedirected) { $hostRun = 'not found (gh found no host.yml run at this sha; input is redirected, so not asked)' }
  else {
    $a = (Read-Host 'No host.yml dispatch at this sha was found with gh. Paste its URL (DoD 3), or Enter for none').Trim()
    $hostRun = if ($a) { "$a (given by the operator)" } else { 'none recorded: no host.yml dispatch at this sha was found and the operator gave none' }
  }
}
if (-not $hostRun) { $hostRun = 'not found (gh found no host.yml run at this sha; -HeaderOnly does not ask)' }

$fresh = (-not (Test-Path -LiteralPath $Out)) -or ((Get-Item -LiteralPath $Out).Length -eq 0)
if ($fresh) {
  Rec "# RFC-0009 operator record: $exeSha on $hostName"
  Rec ''
  Rec 'Appended by bench/relaunch_operator.ps1 (docs/rfc/0009-elevation.md, slice s5c, DoD 4). One section per run; the operator''s words are verbatim, the lines marked `measured` and `check` are the script''s own. A row not listed was not run. The claim is the hosts measured and nothing wider.'
  Rec ''
}
Rec "## Run $([DateTime]::UtcNow.ToString('o')) by $account, terminal $terminal"
Rec ''
Rec "- sha: $fullSha"
Rec "- exe: $Exe"
Rec "- exe-sha256: $exeHash"
Rec "- version: windd $version"
Rec "- build identity: $identity"
Rec "- os-build: $(Get-OsBuild)"
Rec "- host: $hostName"
Rec "- terminal: $terminal (console window class $([OperatorWin]::ConsoleClass()); WT_SESSION is inherited and not used)"
Rec "- uac: EnableLUA=$($uac.EnableLUA) ConsentPromptBehaviorAdmin=$($uac.ConsentPromptBehaviorAdmin) ConsentPromptBehaviorUser=$($uac.ConsentPromptBehaviorUser) PromptOnSecureDesktop=$($uac.PromptOnSecureDesktop)"
Rec "- account: $account (member of Administrators with a limited token: $isAdminAccount)"
Rec "- host.yml dispatch (DoD 3): $hostRun"
Rec "- powershell: $($PSVersionTable.PSVersion)"
Rec ''
Say "record: $Out"
Say "build: windd $version, exe sha256 $exeHash, os $(Get-OsBuild), terminal $terminal, account $account"
Say "uac: EnableLUA=$($uac.EnableLUA) ConsentPromptBehaviorAdmin=$($uac.ConsentPromptBehaviorAdmin) ConsentPromptBehaviorUser=$($uac.ConsentPromptBehaviorUser) PromptOnSecureDesktop=$($uac.PromptOnSecureDesktop)"
Say "host.yml: $hostRun"
if ($HeaderOnly) {
  Rec '(header only: no rows were walked in this run)'
  Rec ''
  $writer.Dispose()
  Say 'header written; -HeaderOnly stops here.'
  exit 0
}
if ([Console]::IsInputRedirected) {
  Rec '(input is redirected: a walk needs an operator at a console; no rows were walked)'
  $writer.Dispose()
  [Console]::Error.WriteLine('relaunch_operator: stdin is redirected; the walk needs an operator at a console')
  exit 1
}

# ---------------------------------------------------------------- which rows
$wanted = @($Rows | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
if ($wanted.Count -eq 0) { $wanted = if ($isAdminAccount) { @('core', 'once') } else { @('standard') } }
$selected = New-Object System.Collections.Generic.List[string]
foreach ($k in $RowTable.Keys) {
  if ($wanted -contains $k -or $wanted -contains $RowTable[$k].Group -or $wanted -contains 'all') { $selected.Add($k) }
}
foreach ($w in $wanted) {
  if ($w -ne 'all' -and -not $RowTable.Contains($w) -and @('core', 'once', 'standard') -notcontains $w) { throw "unknown row or group '$w' (see -List)" }
}
Rec "rows selected: $($selected -join ', ')"
Rec ''
Say "rows: $($selected -join ', ')"

# ---------------------------------------------------------------- the record, per row
$script:rowName = ''
$script:checks = New-Object System.Collections.Generic.List[string]
function Start-Row([string] $id) {
  $script:rowName = $id
  Say ''
  Say "=== row $id : $($RowTable[$id].Title)"
  Rec "### $id : $($RowTable[$id].Title)"
  Rec ''
}
function Rec-Measured([string] $text) { Rec "- measured: $text"; Say "  measured: $text" }
function Rec-Check([string] $name, [bool] $ok, [string] $detail = '') {
  $word = if ($ok) { 'ok' } else { 'DIFFERS' }
  $line = "check: $name : $word$(if ($detail) { " ($detail)" })"
  $script:checks.Add("$($script:rowName): $line")
  Rec "- $line"
  Say "  $line"
}
function Rec-Note([string] $text) { Rec "- note: $text"; Say "  note: $text" }
function Ask([string] $label, [string] $prompt) {
  $a = Read-Host $prompt
  # Verbatim, on one line (Read-Host is one line); fenced so markup in it stays text.
  Rec "- operator ($label): ``$($a -replace '`', "'")``"
  $a
}
function Finish-Row {
  $v = Ask 'verdict' "row $($script:rowName): your verdict (pass / fail / partial / not run) and any note"
  Rec ''
}

# ---------------------------------------------------------------- the fixture service
function Send-Fixture([string] $op, [hashtable] $extra = @{}, [int] $timeoutSec = 120) {
  $id = [guid]::NewGuid().ToString('N')
  $req = @{ op = $op }
  foreach ($k in $extra.Keys) { $req[$k] = $extra[$k] }
  $tmpf = Join-Path $Channel "req-$id.tmp"
  ($req | ConvertTo-Json -Compress) | Set-Content -LiteralPath $tmpf -Encoding utf8
  Move-Item -LiteralPath $tmpf -Destination (Join-Path $Channel "req-$id.json")
  $resf = Join-Path $Channel "res-$id.json"
  $deadline = [DateTime]::UtcNow.AddSeconds($timeoutSec)
  while ([DateTime]::UtcNow -lt $deadline) {
    if (Test-Path -LiteralPath $resf) {
      Start-Sleep -Milliseconds 100
      $res = Get-Content -Raw -LiteralPath $resf | ConvertFrom-Json
      Remove-Item -LiteralPath $resf -Force -ErrorAction SilentlyContinue
      return $res
    }
    Start-Sleep -Milliseconds 250
  }
  throw "the fixture service did not answer '$op' within $timeoutSec s (is it running in an elevated shell?)"
}
function Test-FixtureService {
  if (-not (Test-Path -LiteralPath (Join-Path $Channel 'server.json'))) { return $false }
  try { return [bool](Send-Fixture 'ping' @{} 8).ok } catch { return $false }
}
function Start-FixtureService {
  if (Test-FixtureService) { Say 'fixture service: already running'; return }
  $svc = Join-Path $PSScriptRoot 'relaunch_operator_fixture.ps1'
  $cmd = "pwsh -NoProfile -File `"$svc`" -Channel `"$Channel`""
  Say ''
  Say 'The fixture service must run in an ELEVATED shell (it attaches the fixture VHDs and reads them back). Either run in an elevated shell:'
  Say "    $cmd"
  $a = Read-Host 'or start it now with a UAC prompt (approve with an administrator account)? (y/N); if you started it by hand, press Enter once it prints "ready"'
  if ($a -match '^[yY]') {
    try {
      Start-Process -FilePath (Get-Process -Id $PID).Path -Verb RunAs -ArgumentList @('-NoProfile', '-File', $svc, '-Channel', $Channel | ForEach-Object { Format-Arg $_ }) | Out-Null
    } catch { Say "fixture service: could not be started: $($_.Exception.Message)" }
  }
  $deadline = [DateTime]::UtcNow.AddSeconds(300)
  while ([DateTime]::UtcNow -lt $deadline) {
    if (Test-FixtureService) { Say 'fixture service: up'; return }
    Start-Sleep -Seconds 3
  }
  throw 'the fixture service did not come up within 300 s'
}

# ---------------------------------------------------------------- the image and the runs
$work = Join-Path ([IO.Path]::GetTempPath()) "windd-op-$PID"
New-Item -ItemType Directory -Force $work | Out-Null
$imageLen = 64MB
$image = New-Object byte[] $imageLen
[Random]::new(9091).NextBytes($image)
$image[510] = 0; $image[511] = 0       # never an MBR signature: Windows must keep seeing a raw disk
$imageHash = Get-BytesHash $image
$img = Join-Path $work 'image.bin'
[IO.File]::WriteAllBytes($img, $image)
$ptyrun = Join-Path (Split-Path -Parent $Exe) 'ptyrun.exe'
$havePtyrun = $false
if (Test-Path -LiteralPath $ptyrun) {
  $po = (& $ptyrun --version 2>&1 | Out-String).Trim()
  $havePtyrun = ($po -eq "ptyrun $version")
}
$traceSeq = 0
$slow = @('bs=512', '--transfer-size=512', 'status=progress')

function New-Fx {
  $r = Send-Fixture 'new' @{} 180
  if (-not $r.ok) { throw "fixture: $($r.error)" }
  $c = Send-Fixture 'check' @{ number = [int]$r.number } 60
  if (-not $c.ok) { throw "fixture check: $($c.error)" }
  [int]$r.number
}
function Remove-Fx([int] $n) {
  try { [void](Send-Fixture 'remove' @{ number = $n } 120) } catch { Say "warning: fixture $n was not removed: $($_.Exception.Message)" }
}
function Get-FxHash([int] $n, [long] $len) {
  $r = Send-Fixture 'hash' @{ number = $n; length = $len } 180
  if (-not $r.ok) { throw "fixture hash: $($r.error)" }
  $r.sha256
}

# The write's order in the lines after the parent's `elevate via=relaunch` (the host tests' check).
function Get-Idx([string[]] $t, [string] $prefix, [int] $from = 0) {
  $all = @()
  for ($i = $from; $i -lt $t.Count; $i++) { if ($t[$i].StartsWith($prefix)) { $all += $i } }
  , $all
}
function Test-WriteOrder([string[]] $t, [int] $disk) {
  $e = Get-Idx $t 'elevate via=relaunch'
  if ($e.Count -ne 1) { return $false }
  $iX = Get-Idx $t 'xfer ' $e[0]; $iL = Get-Idx $t 'lock ' $e[0]; $iD = Get-Idx $t 'dismount ' $e[0]
  $iF = Get-Idx $t 'flush role=dst' $e[0]; $iU = Get-Idx $t "update disk=$disk" $e[0]; $iN = Get-Idx $t 'unlock ' $e[0]
  if (-not ($iX.Count -eq 1 -and $iL.Count -ge 1 -and $iD.Count -eq 1 -and $iF.Count -eq 1 -and $iU.Count -eq 1 -and $iN.Count -ge 1)) { return $false }
  $lockMax = ($iL | Measure-Object -Maximum).Maximum
  $unlockMin = ($iN | Measure-Object -Minimum).Minimum
  $e[0] -lt $iX[0] -and $iX[0] -lt $iL[0] -and $lockMax -lt $iD[0] -and $iD[0] -lt $iF[0] -and $iF[0] -lt $iU[0] -and $iU[0] -lt $unlockMin
}
# windd pids (an elevated child's start time is not readable from here, its pid is): a run's
# leftovers are the pids that were not there before it.
function Get-WinddPids { @(Get-Process -Name windd -ErrorAction SilentlyContinue | ForEach-Object { $_.Id }) }
function Get-WinddLeft([int[]] $baseline) { @(Get-WinddPids | Where-Object { $baseline -notcontains $_ }) }

# One windd run in THIS console (the operator types and presses keys here), bounded; $Redirect
# puts stderr on a file; $Cwd, $Program, $UsePty and $PtyArgs vary it. Returns the facts.
function Invoke-Run {
  param([string] $Label, [string[]] $RunArgs, [switch] $Redirect, [string] $Cwd = '', [string] $Program = '', [int] $TimeoutSec = 420,
        [switch] $UsePty, [string[]] $PtyArgs = @())
  if (-not $Program) { $Program = $Exe }
  $script:traceSeq++
  $trace = Join-Path $work ("trace{0}.txt" -f $script:traceSeq)
  $errFile = Join-Path $work ("stderr{0}.txt" -f $script:traceSeq)
  $outFile = Join-Path $work ("stdout{0}.txt" -f $script:traceSeq)
  $env:WINDD_TRACE = $trace
  $base = Get-WinddPids
  $spArgs = @{ PassThru = $true; NoNewWindow = $true }
  if ($Cwd) { $spArgs.WorkingDirectory = $Cwd }
  if ($UsePty) {
    $file = $ptyrun
    $all = @($PtyArgs) + @('--timeout', "$($TimeoutSec - 15)", '--', $Program) + @($RunArgs)
    $spArgs.RedirectStandardOutput = $outFile
    $spArgs.RedirectStandardError = $errFile
  } else {
    $file = $Program
    $all = $RunArgs
    if ($Redirect) { $spArgs.RedirectStandardError = $errFile }
  }
  $timedOut = $false
  $code = $null
  [OperatorWin]::Swallow($true)
  try {
    $p = Start-Process -FilePath $file -ArgumentList @($all | ForEach-Object { Format-Arg $_ }) @spArgs
    $null = $p.Handle
    if (-not $p.WaitForExit($TimeoutSec * 1000)) {
      $timedOut = $true
      & taskkill.exe /T /F /PID $p.Id 2>&1 | Out-Null
      [void]$p.WaitForExit(15000)
    }
    $code = if ($p.HasExited) { $p.ExitCode } else { $null }
  } finally {
    [OperatorWin]::Swallow($false)
    Remove-Item Env:\WINDD_TRACE -ErrorAction SilentlyContinue
  }
  # The elevated child ends itself when its parent is gone; give it a bounded moment.
  $end = [DateTime]::UtcNow.AddSeconds(30)
  while ([DateTime]::UtcNow -lt $end -and (Get-WinddLeft $base).Count -gt 0) { Start-Sleep -Milliseconds 300 }
  $lines = if (Test-Path -LiteralPath $trace) { @(Get-Content -LiteralPath $trace | Where-Object { $_ }) } else { @() }
  $errText = if (Test-Path -LiteralPath $errFile) { (Get-Content -Raw -LiteralPath $errFile) } else { '' }
  $outText = if (Test-Path -LiteralPath $outFile) { (Get-Content -Raw -LiteralPath $outFile) } else { '' }
  [pscustomobject]@{ Code = $code; TimedOut = $timedOut; Trace = $lines; StdErr = $errText; StdOut = $outText; Left = @(Get-WinddLeft $base) }
}

function Rec-Run($run, [int] $disk = -1) {
  $codeText = if ($run.TimedOut) { 'timeout (killed by the script)' } elseif ($null -eq $run.Code) { 'unknown' } else { "$($run.Code)" }
  Rec-Measured "exit code: $codeText"
  if ($run.TimedOut) { Rec-Check 'the run ended inside its bound' $false "bounded at the row's limit" }
  Rec-Measured "trace ($($run.Trace.Count) lines):"
  Rec '```'
  foreach ($l in ($run.Trace | Select-Object -First 80)) { Rec $l }
  if ($run.Trace.Count -gt 80) { Rec "... ($($run.Trace.Count - 80) more lines not shown)" }
  Rec '```'
  $users = @($run.Trace | Where-Object { $_ -match '(^|\s)user=' })
  if ($users.Count -gt 0) { Rec-Measured "trace lines carrying user=: $($users -join ' | ')" }
  if ($run.StdErr.Trim()) { Rec-Measured 'stderr captured to a file:'; Rec '```'; Rec $run.StdErr.TrimEnd(); Rec '```'; Say $run.StdErr.TrimEnd() }
  if ($run.StdOut.Trim()) { Rec-Measured 'stdout captured (ptyrun):'; Rec '```'; Rec $run.StdOut.TrimEnd(); Rec '```' }
  if ($run.Left.Count -gt 0) { Rec-Check 'no windd process is left after the run' $false "left pids: $($run.Left -join ',')" }
  else { Rec-Check 'no windd process is left after the run' $true }
}

# A fresh fixture disk, one run against it, the readback, and the fixture removed. $Pre takes
# the disk's hash before the run, so "unchanged" can be said.
function Invoke-DiskRun {
  param([string] $Label, [string[]] $Extra = @(), [switch] $Redirect, [string] $Cwd = '', [string] $Program = '', [int] $TimeoutSec = 420,
        [switch] $UsePty, [string[]] $PtyArgs = @(), [string] $Source = '', [switch] $Pre, [switch] $Post)
  $n = New-Fx
  try {
    Rec-Measured "fixture: PhysicalDrive$n (a fixed VHD made by the fixture service; identity checked before the run)"
    # Not $pre/$post: PowerShell variables are case-insensitive, so those names are the -Pre and -Post switches.
    $hashBefore = if ($Pre) { Get-FxHash $n $imageLen } else { $null }
    $src = if ($Source) { $Source } else { $img }
    $run = Invoke-Run -Label $Label -RunArgs (@("if=$src", "of=disk:$n", '--allow-fixed') + $Extra) -Redirect:$Redirect -Cwd $Cwd -Program $Program `
      -TimeoutSec $TimeoutSec -UsePty:$UsePty -PtyArgs $PtyArgs
    Rec-Run $run $n
    $hashAfter = $null
    if ($Pre -or $Post) {
      $c = Send-Fixture 'check' @{ number = $n } 60
      if ($c.ok) { $hashAfter = Get-FxHash $n $imageLen } else { Rec-Check 'the fixture identity after the run' $false $c.error }
    }
    # -Pre with -Post is a write that should land: "unchanged" would read DIFFERS on a pass.
    if ($Pre -and -not $Post -and $hashAfter) { Rec-Check 'the disk is unchanged (first 64 MiB hash before = after)' ($hashBefore -eq $hashAfter) "before $hashBefore after $hashAfter" }
    [pscustomobject]@{ Run = $run; Number = $n; Post = $hashAfter }
  } finally { Remove-Fx $n }
}
function Rec-Readback($res, [string] $expectHash = '') {
  if (-not $expectHash) { $expectHash = $imageHash }
  if ($null -eq $res.Post) { Rec-Check 'byte-exact readback' $false 'no readback was taken'; return }
  Rec-Check 'byte-exact readback (SHA-256 of the disk''s first 64 MiB equals the image''s)' ($res.Post -eq $expectHash) "disk $($res.Post) image $expectHash"
}
function Rec-Order($res) {
  Rec-Check 'trace order after the relaunch line: xfer < every lock < dismount < flush < update < every unlock' (Test-WriteOrder $res.Run.Trace $res.Number)
}
function Rec-NoLock($res) {
  $n = @($res.Run.Trace | Where-Object { $_.StartsWith('lock ') }).Count
  Rec-Check 'no `lock` line in the trace' ($n -eq 0) "lock lines: $n"
}
function Rec-Exit($res, [int] $want) {
  Rec-Check "exit code is $want" (($null -ne $res.Run.Code) -and ($res.Run.Code -eq $want)) "got $($res.Run.Code)"
}

# ---------------------------------------------------------------- the rows
function Row-Dialog {
  Say 'Next: windd is run against a fresh fixture disk in THIS console. A UAC dialog will appear. WHILE IT IS UP, read: its title, the publisher line, the "show details" text'
  Say '(open the details), whether the details still show the operands after the header, and whether the dialog came to the FOREGROUND or only a taskbar button flashed.'
  Say 'Approve it, then type the confirmation token at the prompt in THIS console.'
  [void](Read-Host 'Press Enter to start')
  $res = Invoke-DiskRun -Label 'dialog' -Pre -Post
  Rec-Exit $res 0
  Rec-Order $res
  Rec-Readback $res
  Rec-Check 'the run relaunched (a single `elevate via=relaunch` line)' (@($res.Run.Trace | Where-Object { $_.StartsWith('elevate via=relaunch') }).Count -eq 1)
  [void](Ask 'dialog title' 'the dialog TITLE, verbatim')
  [void](Ask 'publisher line' 'the PUBLISHER line, verbatim (for example "Unknown" / "Verified publisher: ...")')
  [void](Ask 'details text' 'the "show details" text, verbatim (the program path and the command line)')
  [void](Ask 'details show operands' 'do the details still show the operands after the header (if=..., of=disk:N)? yes / no / cut off, and what you saw')
  [void](Ask 'consent foreground' 'did the consent dialog come to the foreground, or only a flashing taskbar button? (fact n)')
  [void](Ask 'token typed here' 'did you type the token in this same console, and did the run proceed on it? What did the prompt look like?')
  [void](Ask 'notice text' 'the notice windd printed before the dialog, verbatim')
}
function Row-CtrlcPrompt {
  Say 'Next: approve the dialog; when the prompt "Type <token> to write disk N:" shows, press Ctrl+C in THIS console (do not type the token).'
  [void](Read-Host 'Press Enter to start')
  $res = Invoke-DiskRun -Label 'ctrlc-prompt' -Pre
  Rec-Exit $res 4
  Rec-NoLock $res
  [void](Ask 'what you saw' 'what the console showed after Ctrl+C, verbatim')
}
function Row-CtrlcMid {
  Say 'Next: a slow copy (--yes, bs=512, progress lines). Approve the dialog; when the progress lines are running press Ctrl+C once in THIS console.'
  [void](Read-Host 'Press Enter to start')
  $res = Invoke-DiskRun -Label 'ctrlc-mid' -Extra (@('--yes') + $slow)
  Rec-Exit $res 4
  $t = $res.Run.Trace
  Rec-Check 'a clean tail: xfer, locks, dismount, flush, update, unlock in order' (Test-WriteOrder $t $res.Number)
  Rec-Check 'a stop line is traced' (@($t | Where-Object { $_.StartsWith('stop ') }).Count -ge 1) (($t | Where-Object { $_.StartsWith('stop ') }) -join ' | ')
  [void](Ask 'what you saw' 'the summary lines windd printed after Ctrl+C, verbatim')
}
function Invoke-CtrlcDialog([string] $mode) {
  $verb = if ($mode -eq 'approve') { 'APPROVE' } else { 'DECLINE' }
  if ($havePtyrun) {
    Say "Next: windd runs under ptyrun, which sends Ctrl+C by itself the moment the notice appears (the dialog is pending). Then $verb the dialog."
    Say '(Typed Ctrl+C cannot reach a console while a secure-desktop dialog is up, so the script sends it; the dialog is yours.)'
  } else {
    Say "ptyrun.exe beside the exe is missing or is not this build: you press Ctrl+C yourself. If PromptOnSecureDesktop=1 the keyboard is on the secure desktop and cannot reach this console: say so below."
    Say "Press Ctrl+C in THIS console while the dialog is pending, then $verb the dialog."
  }
  [void](Read-Host 'Press Enter to start')
  $res = Invoke-DiskRun -Label "ctrlc-dialog-$mode" -Pre -TimeoutSec 300 -UsePty:$havePtyrun -PtyArgs @('--ctrl-c-on', 'approve the elevation prompt')
  Rec-Exit $res 4
  Rec-NoLock $res
  [void](Ask 'what you saw' 'what happened to the dialog and the console after the press, verbatim (did the dialog stay up, close, or stay until you answered?)')
}
function Row-Declined {
  Say 'Next: windd runs against a fresh fixture. DECLINE (Cancel / No) the dialog. The words are captured to a file and shown.'
  [void](Read-Host 'Press Enter to start')
  $res = Invoke-DiskRun -Label 'declined' -Redirect -Pre
  Rec-Exit $res 2
  Rec-Check 'stderr holds the declined words (`the elevation prompt was declined`)' ($res.Run.StdErr -match 'elevation prompt was declined') 
  Rec-NoLock $res
  [void](Ask 'what you saw' 'what the notice and the error looked like on the console, verbatim')
}
function Row-Stderr {
  Say 'Next: stderr is redirected to a file, --yes, the notice goes to the console. Approve the dialog.'
  [void](Read-Host 'Press Enter to start')
  $res = Invoke-DiskRun -Label 'stderr' -Redirect -Extra @('--yes') -Post
  Rec-Exit $res 0
  Rec-Order $res
  Rec-Readback $res
  Rec-Check 'the stderr file holds `locked and dismounted`' ($res.Run.StdErr.Contains('locked and dismounted'))
  Rec-Check 'the stderr file holds the summary (`records out`, `copied,`)' ($res.Run.StdErr -match 'records out' -and $res.Run.StdErr -match 'copied,')
  [void](Ask 'console' 'what appeared on the console itself (the notice?), verbatim')
}
function Row-CloseWin {
  Say 'Next: windd runs in a NEW console window (--yes, slow copy). Approve the dialog; when this script says NOW, CLOSE that window with its close button. This window stays.'
  $w = Ask 'window host' 'which host will the new window be: conhost / Windows Terminal tab / other? (look when it opens, answer after)'
  [void](Read-Host 'Press Enter to start')
  $n = New-Fx
  try {
    $script:traceSeq++
    $trace = Join-Path $work ("trace{0}.txt" -f $script:traceSeq)
    $env:WINDD_TRACE = $trace
    $base = Get-WinddPids
    $a = @("if=$img", "of=disk:$n", '--allow-fixed', '--yes') + $slow
    try {
      $p = Start-Process -FilePath $Exe -ArgumentList @($a | ForEach-Object { Format-Arg $_ }) -PassThru
      $null = $p.Handle
    } finally { Remove-Item Env:\WINDD_TRACE -ErrorAction SilentlyContinue }
    $seen = $false
    $deadline = [DateTime]::UtcNow.AddSeconds(300)
    while ([DateTime]::UtcNow -lt $deadline -and -not $p.HasExited) {
      if ((Test-Path -LiteralPath $trace) -and (@(Get-Content -LiteralPath $trace) -match '^xfer ').Count -gt 0) { $seen = $true; break }
      Start-Sleep -Milliseconds 300
    }
    if ($seen) { Write-Host ''; Write-Host '>>> NOW: close that window with its close button <<<'; [Console]::Beep() }
    else { Rec-Check 'the copy started (an xfer line appeared) within 300 s' $false 'the window is left to you' }
    $end = [DateTime]::UtcNow.AddSeconds(90)
    $unlock = $false
    while ([DateTime]::UtcNow -lt $end) {
      $t = if (Test-Path -LiteralPath $trace) { @(Get-Content -LiteralPath $trace) } else { @() }
      if (@($t | Where-Object { $_.StartsWith('unlock ') }).Count -gt 0 -and (Get-WinddLeft $base).Count -eq 0) { $unlock = $true; break }
      Start-Sleep -Milliseconds 500
    }
    if (-not $unlock) { Start-Sleep -Seconds 5 }
    if (-not $p.HasExited) { & taskkill.exe /T /F /PID $p.Id 2>&1 | Out-Null }
    $left = Get-WinddLeft $base
    $lines = if (Test-Path -LiteralPath $trace) { @(Get-Content -LiteralPath $trace | Where-Object { $_ }) } else { @() }
    Rec-Measured "trace ($($lines.Count) lines):"
    Rec '```'; foreach ($l in ($lines | Select-Object -First 80)) { Rec $l }; Rec '```'
    $stops = @($lines | Where-Object { $_.StartsWith('stop ') })
    Rec-Measured "stop lines: $($stops -join ' | ')"
    $iF = Get-Idx $lines 'flush role=dst'; $iU = Get-Idx $lines 'update disk='; $iN = Get-Idx $lines 'unlock '
    Rec-Check 'flush, update and unlock lines are in the trace (the tail ran), in that order' ($iF.Count -ge 1 -and $iU.Count -ge 1 -and $iN.Count -ge 1 -and $iF[0] -lt $iU[0] -and $iU[0] -lt ($iN | Measure-Object -Minimum).Minimum)
    Rec-Check 'no windd process is left (parent or child)' ($left.Count -eq 0) "left pids: $($left -join ',')"
    Rec-Check 'the unlock arrived inside 90 s' $unlock
  } finally { Remove-Fx $n }
  [void](Ask 'what you saw' 'anything the closed window or a new dialog showed, verbatim')
}
function Row-Motw {
  Say 'Next: a copy of the release exe tagged Zone.Identifier ZoneId=3 (downloaded from the Internet) is run. Approve the UAC dialog, type the token. Count the dialogs and read any BEYOND the UAC consent.'
  $copy = Join-Path $work 'windd-motw.exe'
  Copy-Item -LiteralPath $Exe -Destination $copy
  Set-Content -LiteralPath $copy -Stream Zone.Identifier -Value "[ZoneTransfer]`r`nZoneId=3"
  $ch = Get-Sha256Hex $copy
  Rec-Check 'the tagged copy is byte-identical to the release exe' ($ch -eq $exeHash) "copy $ch exe $exeHash"
  Rec-Measured "Zone.Identifier stream: $((Get-Content -LiteralPath $copy -Stream Zone.Identifier -Raw) -replace '\s+', ' ')"
  [void](Read-Host 'Press Enter to start')
  $res = Invoke-DiskRun -Label 'motw' -Program $copy -Post
  Rec-Exit $res 0
  Rec-Readback $res
  [void](Ask 'dialogs' 'how many dialogs appeared in all, and was there a security-warning or SmartScreen dialog BEYOND the UAC consent? (fact j)')
  [void](Ask 'dialog text' 'the title and text of every dialog beyond UAC, verbatim; and the UAC dialog''s publisher line and title for this copy')
}
function Get-FreeLetter { foreach ($c in 'Z', 'Y', 'X', 'W', 'V') { if (-not (Test-Path -LiteralPath "${c}:\")) { return $c } }; $null }
function Row-MappedOperand {
  $l = Get-FreeLetter
  if (-not $l) { Rec-Note 'no free drive letter'; return }
  $dir = Join-Path $work 'substdir'
  New-Item -ItemType Directory -Force $dir | Out-Null
  Copy-Item -LiteralPath $img -Destination (Join-Path $dir 'image.bin')
  $sub = Join-Path ([Environment]::GetFolderPath('System')) 'subst.exe'
  & $sub "${l}:" $dir
  try {
    Rec-Measured "${l}: made with subst in this logon session, pointing at $dir (a subst letter is session-local like a mapped drive: fact k's letters half; a mapped NETWORK drive was not made)"
    Say "Next: windd with if=${l}:\image.bin; expected: denied at once, exit 2, no dialog."
    [void](Read-Host 'Press Enter to start')
    $res = Invoke-DiskRun -Label 'mapped-operand' -Redirect -Source "${l}:\image.bin" -Pre
    Rec-Exit $res 2
    Rec-Check 'stderr holds the ldSessionDrive words (`not visible to the elevated run`)' ($res.Run.StdErr -match 'not visible to the elevated run')
    Rec-NoLock $res
    [void](Ask 'dialog' 'did any dialog appear? (expected: none)')
  } finally { & $sub "${l}:" /d | Out-Null }
}
function Row-MappedCwd {
  $l = Get-FreeLetter
  if (-not $l) { Rec-Note 'no free drive letter'; return }
  $dir = Join-Path $work 'substdir2'
  New-Item -ItemType Directory -Force $dir | Out-Null
  Copy-Item -LiteralPath $img -Destination (Join-Path $dir 'image.bin')
  $sub = Join-Path ([Environment]::GetFolderPath('System')) 'subst.exe'
  & $sub "${l}:" $dir
  try {
    Rec-Measured "cwd ${l}:\ (subst to $dir), operand if=image.bin (relative)"
    Say 'Next: windd with a relative operand under a session-local cwd. Either the copy lands (approve, type the token) or the parent denies it with the ldCwdMismatch words.'
    [void](Read-Host 'Press Enter to start')
    $res = Invoke-DiskRun -Label 'mapped-cwd' -Cwd "${l}:\" -Source 'image.bin' -Post
    $landed = ($res.Run.Code -eq 0)
    Rec-Measured "outcome: $(if ($landed) { 'the copy landed' } else { "not landed, exit $($res.Run.Code)" })"
    if ($landed) { Rec-Readback $res; Rec-Order $res }
    [void](Ask 'what you saw' 'what you saw (the dialog, the prompt, the words if it was denied), verbatim')
  } finally { & $sub "${l}:" /d | Out-Null }
}
function Get-LaunchWords([int] $code) {
  $f = Join-Path $repo 'src\windd\sudoadvice.nim'
  $known = @{ 1260 = 'a software restriction or AppLocker policy blocked the elevation'; 225 = 'an antivirus program blocked the file';
              8235 = 'the policy that elevates only signed and validated executables blocked' }
  $known[$code]
}
function Row-FailureCodes {
  $hints = @{
    1260 = 'a Software Restriction Policy or AppLocker rule that blocks the exe path (set it from an elevated shell, then remove it)'
    225  = 'an antivirus product that blocks the exe on launch (for example a real-time protection block of the file)'
    8235 = 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System ValidateAdminCodeSignatures=1: `reg add HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System /v ValidateAdminCodeSignatures /t REG_DWORD /d 1 /f` from an elevated shell, restored afterwards with `reg add ... /d 0 /f` (or `reg delete ... /f` if it was absent)'
  }
  foreach ($code in 1260, 225, 8235) {
    Say ''
    Say "--- launch failure $code : $($hints[$code])"
    $a = Read-Host "can you reproduce $code on this host now? y = I have set it up / n = not reproducible here"
    if ($a -notmatch '^[yY]') {
      $why = Ask "code $code" "why not (verbatim), e.g. no AppLocker, no AV that blocks"
      Rec-Measured "code ${code}: not reproducible on this host"
      continue
    }
    Rec-Note "code ${code}: the operator answered y (the condition was set up by the operator)"
    $res = Invoke-DiskRun -Label "failure-$code" -Redirect -Extra @('--yes')
    $words = Get-LaunchWords $code
    Rec-Exit $res 2
    Rec-Check "stderr holds the code-$code words ('$words')" ($res.Run.StdErr -match [regex]::Escape($words)) "stderr: $($res.Run.StdErr.Trim())"
    Rec-Check "stderr names win32 code $code" ($res.Run.StdErr -match "\b$code\b")
    [void](Ask "code $code result" "was it reproduced (the dialog never appeared / the launch failed with $code)? Answer reproduced / not reproduced and what you saw")
    [void](Read-Host 'Undo the condition you set up now, then press Enter')
  }
}
function Row-Sudo {
  $sudoExe = Test-Path -LiteralPath (Join-Path ([Environment]::GetFolderPath('System')) 'sudo.exe')
  Rec-Measured "sudo.exe present: $sudoExe; setting before: Enabled=$(Get-SudoReg 'setting'); policy: Enabled=$(Get-SudoReg 'policy')"
  if (-not $sudoExe) { Rec-Note 'sudo for Windows is not installed on this host: the absent state is the only one; the other modes are not measured'; }
  $before = Get-SudoReg 'setting'
  $sudoKey = 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Sudo'
  # A clean path, so the printed command is pasteable: the exe copy and the image under the work directory.
  $copy = Join-Path $work 'windd.exe'
  Copy-Item -LiteralPath $Exe -Destination $copy
  Rec-Check 'the copy run here is byte-identical to the release exe' ((Get-Sha256Hex $copy) -eq $exeHash)
  $modes = @(
    @{ Name = 'disable'; Value = '0'; State = 'ssDisabled'; Words = 'sudo for Windows is installed but off' },
    @{ Name = 'forceNewWindow'; Value = '1'; State = 'ssNewWindow'; Words = 'sudo for Windows is on, but its mode cannot take the confirmation' },
    @{ Name = 'disableInput'; Value = '2'; State = 'ssInputClosed'; Words = 'sudo for Windows is on, but its mode cannot take the confirmation' },
    @{ Name = 'normal'; Value = '3'; State = 'ssInline'; Words = 'run: sudo ' }
  )
  try {
    foreach ($m in $modes) {
      Say ''
      Say "--- mode $($m.Name) (Enabled=$($m.Value), expected state $($m.State))"
      # The registry value sudo config writes and windd reads; `sudo config` itself
      # refuses to run while sudo is disabled, so it cannot leave the disabled state.
      Say "In an ELEVATED shell run:   reg add $sudoKey /v Enabled /t REG_DWORD /d $($m.Value) /f"
      $a = Read-Host 'Enter once set (or "skip" to skip this mode)'
      if ($a -match '^skip') { Rec-Measured "mode $($m.Name): skipped by the operator"; continue }
      $setting = Get-SudoReg 'setting'
      Rec-Measured "mode $($m.Name): HKLM Sudo Enabled=$setting policy=$(Get-SudoReg 'policy')"
      Rec-Check "the setting reads $($m.Value) for mode $($m.Name)" ($setting -eq $m.Value)
      $n = New-Fx
      try {
        $args1 = @("if=$img", "of=disk:$n", '--allow-fixed', '--no-elevate')
        $run = Invoke-Run -Label "sudo-$($m.Name)" -RunArgs $args1 -Redirect -Program $copy -TimeoutSec 60
        Rec-Run $run $n
        Rec-Exit ([pscustomobject]@{ Run = $run }) 2
        Rec-Check "the advice carries the $($m.State) words ('$($m.Words)')" ($run.StdErr.Contains($m.Words)) "stderr: $($run.StdErr.Trim())"
        Rec-NoLock ([pscustomobject]@{ Run = $run })
        if ($m.State -eq 'ssInline') {
          $line = ($run.StdErr -split "`r?`n" | Where-Object { $_ -match 'run: sudo ' } | Select-Object -First 1)
          if (-not $line) { Rec-Check 'a `run: sudo <command>` line was printed' $false 'run it by hand' }
          else {
            $cmdText = ($line -replace '^.*run: sudo ', '').Trim()
            Rec-Measured "printed line: $($line.Trim())"
            Say "Next: the printed command is executed through sudo in THIS console; approve sudo's UAC prompt and type the token."
            [void](Read-Host 'Press Enter to execute it')
            $sudoRun = Invoke-Run -Label 'sudo-inline' -RunArgs @($cmdText -split ' ') -Program (Join-Path ([Environment]::GetFolderPath('System')) 'sudo.exe') -TimeoutSec 420
            Rec-Measured "sudo exit code: $($sudoRun.Code)$(if ($sudoRun.TimedOut) { ' (timeout, killed)' })"
            $c = Send-Fixture 'check' @{ number = $n } 60
            if ($c.ok) {
              $h = Get-FxHash $n $imageLen
              Rec-Check 'byte-exact readback after the printed `sudo` line (SHA-256 of the first 64 MiB equals the image''s)' ($h -eq $imageHash) "disk $h image $imageHash"
            } else { Rec-Check 'fixture identity before the readback' $false $c.error }
          }
        }
      } finally { Remove-Fx $n }
      [void](Ask "mode $($m.Name)" "what windd printed, verbatim (the advice lines), and anything unexpected")
    }
  } finally {
    Say ''
    $restore = if ($before -eq 'absent') { "reg delete $sudoKey /v Enabled /f" } else { "reg add $sudoKey /v Enabled /t REG_DWORD /d $before /f" }
    Say "Restore the sudo mode that was set before (Enabled=$before): in an ELEVATED shell:  $restore"
    [void](Read-Host 'Press Enter once restored')
    Rec-Measured "sudo setting after restore: Enabled=$(Get-SudoReg 'setting') (before: $before)"
  }
}
function Row-AdminProt {
  $tam = Get-PolicyReg 'TypeOfAdminApprovalMode'
  Rec-Measured "HKLM Policies\System TypeOfAdminApprovalMode=$tam (read as: 2 = Administrator protection; the mapping is not verified here)"
  $a = Ask 'availability' 'does this host OFFER Administrator protection (Windows Security > Account protection, or the policy)? y / n / unknown'
  if ($a -notmatch '^[yY]') { Rec-Measured 'fact p: not measured; the DoD row is not available on this host'; return }
  $on = Ask 'enabled' 'is it ON now? y / n (if n, turn it on and sign in again as needed; say how you did)'
  if ($on -notmatch '^[yY]') { Rec-Measured 'fact p: not measured: the feature is offered but was not turned on'; return }
  Say 'Next: a write against a fresh fixture. Approve the dialog the way the feature asks (note how it differs), type the token.'
  [void](Read-Host 'Press Enter to start')
  $res = Invoke-DiskRun -Label 'adminprot' -Pre -Post
  Rec-Order $res
  Rec-Readback $res
  [void](Ask 'exit and outcome' 'did it succeed? the exit code and the words, verbatim')
  [void](Ask 'dialog' 'how the approval differed from the classic consent (credentials, Windows Hello, title, publisher), verbatim')
  [void](Ask 'note text' 'the `windd: running as ...` note, verbatim, or "none"')
  [void](Ask 'accounts' 'the account that approved and the account windd ran as in the child (from the note), verbatim')
}
function Row-Notes {
  Rec-Note 'fact f (docs/rfc/0009-elevation.md facts table): on the windows-2025 runner the product launcher started the child with no dialog and it attached (Actions run 46439732973, measured 2026-11-30). s5b''s rows therefore stay CI rows and are NOT mirrored here.'
  Rec-Note 'the no-desktop denial: slice s4b is done and made it the host vector tests/host/unelevated_errors.ps1 (fact i: a scheduled task is session 0 with no visible window station), not an operator row; it is not walked here.'
  Rec-Note 'ptyrun-driven rows of s5b (the typed token through a pseudo console, --break-after, a second press, parent killed) are the runner''s; this record covers the integrity crossing and the consent dialog.'
}
function Row-Other {
  if ($isAdminAccount) {
    $a = Read-Host 'This account is in the Administrators group: the over-the-shoulder case needs a STANDARD user. Continue anyway (the result is not fact o)? (y/N)'
    if ($a -notmatch '^[yY]') { Rec-Note 'stopped: the account is not a standard user'; return }
  }
  Say 'Next: a write against a fresh fixture. Approve the dialog with the dev host ADMINISTRATOR''s credentials (over the shoulder), type the token here.'
  [void](Read-Host 'Press Enter to start')
  $res = Invoke-DiskRun -Label 'other' -Pre -Post
  Rec-Exit $res 0
  Rec-Order $res
  Rec-Readback $res
  $users = @($res.Run.Trace | Where-Object { $_ -match '(^|\s)user=other(\s|$)' })
  Rec-Check 'a trace line says user=other' ($users.Count -ge 1) "lines: $($users -join ' | ')"
  [void](Ask 'note text' 'the stderr note windd printed (`windd: running as <name>; files it creates belong to that account`), verbatim')
  [void](Ask 'note names' 'which account the note names, and which account approved the dialog')
}
function Row-UZero {
  $key = 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
  $before = Get-PolicyReg 'ConsentPromptBehaviorUser'
  $setCmd = "reg add $key /v ConsentPromptBehaviorUser /t REG_DWORD /d 0 /f"
  $restoreCmd = if ($before -eq 'absent') { "reg delete $key /v ConsentPromptBehaviorUser /f" } else { "reg add $key /v ConsentPromptBehaviorUser /t REG_DWORD /d $before /f" }
  Rec-Measured "ConsentPromptBehaviorUser before: $before"
  try {
    Say ''
    Say 'In an ELEVATED shell (an administrator account) run:'
    Say "    $setCmd"
    Say 'and RESTORE it afterwards. If this script dies, still run:'
    Say "    $restoreCmd"
    [void](Read-Host 'Press Enter once the value is 0')
    $now = Get-PolicyReg 'ConsentPromptBehaviorUser'
    Rec-Measured "ConsentPromptBehaviorUser now: $now"
    if ($now -ne '0') { Rec-Measured "fact u: not measured: the value is $now, not 0"; return }
    Say 'Next: a write against a fresh fixture. NO dialog is expected (auto-deny). If one appears, decline it.'
    [void](Read-Host 'Press Enter to start')
    $res = Invoke-DiskRun -Label 'uzero' -Redirect -Extra @('--yes')
    Rec-Measured "exit code and stderr are above (windd should print the refused-by-policy words with Win32 code 1223; 'the elevation prompt was declined' would mean the policy read did not hold)"
    Rec-Check 'stderr holds the policy words (`refused by policy`)' ($res.Run.StdErr -match 'refused by policy') "stderr: $($res.Run.StdErr.Trim())"
    Rec-NoLock $res
    [void](Ask 'dialog' 'did any dialog appear? y / n, and what you saw')
    [void](Ask 'words' 'the words windd printed, verbatim, and the code if it printed one')
  } finally {
    Say ''
    Say 'RESTORE the value now, from the elevated shell:'
    Say "    $restoreCmd"
    [void](Read-Host 'Press Enter once restored')
    $after = Get-PolicyReg 'ConsentPromptBehaviorUser'
    Rec-Check 'ConsentPromptBehaviorUser is restored' ($after -eq $before) "before $before after $after"
    if ($after -ne $before) { Write-Host "WARNING: the value is not what it was. Run: $restoreCmd" }
  }
}
function Row-Share {
  $unc = (Read-Host 'a UNC share you can reach with explicit credentials, e.g. \\host\share (Enter to skip)').Trim().TrimEnd('\')
  if (-not $unc) { Rec-Measured 'fact k (credentials): skipped by the operator'; return }
  $file = (Read-Host "the UNC path of a readable file on that share, at least 1 MiB, e.g. $unc\file.bin").Trim()
  $user = (Read-Host "user for $unc, as DOMAIN\user or host\user").Trim()
  if (-not $file -or -not $user) { Rec-Measured 'fact k (credentials): not measured: no file or user given'; return }
  $net = Join-Path ([Environment]::GetFolderPath('System')) 'net.exe'
  & $net use $unc "/user:$user" '*'
  $nu = $LASTEXITCODE
  Rec-Measured "net use $unc /user:$user exit=$nu (the password was typed at the console and is not recorded)"
  if ($nu -ne 0) { Rec-Measured 'fact k (credentials): not measured: net use failed'; return }
  try {
    $fi = Get-Item -LiteralPath $file -ErrorAction Stop
    $len = [long][Math]::Min($fi.Length, $imageLen)
    $fs = [IO.File]::OpenRead($file)
    try { $buf = New-Object byte[] $len; $got = 0; while ($got -lt $len) { $r = $fs.Read($buf, $got, [int][Math]::Min(1MB, $len - $got)); if ($r -le 0) { throw 'short read of the share file' }; $got += $r } } finally { $fs.Dispose() }
    $fh = Get-BytesHash $buf
    Rec-Measured "the parent reads $file : $($fi.Length) bytes, first $len bytes SHA-256 $fh"
    Say 'Next: windd with if=<that UNC path>; the elevated child reads it in its own logon session: does it authenticate (as which account), or fail?'
    [void](Read-Host 'Press Enter to start')
    $n = New-Fx
    try {
      $run = Invoke-Run -Label 'share' -RunArgs @("if=$file", "of=disk:$n", '--allow-fixed', "count=$([long]($len / 512))", 'bs=512') -TimeoutSec 420
      Rec-Run $run $n
      $c = Send-Fixture 'check' @{ number = $n } 60
      if ($c.ok) { $h = Get-FxHash $n $len; Rec-Check "the disk's first $len bytes equal the share file's" ($h -eq $fh) "disk $h file $fh" }
    } finally { Remove-Fx $n }
    [void](Ask 'which account' 'did the elevated child read the share? What does that say about the account it authenticated as (fact k)? Verbatim, including any error text')
  } finally { & $net use $unc /delete /y 2>&1 | Out-Null; Rec-Measured "net use $unc deleted" }
}

# ---------------------------------------------------------------- the walk
$needsFixture = @($selected | Where-Object { $_ -ne 'notes' }).Count -gt 0
$exitCode = 0
try {
  if ($needsFixture) { Start-FixtureService }
  foreach ($id in $selected) {
    Start-Row $id
    try {
      switch ($id) {
        'dialog' { Row-Dialog }
        'ctrlc-prompt' { Row-CtrlcPrompt }
        'ctrlc-mid' { Row-CtrlcMid }
        'ctrlc-dialog-approve' { Invoke-CtrlcDialog 'approve' }
        'ctrlc-dialog-decline' { Invoke-CtrlcDialog 'decline' }
        'declined' { Row-Declined }
        'stderr' { Row-Stderr }
        'closewin' { Row-CloseWin }
        'motw' { Row-Motw }
        'mapped-operand' { Row-MappedOperand }
        'mapped-cwd' { Row-MappedCwd }
        'failure-codes' { Row-FailureCodes }
        'sudo' { Row-Sudo }
        'adminprot' { Row-AdminProt }
        'notes' { Row-Notes }
        'other' { Row-Other }
        'uzero' { Row-UZero }
        'share' { Row-Share }
      }
      Finish-Row
    } catch {
      Rec "- row aborted: $($_.Exception.Message)"
      Rec ''
      Say "row $id aborted: $($_.Exception.Message)"
      $exitCode = 1
    }
  }
  Rec '### script checks, summary'
  Rec ''
  $differs = @($script:checks | Where-Object { $_ -match ' : DIFFERS' })
  Rec "- checks recorded: $($script:checks.Count); DIFFERS: $($differs.Count)"
  foreach ($d in $differs) { Rec "  - $d" }
  Rec '- the verdicts above are the operator''s; this summary decides nothing.'
  Rec ''
  Say ''
  Say "checks: $($script:checks.Count), DIFFERS: $($differs.Count); record: $Out"
} finally {
  if ($StopFixture) { try { [void](Send-Fixture 'stop' @{} 20) } catch { } }
  elseif ($needsFixture) { Say "fixture service left running (it ends after its idle time); stop it with -StopFixture on the last run, or close its window." }
  $writer.Dispose()
  Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
exit $exitCode
