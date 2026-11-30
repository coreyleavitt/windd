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
#   Invoke-Demoted -FilePath <exe> -ArgumentList <string[]> [-Env <hashtable>]
#                  [-TimeoutSeconds n]
#       Runs the exe under the demoted token, waits, and returns
#       [pscustomobject]@{ ExitCode; StdOut; StdErr; TokenKind; Method }.
#       With Auto, a strategy that cannot launch falls through to the next.
#       -Env names variables set for the child alone (for example
#       WINDD_TRACE, which a demoted run does not otherwise carry): each is a
#       `set "NAME=value"` in the cmd line ahead of the exe, so the same
#       restrictions as for arguments apply to values (no double quote, percent
#       sign or cmd metacharacter), and a name is letters, digits and underscore.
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
# directory under ProgramData. Every output directory is created with a
# protected DACL in the create call (HostGuards New-DemoteDirectory: SYSTEM,
# Administrators, the caller, and for this user Modify), so nothing a directory
# above grants to Users reaches it; before the elevated script reads or deletes
# anything there it re-checks the directory (Get-DemoteDirFindings) and never
# follows a link. The exe itself is granted read+execute (one non-inherited
# ACE on the file, none when it is under Windows or Program Files).
# Grant-DemotionAccess records a grant and applies it only once the account
# exists, so a machine that demotes through a linked or SAFER token never
# creates the account. Remove-DemotionUser removes the ACEs and the account and
# must be called from the caller's finally. An account left by a killed run is
# deleted and recreated (a new SID), so ACEs it left behind name a dead SID.
#
# A timeout is not retried: once the child has been launched, Invoke-Demoted
# kills its process tree (taskkill /T /F) and throws; it never runs the command
# a second time under another token.
#
# Output capture: the child is started as `cmd /d /s /c "exe args >out 2>err"`
# so no handle inheritance is needed (CreateProcessWithTokenW cannot inherit).
# Consequently arguments may not contain a double quote or a percent sign;
# Invoke-Demoted throws on those instead of mis-quoting them.

#requires -Version 7
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'HostGuards.psm1')

if (-not ('WinddDemote' -as [type])) {
  Add-Type -Language CSharp -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;

// Thrown once the child has been launched: a timeout or a wait failure. The
// command may have run, so the caller must not run it again.
public class DemotedRunException : Exception {
  public DemotedRunException(string m) : base(m) { }
}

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
      if (w == WAIT_TIMEOUT) {
        // TerminateProcess ends the cmd.exe only; the tree it started (the
        // program under test) is ended by taskkill /T.
        try {
          System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("taskkill.exe",
            "/T /F /PID " + pi.dwProcessId) { UseShellExecute = false, CreateNoWindow = true }).WaitForExit(15000);
        } catch (Exception) { }
        TerminateProcess(pi.hProcess, 0xFFFF);
        throw new DemotedRunException("demoted process timed out after " + timeoutMs + " ms and its process tree was killed: " + cmdline);
      }
      if (w != WAIT_OBJECT_0) throw new DemotedRunException("WaitForSingleObject: " + new Win32Exception(Marshal.GetLastWin32Error()).Message);
      uint code;
      if (!GetExitCodeProcess(pi.hProcess, out code)) throw new DemotedRunException("GetExitCodeProcess: " + new Win32Exception(Marshal.GetLastWin32Error()).Message);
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
$script:DemotionGrants = [System.Collections.Generic.List[string]]::new()   # applied
$script:DemotionWanted = [System.Collections.Generic.List[object]]::new()   # @{ Path; Rights }
$script:DemotionDescription = 'windd host tests (temporary)'

