# relaunch_env_r.ps1 - RFC-0009 s1-probe-env fact r: close delivery with an attached child.
# Dot-sourced by relaunch_env.ps1. The inner parent is a pwsh in the console under test; it
# starts `attachspike --probe-r <its pid>` (elevated by runas, or with -Control a plain
# unelevated child, for a smoke run that needs no prompt). The child attaches to the parent's
# console, holds an exclusive lock file, ticks on the console, and logs (to a file, since its
# console dies) any CTRL_CLOSE, the unlock and the parent's exit. The outer script closes
# the console by one vector and reports who died when.
#   -Vector pty      ClosePseudoConsole on a ConPTY we host
#   -Vector conhost  WM_CLOSE posted to a classic conhost window (conhost.exe started explicitly)
#   -Vector wt       a Windows Terminal window; the OPERATOR closes its tab
#   -Vector all      pty then conhost (wt is always asked for by name)

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
public static class PtyHost {
  [StructLayout(LayoutKind.Sequential)] struct COORD { public short X, Y; }
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  struct SIX {
    public int cb; public string r; public string desk; public string title;
    public int x, y, xs, ys, xc, yc, fill; public int flags; public short show; public short cbr;
    public IntPtr r2, hin, hout, herr; public IntPtr attrs;
  }
  [StructLayout(LayoutKind.Sequential)] struct PI { public IntPtr hp, ht; public int pid, tid; }
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool CreatePipe(out IntPtr r, out IntPtr w, IntPtr sa, int n);
  [DllImport("kernel32.dll")] static extern int CreatePseudoConsole(COORD size, IntPtr hin, IntPtr hout, uint flags, out IntPtr hpc);
  [DllImport("kernel32.dll")] static extern void ClosePseudoConsole(IntPtr hpc);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool InitializeProcThreadAttributeList(IntPtr l, int n, int f, ref IntPtr sz);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool UpdateProcThreadAttribute(IntPtr l, uint f, IntPtr a, IntPtr v, IntPtr sz, IntPtr p, IntPtr r);
  [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern bool CreateProcessW(string app, StringBuilder cmd, IntPtr pa, IntPtr ta, bool inh, uint fl, IntPtr env, string dir, ref SIX si, out PI pi);
  [DllImport("kernel32.dll")] static extern bool ReadFile(IntPtr h, byte[] b, int n, out int got, IntPtr ov);
  [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
  static IntPtr hpc, inW, outR;
  // Starts cmdline attached to a new pseudoconsole; a thread drains its output. Returns the pid.
  public static int Start(string cmdline, string dir) {
    IntPtr inR, outW;
    CreatePipe(out inR, out inW, IntPtr.Zero, 0); CreatePipe(out outR, out outW, IntPtr.Zero, 0);
    var sz = new COORD(); sz.X = 120; sz.Y = 30;
    int hr = CreatePseudoConsole(sz, inR, outW, 0, out hpc);
    if (hr != 0) throw new Exception("CreatePseudoConsole hr=" + hr);
    IntPtr n = IntPtr.Zero; InitializeProcThreadAttributeList(IntPtr.Zero, 1, 0, ref n);
    IntPtr list = Marshal.AllocHGlobal(n);
    InitializeProcThreadAttributeList(list, 1, 0, ref n);
    UpdateProcThreadAttribute(list, 0, (IntPtr)0x20016, hpc, (IntPtr)IntPtr.Size, IntPtr.Zero, IntPtr.Zero);
    var si = new SIX(); si.cb = Marshal.SizeOf(typeof(SIX)); si.attrs = list;
    PI pi;
    if (!CreateProcessW(null, new StringBuilder(cmdline), IntPtr.Zero, IntPtr.Zero, false, 0x80000, IntPtr.Zero, dir, ref si, out pi))
      throw new Exception("CreateProcessW failed " + Marshal.GetLastWin32Error());
    var t = new Thread(() => { var b = new byte[4096]; int got; while (ReadFile(outR, b, b.Length, out got, IntPtr.Zero) && got > 0) { } });
    t.IsBackground = true; t.Start();
    return pi.pid;
  }
  // ClosePseudoConsole on a worker (it can block); returns the elapsed milliseconds or "blocked".
  public static string Close() {
    var sw = System.Diagnostics.Stopwatch.StartNew();
    var t = new Thread(() => ClosePseudoConsole(hpc)); t.IsBackground = true; t.Start();
    return t.Join(15000) ? sw.ElapsedMilliseconds + "ms" : "blocked >15000ms";
  }
}
'@

function Test-Alive($id) { try { [void][Diagnostics.Process]::GetProcessById($id); $true } catch { $false } }

# The parent, inside the console under test.
function Invoke-FactRInner {
  New-Item -ItemType Directory -Force $RunDir | Out-Null
  $log = Join-Path $RunDir 'r.log'
  "pid=$PID hwnd=$([EnvProbe]::ConsoleWindow()) tick=$([Environment]::TickCount64) elevated=$(Test-Elevated)" | Set-Content -LiteralPath (Join-Path $RunDir 'parent.txt')
  $args2 = "--probe-r $PID `"$log`" 40000"
  if ($Control) {
    $p = [EnvProbe]::StartNewConsole("`"$Exe`" $args2", $RunDir, $true)
    [void][EnvProbe]::Wait($p, 60000)
  } else {
    [void][EnvProbe]::Launch($Exe, $args2, $RunDir, [IntPtr]::Zero, 60000, 300000)
  }
}

function Invoke-RVector([string]$vector, [System.Collections.Generic.List[string]]$out) {
  $run = Join-Path ([IO.Path]::GetTempPath()) "envspike-r-$vector-$PID"
  Remove-Item -LiteralPath $run -Recurse -Force -ErrorAction SilentlyContinue
  New-Item -ItemType Directory -Force $run | Out-Null
  $pw = (Get-Command pwsh).Source
  $inner = "`"$pw`" -NoProfile -File `"$SpikeScript`" -Probe env -Fact r -Inner -Exe `"$Exe`" -RunDir `"$run`"" + $(if ($Control) { ' -Control' } else { '' })
  $out.Add("r: vector=$vector child=$(if ($Control) { 'UNELEVATED control (smoke run, not the r fact)' } else { 'elevated via runas' }) terminal-of-driver=$(Get-Terminal)")
  $ptyOpen = $false
  switch ($vector) {
    'pty' { [void][PtyHost]::Start($inner, $run); $ptyOpen = $true }
    'conhost' { [void][EnvProbe]::StartNewConsole("conhost.exe $inner", $run, $false) }
    'wt' {
      Write-Host 'r/wt: a Windows Terminal window opens. When the copy ticks start, CLOSE ITS TAB (the x on the tab) and say nothing else.'
      Start-Process wt.exe -ArgumentList (@('-w', 'new', $pw, '-NoProfile', '-File', $SpikeScript, '-Probe', 'env', '-Fact', 'r', '-Inner', '-Exe', $Exe, '-RunDir', $run) + $(if ($Control) { @('-Control') } else { @() })) | Out-Null
    }
  }
  $log = Join-Path $run 'r.log'; $pf = Join-Path $run 'parent.txt'
  $wait = if ($Control) { 40 } else { 200 }
  if ($wait -eq 200) { Write-Host "r/${vector}: approve the UAC prompt when it appears (waiting up to $wait s)" }
  $sw = [Diagnostics.Stopwatch]::StartNew(); $ready = $false
  while ($sw.Elapsed.TotalSeconds -lt $wait) {
    Start-Sleep -Milliseconds 300
    if ((Test-Path $log) -and ((Get-Content -LiteralPath $log -Raw -ErrorAction SilentlyContinue) -match 'tick 10')) { $ready = $true; break }
  }
  if (-not $ready) {
    $out.Add("r: $vector child never reached tick 10 within $wait s (not approved, or attach failed)")
    if (Test-Path $log) { Get-Content -LiteralPath $log | ForEach-Object { $out.Add("r:   $_") } }
    if ($ptyOpen) { [void][PtyHost]::Close() }
    Remove-Item -LiteralPath $run -Recurse -Force -ErrorAction SilentlyContinue
    return
  }
  $pinfo = (Get-Content -LiteralPath $pf -Raw)
  $ppid = [int]([regex]::Match($pinfo, 'pid=(\d+)').Groups[1].Value)
  $hwnd = [IntPtr][int64]([regex]::Match($pinfo, 'hwnd=(\d+)').Groups[1].Value)
  $cpid = [int]([regex]::Match((Get-Content -LiteralPath $log -Raw), 'pid=(\d+)').Groups[1].Value)
  $out.Add("r: parent pid=$ppid child pid=$cpid console hwnd=$hwnd")
  $fire = [Environment]::TickCount64
  switch ($vector) {
    'pty' { $out.Add("r: fired ClosePseudoConsole tick=$fire took $([PtyHost]::Close())"); $ptyOpen = $false }
    'conhost' { $out.Add("r: fired WM_CLOSE to $hwnd tick=$fire posted=$([EnvProbe]::PostMessageW($hwnd, 0x10, [IntPtr]::Zero, [IntPtr]::Zero))") }
    'wt' { Write-Host 'r/wt: CLOSE THE TAB NOW (waiting up to 90 s)'; $out.Add("r: wt waiting for the operator's tab close, tick=$fire") }
  }
  $pGone = $null; $cGone = $null; $sw.Restart()
  $limit = if ($vector -eq 'wt') { 90 } else { 30 }
  while ($sw.Elapsed.TotalSeconds -lt $limit -and (-not $pGone -or -not $cGone)) {
    if (-not $pGone -and -not (Test-Alive $ppid)) { $pGone = [Environment]::TickCount64 }
    if (-not $cGone -and -not (Test-Alive $cpid)) { $cGone = [Environment]::TickCount64 }
    Start-Sleep -Milliseconds 50
  }
  $out.Add("r: parent gone at +$(if ($pGone) { $pGone - $fire } else { 'never (still alive)' }) ms, child gone at +$(if ($cGone) { $cGone - $fire } else { 'never (still alive after ' + $limit + ' s)' }) ms (relative to the fire tick; wt: to the start of the wait)")
  $out.Add('r: child log (GetTickCount64 stamps; fire tick is TickCount64 of this driver, the same clock):')
  Start-Sleep -Milliseconds 500
  Get-Content -LiteralPath $log -ErrorAction SilentlyContinue | ForEach-Object { $out.Add("r:   $_") }
  if (Test-Path "$log.lock") { $out.Add('r: lock file still present (no unlock landed)') } else { $out.Add('r: lock file removed (unlock landed)') }
  foreach ($id in $ppid, $cpid) { if (Test-Alive $id) { Stop-Process -Id $id -Force -ErrorAction SilentlyContinue } }
  Remove-Item -LiteralPath $run -Recurse -Force -ErrorAction SilentlyContinue
}

function Invoke-FactR {
  $out = New-Object System.Collections.Generic.List[string]
  $out.Add((Get-EnvLine))
  if (-not $Control -and (Test-Elevated)) { Write-Host 'BLOCKER: run fact r from an unelevated shell (the child must be elevated by runas)'; return }
  $vectors = switch ($Vector) { '' { @('pty', 'conhost') } 'all' { @('pty', 'conhost') } default { @($Vector) } }
  foreach ($v in $vectors) { Invoke-RVector $v $out }
  $out | ForEach-Object { Write-Host $_ }
  Save-EnvResult $(if ($Control) { 'r-control' } else { 'r' }) $out
}
