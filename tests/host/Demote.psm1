# Demote.psm1 - run a process under a non-elevated token from an elevated
# shell. Used by ci_probe (s9) and by the host scripts that need a
# non-elevated windd (s15, s17).
#
#   Get-DemotedToken [-Kind Auto|Linked|Safer|LocalUser]
#       Returns [pscustomobject]@{ Kind; Handle; Elevated; Detail }. Kind is
#       'linked' (UAC linked token, duplicated to a primary token; only
#       accepted when its TokenElevationType is Limited and it is not
#       elevated), 'safer' (SaferComputeTokenFromLevel, NORMALUSER; only
#       accepted when the token really reports TokenElevation false; on a
#       machine with UAC off it does not), or 'localuser' (a standard local
#       account, see below). Auto tries them in that order. Throws, naming
#       every strategy's failure, when none can be produced.
#       The caller owns Handle; release it with Close-DemotedToken.
#
#   Invoke-Demoted -FilePath <exe> -ArgumentList <string[]> [-TimeoutSeconds n]
#       Runs the exe under the demoted token, waits, and returns
#       [pscustomobject]@{ ExitCode; StdOut; StdErr; TokenKind; Method }.
#       With Auto, a strategy that cannot launch falls through to the next.
#
# Local user strategy (for hosts with no split token and UAC off, such as
# the CI runner). Initialize-DemotionUser creates 'windd-test-user' (random
# 24 character password, member of Users only, never in Administrators).
# LogonUserW (LOGON32_LOGON_INTERACTIVE) proves the account's token: not
# elevated, no enabled Administrators. The process is then started with
# CreateProcessWithLogonW, logonFlags 0: seclogon performs its own real
# interactive logon, the child runs in the caller's session, and the caller
# needs no privilege. (CreateProcessWithTokenW on a LogonUserW token would
# need the token's session fixed up, which needs SeTcb; LOGON_NETCREDENTIALS_ONLY
# keeps the caller's elevated token locally, so it is not used.)
# The user cannot reach the caller's profile, so output files live in a
# directory under ProgramData with a Modify ACE for the user, and the exe's
# directory is granted read+execute unless it is under Windows or Program
# Files. Grant-DemotionAccess does the ACL work; Remove-DemotionUser removes
# those ACEs and the account, and must be called from the caller's finally.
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

  [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
  static extern bool LogonUserW(string user, string domain, string pw, uint type, uint provider, out IntPtr tok);
  [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
  static extern bool CreateProcessWithLogonW(string user, string domain, string pw, uint logonFlags,
    string app, string cmd, uint flags, IntPtr env, string cwd, ref STARTUPINFO si, out PROCESS_INFORMATION pi);
  [DllImport("advapi32.dll", SetLastError = true, EntryPoint = "GetTokenInformation")]
  static extern bool GetTokenInformationBuf(IntPtr tok, int cls, IntPtr buf, int len, out int ret);
  [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
  static extern bool ConvertSidToStringSidW(IntPtr sid, out IntPtr str);
  [DllImport("kernel32.dll")] static extern IntPtr LocalFree(IntPtr h);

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

  // True when the token has the group SID with SE_GROUP_ENABLED (a filtered
  // admin token carries Administrators as deny-only, which is not enabled).
  public static bool HasEnabledGroup(IntPtr tok, string sidString) {
    int need;
    GetTokenInformationBuf(tok, 2 /*TokenGroups*/, IntPtr.Zero, 0, out need);
    if (need <= 0) throw Err("GetTokenInformation(TokenGroups) size query");
    IntPtr buf = Marshal.AllocHGlobal(need);
    try {
      if (!GetTokenInformationBuf(tok, 2, buf, need, out need)) throw Err("GetTokenInformation(TokenGroups)");
      int count = Marshal.ReadInt32(buf);
      int stride = IntPtr.Size * 2;           // PSID + DWORD attributes, padded
      for (int i = 0; i < count; i++) {
        IntPtr entry = IntPtr.Add(buf, IntPtr.Size + i * stride);
        IntPtr sid = Marshal.ReadIntPtr(entry);
        uint attrs = (uint)Marshal.ReadInt32(entry, IntPtr.Size);
        IntPtr str;
        if (!ConvertSidToStringSidW(sid, out str)) throw Err("ConvertSidToStringSidW");
        string s = Marshal.PtrToStringUni(str);
        LocalFree(str);
        if (s == sidString && (attrs & 0x4) != 0) return true;
      }
      return false;
    } finally { Marshal.FreeHGlobal(buf); }
  }

  // Interactive logon of a local account (LogonUserW), as a primary token.
  // The token is only proof of what the account's token looks like (not
  // elevated, no enabled Administrators); the process itself is started by
  // RunAsUser. Returns zero and sets why on any failure; caller owns a
  // non-zero result.
  public static IntPtr LocalUserToken(string user, string pw, out string why) {
    why = null;
    IntPtr tok;
    if (!LogonUserW(user, ".", pw, 2 /*LOGON32_LOGON_INTERACTIVE*/, 0 /*DEFAULT provider*/, out tok)) {
      why = "LogonUserW(" + user + ", interactive): " + new Win32Exception(Marshal.GetLastWin32Error()).Message
        + " (Win32 " + Marshal.GetLastWin32Error() + ")";
      return IntPtr.Zero;
    }
    try {
      if (IsElevated(tok)) { why = "token of " + user + " is elevated"; CloseHandle(tok); return IntPtr.Zero; }
      if (HasEnabledGroup(tok, "S-1-5-32-544")) { why = user + " token has Administrators enabled"; CloseHandle(tok); return IntPtr.Zero; }
    } catch (Exception e) { CloseHandle(tok); why = e.Message; return IntPtr.Zero; }
    return tok;
  }

  static uint WaitExit(PROCESS_INFORMATION pi, int timeoutMs, string cmdline) {
    try {
      uint w = WaitForSingleObject(pi.hProcess, timeoutMs < 0 ? 0xFFFFFFFF : (uint)timeoutMs);
      if (w == WAIT_TIMEOUT) { TerminateProcess(pi.hProcess, 0xFFFF); throw new TimeoutException("demoted process timed out: " + cmdline); }
      if (w != WAIT_OBJECT_0) throw Err("WaitForSingleObject");
      uint code;
      if (!GetExitCodeProcess(pi.hProcess, out code)) throw Err("GetExitCodeProcess");
      return code;
    } finally { CloseHandle(pi.hProcess); CloseHandle(pi.hThread); }
  }

  // Runs cmdline as a local account via CreateProcessWithLogonW, which makes
  // its own interactive logon (so the child's token is the user's, in the
  // caller's session) and needs no privilege from the caller. envTok, when
  // non-zero, supplies the user's default environment block.
  public static uint RunAsUser(string user, string pw, IntPtr envTok, string cmdline, string cwd, int timeoutMs, out string method) {
    IntPtr env = IntPtr.Zero;
    if (envTok != IntPtr.Zero && !CreateEnvironmentBlock(out env, envTok, false)) env = IntPtr.Zero;
    try {
      method = "CreateProcessWithLogonW";
      uint flags = CREATE_NO_WINDOW | (env != IntPtr.Zero ? CREATE_UNICODE_ENVIRONMENT : 0);
      STARTUPINFO si = new STARTUPINFO();
      si.cb = Marshal.SizeOf(typeof(STARTUPINFO));
      PROCESS_INFORMATION pi;
      // logonFlags 0: a real logon of the account. LOGON_NETCREDENTIALS_ONLY
      // (2) would keep the caller's (elevated) token locally, which is the
      // opposite of the goal.
      bool ok = CreateProcessWithLogonW(user, ".", pw, 0, null, cmdline, flags, env, cwd, ref si, out pi);
      if (!ok && Marshal.GetLastWin32Error() == 87 /*ERROR_INVALID_PARAMETER*/) {
        // Some seclogon builds reject CREATE_NO_WINDOW; retry with a console.
        flags = 0x00000010 /*CREATE_NEW_CONSOLE*/ | (env != IntPtr.Zero ? CREATE_UNICODE_ENVIRONMENT : 0);
        method = "CreateProcessWithLogonW(new console)";
        si = new STARTUPINFO(); si.cb = Marshal.SizeOf(typeof(STARTUPINFO));
        ok = CreateProcessWithLogonW(user, ".", pw, 0, null, cmdline, flags, env, cwd, ref si, out pi);
      }
      if (!ok) { int e = Marshal.GetLastWin32Error(); throw new Win32Exception(e, "CreateProcessWithLogonW(" + user + ") failed, Win32 " + e); }
      return WaitExit(pi, timeoutMs, cmdline);
    } finally { if (env != IntPtr.Zero) DestroyEnvironmentBlock(env); }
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
      return WaitExit(pi, timeoutMs, cmdline);
    } finally { if (env != IntPtr.Zero) DestroyEnvironmentBlock(env); }
  }
}
'@
}

