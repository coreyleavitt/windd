# Demote.psm1 - run a process under a non-elevated token from an elevated
# shell. Used by ci_probe (s9) and by the host scripts that need a
# non-elevated windd (s15, s17).
#
#   Get-DemotedToken [-Kind Auto|Linked|Safer]
#       Returns [pscustomobject]@{ Kind; Handle; Elevated; Detail }. Kind is
#       'linked' (UAC linked token, duplicated to a primary token; only
#       accepted when its TokenElevationType is Limited and it is not
#       elevated) or 'safer' (SaferComputeTokenFromLevel, NORMALUSER). Auto
#       prefers linked, then safer. Throws when neither can be produced.
#       The caller owns Handle; release it with Close-DemotedToken.
#
#   Invoke-Demoted -FilePath <exe> -ArgumentList <string[]> [-TimeoutSeconds n]
#       Runs the exe under the demoted token, waits, and returns
#       [pscustomobject]@{ ExitCode; StdOut; StdErr; TokenKind; Method }.
#       With Auto, a linked token that cannot launch falls back to safer.
#
# Output capture: the child is started as `cmd /d /s /c "exe args >out 2>err"`
# so no handle inheritance is needed (CreateProcessWithTokenW cannot inherit).
# Consequently arguments may not contain a double quote or a percent sign;
# Invoke-Demoted throws on those instead of mis-quoting them.

Set-StrictMode -Version Latest

