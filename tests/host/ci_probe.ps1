# ci_probe.ps1 - environment probe for the host gates (RFC-0001 s9).
#
# Requires elevation. Asserts that a fixed VHD can be attached read-only, that
# a console exists for ctrl events (s18), and that a non-elevated token can be
# produced and actually runs a process non-elevated (s15, s17). Prints and
# records:  CI-PROBE token=linked|safer|localuser console=<how> vhd=ok
$ErrorActionPreference = 'Stop'

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  [Console]::Error.WriteLine('ci_probe: this script must run from an elevated shell')
  exit 1
}

. "$PSScriptRoot\New-FixedVhd.ps1"
Import-Module "$PSScriptRoot\Demote.psm1" -Force

Add-Type -Language CSharp -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class ProbeConsole {
  [DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
  [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
  static extern IntPtr CreateFileW(string name, uint access, uint share, IntPtr sa, uint disp, uint flags, IntPtr tmpl);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetConsoleMode(IntPtr h, out uint mode);
  [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
  public static bool ConoutHasMode() {
    // GENERIC_READ|GENERIC_WRITE, FILE_SHARE_READ|WRITE, OPEN_EXISTING
    IntPtr h = CreateFileW("CONOUT$", 0xC0000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
    if (h == new IntPtr(-1)) return false;
    try { uint m; return GetConsoleMode(h, out m); } finally { CloseHandle(h); }
  }
}
'@

$repo = (Resolve-Path "$PSScriptRoot\..\..").Path
$results = Join-Path $repo 'testresults'
[IO.Directory]::CreateDirectory($results) | Out-Null

function Fail([string] $msg) {
  [Console]::Error.WriteLine("ci_probe: $msg")
  try { Remove-DemotionUser } catch { }   # exit skips the caller's finally
  exit 1
}

# 1. A fixed VHD attaches read-only and reports a disk number.
$vhd = Join-Path ([IO.Path]::GetTempPath()) ("windd-ci-probe-" + [guid]::NewGuid().ToString('N') + '.vhd')
try {
  $payload = New-Object byte[] (4MB)
  [Random]::new(7).NextBytes($payload)
  $payload[510] = 0; $payload[511] = 0
  New-FixedVhd -Path $vhd -Payload $payload | Out-Null
  $m = Mount-TestVhd -Path $vhd
  if ($m.Number -isnot [int]) { Fail 'Mount-TestVhd did not return a disk number' }
  Write-Host "ci_probe: fixed VHD attached as disk $($m.Number)"
} catch {
  Fail "VHD attach failed: $($_.Exception.Message)"
} finally {
  try { Dismount-TestVhd -Path $vhd } catch { Write-Host "ci_probe: detach: $($_.Exception.Message)" }
  Remove-Item -Force $vhd -ErrorAction SilentlyContinue
}

# 2. A console exists for ctrl events.
$console = $null
if ([ProbeConsole]::GetConsoleWindow() -ne [IntPtr]::Zero) { $console = 'window' }
elseif ([ProbeConsole]::ConoutHasMode()) { $console = 'conout' }
if (-not $console) { Fail 'no console: GetConsoleWindow is null and CONOUT$ has no console mode (s18 needs one)' }

# 3. A non-elevated token exists and a process started with it is non-elevated.
try {
  $r = Invoke-Demoted -FilePath 'whoami.exe' -ArgumentList '/groups'
} catch {
  Fail "no usable de-elevation token (s15 and s17 depend on one): $($_.Exception.Message)"
} finally {
  Remove-DemotionUser
}
if ($r.ExitCode -ne 0) { Fail "whoami under the demoted token exited $($r.ExitCode): $($r.StdErr)" }
if ($r.StdOut -match 'S-1-16-12288') {
  Fail "process under the $($r.TokenKind) token still carries the high integrity label"
}
Write-Host "ci_probe: demoted process ($($r.TokenKind) via $($r.Method)) lacks S-1-16-12288"

$line = "CI-PROBE token=$($r.TokenKind) console=$console vhd=ok"
Write-Host $line
[IO.File]::WriteAllText((Join-Path $results 'ci_probe.txt'), $line + "`n")
exit 0