$script:DemotionUserName = 'windd-test-user'
$script:DemotionUser = $null   # @{ Name; Password; Sid } once created this session
$script:DemotionGrants = [System.Collections.Generic.List[string]]::new()

function Test-Elevated {
  ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
}

function New-DemotionPassword {
  # 6 characters from each of four classes, shuffled; no quote, percent or
  # space so it survives every layer unmangled.
  $classes = @('ABCDEFGHJKLMNPQRSTUVWXYZ', 'abcdefghijkmnopqrstuvwxyz', '23456789', '!#$*-_+=')
  $chars = [System.Collections.Generic.List[char]]::new()
  foreach ($c in $classes) {
    1..6 | ForEach-Object { $chars.Add($c[[Security.Cryptography.RandomNumberGenerator]::GetInt32($c.Length)]) }
  }
  for ($i = $chars.Count - 1; $i -gt 0; $i--) {
    $j = [Security.Cryptography.RandomNumberGenerator]::GetInt32($i + 1)
    $t = $chars[$i]; $chars[$i] = $chars[$j]; $chars[$j] = $t
  }
  -join $chars
}

function Invoke-Icacls([string[]] $IcaclsArgs) {
  $o = & icacls.exe @IcaclsArgs 2>&1 | Out-String
  if ($LASTEXITCODE -ne 0) { throw "icacls $($IcaclsArgs -join ' ') exited $LASTEXITCODE : $($o.Trim())" }
}