# The `Log on as a batch job` right (SeBatchLogonRight) for an account, through
# the LSA policy API: one right on one SID, nothing else in the policy touched.
# A scheduled task for a password account does not start without it (fact i's
# task ran as an Administrators member, which holds it).
if (-not ('WinddLsa' -as [type])) {
  Add-Type -Language CSharp -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
public static class WinddLsa {
  [StructLayout(LayoutKind.Sequential)]
  struct LSA_OBJECT_ATTRIBUTES {
    public int Length; public IntPtr RootDirectory; public IntPtr ObjectName;
    public uint Attributes; public IntPtr SecurityDescriptor; public IntPtr SecurityQualityOfService;
  }
  [StructLayout(LayoutKind.Sequential)]
  struct LSA_UNICODE_STRING { public ushort Length; public ushort MaximumLength; public IntPtr Buffer; }
  [DllImport("advapi32.dll")] static extern uint LsaOpenPolicy(IntPtr system, ref LSA_OBJECT_ATTRIBUTES attrs, uint access, out IntPtr policy);
  [DllImport("advapi32.dll")] static extern uint LsaAddAccountRights(IntPtr policy, byte[] sid, LSA_UNICODE_STRING[] rights, uint count);
  [DllImport("advapi32.dll")] static extern uint LsaRemoveAccountRights(IntPtr policy, byte[] sid, bool all, LSA_UNICODE_STRING[] rights, uint count);
  [DllImport("advapi32.dll")] static extern uint LsaClose(IntPtr policy);
  [DllImport("advapi32.dll")] static extern uint LsaNtStatusToWinError(uint status);

  static void Change(string sidText, string right, bool add) {
    var sid = new System.Security.Principal.SecurityIdentifier(sidText);
    byte[] bytes = new byte[sid.BinaryLength];
    sid.GetBinaryForm(bytes, 0);
    var attrs = new LSA_OBJECT_ATTRIBUTES();
    attrs.Length = Marshal.SizeOf(typeof(LSA_OBJECT_ATTRIBUTES));
    IntPtr policy;
    uint st = LsaOpenPolicy(IntPtr.Zero, ref attrs, 0x810, out policy); // CREATE_ACCOUNT | LOOKUP_NAMES
    if (st != 0) throw new Win32Exception((int)LsaNtStatusToWinError(st), "LsaOpenPolicy");
    IntPtr buf = Marshal.StringToHGlobalUni(right);
    try {
      var rights = new LSA_UNICODE_STRING[1];
      rights[0].Length = (ushort)(right.Length * 2);
      rights[0].MaximumLength = (ushort)(right.Length * 2 + 2);
      rights[0].Buffer = buf;
      st = add ? LsaAddAccountRights(policy, bytes, rights, 1)
               : LsaRemoveAccountRights(policy, bytes, false, rights, 1);
      // A removal for an account or right that is already gone is the goal.
      if (st != 0 && !(!add && LsaNtStatusToWinError(st) == 2))
        throw new Win32Exception((int)LsaNtStatusToWinError(st), add ? "LsaAddAccountRights" : "LsaRemoveAccountRights");
    } finally { Marshal.FreeHGlobal(buf); LsaClose(policy); }
  }
  public static void Grant(string sid, string right) { Change(sid, right, true); }
  public static void Revoke(string sid, string right) { Change(sid, right, false); }
}
'@
}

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

