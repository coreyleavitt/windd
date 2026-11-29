# relaunch_spike.ps1 - RFC-0009 s2: the parent half of the attached-relaunch
# spike. Run it UNELEVATED (medium IL): it relaunches bin\bench\attachspike.exe
# through ShellExecuteExW `runas`, hidden, with its own pid and std handle
# values (0 for a console handle), a chosen cwd and WINDD_TRACE set, holds a
# Ctrl+C handler that returns TRUE, waits, and prints the child's exit code
# and the facts the child logged. The UAC dialog is the operator's.
#
#   pwsh -NoProfile -File tests\host\relaunch_spike.ps1            (conhost, Windows Terminal)
#   bin\ptyrun.exe --answer-on "type a line" --answer hello --ctrl-c-after 5 -- pwsh -NoProfile -File tests\host\relaunch_spike.ps1
#
# Facts (RFC-0009 facts table): a attach and console I/O, b Ctrl+C reaches the
# child (exit 4) and the parent survives, c the hidden launch and a declined
# dialog (1223), d a redirected handle pulled by value, e cwd and env.
[CmdletBinding()]
param(
  [string] $Exe = (Join-Path $PSScriptRoot '..\..\bin\bench\attachspike.exe'),
  [string] $Cwd = (Join-Path ([System.IO.Path]::GetTempPath()) 'attachspike-cwd'),
  [string] $Label = 'run'
)
$ErrorActionPreference = 'Stop'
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
  public static string StdValues() {
    var parts = new string[3];
    int[] ids = { -10, -11, -12 };
    for (int i = 0; i < 3; i++) {
      IntPtr h = GetStdHandle(ids[i]);
      parts[i] = (h == IntPtr.Zero || h == new IntPtr(-1) || GetFileType(h) == 2) ? "0" : h.ToInt64().ToString();
    }
    return string.Join(" ", parts);
  }
  public static string Run(string exe, string args, string dir) {
    keep = OnCtrl;
    SetConsoleCtrlHandler(keep, true);
    var s = new SEI();
    s.cbSize = Marshal.SizeOf(typeof(SEI));
    s.fMask = 0x40 | 0x100;            // SEE_MASK_NOCLOSEPROCESS | SEE_MASK_NOASYNC
    s.lpVerb = "runas"; s.lpFile = exe; s.lpParameters = args; s.lpDirectory = dir;
    s.nShow = 0;                        // SW_HIDE
    if (!ShellExecuteExW(ref s)) return "launch-failed " + Marshal.GetLastWin32Error();
    WaitForSingleObject(s.hProcess, 0xFFFFFFFF);
    uint code; GetExitCodeProcess(s.hProcess, out code);
    return "exit " + code;
  }
}
'@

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
