# relaunch_env.ps1 - RFC-0009 s1-probe-env: dot-sourced by relaunch_spike.ps1
# for `-Probe env -Fact w|v|i|n|r|all`. Every wait is bounded.
#   w  a Break handler across FreeConsole + AttachConsole        (no operator)
#   v  does a pending consent dialog time out by itself          (leave it unanswered, up to 20 min)
#   i  runas from a scheduled task with no interactive desktop   (may need one elevated launch)
#   n  hwnd = GetConsoleWindow(): foreground or flashing button  (operator, interactive)
#   r  close delivery with an attached child                     (relaunch_env_r.ps1; operator for the WT tab)
# `all` runs w and i. Results print and go to bin\bench\relaunch-env-<fact>-<pid>.txt.

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
public class SpikeProc { public int Pid; public IntPtr H; }
public static class EnvProbe {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  public struct SEI {
    public int cbSize; public uint fMask; public IntPtr hwnd;
    public string lpVerb; public string lpFile; public string lpParameters; public string lpDirectory;
    public int nShow; public IntPtr hInstApp; public IntPtr lpIDList; public string lpClass;
    public IntPtr hkeyClass; public uint dwHotKey; public IntPtr hIconOrMonitor; public IntPtr hProcess;
  }
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  struct SI {
    public int cb; public string r; public string desk; public string title;
    public int x, y, xs, ys, xc, yc, fill; public int flags; public short show; public short cbr;
    public IntPtr r2, hin, hout, herr;
  }
  [StructLayout(LayoutKind.Sequential)] struct PI { public IntPtr hp, ht; public int pid, tid; }
  [DllImport("shell32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool ShellExecuteExW(ref SEI s);
  [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern bool CreateProcessW(string app, StringBuilder cmd, IntPtr pa, IntPtr ta, bool inh, uint fl, IntPtr env, string dir, ref SI si, out PI pi);
  [DllImport("kernel32.dll")] static extern IntPtr GetConsoleWindow();
  [DllImport("kernel32.dll")] static extern bool GetConsoleMode(IntPtr h, out uint m);
  [DllImport("kernel32.dll")] static extern IntPtr GetStdHandle(int n);
  [DllImport("kernel32.dll")] static extern uint GetFileType(IntPtr h);
  [DllImport("kernel32.dll")] static extern bool ProcessIdToSessionId(int pid, out int sid);
  [DllImport("kernel32.dll")] static extern int GetCurrentProcessId();
  [DllImport("kernel32.dll")] static extern int GetProcessId(IntPtr h);
  [DllImport("kernel32.dll")] static extern uint WaitForSingleObject(IntPtr h, uint ms);
  [DllImport("kernel32.dll")] static extern bool GetExitCodeProcess(IntPtr h, out uint c);
  [DllImport("kernel32.dll")] static extern bool TerminateProcess(IntPtr h, uint c);
  [DllImport("user32.dll")] static extern IntPtr GetProcessWindowStation();
  [DllImport("user32.dll")] static extern IntPtr GetThreadDesktop(int tid);
  [DllImport("kernel32.dll")] static extern int GetCurrentThreadId();
  [DllImport("user32.dll", CharSet = CharSet.Unicode)]
  static extern bool GetUserObjectInformationW(IntPtr h, int idx, StringBuilder b, int n, out int need);
  [DllImport("user32.dll")] static extern bool GetUserObjectInformationW(IntPtr h, int idx, ref uint flags, int n, out int need);
  [DllImport("user32.dll")] public static extern bool PostMessageW(IntPtr h, uint msg, IntPtr w, IntPtr l);
  public static IntPtr ConsoleWindow() { return GetConsoleWindow(); }
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassNameW(IntPtr h, System.Text.StringBuilder b, int n);
  public static string ConsoleClass() { var h = GetConsoleWindow(); if (h == IntPtr.Zero) return "none"; var b = new System.Text.StringBuilder(256); GetClassNameW(h, b, 256); return b.ToString(); }
  public static int Pid() { return GetCurrentProcessId(); }
  // CREATE_NEW_CONSOLE (0x10), SW_HIDE or SW_SHOWNORMAL: a child with a console of its own.
  public static SpikeProc StartNewConsole(string cmdline, string dir, bool hide) {
    var si = new SI(); si.cb = Marshal.SizeOf(typeof(SI));
    if (hide) { si.flags = 1; si.show = 0; }
    PI pi;
    if (!CreateProcessW(null, new StringBuilder(cmdline), IntPtr.Zero, IntPtr.Zero, false, 0x10, IntPtr.Zero, dir, ref si, out pi))
      throw new Exception("CreateProcessW failed " + Marshal.GetLastWin32Error());
    var p = new SpikeProc(); p.Pid = pi.pid; p.H = pi.hp; return p;
  }
  // exit code, or -1 on timeout
  public static long Wait(SpikeProc p, uint ms) {
    if (WaitForSingleObject(p.H, ms) != 0) return -1;
    uint c; GetExitCodeProcess(p.H, out c); return c;
  }
  public static void Kill(SpikeProc p) { TerminateProcess(p.H, 1); }
  static string Name(IntPtr h) {
    var b = new StringBuilder(256); int need;
    return GetUserObjectInformationW(h, 2, b, 512, out need) ? b.ToString() : "?";
  }
  public static string Context() {
    int sid; ProcessIdToSessionId(GetCurrentProcessId(), out sid);
    IntPtr ws = GetProcessWindowStation(); uint fl = 0; int need;
    bool ok = GetUserObjectInformationW(ws, 1, ref fl, 12, out need);
    uint m; string t = "";
    foreach (int n in new int[] { -10, -11, -12 }) {
      IntPtr h = GetStdHandle(n);
      t += (n == -10 ? "stdin" : n == -11 ? "stdout" : "stderr") + "=" +
           (h == IntPtr.Zero ? "null" : h == (IntPtr)(-1) ? "invalid" : "type" + GetFileType(h) + (GetConsoleMode(h, out m) ? "/console" : "")) + " ";
    }
    return "session=" + sid + " winsta=" + Name(ws) + " winstaVisible=" + (ok && (fl & 1) != 0) +
           " desktop=" + Name(GetThreadDesktop(GetCurrentThreadId())) +
           " consoleWindow=" + (GetConsoleWindow() == IntPtr.Zero ? "NULL" : "present") + " " + t +
           "userInteractive=" + Environment.UserInteractive;
  }
  // ShellExecuteExW `runas` on a worker thread (it blocks while a dialog is up). Returns
  // "ok=.. err=.. launchms=.. exit=.." or "pending-after-<ms>" when it has not returned by totalMs.
  public static string Launch(string exe, string args, string dir, IntPtr hwnd, uint childWaitMs, uint totalMs) {
    string res = null; var sw = System.Diagnostics.Stopwatch.StartNew();
    var th = new Thread(() => {
      var s = new SEI(); s.cbSize = Marshal.SizeOf(typeof(SEI)); s.fMask = 0x40 | 0x100; s.hwnd = hwnd;
      s.lpVerb = "runas"; s.lpFile = exe; s.lpParameters = args; s.lpDirectory = dir; s.nShow = 0;
      bool ok = ShellExecuteExW(ref s);
      int err = ok ? 0 : Marshal.GetLastWin32Error(); long ms = sw.ElapsedMilliseconds; string exit = "-";
      if (ok) {
        if (WaitForSingleObject(s.hProcess, childWaitMs) == 0) { uint c; GetExitCodeProcess(s.hProcess, out c); exit = c.ToString(); }
        else exit = "child-timeout";
      }
      res = "ok=" + ok + " err=" + err + " launchms=" + ms + " exit=" + exit;
    });
    th.IsBackground = true; th.Start();
    if (!th.Join((int)totalMs)) return "pending-after-" + sw.ElapsedMilliseconds + "ms (ShellExecuteExW had not returned)";
    return res;
  }
}
'@

# By the console window's class, not WT_SESSION: `conhost.exe pwsh ...` started from a
# Windows Terminal tab inherits WT_SESSION, so the variable labelled both of fact n's
# runs (2026-11-30) Windows Terminal.
function Get-Terminal {
  switch ([EnvProbe]::ConsoleClass()) {
    'PseudoConsoleWindow' { 'Windows Terminal (ConPTY)' }
    'ConsoleWindowClass' { 'conhost' }
    default { "other ($_)" }
  }
}
function Get-EnvLine {
  $ub = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').UBR
  "env: build=$([Environment]::OSVersion.Version.Build).$ub terminal=$(Get-Terminal) EnableLUA=$(Get-Reg EnableLUA) ConsentPromptBehaviorAdmin=$(Get-Reg ConsentPromptBehaviorAdmin) PromptOnSecureDesktop=$(Get-Reg PromptOnSecureDesktop)"
}
function Test-Elevated {
  ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
function Save-EnvResult($fact, $lines) {
  $f = Join-Path (Split-Path -Parent $Exe) "relaunch-env-$fact-$PID.txt"
  $lines | Set-Content -LiteralPath $f
  Write-Host "results: $f"
}

# w: handler registered before FreeConsole + AttachConsole(A); events sent after the switch.
function Invoke-FactW {
  $out = New-Object System.Collections.Generic.List[string]
  $out.Add((Get-EnvLine))
  $dir = Join-Path ([IO.Path]::GetTempPath()) "envspike-w-$PID"
  New-Item -ItemType Directory -Force $dir | Out-Null
  try {
    foreach ($delivery in 'self', 'holder') {
      foreach ($mode in 'plain', 'ignore', 'late') { foreach ($ev in 'break', 'ctrlc') {
        $log = Join-Path $dir "w-$mode-$delivery-$ev.log"; $flag = Join-Path $dir "w-$mode-$delivery-$ev.flag"
        $a = [EnvProbe]::StartNewConsole("`"$Exe`" --hold 25000 `"$log`" `"$flag`"", $dir, $true)
        Start-Sleep -Milliseconds 700
        $c = [EnvProbe]::StartNewConsole("`"$Exe`" --probe-w $($a.Pid) $mode $delivery $ev `"$log`" `"$flag`"", $dir, $true)
        $code = [EnvProbe]::Wait($c, 20000)
        if ($code -eq -1) { [EnvProbe]::Kill($c); $out.Add("w: $mode/$delivery child TIMED OUT (killed)") }
        Start-Sleep -Milliseconds 1500
        [void][EnvProbe]::Wait($a, 100)
        [EnvProbe]::Kill($a)
        $out.Add("w: mode=$mode delivery=$delivery event=$ev child-exit=$code (0xC000013A = 3221225786 = killed by the default handler)")
        foreach ($l in (Get-Content -LiteralPath $log -ErrorAction SilentlyContinue)) { $out.Add("w:   $l") }
      } }
    }
  } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
  $out | ForEach-Object { Write-Host $_ }
  Save-EnvResult 'w' $out
}

# v: leave a consent dialog unanswered and watch ShellExecuteExW. Bounded at 20 minutes.
function Invoke-FactV {
  $out = New-Object System.Collections.Generic.List[string]
  $out.Add((Get-EnvLine))
  if (Test-Elevated) { Write-Host 'BLOCKER: run fact v from an unelevated shell (an elevated one gets no dialog)'; return }
  $start = Get-Date
  $out.Add("v: start $($start.ToString('s')) tick=$([Environment]::TickCount64)")
  Write-Host 'OPERATOR: do not answer this consent prompt (fact v)'
  $r = [EnvProbe]::Launch($Exe, '--version', $Cwd, [IntPtr]::Zero, 10000, 1200000)
  $out.Add("v: result after $([int]((Get-Date) - $start).TotalSeconds) s: $r")
  $cons = @(Get-Process consent -ErrorAction SilentlyContinue)
  $out.Add("v: consent.exe processes at end: $($cons.Count)")
  $out.Add("v: end $((Get-Date).ToString('s'))")
  $out | ForEach-Object { Write-Host $_ }
  Save-EnvResult 'v' $out
}

# n: operator, interactive. hwnd 0 (control) against hwnd = GetConsoleWindow().
function Invoke-FactN {
  $out = New-Object System.Collections.Generic.List[string]
  $out.Add((Get-EnvLine))
  if (Test-Elevated) { Write-Host 'BLOCKER: run fact n from an unelevated shell'; return }
  $hw = [EnvProbe]::ConsoleWindow()
  $out.Add("n: terminal=$(Get-Terminal) GetConsoleWindow=$hw")
  if ((Get-Reg PromptOnSecureDesktop) -eq 1) {
    Write-Host 'NOTE: PromptOnSecureDesktop=1, so the consent prompt is on the secure desktop: the foreground question may not arise. Answer what you see.'
  }
  Write-Host "This run: terminal=$(Get-Terminal). Two launches follow. For each, do NOT touch anything until the consent"
  Write-Host 'prompt is up or you are sure it is not, then answer the questions, then approve or decline the prompt as you like.'
  foreach ($case in @(@('control, hwnd=NULL', [IntPtr]::Zero), @('test, hwnd=GetConsoleWindow()', $hw))) {
    [void](Read-Host "Press Enter to launch the $($case[0]) case")
    Write-Host 'WATCH: does the consent prompt come to the foreground by itself, or does a taskbar button only flash?'
    $t = [EnvProbe]::Launch($Exe, '--version', $Cwd, $case[1], 10000, 180000)
    $out.Add("n: $($case[0]): $t")
    Write-Host "launch returned: $t"
    $fg = Read-Host 'Did the prompt come to the FOREGROUND without a click (f), only a FLASHING taskbar button (b), or something else (describe)?'
    $out.Add("n: $($case[0]): operator saw: $fg")
  }
  $out | ForEach-Object { Write-Host $_ }
  Save-EnvResult 'n' $out
}

# i, the task side: runs inside the scheduled task. Writes as it goes, so a hang still leaves the context.
function Invoke-FactIInner {
  New-Item -ItemType Directory -Force $Cwd | Out-Null
  "i-inner: whoami=$([Security.Principal.WindowsIdentity]::GetCurrent().Name) pid=$PID elevated=$(Test-Elevated)" | Set-Content -LiteralPath $OutFile
  "i-inner: $([EnvProbe]::Context())" | Add-Content -LiteralPath $OutFile
  $r = [EnvProbe]::Launch($Exe, '--version', $Cwd, [IntPtr]::Zero, 10000, 60000)
  "i-inner: ShellExecuteExW runas: $r" | Add-Content -LiteralPath $OutFile
}

# i: register an S4U task (no interactive desktop) for this user, run it, read what it saw.
function Invoke-FactI {
  $out = New-Object System.Collections.Generic.List[string]
  $out.Add((Get-EnvLine))
  $ssh = Get-Service sshd -ErrorAction SilentlyContinue
  $out.Add("i: sshd service: $(if ($ssh) { $ssh.Status } else { 'absent' }); ssh half $(if ($ssh -and $ssh.Status -eq 'Running') { 'measurable' } else { 'not measurable on this host (no running sshd); nothing installed or started' })")
  $me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
  $name = "windd-probe-i-$PID"
  $taskOut = Join-Path ([IO.Path]::GetTempPath()) "envspike-i-$PID.txt"
  $pw = (Get-Command pwsh).Source
  $argStr = "-NoProfile -File `"$SpikeScript`" -Probe env -Fact i -Inner -Exe `"$Exe`" -OutFile `"$taskOut`""
  $registered = $false
  try {
    try {
      $act = New-ScheduledTaskAction -Execute $pw -Argument $argStr
      $pr = New-ScheduledTaskPrincipal -UserId $me -LogonType S4U -RunLevel Limited
      Register-ScheduledTask -TaskName $name -Action $act -Principal $pr -Force -ErrorAction Stop | Out-Null
      $registered = $true
      $out.Add("i: registered task $name for $me, LogonType S4U, RunLevel Limited ($(if (Test-Elevated) { 'from an elevated shell' } else { 'unelevated' }))")
    } catch {
      $out.Add("i: Register-ScheduledTask failed ($(if (Test-Elevated) { 'elevated' } else { 'unelevated' })): $($_.Exception.Message)")
    }
    if ($registered) {
      Start-ScheduledTask -TaskName $name
      $sw = [Diagnostics.Stopwatch]::StartNew()
      while ($sw.Elapsed.TotalSeconds -lt 150) {
        Start-Sleep -Seconds 2
        if ((Get-ScheduledTask -TaskName $name).State -ne 'Running' -and $sw.Elapsed.TotalSeconds -gt 4) { break }
      }
      $info = Get-ScheduledTaskInfo -TaskName $name
      $out.Add("i: task state=$((Get-ScheduledTask -TaskName $name).State) lastResult=$($info.LastTaskResult) waited=$([int]$sw.Elapsed.TotalSeconds) s")
      if (Test-Path -LiteralPath $taskOut) { foreach ($l in (Get-Content -LiteralPath $taskOut)) { $out.Add($l) } }
      else { $out.Add('i: the task wrote no result file') }
      Stop-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
    } elseif (-not $NoElevate -and -not (Test-Elevated)) {
      Write-Host 'i: registering needs elevation; one elevated launch follows (3 minute limit, approve the UAC prompt)'
      $elOut = Join-Path ([IO.Path]::GetTempPath()) "envspike-i-el-$PID.txt"
      # ShellExecuteExW blocks while the dialog is up, so it runs on a bounded worker.
      $q = '"'
      $elArgs = "-NoProfile -File $q$SpikeScript$q -Probe env -Fact i -NoElevate -Exe $q$Exe$q -OutFile $q$elOut$q"
      $el = [EnvProbe]::Launch($pw, $elArgs, $Cwd, [IntPtr]::Zero, 170000, 180000)
      $out.Add("i: elevated launch: $el")
      $t0 = Get-Date
      while (-not (Test-Path -LiteralPath $elOut) -and ((Get-Date) - $t0).TotalSeconds -lt 20 -and $el -notmatch 'pending|ok=False') { Start-Sleep -Seconds 1 }
      if (Test-Path -LiteralPath $elOut) {
        $out.Add('i: elevated registration run:')
        foreach ($l in (Get-Content -LiteralPath $elOut)) { $out.Add($l) }
      } else { $out.Add('i: pending operator: the elevated launch was not approved or did not finish within 3 minutes') }
      Remove-Item -LiteralPath $elOut -Force -ErrorAction SilentlyContinue
    }
  } finally {
    if ($registered) {
      Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue
      $out.Add("i: task $name removed")
    }
    Remove-Item -LiteralPath $taskOut -Force -ErrorAction SilentlyContinue
  }
  if ($NoElevate -and $OutFile) { $out | Set-Content -LiteralPath $OutFile; return }
  $out | ForEach-Object { Write-Host $_ }
  Save-EnvResult 'i' $out
}

. (Join-Path $PSScriptRoot 'relaunch_env_r.ps1')

function Invoke-EnvProbe {
  switch ($Fact) {
    'w' { Invoke-FactW }
    'v' { Invoke-FactV }
    'i' { if ($Inner) { Invoke-FactIInner } else { Invoke-FactI } }
    'n' { Invoke-FactN }
    'r' { if ($Inner) { Invoke-FactRInner } else { Invoke-FactR } }
    'all' { Invoke-FactW; Invoke-FactI }
    default { Write-Host 'usage: -Probe env -Fact w|v|i|n|r|all   (all = w and i; v waits up to 20 min; n and r are operator runs)' }
  }
}