# Create the standard local user, member of Users only, then apply the grants
# recorded so far. An account of that name that already exists was left by a
# killed run: it is deleted and recreated, so its old SID (and any ACE still
# naming it) is dead. An account of that name that is not ours is refused.
# Needs elevation.
function Initialize-DemotionUser {
  [CmdletBinding()]
  param()
  if ($script:DemotionUser) { return $script:DemotionUser }
  if (-not (Test-Elevated)) { throw "creating $($script:DemotionUserName) needs an elevated shell" }
  $name = $script:DemotionUserName
  $pw = New-DemotionPassword
  $step = 'ConvertTo-SecureString'
  $made = $false
  try {
    $secure = ConvertTo-SecureString $pw -AsPlainText -Force
    $step = 'Get-LocalUser'
    $u = Get-LocalUser -Name $name -ErrorAction SilentlyContinue
    $left = Get-DemotionLeftoverAction -Account $u -Marker $script:DemotionDescription
    if ($left -eq 'refuse') {
      throw "an account named $name exists and was not created by these scripts (description '$($u.Description)'); not touching it"
    }
    if ($left -eq 'replace') {
      $step = 'Remove-LocalUser (account left by a killed run)'
      Remove-LocalUser -Name $name -ErrorAction Stop
    }
    $step = 'New-LocalUser'
    New-LocalUser -Name $name -Password $secure -PasswordNeverExpires -AccountNeverExpires `
      -UserMayNotChangePassword -Description $script:DemotionDescription -ErrorAction Stop | Out-Null
    $made = $true
    $u = Get-LocalUser -Name $name -ErrorAction Stop
    $step = 'Add-LocalGroupMember Users'
    Add-LocalGroupMember -SID 'S-1-5-32-545' -Member $name -ErrorAction Stop
    $step = 'Get-LocalGroupMember Administrators'
    $admins = @(Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction Stop | Where-Object { $_.SID -eq $u.SID })
    if ($admins.Count -gt 0) {
      $step = 'Remove-LocalGroupMember Administrators'
      Remove-LocalGroupMember -SID 'S-1-5-32-544' -Member $name -ErrorAction Stop
    }
  } catch {
    # Remove-DemotionUser only deletes what $script:DemotionUser names, so an
    # account this call created before failing is removed here.
    if ($made) { try { Remove-LocalUser -Name $name -ErrorAction Stop } catch { Write-Warning "could not remove the half-made $name : $($_.Exception.Message)" } }
    throw "local user setup failed at ${step}: $($_.Exception.Message)"
  }
  $script:DemotionUser = [pscustomobject]@{ Name = $name; Password = $pw; Sid = $u.SID.Value }
  foreach ($w in @($script:DemotionWanted)) { Add-DemotionGrant $script:DemotionUser $w.Path $w.Rights }
  $script:DemotionUser
}

function Add-DemotionGrant($User, [string] $Path, [string] $Rights) {
  # A directory's ACE is inherited by what is created in it; a file's is not.
  $inherit = if (Test-Path -LiteralPath $Path -PathType Container) { '(OI)(CI)' } else { '' }
  try {
    Invoke-Icacls @($Path, '/grant', "*$($User.Sid):$inherit$Rights")
  } catch {
    throw "granting $Rights on '$Path' to $($User.Name) failed: $($_.Exception.Message)"
  }
  if (-not $script:DemotionGrants.Contains($Path)) { $script:DemotionGrants.Add($Path) }
}

# Record that the demotion user needs $Rights ('M' modify or 'RX') on a path.
# The ACE is applied as soon as the account exists (at once when it already
# does) and taken back by Remove-DemotionUser. Recording does not create the
# account, so a linked or SAFER token never costs one.
function Grant-DemotionAccess {
  [CmdletBinding()]
  param([Parameter(Mandatory)][string] $Path, [ValidateSet('M', 'RX')][string] $Rights = 'RX')
  $script:DemotionWanted.Add(@{ Path = $Path; Rights = $Rights })
  if ($script:DemotionUser) { Add-DemotionGrant $script:DemotionUser $Path $Rights }
}

# Undo Initialize-DemotionUser: remove the ACEs granted, then the account.
# Safe to call when nothing was created, and never throws. Only the account
# this session created (its SID, held in $script:DemotionUser) is deleted, and
# only while it still carries the marker description: where the linked token
# works nothing is created, and a real account of that name is left alone.
function Remove-DemotionUser {
  [CmdletBinding()]
  param()
  $name = $script:DemotionUserName
  $sid = if ($script:DemotionUser) { $script:DemotionUser.Sid } else { $null }
  if (-not $sid) { $script:DemotionGrants.Clear(); $script:DemotionWanted.Clear(); return }
  foreach ($p in $script:DemotionGrants) {
    if (Test-Path -LiteralPath $p) {
      try { Invoke-Icacls @($p, '/remove', "*$sid") } catch { Write-Warning "Remove-DemotionUser: $($_.Exception.Message)" }
    }
  }
  $script:DemotionGrants.Clear()
  $script:DemotionWanted.Clear()
  $script:DemotionUser = $null
  if (-not (Test-Elevated)) { Write-Warning "Remove-DemotionUser: not elevated, $name left in place"; return }
  try {
    $acct = Get-LocalUser -Name $name -ErrorAction SilentlyContinue
    $act = Get-DemotionRemoveAction -Account $acct -CreatedSid $sid -Marker $script:DemotionDescription
    if ($act -eq 'keep') { Write-Warning "Remove-DemotionUser: $name is not the account this run created (SID or description differs); left in place"; return }
    if ($act -eq 'delete') { Remove-LocalUser -SID $sid -ErrorAction Stop }
  } catch { Write-Warning "Remove-DemotionUser: Remove-LocalUser $name failed: $($_.Exception.Message)" }
}

function Grant-DemotionBatchRight {
  [CmdletBinding()]
  param([Parameter(Mandatory)][string] $Sid)
  if (-not (Test-Elevated)) { throw 'granting the batch logon right needs an elevated shell' }
  [WinddLsa]::Grant($Sid, 'SeBatchLogonRight')
}

# Never throws: the caller is in a finally.
function Revoke-DemotionBatchRight {
  [CmdletBinding()]
  param([Parameter(Mandatory)][string] $Sid)
  try { [WinddLsa]::Revoke($Sid, 'SeBatchLogonRight') }
  catch { Write-Warning "Revoke-DemotionBatchRight: $($_.Exception.Message)" }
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

function Invoke-Demoted {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string] $FilePath,
    [string[]] $ArgumentList = @(),
    [hashtable] $Env = @{},
    [int] $TimeoutSeconds = 120,
    [ValidateSet('Auto', 'Linked', 'Safer', 'LocalUser')][string] $Kind = 'Auto'
  )
  $setters = ''
  foreach ($k in $Env.Keys) {
    $v = [string] $Env[$k]
    if ($k -notmatch '\A[A-Za-z_][A-Za-z0-9_]*\z') { throw "Invoke-Demoted: bad environment variable name: $k" }
    if ($v -match '["%&|<>^]') { throw "Invoke-Demoted cannot pass an environment value containing a double quote, percent sign or cmd metacharacter: $k" }
    $setters += 'set "' + $k + '=' + $v + '"&& '
  }
  $exe = (Get-Command $FilePath -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
  $inner = (ConvertTo-CmdArg $exe) + (($ArgumentList | ForEach-Object { ' ' + (ConvertTo-CmdArg $_) }) -join '')

  $kinds = if ($Kind -eq 'Auto') { @('Linked', 'Safer', 'LocalUser') } else { @($Kind) }
  $errors = @()
  foreach ($k in $kinds) {
    $tok = $null
    $dir = $null
    $base = $null
    try {
      $tok = Get-DemotedToken -Kind $k

      # Output files. The token kinds that are the caller's own user use the
      # caller's temp; the local user cannot reach another profile, so it
      # gets a directory under ProgramData. Either way the directory is made
      # with a protected DACL that names who may write in it.
      $base = if ($tok.Kind -eq 'localuser') { [Environment]::GetFolderPath('CommonApplicationData') } else { [IO.Path]::GetTempPath() }
      $u = if ($tok.Kind -eq 'localuser') { Initialize-DemotionUser } else { $null }
      $writer = if ($u) { $u.Sid } else { $null }
      $dir = New-DemoteDirectory -Base $base -WriterSid $writer
      $out = Join-Path $dir 'out.txt'
      $err = Join-Path $dir 'err.txt'
      $cmd = '"{0}" /d /s /c "{1}{2} >"{3}" 2>"{4}""' -f $env:ComSpec, $setters, $inner, $out, $err

      $method = $null
      if ($tok.Kind -eq 'localuser') {
        if (-not (Test-PubliclyReadable $exe)) { Grant-DemotionAccess -Path $exe -Rights RX }
        $envTok = $tok.Handle   # LogonUserW token, only used for the environment block
        $code = [WinddDemote]::RunAsUser($u.Name, $u.Password, $envTok, $cmd, $dir, $TimeoutSeconds * 1000, [ref] $method)
      } else {
        $code = [WinddDemote]::Run($tok.Handle, $cmd, $TimeoutSeconds * 1000, [ref] $method)
      }
      # The directory was writable by the demoted process: re-check it, and
      # never read through a link.
      $bad = @(Get-DemoteDirFindings -Path $dir -Base $base -WriterSid $writer)
      if ($bad.Count -gt 0) { throw "demote directory changed while the command ran: $($bad -join '; ')" }
      $so = Read-DemoteOutput $out
      $se = Read-DemoteOutput $err
      return [pscustomobject]@{
        ExitCode = [int] $code; StdOut = $so; StdErr = $se
        TokenKind = $tok.Kind; Method = $method
      }
    } catch {
      # Only a failure to launch falls through to the next token kind. Once the
      # command has been launched (timeout, wait failure) it may have run, and
      # it is not run again.
      for ($e = $_.Exception; $e; $e = $e.InnerException) {
        if ($e.GetType().Name -eq 'DemotedRunException') { throw "Invoke-Demoted ($k): $($e.Message)" }
      }
      $errors += "${k}: $($_.Exception.Message)"
    } finally {
      if ($tok) { Close-DemotedToken $tok }
      if ($dir) { Remove-DemoteDirectory -Path $dir -Base $base }
    }
  }
  throw "Invoke-Demoted failed ($($errors -join '; '))"
}

Export-ModuleMember -Function Get-DemotedToken, Close-DemotedToken, Invoke-Demoted,
  Initialize-DemotionUser, Grant-DemotionAccess, Remove-DemotionUser,
  Grant-DemotionBatchRight, Revoke-DemotionBatchRight
