# relaunch_o.ps1 - RFC-0009 s1-probe-o: dot-sourced by relaunch_spike.ps1 for `-Probe o`.
# Run it UNELEVATED, from a LOCAL STANDARD-USER account; the operator approves the one UAC
# dialog with the dev host's administrator credentials (over the shoulder).
#
#   pwsh -NoProfile -File bench\relaunch_spike.ps1 -Probe o
#
# Steps (each interactive step is a Read-Host; every wait is bounded):
#   0  refuses to run elevated; prints the env line and who the parent is
#   p? asks whether Administrator protection is on (and reads the registry value that names it)
#   k  optional: a UNC share and credentials; `net use /user:` it in THIS user's session
#   o  one elevated launch of attachspike.exe --probe-o (facts o, p and the k access test):
#      SeDebugPrivilege, OpenProcess on the parent, OpenProcessToken on the parent, TokenUser
#      and TokenElevationType against the parent's, AttachConsole, DuplicateHandle of a handle
#      the parent opened, windd's sudoState, and access to the UNC path as the elevated account
#   u  optional: ConsentPromptBehaviorUser=0 (the operator sets it from an ELEVATED shell with
#      the printed command and restores it afterwards), then ShellExecuteExW runas: ok and code
# -Control runs the child UNELEVATED as the current user through CreateProcess (no dialog, no
# k, no u): a smoke of the plumbing, labelled in every line as NOT the fact.
# Results print and go to bin\bench\relaunch-o-<pid>.txt (relaunch-o-control-<pid>.txt).

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class OProbe {
  [DllImport("advapi32.dll", SetLastError = true)] static extern bool OpenProcessToken(IntPtr p, uint access, out IntPtr tok);
  [DllImport("advapi32.dll", SetLastError = true)] static extern bool GetTokenInformation(IntPtr tok, int cls, out int info, int n, out int ret);
  [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
  [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
  // The same format as attachspike's sidOf: TokenElevationType (18) and TokenElevation (20).
  public static string Elevation() {
    IntPtr t;
    if (!OpenProcessToken(GetCurrentProcess(), 8, out t)) return "open-token-failed " + Marshal.GetLastWin32Error();
    int et, el, r;
    GetTokenInformation(t, 18, out et, 4, out r);
    GetTokenInformation(t, 20, out el, 4, out r);
    CloseHandle(t);
    return "elevationtype=" + et + " elevated=" + el;
  }
}
'@

function Get-OEnvLine {
  $ub = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').UBR
  "env: build=$([Environment]::OSVersion.Version.Build).$ub EnableLUA=$(Get-Reg EnableLUA) ConsentPromptBehaviorAdmin=$(Get-Reg ConsentPromptBehaviorAdmin) ConsentPromptBehaviorUser=$(Get-Reg ConsentPromptBehaviorUser) PromptOnSecureDesktop=$(Get-Reg PromptOnSecureDesktop)"
}

function Save-OResult($lines, [bool]$isControl) {
  $name = if ($isControl) { "relaunch-o-control-$PID.txt" } else { "relaunch-o-$PID.txt" }
  $f = Join-Path (Split-Path -Parent $Exe) $name
  try { $lines | Set-Content -LiteralPath $f -ErrorAction Stop }
  catch {
    $f = Join-Path ([IO.Path]::GetTempPath()) $name
    $lines | Set-Content -LiteralPath $f
    Write-Host "(bin\bench was not writable by this account)"
  }
  Write-Host "results: $f"
}

# The codes launchFailureWords names, read from src\windd\sudoadvice.nim so the comparison follows the source.
function Get-LaunchFailureCodes {
  $f = Join-Path $PSScriptRoot '..\src\windd\sudoadvice.nim'
  if (Test-Path -LiteralPath $f) {
    $t = Get-Content -Raw -LiteralPath $f
    if ($t -match '(?s)func launchFailureWords\*.*?\r?\n\s*else:') {
      $codes = @([regex]::Matches($Matches[0], '(?m)^\s*of (\d+):') | ForEach-Object { [int]$_.Groups[1].Value })
      if ($codes.Count -gt 0) { return @{ Codes = $codes; Source = $f } }
    }
  }
  @{ Codes = @(1223, 1260, 225, 8235); Source = 'built-in copy of the four codes (src\windd\sudoadvice.nim was not readable here)' }
}

function Get-RegValueRaw($path, $name) {
  $v = Get-ItemProperty -LiteralPath $path -Name $name -ErrorAction SilentlyContinue
  if ($null -eq $v) { 'absent' } else { [string]$v.$name }
}

function Invoke-OProbe {
  if (Test-Elevated) {
    Write-Host 'REFUSED: this shell is elevated. Run it unelevated, from a local standard-user account.'
    exit 1
  }
  $out = New-Object System.Collections.Generic.List[string]
  function Say($t) { $out.Add($t); Write-Host $t }
  $isControl = [bool]$Control
  if ($isControl) { Say 'CONTROL RUN: the child is UNELEVATED and runs as the current user through CreateProcess. This is a plumbing smoke, NOT the fact; no dialog, no k, no u.' }
  Say (Get-OEnvLine)

  # who the parent is
  $me = [Security.Principal.WindowsIdentity]::GetCurrent()
  $parentSid = $me.User.Value
  $parentElev = [OProbe]::Elevation()
  Say "parent: pid=$PID user=$($me.Name) sid=$parentSid $parentElev"
  # The system copies by full path: a shell with Git or MSYS on PATH has other whoami and net.
  $sys32 = [Environment]::GetFolderPath('System')
  $netExe = Join-Path $sys32 'net.exe'
  $groups = (& (Join-Path $sys32 'whoami.exe') /groups 2>&1 | Out-String)
  $adminGroup = $groups -match 'S-1-5-32-544'
  Say "parent: Administrators group on the token=$adminGroup (a standard user has none; True with a filtered token means this is a split-token administrator, which is not the fact o case)"
  if ($adminGroup -and -not $isControl) {
    $ans = Read-Host 'This account is in the Administrators group. The result is not the fact. Continue anyway? (y/N)'
    if ($ans -notmatch '^[yY]') { Say 'stopped by the operator: the account is not a standard user'; Save-OResult $out $isControl; return }
  }

  # p: is Administrator protection on?
  $tam = Get-Reg 'TypeOfAdminApprovalMode'
  Say "p: registry HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System TypeOfAdminApprovalMode=$tam (read as: 2 = Administrator protection, 1 or absent = Admin Approval Mode; this mapping is not verified on this host, so the operator's answer below is recorded beside it)"
  $apAnswer = 'n/a (control)'
  if (-not $isControl) {
    $apAnswer = Read-Host 'Is Administrator protection turned ON on this host (Windows Security > Account protection, or the policy "Configure type of Admin Approval Mode")? y / n / unknown'
  }
  Say "p: operator says Administrator protection on=$apAnswer"
  $apOn = ($apAnswer -match '^[yY]') -or ($tam -eq '2')
  $sudoExe = Test-Path -LiteralPath (Join-Path $env:SystemRoot 'System32\sudo.exe')
  Say ("p: sudo.exe present=$sudoExe setting(HKLM CurrentVersion\Sudo Enabled)=$(Get-RegValueRaw 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Sudo' 'Enabled') " +
       "policy(HKLM Policies\Microsoft\Windows\Sudo Enabled)=$(Get-RegValueRaw 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Sudo' 'Enabled')")

  # a directory both accounts can write, holding a copy of the child
  $shared = Join-Path ([IO.Path]::GetTempPath()) "relaunch-o-$PID"
  New-Item -ItemType Directory -Force $shared | Out-Null
  $mapped = $null
  $dupStream = $null
  try {
    $aclOut = (& (Join-Path $sys32 'icacls.exe') $shared /grant '*S-1-5-11:(OI)(CI)M' 2>&1 | Out-String).Trim()
    $acl = if ($aclOut -match 'Successfully processed 1 files') { 'granted' } else { $aclOut }
    Say "setup: shared dir $shared (Authenticated Users modify, removed at the end): $($acl -replace '\s+', ' ')"
    $childExe = Join-Path $shared 'attachspike.exe'
    Copy-Item -LiteralPath $Exe -Destination $childExe -Force
    $log = Join-Path $shared 'o.log'

    # k: the credential half, optional
    $unc = ''
    if ($isControl) {
      Say 'k: skipped under -Control'
    } else {
      $share = Read-Host 'k (optional): a UNC share you can reach with explicit credentials, e.g. \\host\share (Enter to skip)'
      if ($share.Trim()) {
        $unc = $share.Trim().TrimEnd('\')
        $user = Read-Host "k: user for $unc, as DOMAIN\user or host\user (Enter to skip)"
        if (-not $user.Trim()) { $unc = ''; Say 'k: not measured: no user given' }
        else {
          Write-Host "k: net use will ask for the password at the console (it is not stored or logged)"
          & $netExe use $unc "/user:$($user.Trim())" '*'
          $nuCode = $LASTEXITCODE
          Say "k: net use $unc /user:$($user.Trim()) exit=$nuCode"
          if ($nuCode -ne 0) { $unc = ''; Say 'k: not measured: net use failed' }
          else {
            $mapped = $unc
            $pa = Test-Path -LiteralPath $unc
            Say "k: parent ($($me.Name), standard user's session) Test-Path $unc=$pa"
            $parentConn = ((& $netExe use 2>&1 | Out-String) -split "`r?`n" | Where-Object { $_ -match [regex]::Escape($unc) }) -join ' | '
            Say "k: parent net use line: $parentConn"
          }
        }
      } else { Say 'k: skipped by the operator' }
    }

    # a handle the parent opens, for the child's DuplicateHandle (stands in for a redirected std handle)
    $dupPath = Join-Path $shared 'dup.txt'
    $dupStream = [IO.File]::Open($dupPath, 'Create', 'ReadWrite', 'ReadWrite')
    $dupVal = $dupStream.SafeFileHandle.DangerousGetHandle().ToInt64()
    Say "setup: parent file handle $dupVal opened on $dupPath for the child to DuplicateHandle (a stand-in for a redirected std handle, which a console run does not have)"

    # o, p, k access: the one elevated launch
    $q = '"'
    $childArgs = "--probe-o $PID $parentSid $q$log$q $dupVal"
    if ($unc) { $childArgs += " $q$unc$q" }
    if ($isControl) {
      $r = [EnvProbe]::StartNewConsole("$q$childExe$q $childArgs", $shared, $true)
      $code = [EnvProbe]::Wait($r, 60000)
      if ($code -eq -1) { [EnvProbe]::Kill($r) }
      $launch = "control: unelevated CreateProcess exit=$(if ($code -eq -1) { 'timeout (killed)' } else { $code })"
    } else {
      Write-Host ''
      Write-Host 'OPERATOR: next is ONE UAC prompt. Approve it with the dev host administrator credentials.'
      Write-Host 'The wait is bounded at 3 minutes; declining ends the step with the code recorded.'
      [void](Read-Host 'Press Enter to launch the elevated child')
      $launch = [EnvProbe]::Launch($childExe, $childArgs, $shared, [IntPtr]::Zero, 60000, 200000)
    }
    Say "o: launch: $launch"

    $lines = if (Test-Path -LiteralPath $log) { @(Get-Content -LiteralPath $log) } else { @() }
    if ($lines.Count -eq 0) { Say 'o: no child log: the child did not run or could not write the shared dir' }
    foreach ($l in $lines) { Say "o: child: $l" }
    $tag = if ($isControl) { ' (CONTROL, not the fact)' } else { '' }
    $childTu = (($lines | Where-Object { $_ -like 'tokenuser=*' } | Select-Object -First 1) -replace '^tokenuser=', '')
    if ($childTu) {
      $childSid = ($childTu -split ' ')[0]
      $cmp = if ($childSid -ceq $parentSid) { 'same' } else { 'other' }
      Say "o: TokenUser child=$childSid parent=$parentSid compare=$cmp$tag"
      Say "o: elevation child=[$(($childTu -split ' ', 2)[1])] parent=[$parentElev]$tag"
    } else { Say 'o: child TokenUser not read' }
    $after = ($lines | Where-Object { $_ -like 'parent-after-seDebug:*' } | Select-Object -First 1)
    $before = ($lines | Where-Object { $_ -like 'parent-before-seDebug:*' } | Select-Object -First 1)
    foreach ($pair in @(@('before SeDebug', $before), @('after SeDebug', $after))) {
      if ($pair[1]) {
        $denied = $pair[1] -match 'open-token-failed (\d+)|query-open-failed err=(\d+)'
        $m = [regex]::Match($pair[1], '(?i)open=(true|false) err=(\d+)')
        Say "o: $($pair[0]): OpenProcess(DUP_HANDLE|QUERY_LIMITED|SYNCHRONIZE) open=$($m.Groups[1].Value) err=$($m.Groups[2].Value); OpenProcessToken on the parent denied=$denied$tag"
      }
    }
    $att = ($lines | Where-Object { $_ -like 'attach=*' } | Select-Object -First 1)
    $dup = ($lines | Where-Object { $_ -like 'dup: DuplicateHandle*' } | Select-Object -First 1)
    Say "o: AttachConsole: $att; DuplicateHandle: $dup$tag"
    $dupStream.Flush()
    $back = try {
      $rs = [IO.File]::Open($dupPath, 'Open', 'Read', 'ReadWrite')
      try { (New-Object IO.StreamReader($rs)).ReadToEnd() } finally { $rs.Dispose() }
    } catch { "read failed: $($_.Exception.Message)" }
    Say "o: text the child wrote through the duplicated handle, read back by the parent: [$back]$tag"

    # p: the same child under Administrator protection
    if ($apOn) {
      Say "p: Administrator protection reported on. TokenUser, TokenElevationType, attach, DuplicateHandle, the SeDebug open and windd's sudostate are the o lines above (same launch): child [$childTu] vs parent [$parentSid $parentElev]. The note text is s3e's, not produced here.$tag"
    } else {
      Say 'p: not measured / not available: Administrator protection is not on for this host (registry and operator answer above)'
    }

    # k: the elevated child's side
    if ($unc) {
      foreach ($l in ($lines | Where-Object { $_ -like 'k: *' -or $_ -like 'whoami=*' })) { Say "k: child side: $l" }
      Say 'k: read: whoami names the account the child runs as; the unc open and WNetGetUserName give the access result and the account the redirector connected as for that name in the elevated logon session'
    }

    # u
    if ($isControl) { Say 'u: skipped under -Control' }
    else {
      $go = Read-Host 'u (optional): measure ShellExecuteExW runas with ConsentPromptBehaviorUser=0? Needs a one-line registry change from an elevated shell. (y/N)'
      if ($go -notmatch '^[yY]') { Say 'u: skipped by the operator' }
      else {
        $key = 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
        $uBefore = Get-Reg 'ConsentPromptBehaviorUser'
        Say "u: ConsentPromptBehaviorUser before=$uBefore"
        $setCmd = "reg add $key /v ConsentPromptBehaviorUser /t REG_DWORD /d 0 /f"
        $restoreCmd = if ($uBefore -eq 'absent') { "reg delete $key /v ConsentPromptBehaviorUser /f" } else { "reg add $key /v ConsentPromptBehaviorUser /t REG_DWORD /d $uBefore /f" }
        Write-Host ''
        Write-Host 'OPERATOR: in an ELEVATED shell (an administrator account, not this one), run:'
        Write-Host "    $setCmd"
        Write-Host 'and RESTORE it afterwards (this script asks you to, below). If this script dies, still run:'
        Write-Host "    $restoreCmd"
        [void](Read-Host 'Press Enter once the value is set to 0')
        $uNow = Get-Reg 'ConsentPromptBehaviorUser'
        Say "u: ConsentPromptBehaviorUser now=$uNow"
        if ("$uNow" -ne '0') { Say "u: not measured: the value is $uNow, not 0" }
        else {
          Write-Host 'u: launching runas (a dialog should NOT appear; if one does, decline it). Bounded at 3 minutes.'
          $ur = [EnvProbe]::Launch($childExe, '--version', $shared, [IntPtr]::Zero, 10000, 200000)
          $dlg = Read-Host 'Did any dialog appear? (y/n)'
          Say "u: ShellExecuteExW runas with ConsentPromptBehaviorUser=0: $ur; operator saw a dialog=$dlg"
          $em = [regex]::Match($ur, 'ok=(True|False) err=(\d+)')
          if ($em.Groups[1].Value -eq 'False') {
            $ec = [int]$em.Groups[2].Value
            $known = Get-LaunchFailureCodes
            $isNew = $known.Codes -notcontains $ec
            Say "u: code=$ec; launchFailureWords names $($known.Codes -join ', ') (from $($known.Source)); new=$isNew$(if ($isNew) { ' (s1a-ii adds it, otherwise it takes the else words)' })"
          } elseif ($em.Groups[1].Value -eq 'True') {
            Say 'u: the launch succeeded (ok=True): no failure code to compare'
          } else { Say "u: result not parsed: $ur" }
        }
        Write-Host ''
        Write-Host 'OPERATOR: restore the value now, from the elevated shell:'
        Write-Host "    $restoreCmd"
        [void](Read-Host 'Press Enter once it is restored')
        $uAfter = Get-Reg 'ConsentPromptBehaviorUser'
        Say "u: ConsentPromptBehaviorUser after restore=$uAfter (before was $uBefore); restored=$("$uAfter" -eq "$uBefore")"
        if ("$uAfter" -ne "$uBefore") { Write-Host "WARNING: the value is not what it was. Run: $restoreCmd" }
      }
    }
  } finally {
    if ($dupStream) { $dupStream.Dispose() }
    if ($mapped) { & $netExe use $mapped /delete /y 2>&1 | Out-Null; Say "cleanup: net use $mapped deleted" }
    Remove-Item -LiteralPath $shared -Recurse -Force -ErrorAction SilentlyContinue
    Say "cleanup: removed $shared"
  }
  Save-OResult $out $isControl
}