# Create (or reset) the standard local user, member of Users only. Idempotent:
# an existing account gets a fresh password and is re-enabled. Needs elevation.
function Initialize-DemotionUser {
  [CmdletBinding()]
  param()
  if ($script:DemotionUser) { return $script:DemotionUser }
  if (-not (Test-Elevated)) { throw "creating $($script:DemotionUserName) needs an elevated shell" }
  $name = $script:DemotionUserName
  $pw = New-DemotionPassword
  $step = 'ConvertTo-SecureString'
  try {
    $secure = ConvertTo-SecureString $pw -AsPlainText -Force
    $step = 'Get-LocalUser'
    $u = Get-LocalUser -Name $name -ErrorAction SilentlyContinue
    if ($u) {
      $step = 'Set-LocalUser (reset password of existing account)'
      Set-LocalUser -Name $name -Password $secure -PasswordNeverExpires $true -ErrorAction Stop
      $step = 'Enable-LocalUser'
      Enable-LocalUser -Name $name -ErrorAction Stop
    } else {
      $step = 'New-LocalUser'
      New-LocalUser -Name $name -Password $secure -PasswordNeverExpires -AccountNeverExpires `
        -UserMayNotChangePassword -Description 'windd host tests (temporary)' -ErrorAction Stop | Out-Null
    }
    $u = Get-LocalUser -Name $name -ErrorAction Stop
    $step = 'Get-LocalGroupMember Users'
    $users = @(Get-LocalGroupMember -SID 'S-1-5-32-545' -ErrorAction Stop | Where-Object { $_.SID -eq $u.SID })
    if ($users.Count -eq 0) {
      $step = 'Add-LocalGroupMember Users'
      Add-LocalGroupMember -SID 'S-1-5-32-545' -Member $name -ErrorAction Stop
    }
    $step = 'Get-LocalGroupMember Administrators'
    $admins = @(Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction Stop | Where-Object { $_.SID -eq $u.SID })
    if ($admins.Count -gt 0) {
      $step = 'Remove-LocalGroupMember Administrators'
      Remove-LocalGroupMember -SID 'S-1-5-32-544' -Member $name -ErrorAction Stop
    }
  } catch {
    throw "local user setup failed at ${step}: $($_.Exception.Message)"
  }
  $script:DemotionUser = [pscustomobject]@{ Name = $name; Password = $pw; Sid = $u.SID.Value }
  $script:DemotionUser
}

# Grant the demotion user an inheritable ACE on a directory, remembered so
# Remove-DemotionUser can take it back. Rights: 'M' (modify) or 'RX'.
function Grant-DemotionAccess {
  [CmdletBinding()]
  param([Parameter(Mandatory)][string] $Path, [ValidateSet('M', 'RX')][string] $Rights = 'RX')
  $u = Initialize-DemotionUser
  try {
    Invoke-Icacls @($Path, '/grant', "*$($u.Sid):(OI)(CI)$Rights")
  } catch {
    throw "granting $Rights on '$Path' to $($u.Name) failed: $($_.Exception.Message)"
  }
  if (-not $script:DemotionGrants.Contains($Path)) { $script:DemotionGrants.Add($Path) }
}

# Undo Initialize-DemotionUser: remove the ACEs granted, then the account.
# Safe to call when nothing was created, and never throws.
function Remove-DemotionUser {
  [CmdletBinding()]
  param()
  $name = $script:DemotionUserName
  $sid = if ($script:DemotionUser) { $script:DemotionUser.Sid } else { $null }
  if (-not $sid) {
    $u = Get-LocalUser -Name $name -ErrorAction SilentlyContinue
    if ($u) { $sid = $u.SID.Value }
  }
  if (-not $sid) { return }
  foreach ($p in $script:DemotionGrants) {
    if (Test-Path -LiteralPath $p) {
      try { Invoke-Icacls @($p, '/remove', "*$sid") } catch { Write-Warning "Remove-DemotionUser: $($_.Exception.Message)" }
    }
  }
  $script:DemotionGrants.Clear()
  $script:DemotionUser = $null
  if (-not (Test-Elevated)) { Write-Warning "Remove-DemotionUser: not elevated, $name left in place"; return }
  try { Remove-LocalUser -Name $name -ErrorAction Stop }
  catch { Write-Warning "Remove-DemotionUser: Remove-LocalUser $name failed: $($_.Exception.Message)" }
}

function Get-DemotedToken {
  [CmdletBinding()]
  param([ValidateSet('Auto', 'Linked', 'Safer', 'LocalUser')][string] $Kind = 'Auto')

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
  if ($Kind -in 'Auto', 'LocalUser') {
    try {
      $u = Initialize-DemotionUser
      $why = $null
      $h = [WinddDemote]::LocalUserToken($u.Name, $u.Password, [ref] $why)
      if ($h -ne [IntPtr]::Zero) {
        return [pscustomobject]@{ Kind = 'localuser'; Handle = $h; Elevated = $false; Detail = "local standard user $($u.Name)" }
      }
      $notes += "localuser: $why"
    } catch {
      $notes += "localuser: $($_.Exception.Message)"
    }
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

# Directories the standard user can already read and execute from.
function Test-PubliclyReadable([string] $Path) {
  foreach ($root in @($env:SystemRoot, $env:ProgramFiles, ${env:ProgramFiles(x86)})) {
    if ($root -and $Path.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { return $true }
  }
  $false
}

function Invoke-Demoted {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string] $FilePath,
    [string[]] $ArgumentList = @(),
    [int] $TimeoutSeconds = 120,
    [ValidateSet('Auto', 'Linked', 'Safer', 'LocalUser')][string] $Kind = 'Auto'
  )
  $exe = (Get-Command $FilePath -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
  $inner = (ConvertTo-CmdArg $exe) + (($ArgumentList | ForEach-Object { ' ' + (ConvertTo-CmdArg $_) }) -join '')

  $kinds = if ($Kind -eq 'Auto') { @('Linked', 'Safer', 'LocalUser') } else { @($Kind) }
  $errors = @()
  foreach ($k in $kinds) {
    $tok = $null
    $dir = $null
    try {
      $tok = Get-DemotedToken -Kind $k

      # Output files. The token kinds that are the caller's own user use the
      # caller's temp; the local user cannot reach another profile, so it
      # gets a directory under ProgramData with a Modify ACE.
      $base = if ($tok.Kind -eq 'localuser') { [Environment]::GetFolderPath('CommonApplicationData') } else { [IO.Path]::GetTempPath() }
      $dir = Join-Path $base ("windd-demote-" + [guid]::NewGuid().ToString('N'))
      [IO.Directory]::CreateDirectory($dir) | Out-Null
      $out = Join-Path $dir 'out.txt'
      $err = Join-Path $dir 'err.txt'
      $cmd = '"{0}" /d /s /c "{1} >"{2}" 2>"{3}""' -f $env:ComSpec, $inner, $out, $err

      $method = $null
      if ($tok.Kind -eq 'localuser') {
        $u = Initialize-DemotionUser
        Grant-DemotionAccess -Path $dir -Rights M
        $exeDir = Split-Path -Parent $exe
        if (-not (Test-PubliclyReadable $exeDir)) { Grant-DemotionAccess -Path $exeDir -Rights RX }
        $envTok = $tok.Handle   # LogonUserW token, only used for the environment block
        $code = [WinddDemote]::RunAsUser($u.Name, $u.Password, $envTok, $cmd, $dir, $TimeoutSeconds * 1000, [ref] $method)
      } else {
        $code = [WinddDemote]::Run($tok.Handle, $cmd, $TimeoutSeconds * 1000, [ref] $method)
      }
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
      if ($dir) { Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue }
    }
  }
  throw "Invoke-Demoted failed ($($errors -join '; '))"
}

Export-ModuleMember -Function Get-DemotedToken, Close-DemotedToken, Invoke-Demoted,
  Initialize-DemotionUser, Grant-DemotionAccess, Remove-DemotionUser
