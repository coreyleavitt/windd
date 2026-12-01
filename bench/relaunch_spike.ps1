# relaunch_spike.ps1 - RFC-0009 s2: the parent half of the attached-relaunch
# spike. Run it UNELEVATED (medium IL): it relaunches bin\bench\attachspike.exe
# through ShellExecuteExW `runas`, hidden, with its own pid and std handle
# values (0 for a console handle), a chosen cwd and WINDD_TRACE set, holds a
# Ctrl+C handler that returns TRUE, waits, and prints the child's exit code
# and the facts the child logged. The UAC dialog is the operator's.
#
#   pwsh -NoProfile -File bench\relaunch_spike.ps1            (conhost, Windows Terminal)
#   bin\ptyrun.exe --answer-on "type a line" --answer hello --ctrl-c-after 5 -- pwsh -NoProfile -File bench\relaunch_spike.ps1
#
# Facts (RFC-0009 facts table): a attach and console I/O, b Ctrl+C reaches the
# child (exit 4) and the parent survives, c the hidden launch and a declined
# dialog (1223), d a redirected handle pulled by value, e cwd and env.
[CmdletBinding()]
param(
  [string] $Exe = (Join-Path $PSScriptRoot '..\bin\bench\attachspike.exe'),
  [string] $Cwd = (Join-Path ([System.IO.Path]::GetTempPath()) 'attachspike-cwd'),
  [string] $Label = 'run',
  [ValidateSet('','wire','env','o')] [string] $Probe = '',
  # RFC-0009 s1-probe-o: `-Probe o` (bench/relaunch_o.ps1), from a standard-user account; -Control is its unelevated smoke.
  # RFC-0009 s1-probe-env: `-Probe env -Fact w|v|i|n|r|all` (bench/relaunch_env.ps1).
  # The rest are internal to those facts: -Inner (the task or the console side), -OutFile,
  # -RunDir, -NoElevate, and for r -Vector pty|conhost|wt|all and -Control (unelevated child).
  [ValidateSet('','w','v','i','n','r','all')] [string] $Fact = '',
  [switch] $Inner, [switch] $NoElevate, [switch] $Control,
  [string] $OutFile = '', [string] $RunDir = '',
  [ValidateSet('','pty','conhost','wt','all')] [string] $Vector = '',
  # RFC-0009 s1-probe-ct: one run of attachspike's --session-line under ConPTY
  # in the container, through dev.ps1 (a record, not a test).
  [switch] $Container,
  # RFC-0009 s1-probe-runner: the windows-2025 runner (elevated, UAC off), run by the
  # host.yml probe step. -Runner is the outer half (ptyrun and the session lines);
  # -Runner -Inner is the parent that ptyrun starts, so the child has a console to attach to.
  [switch] $Runner,
  [string] $Ptyrun = (Join-Path $PSScriptRoot '..\bin\ptyrun.exe')
)
$ErrorActionPreference = 'Stop'
if ($Container) {
  & (Join-Path $PSScriptRoot '..\dev.ps1') test (Join-Path $PSScriptRoot 'container_session.nim')
  exit $LASTEXITCODE
}
$Exe = (Resolve-Path -LiteralPath $Exe).Path
New-Item -ItemType Directory -Force $Cwd | Out-Null
$env:WINDD_TRACE = 'C:\from-parent\trace.txt'

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class RelaunchSpike {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  public struct SEI {
    public int cbSize; public uint fMask; public IntPtr hwnd;
    public string lpVerb; public string lpFile; public string lpParameters; public string lpDirectory;
    public int nShow; public IntPtr hInstApp; public IntPtr lpIDList; public string lpClass;
    public IntPtr hkeyClass; public uint dwHotKey; public IntPtr hIconOrMonitor; public IntPtr hProcess;
  }
  [DllImport("shell32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool ShellExecuteExW(ref SEI sei);
  [DllImport("kernel32.dll")] static extern IntPtr GetStdHandle(int n);
  [DllImport("kernel32.dll")] static extern uint GetFileType(IntPtr h);
  [DllImport("kernel32.dll")] static extern uint WaitForSingleObject(IntPtr h, uint ms);
  [DllImport("kernel32.dll")] static extern bool GetExitCodeProcess(IntPtr h, out uint code);
  public delegate bool Handler(uint t);
  [DllImport("kernel32.dll")] static extern bool SetConsoleCtrlHandler(Handler h, bool add);
  static Handler keep;
  public static int CtrlSeen;
  static bool OnCtrl(uint t) { CtrlSeen++; return true; }
  public static long LaunchMs = -1;
  public static string StdValues() {
    var parts = new string[3];
    int[] ids = { -10, -11, -12 };
    for (int i = 0; i < 3; i++) {
      IntPtr h = GetStdHandle(ids[i]);
      parts[i] = (h == IntPtr.Zero || h == new IntPtr(-1) || GetFileType(h) == 2) ? "0" : h.ToInt64().ToString();
    }
    return string.Join(" ", parts);
  }
  // RFC-0009 s1-probe-wire: one launch, bounded wait.
  // Returns "ok=<bool> err=<GetLastError> launchms=<n> totalms=<n> exit=<code|timeout|->".
  public static string Try(string exe, string args, string dir, uint waitMs) {
    var s = new SEI();
    s.cbSize = Marshal.SizeOf(typeof(SEI));
    s.fMask = 0x40 | 0x100;
    s.lpVerb = "runas"; s.lpFile = exe; s.lpParameters = args; s.lpDirectory = dir;
    s.nShow = 0;
    var sw = System.Diagnostics.Stopwatch.StartNew();
    bool ok = ShellExecuteExW(ref s);
    int err = ok ? 0 : Marshal.GetLastWin32Error();
    long launchMs = sw.ElapsedMilliseconds;
    string exit = "-";
    if (ok) {
      uint w = WaitForSingleObject(s.hProcess, waitMs);
      if (w == 0) { uint code; GetExitCodeProcess(s.hProcess, out code); exit = code.ToString(); }
      else exit = "timeout";
    }
    return "ok=" + ok + " err=" + err + " launchms=" + launchMs + " totalms=" + sw.ElapsedMilliseconds + " exit=" + exit;
  }
  [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern IntPtr CreateFileW(string n, uint access, uint share, IntPtr sa, uint disp, uint flags, IntPtr t);
  [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
  [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern uint QueryDosDeviceW(string n, System.Text.StringBuilder b, uint max);
  public static string OpenTest(string path) {
    IntPtr h = CreateFileW(path, 0x80, 7, IntPtr.Zero, 3, 0x02000000, IntPtr.Zero);
    if (h == new IntPtr(-1)) return "open=false err=" + Marshal.GetLastWin32Error();
    CloseHandle(h);
    return "open=true err=0";
  }
  public static string DosDevice(string letter) {
    var b = new System.Text.StringBuilder(2048);
    uint n = QueryDosDeviceW(letter + ":", b, 2048);
    return n == 0 ? "err " + Marshal.GetLastWin32Error() : b.ToString();
  }
  public static string Run(string exe, string args, string dir) {
    keep = OnCtrl;
    SetConsoleCtrlHandler(keep, true);
    var s = new SEI();
    s.cbSize = Marshal.SizeOf(typeof(SEI));
    s.fMask = 0x40 | 0x100;            // SEE_MASK_NOCLOSEPROCESS | SEE_MASK_NOASYNC
    s.lpVerb = "runas"; s.lpFile = exe; s.lpParameters = args; s.lpDirectory = dir;
    s.nShow = 0;                        // SW_HIDE
    var sw = System.Diagnostics.Stopwatch.StartNew();
    bool launched = ShellExecuteExW(ref s);
    LaunchMs = sw.ElapsedMilliseconds;
    if (!launched) return "launch-failed " + Marshal.GetLastWin32Error();
    WaitForSingleObject(s.hProcess, 0xFFFFFFFF);
    uint code; GetExitCodeProcess(s.hProcess, out code);
    return "exit " + code;
  }
}
'@

function Get-Reg($name) {
  $v = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' -Name $name -ErrorAction SilentlyContinue
  if ($null -eq $v) { 'absent' } else { $v.$name }
}

function Invoke-WireProbe {
  $out = New-Object System.Collections.Generic.List[string]
  function Say($t) { $out.Add($t); Write-Host $t }
  $ub = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').UBR
  Say "env: os=$([Environment]::OSVersion.Version).$ub terminal=$(if ($env:WT_SESSION) {'Windows Terminal'} else {'conhost-or-other'}) host=$($Host.Name)"
  foreach ($n in 'EnableLUA','ConsentPromptBehaviorAdmin','ConsentPromptBehaviorUser','PromptOnSecureDesktop','EnableLinkedConnections') {
    Say "reg: $n=$(Get-Reg $n)"
  }
  $myUser = [Security.Principal.WindowsIdentity]::GetCurrent()
  Say "parent: pid=$PID sid=$($myUser.User.Value)"

  # k: letters made in this unelevated shell
  $made = @()
  $used = (Get-PSDrive -PSProvider FileSystem).Name
  $free = [char[]](90..68) | Where-Object { $used -notcontains [string]$_ -and -not (Test-Path "$($_):\") }
  $sub = [string]$free[0]
  $subDir = Join-Path ([System.IO.Path]::GetTempPath()) 'attachspike-subst'
  New-Item -ItemType Directory -Force $subDir | Out-Null
  $mapped = $null
  try {
    & subst.exe "$($sub):" $subDir | Out-Null
    if (Test-Path "$($sub):\") { $made += $sub; Say "k: subst $($sub): -> $subDir" } else { Say "k: subst $($sub): not created" }
    $share = $null
    $nv = (& net.exe view '\\localhost' 2>&1) | Out-String
    foreach ($ln in ($nv -split "`r?`n")) {
      if ($ln -match '^(\S+)\s+Disk\b') { $share = $Matches[1]; break }
    }
    if ($share -and (Test-Path "\\localhost\$share")) {
      $ml = [string]$free[1]
      & net.exe use "$($ml):" "\\localhost\$share" 2>&1 | Out-Null
      if (Test-Path "$($ml):\") { $mapped = $ml; $made += $ml; Say "k: mapped $($ml): -> \\localhost\$share" }
      else { Say "k: mapped half not measured: net use of \\localhost\$share failed" }
    } else {
      Say "k: mapped half not measured: no SMB disk share reachable without admin rights (net view \\localhost shows none)"
    }
    $letters = @('C') + $made
    foreach ($l in $letters) {
      Say ("k: parent letter $($l): dosdevice=[$([RelaunchSpike]::DosDevice($l))] globalroot " +
           [RelaunchSpike]::OpenTest("\\?\GLOBALROOT\GLOBAL??\$($l):\") + " global " +
           [RelaunchSpike]::OpenTest("\\?\Global\$($l):\") + " plain " + [RelaunchSpike]::OpenTest("$($l):\"))
    }

    # q vectors
    $uml = [string][char]0xFC; $jp = ([string][char]0x65E5) + [char]0x672C; $emo = [char]::ConvertFromUtf32(0x1F600)
    $vec = '%1 %* %TEMP% "C:\a b\" "quoted with spaces" caf' + $uml + '-' + $jp + '-' + $emo
    $lettersArg = ($letters -join '')
    $prefix = "--probe-wire $PID $lettersArg $vec"
    $quotedExe = '"' + $Exe + '"'

    # m, then A: whole line (quoted exe + space + parameters) of exactly $total UTF-16 units
    $wait = 300000
    $aTotal = $null
    foreach ($total in 32768, 32767, 32766, 32760, 32700, 32000, 30000, 16000) {
      $padLen = $total - ($quotedExe.Length + 1 + $prefix.Length + 1)
      $params = $prefix + ' ' + ('x' * $padLen)
      $line = $quotedExe + ' ' + $params
      if ($line.Length -ne $total) { throw "line length $($line.Length) != $total" }
      if ($total -eq 32768) { Write-Host "parent: length probe m at $total units (expected to fail with no prompt)" }
      else { Write-Host "parent: launch A at $total units: approve the UAC prompt if it appears" }
      $r = [RelaunchSpike]::Try($Exe, $params, $Cwd, $wait)
      Say "m: line=$total units: $r"
      if ($r -match 'ok=True') { $aTotal = $total; $aParams = $params; $aLine = $line; $aRes = $r; break }
      if ($total -ne 32768 -and $r -match 'err=1223' -and $r -match 'launchms=(d{4,})') {
        Write-Host 'parent: dialog declined (1223); retrying this launch once'
        $r = [RelaunchSpike]::Try($Exe, $params, $Cwd, $wait)
        Say "m: line=$total units (retry): $r"
        if ($r -match 'ok=True') { $aTotal = $total; $aParams = $params; $aLine = $line; $aRes = $r; break }
        Say 'BLOCKER: declined twice'; return $out
      }
    }
    if (-not $aTotal) { Say 'BLOCKER: no length launched'; return $out }
    Say "A: launched at $aTotal units: $aRes"

    # q, l, t, k: compare the child's logs
    $dir = Split-Path -Parent $Exe
    $bin = Join-Path $dir "attachspike-$PID-cmdline.bin"
    if (Test-Path -LiteralPath $bin) {
      $got = [System.Text.Encoding]::Unicode.GetString([IO.File]::ReadAllBytes($bin))
      $exact = $got -ceq $aLine
      Say "q: child cmdline units=$($got.Length) passed units=$($aLine.Length) equal-to-quoted-exe+params=$exact endswith-params=$($got.EndsWith($aParams, [StringComparison]::Ordinal)) startswith-quoted-exe=$($got.StartsWith($quotedExe, [StringComparison]::Ordinal))"
      if (-not $exact) {
        $n = [Math]::Min($got.Length, $aLine.Length); $i = 0
        while ($i -lt $n -and $got[$i] -ceq $aLine[$i]) { $i++ }
        $lo = [Math]::Max(0, $i - 20)
        Say "q: first difference at index $i; child=[$($got.Substring($lo, [Math]::Min(80, $got.Length - $lo)))] passed=[$($aLine.Substring($lo, [Math]::Min(80, $aLine.Length - $lo)))]"
      }
      $vi = $got.IndexOf($vec, [StringComparison]::Ordinal)
      Say "q: vector present verbatim in child line=$($vi -ge 0) index=$vi"
    } else { Say 'q: no child cmdline log' }
    $wl = Join-Path $dir "attachspike-$PID-wire.log"
    if (Test-Path -LiteralPath $wl) {
      $lines = Get-Content -LiteralPath $wl
      $lines | ForEach-Object { Say "child: $_" }
      $tu = ($lines | Where-Object { $_ -like 'tokenuser=*' }) -replace '^tokenuser=(\S+).*', '$1'
      Say "t: child sid=$tu parent sid=$($myUser.User.Value) equal=$($tu -ceq $myUser.User.Value)"
      $pp = ($lines | Where-Object { $_ -like 'ntstatus=*' }) -replace '.*\sppid=(\d+)\s.*', '$1'
      Say "l: child parent pid=$pp caller pid=$PID equal=$($pp -eq [string]$PID)"
    } else { Say 'no child wire log' }

    # j: Zone.Identifier-tagged copy
    $tagDir = Join-Path ([System.IO.Path]::GetTempPath()) 'attachspike-tagged'
    New-Item -ItemType Directory -Force $tagDir | Out-Null
    $tagExe = Join-Path $tagDir 'attachspike-tagged.exe'
    Copy-Item -LiteralPath $Exe -Destination $tagExe -Force
    Set-Content -LiteralPath $tagExe -Stream Zone.Identifier -Value "[ZoneTransfer]`r`nZoneId=3"
    Say "j: tag present: $((Get-Content -LiteralPath $tagExe -Stream Zone.Identifier) -join ' ')"
    Write-Host 'parent: launch B, a Zone.Identifier-tagged exe. WATCH for any security-warning or SmartScreen dialog besides the UAC consent, and say whether one appeared.'
    $rb = [RelaunchSpike]::Try($tagExe, '--version', $Cwd, $wait)
    if ($rb -match 'err=1223') {
      Write-Host 'parent: dialog declined (1223); retrying once'
      $rb = [RelaunchSpike]::Try($tagExe, '--version', $Cwd, $wait)
    }
    Say "j: launch B: $rb (extra dialog: operator to confirm)"
  } finally {
    foreach ($l in $made) {
      if ($l -eq $mapped) { & net.exe use "$($l):" /delete /y 2>&1 | Out-Null } else { & subst.exe "$($l):" /d 2>&1 | Out-Null }
    }
    Remove-Item -LiteralPath (Join-Path ([System.IO.Path]::GetTempPath()) 'attachspike-tagged') -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $subDir -Recurse -Force -ErrorAction SilentlyContinue
    Say "cleanup: removed letters $($made -join ',') and the tagged copy"
  }
  return $out
}

if ($Probe -eq 'env') {
  $SpikeScript = $PSCommandPath
  . (Join-Path $PSScriptRoot 'relaunch_env.ps1')
  Invoke-EnvProbe
  exit 0
}

if ($Probe -eq 'o') {
  . (Join-Path $PSScriptRoot 'relaunch_env.ps1')   # Test-Elevated and the EnvProbe launch helpers
  . (Join-Path $PSScriptRoot 'relaunch_o.ps1')
  Invoke-OProbe
  exit 0
}

if ($Probe -eq 'wire') {
  $res = Invoke-WireProbe
  $res | Set-Content -LiteralPath (Join-Path (Split-Path -Parent $Exe) "relaunch-wire-$PID.txt")
  exit 0
}

if ($Runner) {
  $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
  if ($Inner) {
    # The parent under ptyrun: one relaunch by `runas`, hidden, then the checks on what the child logged.
    $std = [RelaunchSpike]::StdValues()
    Write-Host "runner-inner: pid $PID std $std admin=$isAdmin"
    $result = [RelaunchSpike]::Run($Exe, "--spike-attach $PID $std", $Cwd)
    Write-Host "runner-inner: child $result launchms=$([RelaunchSpike]::LaunchMs) parentctrl=$([RelaunchSpike]::CtrlSeen)"
    $childLog = Join-Path (Split-Path -Parent $Exe) "attachspike-$PID.log"
    $lines = if (Test-Path -LiteralPath $childLog) { @(Get-Content -LiteralPath $childLog) } else { @() }
    $lines | ForEach-Object { Write-Host "runner-child: $_" }
    $started = ($result -notlike 'launch-failed*')
    $attached = [bool]($lines | Where-Object { $_ -match '^attach=1(\s|$)' })
    $typed = [bool]($lines | Where-Object { $_ -match 'read ok=1.*text=\[hello\]' })
    Write-Host "runner-inner: started=$started attached=$attached typedread=$typed"
    if ($started -and $attached) { Write-Host 'RUNNER-INNER: PASS'; exit 0 }
    Write-Host 'RUNNER-INNER: FAIL'; exit 1
  }
  $fail = @()
  $ver = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').UBR
  Write-Host "runner: os=$([Environment]::OSVersion.Version).$ver admin=$isAdmin pid=$PID EnableLUA=$(Get-Reg 'EnableLUA') ConsentPromptBehaviorAdmin=$(Get-Reg 'ConsentPromptBehaviorAdmin')"
  if (-not $isAdmin) { Write-Host 'runner: not elevated; the mode needs an elevated shell'; Write-Host 'RELAUNCH-RUNNER: FAIL'; exit 1 }
  $Ptyrun = (Resolve-Path -LiteralPath $Ptyrun).Path

  # s, host-gate shape: redirected handles, as host.yml starts each host script.
  $o = Join-Path $Cwd 'session-host.out.txt'; $e = Join-Path $Cwd 'session-host.err.txt'
  $p = Start-Process -FilePath $Exe -ArgumentList '--session-line' -NoNewWindow -PassThru `
    -RedirectStandardOutput $o -RedirectStandardError $e
  $null = $p.Handle
  $null = $p.WaitForExit(60000)
  Write-Host "runner: s host-gate shape: exit=$($p.ExitCode)"
  foreach ($f in @($o, $e)) { if (Test-Path $f) { Get-Content -LiteralPath $f | ForEach-Object { if ($_.Trim()) { Write-Host "runner-s-host: $_" } } } }
  if ($p.ExitCode -ne 0) { $fail += 's-host' }

  # s, under ptyrun.
  $sp = & $Ptyrun --timeout 60 -- $Exe --session-line | Out-String
  $spCode = $LASTEXITCODE
  Write-Host "runner: s under ptyrun: exit=$spCode"
  ($sp -split "`r?`n") | ForEach-Object { if ($_.Trim()) { Write-Host "runner-s-pty: $($_.Trim())" } }
  if ($spCode -ne 0) { $fail += 's-pty' }

  # f: the relaunch, the parent under ptyrun so the child can attach to its console.
  $pw = (Get-Command pwsh).Source
  $fo = & $Ptyrun --timeout 170 --answer-on 'type a line' --answer hello --ctrl-c-on 'tick 3 bytes' -- `
    $pw -NoProfile -File $PSCommandPath -Runner -Inner -Exe $Exe -Cwd $Cwd | Out-String
  $fCode = $LASTEXITCODE
  Write-Host "runner: f under ptyrun: exit=$fCode"
  ($fo -split "`r?`n") | ForEach-Object { if ($_.Trim()) { Write-Host "runner-f: $($_.Trim())" } }
  if ($fCode -ne 0 -or $fo -notmatch 'RUNNER-INNER: PASS') { $fail += 'f' }

  if ($fail.Count -eq 0) { Write-Host 'RELAUNCH-RUNNER: PASS'; exit 0 }
  Write-Host "failed: $($fail -join ', ')"
  Write-Host 'RELAUNCH-RUNNER: FAIL'
  exit 1
}

$std = [RelaunchSpike]::StdValues()
Write-Host "parent: pid $PID std $std cwd-for-child $Cwd"
$result = [RelaunchSpike]::Run($Exe, "--spike-attach $PID $std", $Cwd)
Write-Host "parent: survived the wait; child $result; ctrl events seen by parent $([RelaunchSpike]::CtrlSeen)"
$childLog = Join-Path (Split-Path -Parent $Exe) "attachspike-$PID.log"
$summary = @("label=$Label", "std=$std", "result=$result", "parentctrl=$([RelaunchSpike]::CtrlSeen)")
if (Test-Path -LiteralPath $childLog) { $summary += Get-Content -LiteralPath $childLog }
else { $summary += 'no child log' }
$summary | ForEach-Object { Write-Host "  $_" }
$summary | Set-Content -LiteralPath (Join-Path (Split-Path -Parent $Exe) "relaunch-$Label-$PID.txt")