if (-not ('WinddDemote' -as [type])) {
  Add-Type -Language CSharp -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;

public static class WinddDemote {
  const uint TOKEN_QUERY = 0x0008;
  const int TokenElevationType = 18, TokenElevation = 20, TokenLinkedToken = 19;
  const uint MAXIMUM_ALLOWED = 0x02000000;
  const uint CREATE_UNICODE_ENVIRONMENT = 0x00000400, CREATE_NO_WINDOW = 0x08000000;
  const uint WAIT_OBJECT_0 = 0, WAIT_TIMEOUT = 0x102;
  const int ERROR_PRIVILEGE_NOT_HELD = 1314, ERROR_ACCESS_DENIED = 5;

  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  struct STARTUPINFO {
    public int cb; public string lpReserved, lpDesktop, lpTitle;
    public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
    public short wShowWindow, cbReserved2; public IntPtr lpReserved2, hStdInput, hStdOutput, hStdError;
  }
  [StructLayout(LayoutKind.Sequential)]
  struct PROCESS_INFORMATION { public IntPtr hProcess, hThread; public int dwProcessId, dwThreadId; }

  [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool CloseHandle(IntPtr h);
  [DllImport("kernel32.dll", SetLastError = true)] static extern uint WaitForSingleObject(IntPtr h, uint ms);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetExitCodeProcess(IntPtr h, out uint code);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool TerminateProcess(IntPtr h, uint code);
  [DllImport("advapi32.dll", SetLastError = true)]
  static extern bool OpenProcessToken(IntPtr proc, uint access, out IntPtr tok);
  [DllImport("advapi32.dll", SetLastError = true)]
  static extern bool GetTokenInformation(IntPtr tok, int cls, out uint info, int len, out int ret);
  [DllImport("advapi32.dll", SetLastError = true, EntryPoint = "GetTokenInformation")]
  static extern bool GetTokenInformationH(IntPtr tok, int cls, out IntPtr info, int len, out int ret);
  [DllImport("advapi32.dll", SetLastError = true)]
  static extern bool DuplicateTokenEx(IntPtr tok, uint access, IntPtr attrs, int implevel, int type, out IntPtr newTok);
  [DllImport("advapi32.dll", SetLastError = true)]
  static extern bool SaferCreateLevel(uint scope, uint level, uint open, out IntPtr h, IntPtr reserved);
  [DllImport("advapi32.dll", SetLastError = true)]
  static extern bool SaferComputeTokenFromLevel(IntPtr level, IntPtr inTok, out IntPtr outTok, uint flags, IntPtr reserved);
  [DllImport("advapi32.dll", SetLastError = true)] static extern bool SaferCloseLevel(IntPtr h);
  [DllImport("userenv.dll", SetLastError = true)]
  static extern bool CreateEnvironmentBlock(out IntPtr env, IntPtr tok, bool inherit);
  [DllImport("userenv.dll", SetLastError = true)] static extern bool DestroyEnvironmentBlock(IntPtr env);
  [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
  static extern bool CreateProcessAsUserW(IntPtr tok, string app, string cmd, IntPtr pa, IntPtr ta,
    bool inherit, uint flags, IntPtr env, string cwd, ref STARTUPINFO si, out PROCESS_INFORMATION pi);
  [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
  static extern bool CreateProcessWithTokenW(IntPtr tok, uint logon, string app, string cmd,
    uint flags, IntPtr env, string cwd, ref STARTUPINFO si, out PROCESS_INFORMATION pi);

  static Win32Exception Err(string what) { return new Win32Exception(Marshal.GetLastWin32Error(), what); }

  public static void Close(IntPtr h) { if (h != IntPtr.Zero) CloseHandle(h); }

  static IntPtr OpenSelf(uint access) {
    IntPtr t;
    if (!OpenProcessToken(GetCurrentProcess(), access, out t)) throw Err("OpenProcessToken");
    return t;
  }

  public static bool IsElevated(IntPtr tok) {
    uint v; int n;
    if (!GetTokenInformation(tok, TokenElevation, out v, 4, out n)) throw Err("GetTokenInformation(TokenElevation)");
    return v != 0;
  }

  // 1 = default (no split token), 2 = full (elevated), 3 = limited.
  public static int ElevationType(IntPtr tok) {
    uint v; int n;
    if (!GetTokenInformation(tok, TokenElevationType, out v, 4, out n)) throw Err("GetTokenInformation(TokenElevationType)");
    return (int)v;
  }

  public static bool SelfElevated() {
    IntPtr t = OpenSelf(TOKEN_QUERY);
    try { return IsElevated(t); } finally { CloseHandle(t); }
  }
  public static int SelfElevationType() {
    IntPtr t = OpenSelf(TOKEN_QUERY);
    try { return ElevationType(t); } finally { CloseHandle(t); }
  }

  // The UAC linked token as a primary token. Returns zero and sets why on any
  // reason it is unusable. The caller owns a non-zero result.
  public static IntPtr LinkedPrimary(out string why) {
    why = null;
    IntPtr self = OpenSelf(TOKEN_QUERY);
    IntPtr linked = IntPtr.Zero, prim = IntPtr.Zero;
    try {
      int n;
      if (!GetTokenInformationH(self, TokenLinkedToken, out linked, IntPtr.Size, out n)) {
        why = "TokenLinkedToken: " + new Win32Exception(Marshal.GetLastWin32Error()).Message;
        return IntPtr.Zero;
      }
      int et = ElevationType(linked);
      if (et != 3) { why = "linked token elevation type is " + et + ", not limited (3)"; return IntPtr.Zero; }
      if (!DuplicateTokenEx(linked, MAXIMUM_ALLOWED, IntPtr.Zero, 2 /*SecurityImpersonation*/, 1 /*TokenPrimary*/, out prim)) {
        why = "DuplicateTokenEx(linked): " + new Win32Exception(Marshal.GetLastWin32Error()).Message;
        return IntPtr.Zero;
      }
      if (IsElevated(prim)) { CloseHandle(prim); why = "duplicated linked token is elevated"; return IntPtr.Zero; }
      IntPtr r = prim; prim = IntPtr.Zero; return r;
    } finally {
      CloseHandle(self);
      if (linked != IntPtr.Zero) CloseHandle(linked);
      if (prim != IntPtr.Zero) CloseHandle(prim);
    }
  }

  // SAFER normal-user token: a restricted copy of the caller's primary token.
  public static IntPtr SaferNormalUser(out string why) {
    why = null;
    IntPtr level, tok;
    if (!SaferCreateLevel(2 /*SAFER_SCOPEID_USER*/, 0x20000 /*SAFER_LEVEL_NORMALUSER*/, 1 /*SAFER_LEVEL_OPEN*/, out level, IntPtr.Zero)) {
      why = "SaferCreateLevel: " + new Win32Exception(Marshal.GetLastWin32Error()).Message; return IntPtr.Zero;
    }
    try {
      if (!SaferComputeTokenFromLevel(level, IntPtr.Zero, out tok, 0, IntPtr.Zero)) {
        why = "SaferComputeTokenFromLevel: " + new Win32Exception(Marshal.GetLastWin32Error()).Message; return IntPtr.Zero;
      }
    } finally { SaferCloseLevel(level); }
    try {
      if (IsElevated(tok)) { why = "SAFER token is elevated"; CloseHandle(tok); return IntPtr.Zero; }
    } catch (Exception e) { CloseHandle(tok); why = e.Message; return IntPtr.Zero; }
    return tok;
  }

  // Runs cmdline under a primary token and waits. Returns the exit code and
  // names the API that launched it. Throws on failure or timeout.
  public static uint Run(IntPtr tok, string cmdline, int timeoutMs, out string method) {
    IntPtr env = IntPtr.Zero;
    if (!CreateEnvironmentBlock(out env, tok, false)) env = IntPtr.Zero;
    try {
      STARTUPINFO si = new STARTUPINFO();
      si.cb = Marshal.SizeOf(typeof(STARTUPINFO));
      PROCESS_INFORMATION pi;
      uint flags = CREATE_NO_WINDOW | (env != IntPtr.Zero ? CREATE_UNICODE_ENVIRONMENT : 0);
      method = "CreateProcessAsUserW";
      bool ok = CreateProcessAsUserW(tok, null, cmdline, IntPtr.Zero, IntPtr.Zero, false, flags, env, null, ref si, out pi);
      if (!ok) {
        int e = Marshal.GetLastWin32Error();
        if (e != ERROR_PRIVILEGE_NOT_HELD && e != ERROR_ACCESS_DENIED)
          throw new Win32Exception(e, "CreateProcessAsUserW");
        method = "CreateProcessWithTokenW";
        si = new STARTUPINFO(); si.cb = Marshal.SizeOf(typeof(STARTUPINFO));
        if (!CreateProcessWithTokenW(tok, 0, null, cmdline, flags, env, null, ref si, out pi))
          throw Err("CreateProcessWithTokenW (after CreateProcessAsUserW error " + e + ")");
      }
      try {
        uint w = WaitForSingleObject(pi.hProcess, timeoutMs < 0 ? 0xFFFFFFFF : (uint)timeoutMs);
        if (w == WAIT_TIMEOUT) { TerminateProcess(pi.hProcess, 0xFFFF); throw new TimeoutException("demoted process timed out: " + cmdline); }
        if (w != WAIT_OBJECT_0) throw Err("WaitForSingleObject");
        uint code;
        if (!GetExitCodeProcess(pi.hProcess, out code)) throw Err("GetExitCodeProcess");
        return code;
      } finally { CloseHandle(pi.hProcess); CloseHandle(pi.hThread); }
    } finally { if (env != IntPtr.Zero) DestroyEnvironmentBlock(env); }
  }
}
'@
}

function Get-DemotedToken {
  [CmdletBinding()]
  param([ValidateSet('Auto', 'Linked', 'Safer')][string] $Kind = 'Auto')

  $notes = @()
  if ($Kind -in 'Auto', 'Linked') {
    $why = $null
    $h = [WinddDemote]::LinkedPrimary([ref] $why)
    if ($h -ne [IntPtr]::Zero) {
      return [pscustomobject]@{ Kind = 'linked'; Handle = $h; Elevated = $false; Detail = 'UAC linked token' }
    }
    $notes += "linked: $why"
  }
  if ($Kind -in 'Auto', 'Safer') {
    $why = $null
    $h = [WinddDemote]::SaferNormalUser([ref] $why)
    if ($h -ne [IntPtr]::Zero) {
      return [pscustomobject]@{ Kind = 'safer'; Handle = $h; Elevated = $false; Detail = 'SAFER normal user token' }
    }
    $notes += "safer: $why"
  }
  throw "no non-elevated token available ($($notes -join '; '))"
}

function Close-DemotedToken {
  [CmdletBinding()]
  param([Parameter(Mandatory)] $Token)
  [WinddDemote]::Close($Token.Handle)
}

function ConvertTo-CmdArg([string] $a) {
  if ($a.Contains('"') -or $a.Contains('%')) {
    throw "Invoke-Demoted cannot pass an argument containing a double quote or percent sign: $a"
  }
  # Double trailing backslashes so the closing quote is not escaped for the child.
  $trail = [regex]::Match($a, '\\+$').Value
  '"' + $a + $trail + '"'
}

function Invoke-Demoted {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string] $FilePath,
    [string[]] $ArgumentList = @(),
    [int] $TimeoutSeconds = 120,
    [ValidateSet('Auto', 'Linked', 'Safer')][string] $Kind = 'Auto'
  )
  $exe = (Get-Command $FilePath -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
  $dir = Join-Path ([IO.Path]::GetTempPath()) ("windd-demote-" + [guid]::NewGuid().ToString('N'))
  [IO.Directory]::CreateDirectory($dir) | Out-Null
  $out = Join-Path $dir 'out.txt'
  $err = Join-Path $dir 'err.txt'
  try {
    $inner = (ConvertTo-CmdArg $exe) + (($ArgumentList | ForEach-Object { ' ' + (ConvertTo-CmdArg $_) }) -join '')
    $cmd = '"{0}" /d /s /c "{1} >"{2}" 2>"{3}""' -f $env:ComSpec, $inner, $out, $err

    $kinds = if ($Kind -eq 'Auto') { @('Linked', 'Safer') } else { @($Kind) }
    $errors = @()
    foreach ($k in $kinds) {
      $tok = $null
      try {
        $tok = Get-DemotedToken -Kind $k
        $method = $null
        $code = [WinddDemote]::Run($tok.Handle, $cmd, $TimeoutSeconds * 1000, [ref] $method)
        $so = if (Test-Path $out) { [IO.File]::ReadAllText($out) } else { '' }
        $se = if (Test-Path $err) { [IO.File]::ReadAllText($err) } else { '' }
        return [pscustomobject]@{
          ExitCode = [int] $code; StdOut = $so; StdErr = $se
          TokenKind = $tok.Kind; Method = $method
        }
      } catch {
        $errors += "${k}: $($_.Exception.Message)"
      } finally {
        if ($tok) { Close-DemotedToken $tok }
      }
    }
    throw "Invoke-Demoted failed ($($errors -join '; '))"
  } finally {
    Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue
  }
}

Export-ModuleMember -Function Get-DemotedToken, Close-DemotedToken, Invoke-Demoted
