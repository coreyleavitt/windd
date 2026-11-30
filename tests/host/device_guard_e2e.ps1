# device_guard_e2e.ps1 - RFC-0002 s12 gate: load-bearing property 2 through
# windd.exe on the host. windd never writes a byte to a disk that hosts the
# system, boot, pagefile, dump or VHD host volume: the guard refuses it from the
# zero-access probe (the ordinary case), and when the disk number moves between
# the confirmation and the write-open, the pin check on the write handle refuses
# before the first write (the race). Requires elevation, bin\windd.exe and
# bin\ptyrun.exe (dev.ps1 build).
#
# Fixtures (fixed VHDs attached READ-WRITE, the only disks windd writes here;
# their bus is file-backed virtual, so every write vector passes --allow-fixed):
#   F  New-FormattedVhd's NTFS VHD (64 MiB, WINDDFIX, known.bin), mounted with
#      a letter: the volume the place vectors put the source, the trace file and
#      the current directory on; the too-small, read-only and Ctrl+C targets.
#   A  a raw 5 MiB VHD and B a raw 8 MiB VHD, for the renumber race.
#   C  a raw 16 MiB VHD (zeros), for the sharing-violation vector: its copy
#      uses 512-byte unbuffered writes, which hold the write handle for some
#      40-60 s on a hosted runner, far longer than the second writer's refusal
#      needs.
#
# Vectors, in order:
#   * Every disk that hosts a role (the role-disk loop: Get-Disk IsBoot is the
#     system role's disk, IsSystem the ESP's, the boot role's, plus the pagefile
#     and dump disks) as disk:N, \\.\PhysicalDriveN and
#     \\.\GLOBALROOT<its DOS device>, and its boot volume as vol:C, \\.\C: and
#     \\?\Volume{GUID} (the guard judges a volume's whole disk, and a volume's
#     probe line carries its disk's number): exit 1, the guard's words, a
#     `probe role=dst` line with devnum=N, no prompt, no `open role=dst`, no
#     `lock`. Twice: as a
#     user would run it (the source, trace, cwd and windd.exe where they are;
#     when any of them is on the system disk the guard's first word is the place
#     refusal, which it ranks ahead of the verdict), and with all four moved onto
#     F's volume, where the verdict itself is reached: `refused (<first role>)`
#     and the exact roles phrase built from every role the disk hosts ("the
#     system and boot volumes": the ESP shares disk 0 with C:).
#   * The ESP vectors: its GUID path as a spelling, and the `system` trace line's
#     boot= equal to its NT device. On GitHub Actions a missing role disk or ESP
#     fails the run instead of skipping.
#   * The dump role, through the exe: DedicatedDumpFile pointed at F's volume for
#     the duration of the vector (restored, or removed when it was absent), then
#     `refused (dump)` for disk:F and `GUARD dump` in `windd list`.
#   * The place refusals against F: a source file on F's volume, WINDD_TRACE on
#     it, a current directory on it, and a disk-backed source on the target
#     itself (if=disk:F of=disk:F, the device-source place s3b owed): each exit 1
#     with "<what> is on the target disk", no `open role=dst`, no `lock`.
#   * The VHD host fact on a differencing chain (RFC-0002 review R2): a base
#     VHD on F's volume and a differencing child in the temp folder, the child
#     attached. bin\chainhosts.exe (windd's own chainHostDevices) asked of the
#     child's volume names both host volumes, the base's included: the guard's
#     host fact reads a native-boot chain from one reply, and an attach goes
#     through the same driver. Also: F's volume names its one host, and a volume
#     that is not a VHD's names none.
#   * An image larger than F: exit 1 "the write needs N bytes of the target but
#     it holds M", no `lock` line (the plan runs before the lock), the volume
#     untouched.
#   * Set-Disk -IsReadOnly on F: exit 1 `refused (read-only)` before any prompt.
#   * The renumber race on A and B, through ptyrun's pause (below).
#   * A second `windd --yes` on C while a first copy holds its write handle:
#     exit 2 with ERROR_SHARING_VIOLATION (error 32), no `xfer`; the first copy
#     exits 0.
#   * Ctrl+C mid-copy on F through ptyrun --ctrl-c-after: exit 4 ("interrupted"),
#     and in the trace flush, then update (the volume table re-read), then
#     unlock, after the lock and dismount lines.
#   * Opt-in: WINDD_E2E_USB_DISK=N writes a 4 MiB image to a real USB stick with
#     --yes and WITHOUT --allow-fixed (d1's default-allow branch), exit 0 and
#     the bytes read back. Printed as skipped when unset, which is every CI run;
#     run it locally before a release with a stick whose contents can go.
#
# The race. ptyrun runs windd against A with --pause-at "to write disk" and
# --resume-file go: when the prompt is up it creates go.paused and types nothing.
# The script then detaches A and attaches B, which Windows usually (not by
# contract) gives A's freed number, and creates go; ptyrun types A's token (taken
# from an earlier wrong-token run against A). windd's clearance is A's pin
# (identity, serial, size); the write handle it opens is PhysicalDrive<A's
# number>, now B, whose pin differs (B is a different size, so the pins cannot
# agree). Asserted: exit 1 "target changed while opening", no `lock` line, B's
# bytes unchanged (read through \\.\PhysicalDrive and, after detach, the VHD
# file). When B gets another number the race was not reproduced: the swap is
# retried (up to five attempts, the run of a missed attempt is let finish and
# its code printed as a note). If no attempt reproduces it, the pin vector is
# "skip ... race not reproduced" locally and a FAILURE under GITHUB_ACTIONS
# (Skip-OrFail), never a pass; B's bytes are checked only after a reproduced
# race. An attempt that fails in its setup (an attach timing out, no prompt, no
# pause) is cleaned up and retried the same way; it fails the run only when every
# attempt did. The final marker names the race state and the attempt count.
#
# The s1b host fact (a Windows booted from a VHD): the `system` trace line's
# host= field is printed from one run. On a machine not booted from a VHD it is
# `none`; the success path of that fact cannot be exercised unless the runner
# boots from a VHD, and is not.
#
# Mutation record (RFC-0002 mutation table, s12 rows; host only). Each is
# measured against a mutant exe from a throwaway branch: edit, commit,
# `dev.ps1 build`, run this script elevated. The measured results are in the
# RFC's Mutation table; the rows run in CI through
# .github/workflows/mutation.yml.
#   * Guard call removed: in src/windd/guard.nim `guard`, return the minted
#     clearance before the verdict is consulted. The system-disk vectors go red:
#     the prompt block (`Type ... to write disk N`) appears and the refusal is
#     "needs a console" instead of the guard's words. The vectors never pass
#     --yes on the system disk, so the red is the prompt, not a write.
#   * Pin compare on the write handle removed: in src/windd/devicewrite.nim
#     `steps` (step 2), delete the disk-pin compare, the `wTargetChanged` return
#     after the pin read (`pinRead.get.get != c.clearance.pin`); not the volume
#     extent compare (`ex.get.get != extent.get`), which is s13a's row. The race
#     vector goes red when it reproduces: exit 0 and B's bytes are A's image.
#   * Flush made conditional on conv=fsync: in devicewrite.nim `cleanup`, run
#     `open.flush` only under a flag the vectors do not pass. The Ctrl+C vector's
#     trace order goes red: no `flush role=dst` line before `update`.
#
# The runners' shared pieces (trace helpers, fixture waits, the sidecar's pure
# decisions) are HostRun.psm1's, shared with
# device_write_e2e, device_contention_e2e and list_e2e. One line per vector;
# ends with DEVICE-GUARD-E2E: PASS.
$ErrorActionPreference = 'Stop'

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  [Console]::Error.WriteLine('device_guard_e2e: this script must run from an elevated shell')
  exit 1
}
. "$PSScriptRoot\New-FixedVhd.ps1"

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$exe = Join-Path $repo 'bin\windd.exe'
$ptyrun = Join-Path $repo 'bin\ptyrun.exe'
$seam = Join-Path $repo 'bin\seam\windd.exe'
Import-Module "$PSScriptRoot\WinddBuild.psm1" -Force
Import-Module "$PSScriptRoot\HostRun.psm1" -Force
Assert-WinddBuild -Exe $exe -Repo $repo -Ptyrun -Seam | Out-Null
$results = Join-Path $repo 'testresults'
[IO.Directory]::CreateDirectory($results) | Out-Null

$failures = 0
$skips = 0
function Vector([string] $name, [bool] $ok, [string] $detail = '') {
  if ($ok) { Write-Host "ok   $name" }
  else {
    Write-Host "FAIL $name $detail"
    $script:failures++
  }
}
function Skip([string] $name, [string] $reason) {
  Write-Host "skip $name ($reason)"
  $script:skips++
}
# A precondition the GitHub windows-2025 runner always meets: there a miss is a
# failure, not a skip (HostRun.psm1 Write-PreconditionMiss prints it as
# PRECONDITION, not FAIL); off CI it is a skip.
function Skip-OrFail([string] $name, [string] $reason) {
  if (Write-PreconditionMiss $name $reason) { $script:failures++ } else { $script:skips++ }
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('windd-devguard-' + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($tmp) | Out-Null
$runSeconds = 120
Initialize-HostRun -Exe $exe -Tmp $tmp -Results $results -Prefix 'device_guard_e2e' `
  -AssertVhdDisk { param($p, $n, $s) Assert-VhdDisk -Path $p -DiskNumber $n -SizeBytes $s }

# ---------------- running windd ----------------
# Each runner sets WINDD_TRACE to a fresh file, keeps the trace for the CI
# artifact, and returns Code, Output (everything the exe printed, merged),
# StdErr (only the split runners separate it) and Trace (the lines).

# A program started as its own process with stdout and stderr in separate
# files, not waited for: the caller polls, then calls Wait-Run. WINDD_TRACE is
# in the child's environment at start and cleared here at once, so a later
# runner cannot inherit it.
function Start-Run([string] $label, [string] $File, [string[]] $ProgArgs) {
  $t = New-TracePath $label
  $outFile = Join-Path $tmp ("out{0}.txt" -f $t.Seq)
  $errFile = Join-Path $tmp ("err{0}.txt" -f $t.Seq)
  $p = Start-Process -FilePath $File -NoNewWindow -PassThru -RedirectStandardOutput $outFile -RedirectStandardError $errFile `
    -ArgumentList @($ProgArgs | ForEach-Object { Format-ProcessArg $_ })
  $null = $p.Handle
  Remove-Item Env:\WINDD_TRACE -ErrorAction SilentlyContinue
  [pscustomobject]@{ Process = $p; T = $t; OutFile = $outFile; ErrFile = $errFile; Started = [DateTime]::UtcNow }
}

function Wait-Run($h, [int] $seconds = $runSeconds) {
  $code = -1
  if (-not $h.Process.WaitForExit($seconds * 1000)) {
    & taskkill.exe /T /F /PID $h.Process.Id | Out-Null
    $h.Process.WaitForExit(30000) | Out-Null
    $code = -2
  } else { $code = $h.Process.ExitCode }
  $so = if (Test-Path -LiteralPath $h.OutFile) { Get-Content -LiteralPath $h.OutFile -Raw } else { '' }
  $se = if (Test-Path -LiteralPath $h.ErrFile) { Get-Content -LiteralPath $h.ErrFile -Raw } else { '' }
  $r = Complete-Run $h.T $code ("$so$se") "$se"
  $r | Add-Member -NotePropertyName StdOut -NotePropertyValue "$so" -PassThru |
    Add-Member -NotePropertyName Seconds -NotePropertyValue ([DateTime]::UtcNow - $h.Started).TotalSeconds -PassThru
}

# The exe in ptyrun's pseudo console, with ptyrun's own options first. The
# console merges the two streams; Output is that stream.
function Invoke-WinddPty([string] $label, [string[]] $PtyArgs, [string[]] $WinddArgs, [string] $Program = $exe) {
  $t = New-TracePath $label
  $out = ''
  $code = -1
  try {
    $out = & $ptyrun @PtyArgs '--timeout' "$runSeconds" '--' $Program @WinddArgs | Out-String
    $code = $LASTEXITCODE
  } finally { $r = Complete-Run $t $code $out '' }
  $r
}

# ---------------- reading the trace and the disk ----------------

# The index of the first trace line with the prefix, or -1; and every index.
function Get-TraceIndex([string[]] $trace, [string] $prefix) {
  $all = @()
  for ($i = 0; $i -lt $trace.Count; $i++) { if ($trace[$i].StartsWith($prefix)) { $all += $i } }
  , $all
}

function Test-NoWrite($run) {
  (Get-TraceLine $run 'open role=dst').Count -eq 0 -and (Get-TraceLine $run 'lock ').Count -eq 0
}

function Test-ProbeOf($run, [int] $disk) {
  $probe = Get-TraceLine $run 'probe role=dst '
  $probe.Count -eq 1 -and (Get-Field $probe[0] 'kind') -eq 'device' -and (Get-Field $probe[0] 'devnum') -eq [string]$disk
}

function New-RandomImage([string] $path, [int] $seed, [int] $length) {
  $b = New-Object byte[] $length
  [Random]::new($seed).NextBytes($b)
  $b[510] = 0; $b[511] = 0        # never an MBR signature: Windows must keep seeing a raw disk
  [IO.File]::WriteAllBytes($path, $b)
  , $b
}

# A zero-filled file of $length bytes, without writing them.
function New-ZeroFile([string] $path, [long] $length) {
  $fs = [IO.File]::Create($path)
  try { $fs.SetLength($length) } finally { $fs.Dispose() }
}

Add-Type -Namespace WinddTest -Name Dos -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = true)]
public static extern uint QueryDosDevice(string name, System.Text.StringBuilder target, uint max);
'@
function Get-DosDevice([int] $Number) {
  $sb = New-Object Text.StringBuilder 1024
  if ([WinddTest.Dos]::QueryDosDevice("PhysicalDrive$Number", $sb, 1024) -gt 0) { $sb.ToString() }
  else { "\Device\Harddisk$Number\DR$Number" }
}

# The NT device of a DOS-namespace name, as QueryDosDevice spells it
# (`Volume{GUID}` -> `\Device\HarddiskVolumeN`); $null when it does not resolve.
function Get-NtDevice([string] $Name) {
  $sb = New-Object Text.StringBuilder 1024
  if ([WinddTest.Dos]::QueryDosDevice($Name, $sb, 1024) -gt 0) { $sb.ToString() } else { $null }
}

# refusal.nim rolesWords: "the system volume", "the system and boot volumes",
# "the system, boot and dump volumes", in the order Get-HostedRoles returns.
function Format-RolesWords([string[]] $Roles) {
  if ($Roles.Count -eq 0) { return 'no volume' }
  if ($Roles.Count -eq 1) { return "the $($Roles[0]) volume" }
  "the $($Roles[0..($Roles.Count - 2)] -join ', ') and $($Roles[-1]) volumes"
}

# A refusal of the system disk: exit 1 with $words, the probe saw disk $disk, no
# prompt was reached, nothing opened it for write, nothing was locked.
function Test-SystemRefused([string] $name, $r, [int] $disk, [string] $words) {
  $probeOk = Test-ProbeOf $r $disk
  $noPrompt = $null -eq (Get-PromptToken $r.Output)
  Vector "$name`: exit 1 with '$words'" ($r.Code -eq 1 -and $r.Output.Contains($words)) "code=$($r.Code) output=$($r.Output.Trim())"
  Vector "$name`: probe role=dst devnum=$disk, no prompt, no open role=dst, no lock" `
    ($probeOk -and $noPrompt -and (Test-NoWrite $r)) "probeOk=$probeOk noPrompt=$noPrompt trace=$($r.Trace -join ' | ')"
}

# ---------------- CrashControl DedicatedDumpFile ----------------
# The dump vectors change a machine-wide registry value. A run killed between
# the change and the restore would leave it changed, so the original is written
# to a sidecar at a FIXED path (a per-run path could not be found by the next
# run) before the value is touched, the restore reads the sidecar, and a
# sidecar left by a killed earlier run is restored from at script start.
$crashKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\CrashControl'
# The sidecar's content goes to HKLM, so it lives in an admin-only directory
# (%ProgramData%\windd-e2e: inheritance removed, SYSTEM and Administrators
# only, owned by Administrators), never in %TEMP%, and a read verifies the
# directory and the file are admin-only before it believes either.
$dumpSidecarDir = Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'windd-e2e'
$dumpSidecar = Join-Path $dumpSidecarDir 'windd-guard-e2e-dumpfile.restore.json'
# The probe vectors' sidecar: a separate path in the same directory, so a kill
# mid-vector cannot lock or refuse the live one.
$probeSidecar = Join-Path $dumpSidecarDir 'windd-guard-e2e-probe.json'
# The one ACL policy for the directory and every file in it: owned by SYSTEM or
# Administrators, never the current user (a non-elevated process of the same user
# could have created the directory, ordinary users may create folders under
# ProgramData, or could rewrite a user-owned file through the owner's implicit
# WRITE_DAC), every allow rule for SYSTEM or Administrators, and a directory also
# has inheritance removed. New-AdminOnlySecurity builds it for a creation;
# Get-AclProblem checks it on a read; both use these SIDs.
$sidSystem = [Security.Principal.SecurityIdentifier]'S-1-5-18'
$sidAdmins = [Security.Principal.SecurityIdentifier]'S-1-5-32-544'
$adminOnlySids = @($sidSystem.Value, $sidAdmins.Value)
# A `.part` older than this is a killed write's, not a concurrent writer's.
$stalePartAge = [TimeSpan]::FromMinutes(10)

# A security descriptor of the policy, for a directory (rules inherited by its
# contents) or a file: protected, owned by Administrators, FullControl for SYSTEM
# and Administrators and nobody else.
function New-AdminOnlySecurity([bool] $isDir) {
  if ($isDir) {
    $sec = New-Object Security.AccessControl.DirectorySecurity
    $inherit = [Security.AccessControl.InheritanceFlags]'ContainerInherit,ObjectInherit'
  } else {
    $sec = New-Object Security.AccessControl.FileSecurity
    $inherit = [Security.AccessControl.InheritanceFlags]::None
  }
  $sec.SetAccessRuleProtection($true, $false)
  $sec.SetOwner($sidAdmins)
  foreach ($sid in $sidSystem, $sidAdmins) {
    $sec.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($sid, 'FullControl', $inherit, 'None', 'Allow')))
  }
  $sec
}

# Why an ACL is not admin-only, or $null (see the policy above). An unresolvable
# SID is named by its value, never thrown: this is a refusal, not a failure to
# produce one.
function Get-AclProblem($acl, [bool] $isDir) {
  try { $owner = $acl.GetOwner([Security.Principal.SecurityIdentifier]) } catch { return "its owner '$($acl.Owner)' does not resolve" }
  if ($null -eq $owner -or $owner.Value -notin $adminOnlySids) { return "its owner is $($acl.Owner), not SYSTEM or Administrators" }
  if ($isDir -and -not $acl.AreAccessRulesProtected) { return 'it inherits access rules from its parent' }
  foreach ($rule in $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
    if ($rule.AccessControlType -eq 'Allow' -and $rule.IdentityReference.Value -notin $adminOnlySids) {
      $who = try { $rule.IdentityReference.Translate([Security.Principal.NTAccount]).Value } catch { $rule.IdentityReference.Value }
      return "it grants access to $who"
    }
  }
  $null
}

# Why the path is not admin-only (not a reparse point, then Get-AclProblem), or $null.
function Get-AdminOnlyProblem([string] $path, [bool] $isDir) {
  $item = Get-Item -LiteralPath $path -Force
  if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { return 'it is a reparse point' }
  Get-AclProblem (Get-Acl -LiteralPath $path) $isDir
}

# A probe sidecar path's own files: the path and its `.refused-*` asides.
function Get-ProbeFile([string] $Path) {
  @(Get-ChildItem -LiteralPath (Split-Path -Parent $Path) -Filter ((Split-Path -Leaf $Path) + '*') -File -Force -ErrorAction SilentlyContinue)
}
function Get-ProbeAsides([string] $Path) {
  @(Get-ProbeFile $Path | Where-Object { $_.Name -like ((Split-Path -Leaf $Path) + '.refused-*') })
}
function Clear-Probe([string] $Path) {
  Get-ProbeFile $Path | Remove-Item -Force -ErrorAction SilentlyContinue
}

# The sidecar directory, created with its admin-only ACL in the creating call
# (no window where it inherits ProgramData's), then verified either way: a
# directory somebody else made first is refused, not repaired.
function Initialize-DumpSidecarDir {
  if (-not (Test-Path -LiteralPath $dumpSidecarDir)) {
    try { $null = [IO.FileSystemAclExtensions]::Create([IO.DirectoryInfo]$dumpSidecarDir, (New-AdminOnlySecurity $true)) }
    catch { Write-Host "note: creating $dumpSidecarDir failed: $($_.Exception.Message)" }
  }
  if (-not (Test-Path -LiteralPath $dumpSidecarDir -PathType Container)) { return "$dumpSidecarDir could not be created" }
  $p = Get-AdminOnlyProblem $dumpSidecarDir $true
  if ($p) { return "$dumpSidecarDir is not admin-only: $p" }
  # A temp left by a killed write; removed only here, in the verified directory,
  # and only once stale: a fresh one may be a concurrent run's write in flight.
  $nowUtc = [DateTime]::UtcNow
  Get-ChildItem -LiteralPath $dumpSidecarDir -Filter '*.part' -File -Force -ErrorAction SilentlyContinue |
    Where-Object { Test-StaleTemp $_.LastWriteTimeUtc $nowUtc $stalePartAge } |
    Remove-Item -Force -ErrorAction SilentlyContinue
  # Likewise the probe sidecar and its asides a killed vector left.
  Clear-Probe $probeSidecar
  $null
}

# Existed, Kind (RegistryValueKind as text) and Value, unexpanded, as the
# registry holds them.
function Get-DumpFileState([string] $KeyPath = $crashKey) {
  $key = Get-Item -LiteralPath $KeyPath
  if ($key.GetValueNames() -notcontains 'DedicatedDumpFile') {
    return [pscustomobject]@{ Existed = $false; Kind = ''; Value = $null }
  }
  $kind = $key.GetValueKind('DedicatedDumpFile')
  $v = $key.GetValue('DedicatedDumpFile', $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
  if ($kind -eq 'Binary') { $v = [Convert]::ToBase64String([byte[]]$v) }
  elseif ($kind -eq 'MultiString') { $v = @($v) }
  [pscustomobject]@{ Existed = $true; Kind = "$kind"; Value = $v }
}

# Puts the value back as the state says: its own type, or absent. Loud: an
# already-absent value is success, any other failure throws.
function Set-DumpFileState($s, [string] $KeyPath = $crashKey) {
  if (-not $s.Existed) {
    if ((Get-DumpFileState $KeyPath).Existed) { Remove-ItemProperty -LiteralPath $KeyPath -Name DedicatedDumpFile -ErrorAction Stop }
    return
  }
  $v = $s.Value
  if ($s.Kind -eq 'Binary') { $v = [Convert]::FromBase64String([string]$v) }
  elseif ($s.Kind -eq 'MultiString') { $v = [string[]]@($v) }
  elseif ($s.Kind -eq 'DWord') { $v = [int]$v }
  elseif ($s.Kind -eq 'QWord') { $v = [long]$v }
  Set-ItemProperty -LiteralPath $KeyPath -Name DedicatedDumpFile -Value $v -Type $s.Kind -ErrorAction Stop
}

# Whether a sidecar file is there, without turning an access error into "absent":
# only a definite not-found is $false; any other error reads as present, so the
# caller goes on to read (and report) it rather than skip it.
function Test-SidecarPresent([string] $Path = $dumpSidecar) {
  if ([IO.File]::Exists($Path)) { return $true }
  try { $null = Get-Item -LiteralPath $Path -Force -ErrorAction Stop; return $true }
  catch [System.Management.Automation.ItemNotFoundException] { return $false }
  catch { return $true }
}

# Opens the sidecar once (writers denied while it is open), verifies the ACL on
# that same handle, and reads the content from it: no check-to-read window.
# Returns Kind = Ok (Text set), NotAdminOnly (a reparse point or an ACL problem;
# Problem says which) or Unreadable (an I/O failure, e.g. a sharing violation;
# the file's own state is unknown, so the caller must not judge or move it).
function Read-DumpSidecar([string] $Path = $dumpSidecar) {
  $fs = $null
  try {
    $item = Get-Item -LiteralPath $Path -Force
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
      return [pscustomobject]@{ Kind = 'NotAdminOnly'; Problem = 'it is a reparse point'; Text = $null }
    }
    $fs = New-Object IO.FileStream($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    $p = Get-AclProblem ([IO.FileSystemAclExtensions]::GetAccessControl($fs)) $false
    if ($p) { return [pscustomobject]@{ Kind = 'NotAdminOnly'; Problem = $p; Text = $null } }
    $text = (New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8)).ReadToEnd()
    [pscustomobject]@{ Kind = 'Ok'; Problem = $null; Text = $text }
  } catch { [pscustomobject]@{ Kind = 'Unreadable'; Problem = "it could not be read: $($_.Exception.Message)"; Text = $null } }
  finally { if ($fs) { $fs.Dispose() } }
}

# The one typed read of the sidecar, used by the every-run read-back and by the
# start-up restore: Read-DumpSidecar (single handle, ACL check), then the parse
# and shape check. Kind is Ok (State is the parsed {Original, Set}), NotAdminOnly,
# Unreadable or Invalid (bad JSON or shape); Problem says why, $null when Ok.
function Read-DumpSidecarChecked([string] $Path = $dumpSidecar) {
  $r = Read-DumpSidecar $Path
  if ($r.Kind -ne 'Ok') { return [pscustomobject]@{ Kind = $r.Kind; Problem = $r.Problem; State = $null } }
  ConvertFrom-DumpSidecarText $r.Text
}

# Renames the sidecar to `.refused-<guid>` so nothing later overwrites or deletes
# it. Returns AsidePath ($null when the rename failed) and Where, in words.
function Move-DumpSidecarAside([string] $Path = $dumpSidecar) {
  $to = "$Path.refused-$([guid]::NewGuid().ToString('N'))"
  try { Move-Item -LiteralPath $Path -Destination $to -ErrorAction Stop }
  catch { return [pscustomobject]@{ AsidePath = $null; Where = "could not be renamed aside ($($_.Exception.Message)); it is still at $Path" } }
  [pscustomobject]@{ AsidePath = $to; Where = "kept as $to" }
}

# Start-up repair of a sidecar a killed (or failed-to-clean-up) run left. It
# prints nothing about failures and counts nothing: it returns the outcome, and
# the caller reports and counts. $Path is the live sidecar by default; the probe
# vectors pass their own, so a kill mid-vector cannot lock out the live one.
# Action: 'None' (no sidecar), 'RemovedOnly' (the registry already held the
# original), 'Restored', 'Refused' (not acted on; renamed aside or left in place
# per Get-DumpSidecarDisposition), 'RestoreFailed' (the write threw or did not
# read back as the original; the sidecar is LEFT IN PLACE, being the only record
# of the original while the registry may still hold the Set value, so the next
# start-up retries, and judges it Refuse and sets it aside if the write did
# partly land), 'RemoveFailed' (the restore, or the nothing-to-restore decision,
# stands but the sidecar could not be deleted). $Setter is called `& $Setter state
# $KeyPath` (default Set-DumpFileState itself; the vectors inject a failing one).
# $KeyPath is the registry key whose DedicatedDumpFile is judged and written: the
# CrashControl key, or a scratch key for the vectors that must not touch HKLM.
# Failed is true for all but None/RemovedOnly/Restored; Message says why and where
# the sidecar is.
function Restore-DumpFileFromSidecar([string] $Path = $dumpSidecar, [scriptblock] $Setter = ${function:Set-DumpFileState}, [string] $KeyPath = $crashKey) {
  $out = { param($action, $why, $asidePath, $where)
    [pscustomobject]@{ Action = $action; Failed = [bool] $why; Message = $(if ($why) { "$why; $where" }); AsidePath = $asidePath }
  }
  if (-not (Test-SidecarPresent $Path)) { return & $out 'None' $null $null $null }
  $r = Read-DumpSidecarChecked $Path
  $decision = ''
  if ($r.Kind -eq 'Ok') {
    try { $decision = Get-DumpRestoreDecision $r.State (Get-DumpFileState $KeyPath) }
    catch { return & $out 'Refused' "the registry could not be read ($($_.Exception.Message)); sidecar not judged" $null "left in place at $Path. Inspect it and delete it by hand" }
  }
  $disp = Get-DumpSidecarDisposition $r.Kind $decision
  if ($disp -ne 'Act') {
    $why = switch ($r.Kind) {
      'Unreadable' { $r.Problem }
      'NotAdminOnly' { "the file is not admin-only: $($r.Problem)" }
      'Invalid' { $r.Problem }
      default { 'DedicatedDumpFile is neither the original nor the value the run set; it was changed since' }
    }
    if ($disp -eq 'InPlace') { return & $out 'Refused' "sidecar refused, registry left alone ($why)" $null "left in place at $Path. Inspect it and delete it by hand" }
    $a = Move-DumpSidecarAside $Path
    return & $out 'Refused' "sidecar refused, registry left alone ($why)" $a.AsidePath "$($a.Where). Inspect it and delete it by hand"
  }
  if ($decision -eq 'Restore') {
    $failed = $false
    $bad = ''
    try {
      & $Setter $r.State.Original $KeyPath
      if (-not (Test-DumpFileStateEqual $r.State.Original (Get-DumpFileState $KeyPath))) { $failed = $true; $bad = 'the value read back is not the original' }
    } catch { $failed = $true; $bad = $_.Exception.Message }
    if ($failed) { return & $out 'RestoreFailed' "the restore failed ($bad); DedicatedDumpFile may still hold the value the killed run set" $null "sidecar left in place at $Path so the next start-up retries. Restore it by hand if that fails" }
  }
  try { Remove-Item -LiteralPath $Path -Force -ErrorAction Stop }
  catch {
    $did = if ($decision -eq 'Restore') { 'DedicatedDumpFile was restored' } else { 'registry left alone' }
    return & $out 'RemoveFailed' "the sidecar could not be removed ($($_.Exception.Message)); $did" $null "left in place at $Path. Delete it by hand"
  }
  & $out $(if ($decision -eq 'Restore') { 'Restored' } else { 'RemovedOnly' }) $null $null $null
}

# Writes text to a sidecar path atomically: a temp file in the same directory,
# created owned by Administrators with a protected SYSTEM+Administrators DACL
# (so it is admin-owned whatever the default-owner policy), flushed to disk,
# then a replacing move. A kill mid-write leaves the old sidecar or none, never
# a truncated one. Write-DumpSidecar is the state form; the text form lets a
# vector plant content that is not valid JSON through the same admin-only path.
function Write-DumpSidecarText([string] $text, [string] $Path = $dumpSidecar) {
  $part = "$Path.$([guid]::NewGuid().ToString('N')).part"
  try {
    $fs = [IO.FileSystemAclExtensions]::Create([IO.FileInfo]$part, [IO.FileMode]::CreateNew, [Security.AccessControl.FileSystemRights]::FullControl, [IO.FileShare]::None, 4096, [IO.FileOptions]::None, (New-AdminOnlySecurity $false))
    try {
      $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes($text)
      $fs.Write($bytes, 0, $bytes.Length)
      $fs.Flush($true)
    } finally { $fs.Dispose() }
    Move-Item -LiteralPath $part -Destination $Path -Force -ErrorAction Stop
  } catch {
    Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
    throw
  }
}
function Write-DumpSidecar($state, [string] $Path = $dumpSidecar) {
  Write-DumpSidecarText (ConvertTo-Json -InputObject $state -Compress) $Path
}

$sidecarProblem = Initialize-DumpSidecarDir
if ($sidecarProblem) {
  Write-Host "FAIL dump: $sidecarProblem; delete or fix it by hand"
  Write-Host 'DEVICE-GUARD-E2E: FAIL (1)'
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
  exit 1
}
$startup = Restore-DumpFileFromSidecar
if ($startup.Action -eq 'Restored') { Write-Host "note: restored CrashControl DedicatedDumpFile from a killed earlier run ($dumpSidecar)" }
if ($startup.Action -eq 'RemovedOnly') { Write-Host "note: removed a stale sidecar; DedicatedDumpFile already held the original ($dumpSidecar)" }
if ($startup.Failed) {
  Write-Host "FAIL dump: $($startup.Message)"
  $failures++
  Write-Host "DEVICE-GUARD-E2E: FAIL (the dump restore start-up check ended '$($startup.Action)'; no vector ran)"
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
  exit 1
}

# The stale-temp removal in the verified directory: a `.part` a killed write left
# is gone after the directory is initialised again, a fresh one (a concurrent
# run's write in flight) stays (the sidecar itself, if any, is not a `.part` and
# stays).
$stalePart = "$dumpSidecar.$([guid]::NewGuid().ToString('N')).part"
$freshPart = "$dumpSidecar.$([guid]::NewGuid().ToString('N')).part"
Set-Content -LiteralPath $stalePart -Value 'stale' -Encoding ascii
Set-Content -LiteralPath $freshPart -Value 'fresh' -Encoding ascii
(Get-Item -LiteralPath $stalePart -Force).LastWriteTimeUtc = [DateTime]::UtcNow - $stalePartAge - [TimeSpan]::FromMinutes(1)
$sidecarProblem = Initialize-DumpSidecarDir
Vector 'dump sidecar: a stale .part is removed when the directory is initialised' `
  (-not $sidecarProblem -and -not (Test-Path -LiteralPath $stalePart)) "problem=$sidecarProblem part still present=$(Test-Path -LiteralPath $stalePart)"
Vector 'dump sidecar: a fresh .part (a concurrent write) is left alone' `
  (-not $sidecarProblem -and (Test-Path -LiteralPath $freshPart)) "problem=$sidecarProblem part present=$(Test-Path -LiteralPath $freshPart)"
Remove-Item -LiteralPath $stalePart, $freshPart -Force -ErrorAction SilentlyContinue
# Likewise a probe sidecar and an aside a killed probe vector left.
$staleProbe = $probeSidecar
$staleAside = "$probeSidecar.refused-$([guid]::NewGuid().ToString('N'))"
Set-Content -LiteralPath $staleProbe -Value 'stale' -Encoding ascii
Set-Content -LiteralPath $staleAside -Value 'stale' -Encoding ascii
$sidecarProblem = Initialize-DumpSidecarDir
Vector 'dump sidecar: a stale probe sidecar and its aside are removed when the directory is initialised' `
  (-not $sidecarProblem -and @(Get-ProbeFile $probeSidecar).Count -eq 0) "problem=$sidecarProblem left=$((Get-ProbeFile $probeSidecar | ForEach-Object Name) -join ', ')"
Clear-Probe $probeSidecar

$fVhd = Join-Path $tmp 'f.vhd'
$aVhd = Join-Path $tmp 'a.vhd'
$bVhd = Join-Path $tmp 'b.vhd'
$cVhd = Join-Path $tmp 'c.vhd'
$childVhd = Join-Path $tmp 'chain-child.vhd'
$baseVhd = $null   # on F's volume, set once F is mounted
$chainhosts = Join-Path $repo 'bin\chainhosts.exe'
$pty = $null
$first = $null
$raceNote = 'race vector did not run'
$savedInterval = $env:WINDD_PROGRESS_INTERVAL_MS
try {
  # A scratch HKCU key left by a killed earlier run is removed before anything
  # reads it (the dump vectors below recreate it).
  $scratchKey = 'HKCU:\Software\windd-e2e-scratch'
  if (Test-Path -LiteralPath $scratchKey) {
    try { Remove-Item -LiteralPath $scratchKey -Recurse -Force -ErrorAction Stop; Write-Host "note: removed a stale scratch key $scratchKey" }
    catch { Write-Host "warning: could not remove the stale scratch key ${scratchKey}: $($_.Exception.Message)" }
  }
  $small = Join-Path $tmp 'small.bin'
  $null = New-RandomImage $small 1201 1MB

  # ---------------- F: the NTFS fixture ----------------
  $fBytes = 64MB
  $f = New-FormattedVhd -Path $fVhd -SizeBytes $fBytes
  $mf = Mount-TestVhd -Path $fVhd -ReadWrite
  $nf = $mf.Number
  Set-FixtureWritable -Path $fVhd -Number $nf -SizeBytes $fBytes
  $fv = Wait-FixtureVolume $nf
  Write-Host "F: PhysicalDrive$nf, $fBytes bytes, volume $($fv.Path) letter '$($fv.DriveLetter)' label '$($fv.Label)'"
  Vector 'F: the fixture volume is mounted with a drive letter' ([bool] $fv.DriveLetter) "volume=$($fv.Path)"
  Vector 'F: the fixture volume GUID was read (the vol= checks name it)' ([bool] $fv.Guid) "volume=$($fv.Path)"
  if (-not $fv.DriveLetter) { throw 'the place vectors need a drive letter on F' }
  $dimg = Get-DiskImage -ImagePath $fVhd
  $bad = @(Test-VhdDiskIdentity -Disk (Get-Disk -Number $nf) -ImageNumber $dimg.Number -DiskNumber $nf -SizeBytes $fBytes)
  Vector "F: Test-VhdDiskIdentity agrees disk $nf is the fixture" ($bad.Count -eq 0) ($bad -join '; ')
  if ($bad.Count -gt 0) { throw "disk $nf is not the fixture; not continuing" }
  $knownPath = $fv.Root + $f.KnownFile
  function Test-KnownIntact {
    try {
      $k = [IO.File]::ReadAllBytes($knownPath)
      $k.Length -eq $f.KnownBytes.Length -and (Test-BytesEqual $k 0 ([byte[]]$f.KnownBytes) 0 $k.Length)
    } catch { $false }
  }
  Vector 'F: known.bin reads back before any run' (Test-KnownIntact)

  # ---------------- the real system disks ----------------
  # The disks that host a role, each with its own expected refusal word: the
  # first role the disk hosts, in guard.nim's order (system, boot, pagefile).
  # Terminology: Get-Disk IsBoot is the Windows volume's disk, the RFC's system
  # role; IsSystem is the firmware system partition's disk, the RFC's boot role.
  # dump and host are not derived here; they rank after these three.
  $espGpt = '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}'
  $roleDisks = @(Get-Disk | Sort-Object Number | ForEach-Object {
    $w = @(Get-HostedRoles $_.Number)
    if ($w.Count -gt 0) { [pscustomobject]@{ Number = $_.Number; Roles = $w } }
  })
  if ($roleDisks.Count -eq 0) {
    Skip-OrFail 'system disk vectors' 'no disk hosts the system, boot or pagefile role (Get-Disk IsBoot, IsSystem, Win32_PageFileUsage)'
  }
  foreach ($rd in $roleDisks) {
    $ns = $rd.Number
    $want = $rd.Roles[0]
    $dos = Get-DosDevice $ns
    $rolesPhrase = "the disk hosts $(Format-RolesWords $rd.Roles), which windd never writes"
    Write-Host "role disk: PhysicalDrive$ns is $dos, hosts $($rd.Roles -join ', '), expected word '$want', phrase '$rolesPhrase'"
    $spellings = [ordered]@{ "disk:$ns" = "disk:$ns"; "\\.\PhysicalDrive$ns" = "\\.\PhysicalDrive$ns"; "\\.\GLOBALROOT$dos" = "\\.\GLOBALROOT$dos" }

    # The boot volume's spellings (the Identity section: a volume spelling meets
    # the same guard, over its whole disk): its letter as vol:C and \\.\C:, and
    # its GUID path without the trailing backslash (with it the open is the root
    # directory, not the volume).
    $bootLetter = $env:SystemDrive.TrimEnd(':')
    $bootVol = Get-Volume -DriveLetter $bootLetter -ErrorAction SilentlyContinue
    $bootPart = @(Get-Partition -DiskNumber $ns | Where-Object { "$($_.DriveLetter)" -eq $bootLetter })
    if ($bootPart.Count -eq 1 -and $bootVol -and $bootVol.Path) {
      $guid = $bootVol.Path.TrimEnd('\')
      Write-Host "boot volume: ${bootLetter}: is $guid on disk $ns"
      $spellings["vol:$bootLetter"] = "vol:$bootLetter"
      $spellings["\\.\${bootLetter}:"] = "\\.\${bootLetter}:"
      $spellings[$guid] = $guid
    } elseif ($rd.Roles -contains 'system') {
      Skip-OrFail 'system volume vectors' "the boot volume $env:SystemDrive is not a lettered partition of disk $ns"
    }

    # The ESP (the firmware system partition) by its GUID path, trimmed of the
    # trailing backslash as the boot volume's is. Its NT device, as
    # QueryDosDevice spells it, is what the `system` trace line's boot= must equal.
    $espGuid = $null
    $espNt = $null
    $esp = @(Get-Partition -DiskNumber $ns -ErrorAction SilentlyContinue |
      Where-Object { $_.GptType -eq $espGpt -or $_.Type -eq 'System' })
    foreach ($ep in $esp) {
      $ap = @($ep.AccessPaths | Where-Object { $_ -like '\\?\Volume{*' })
      if ($ap.Count -gt 0) { $espGuid = $ap[0].TrimEnd('\'); break }
    }
    if ($espGuid) {
      $espNt = Get-NtDevice ($espGuid -replace '^\\\\\?\\', '')
      Write-Host "ESP: $espGuid is $espNt on disk $ns"
      Vector "ESP $espGuid resolves to an NT device through QueryDosDevice" ([bool] $espNt) "name=$espGuid"
      $spellings[$espGuid] = $espGuid
    } else {
      # Only the disk hosting the boot role must carry the ESP; another role
      # disk (a pagefile disk, say) has none, and that is not a fault.
      if ($rd.Roles -contains 'boot') {
        Skip-OrFail "ESP vectors on disk $ns" 'the disk hosts the boot role, but no firmware system partition with a volume GUID path was found on it'
      } else {
        Skip "ESP vectors on disk $ns" 'the disk does not host the boot role, so it carries no ESP'
      }
    }

    # As a user runs it: whatever the guard says first. When the source, the
    # trace, the cwd or the exe is on the system disk that is the place refusal
    # (ranked ahead of the verdict); otherwise the verdict.
    $sysLine = $null
    $espLine = $null
    foreach ($k in $spellings.Keys) {
      $r = Invoke-Windd "system $k as run" @("if=$small", "of=$($spellings[$k])")
      $words = if ($r.Output.Contains('is on the target disk')) { 'is on the target disk' } else { "refused ($want)" }
      Test-SystemRefused "system disk of=$k" $r $ns $words
      $sl = Get-TraceLine $r 'system '
      if ($sl.Count -eq 1) { $sysLine = $sl[0]; if ($k -eq $espGuid) { $espLine = $sl[0] } }
    }
    # RFC-0009 s5b: the same refusal through the relaunch. `.limited.` in the
    # source's name makes the seam exe answer a limited token, so the device
    # target relaunches through the product launcher; the elevated child's guard
    # denies the system disk: exit 1 (the parent mirrors it), no `open role=dst`,
    # no lock, no prompt. The words are the guard's, as run from this checkout.
    $smallLimited = Join-Path $tmp 'small.limited.bin'
    Copy-Item -LiteralPath $small -Destination $smallLimited -Force
    $rr = Invoke-WinddPty "system disk:$ns through the relaunch" @() @("if=$smallLimited", "of=disk:$ns") $seam
    $rrWords = $rr.Output.Contains('is on the target disk') -or $rr.Output.Contains("refused ($want)")
    Vector "system disk of=disk:$ns through the relaunch: relaunched, the child's guard denies it, exit 1 mirrored by the parent" `
      ($rr.Code -eq 1 -and $rrWords -and (Get-TraceLine $rr 'elevate via=relaunch').Count -eq 1) "code=$($rr.Code) output=$($rr.Output.Trim()) trace=$($rr.Trace -join ' | ')"
    Vector "system disk of=disk:$ns through the relaunch: no prompt, no open role=dst, no lock" `
      (($null -eq (Get-PromptToken $rr.Output)) -and (Test-NoWrite $rr)) "trace=$($rr.Trace -join ' | ')"
    Remove-Item -LiteralPath $smallLimited -Force
    if ($sysLine) {
      Write-Host "system facts: $sysLine"
      Write-Host "s1b host fact: host=$(Get-Field $sysLine 'host') (a Windows not booted from a VHD reads none; the success path is not exercised here)"
    }
    if ($espGuid -and $espNt) {
      $gotBoot = if ($espLine) { Get-Field $espLine 'boot' } else { $null }
      Vector "ESP $espGuid`: the system line's boot= is the ESP's NT device $espNt (QueryDosDevice)" `
        ($null -ne $gotBoot -and $gotBoot -ieq $espNt) "boot=$gotBoot line=$espLine"
    }

    # With every place on F's volume: the verdict itself.
    $fExe = $fv.Root + 'windd.exe'
    Copy-Item -LiteralPath $exe -Destination $fExe -Force
    $fSmall = $fv.Root + 'small.bin'
    Copy-Item -LiteralPath $small -Destination $fSmall -Force
    foreach ($k in $spellings.Keys) {
      $r = Invoke-Windd "system $k from F" @("if=$fSmall", "of=$($spellings[$k])") -Exe $fExe -Cwd $fv.Root -TraceDir $fv.Root
      Test-SystemRefused "system disk of=$k, every place on F" $r $ns "refused ($want)"
      Vector "system disk of=$k, every place on F: the words name every hosted role ($($rd.Roles -join ', '))" `
        ($r.Output.Contains($rolesPhrase)) "want '$rolesPhrase' output=$($r.Output.Trim())"
    }
    Remove-Item -LiteralPath $fExe, $fSmall -Force
    Vector 'F: known.bin intact after the system-disk vectors' (Test-KnownIntact)
  }

  # ---------------- the dump role, through the exe ----------------
  # DedicatedDumpFile pointed at a path on F's volume (nothing is created there;
  # only the value is read), set for these vectors alone: while it is set F's disk
  # reads dump before read-only, which the later F vectors do not expect.
  $dumpBefore = Get-DumpFileState
  # The host's own value becomes the sidecar's Original, so it must pass the same
  # shape check the sidecar is read through. A value outside the shapes (a UNC
  # path, say) would make every sidecar invalid: name that here, and run no
  # vector that writes the registry.
  $hostShape = Test-DumpFileState $dumpBefore
  Vector 'dump: the host DedicatedDumpFile is within the shapes the sidecar records' (-not $hostShape) "value=$(ConvertTo-Json -InputObject $dumpBefore -Compress): $hostShape; the dump vectors that write the registry did not run"
  $dumpHostOk = -not $hostShape

  # The start-up restore, driven on every run. Every probe vector uses its own
  # sidecar path ($probeSidecar), never the live recovery sidecar, so a kill
  # mid-vector cannot leave the live one locked or refused (a stale probe file is
  # cleared by Initialize-DumpSidecarDir). The vectors outside the registry-
  # protected try below write no HKLM value: they use sidecars the current value
  # matches or does not match, or that are never judged, or a scratch HKCU key.
  # The ones that can write HKLM (the Restore and RestoreFailed vectors) run
  # inside the try, and write only values the live sidecar covers. The restore
  # reports an outcome and counts nothing, so these vectors are the only
  # PASS/FAIL. Each removes its own sidecar and asides.
  function New-ProbeState([string] $Root) { [pscustomobject]@{ Existed = $true; Kind = 'String'; Value = ($Root + "windd-probe-$([guid]::NewGuid().ToString('N')).dmp") } }
  # Runs $body as `& $body $Path $Context`: the body names nothing of this
  # function's own scope ($Path, $name, $body), and what it needs beyond the
  # script's own variables arrives in $Context.
  function Invoke-ProbeVector([string] $name, [string] $Path, [scriptblock] $body, $Context = @{}) {
    try { Clear-Probe $Path; & $body $Path $Context }
    catch { Vector $name $false "threw: $($_.Exception.Message)" }
    finally { Clear-Probe $Path }
  }
  # An outcome that refused: failed, the sidecar renamed aside (one aside, the
  # probe path gone) or left in place, the registry unchanged ($Expected), and
  # the reason.
  function Test-ProbeRefusal($o, [string] $reason, [bool] $aside, [string] $Path, $Expected) {
    $asides = @(Get-ProbeAsides $Path)
    $placeOk = if ($aside) { [bool] $o.AsidePath -and $asides.Count -eq 1 -and -not (Test-SidecarPresent $Path) }
               else { -not $o.AsidePath -and $asides.Count -eq 0 -and (Test-SidecarPresent $Path) }
    $o.Action -eq 'Refused' -and $o.Failed -and $placeOk -and $o.Message -like "*$reason*" -and (Test-DumpFileStateEqual $Expected (Get-DumpFileState))
  }
  # RestoreFailed: the sidecar's Set is the current value (so the decision is
  # Restore) and its Original a value the live sidecar covers; the injected setter
  # throws or writes nothing. The outcome must carry $reason, the sidecar be kept
  # in place with no aside, and the registry hold $Set still.
  function Test-RestoreFailedProbe([string] $nm, [scriptblock] $setter, [string] $reason, [string] $Path, $Original, $Set) {
    Invoke-ProbeVector $nm $Path {
      param($p, $c)
      Write-DumpSidecar ([pscustomobject]@{ Original = $c.Original; Set = $c.Set }) $p
      $o = Restore-DumpFileFromSidecar $p -Setter $c.Setter
      Vector $c.Name ($o.Action -eq 'RestoreFailed' -and $o.Failed -and $o.Message -like "*$($c.Reason)*" -and (Test-SidecarPresent $p) -and -not $o.AsidePath -and @(Get-ProbeAsides $p).Count -eq 0 -and (Test-DumpFileStateEqual $c.Set (Get-DumpFileState))) "outcome=$($o.Action) failed=$($o.Failed) aside=$($o.AsidePath) message=$($o.Message)"
    } @{ Name = $nm; Setter = $setter; Reason = $reason; Original = $Original; Set = $Set }
  }
  # The fixture root decides the probe paths; a bad one (e.g. no drive letter)
  # would make every Original/Set probe Invalid, so it is named up front.
  $probeShape = Test-DumpFileState (New-ProbeState $fv.Root)
  Vector 'dump start-up restore: the probe fixture state passes the sidecar shape check' (-not $probeShape) "fixture root '$($fv.Root)': $probeShape"
  $probesOk = -not $probeShape
  if (-not $probesOk) {
    Skip 'dump start-up restore vectors' 'the probe fixture state fails the shape check (counted above), so no probe sidecar would be valid'
  } else {
    # The vectors whose sidecar Original is the host's own value need it to pass the
    # shape check ($dumpHostOk); otherwise the sidecar is invalid and the vector
    # would fail for a reason already counted.
    $nm = 'dump start-up restore: a sidecar whose Original is the current value is removed, nothing restored or refused'
    if (-not $dumpHostOk) { Skip $nm 'the host DedicatedDumpFile is outside the sidecar shapes (counted above), so it cannot be a sidecar Original' }
    else {
    Invoke-ProbeVector $nm $probeSidecar {
      param($p)
      Write-DumpSidecar ([pscustomobject]@{ Original = $dumpBefore; Set = (New-ProbeState $fv.Root) }) $p
      $o = Restore-DumpFileFromSidecar $p
      Vector $nm ($o.Action -eq 'RemovedOnly' -and -not $o.Failed -and -not (Test-SidecarPresent $p) -and @(Get-ProbeAsides $p).Count -eq 0 -and (Test-DumpFileStateEqual $dumpBefore (Get-DumpFileState))) "outcome=$($o.Action) failed=$($o.Failed) message=$($o.Message)"
    }
    }
    $nm = 'dump start-up restore: a sidecar matching neither the current value is refused (changed since), renamed aside, registry unchanged'
    Invoke-ProbeVector $nm $probeSidecar {
      param($p)
      Write-DumpSidecar ([pscustomobject]@{ Original = (New-ProbeState $fv.Root); Set = (New-ProbeState $fv.Root) }) $p
      $o = Restore-DumpFileFromSidecar $p
      Vector $nm (Test-ProbeRefusal $o 'neither the original nor the value the run set' $true $p $dumpBefore) "outcome=$($o.Action) failed=$($o.Failed) aside=$($o.AsidePath) message=$($o.Message)"
    }
    $nm = 'dump start-up restore: a sidecar that is not JSON is refused (not valid JSON), renamed aside, registry unchanged'
    Invoke-ProbeVector $nm $probeSidecar {
      param($p)
      Write-DumpSidecarText 'this is not json' $p
      $o = Restore-DumpFileFromSidecar $p
      Vector $nm (Test-ProbeRefusal $o 'not valid JSON' $true $p $dumpBefore) "outcome=$($o.Action) failed=$($o.Failed) aside=$($o.AsidePath) message=$($o.Message)"
    }
    $nm = 'dump start-up restore: a sidecar of the wrong shape is refused (names the bad field), renamed aside, registry unchanged'
    Invoke-ProbeVector $nm $probeSidecar {
      param($p)
      Write-DumpSidecarText '{"Original":1,"Set":2}' $p
      $o = Restore-DumpFileFromSidecar $p
      Vector $nm (Test-ProbeRefusal $o 'Original:' $true $p $dumpBefore) "outcome=$($o.Action) failed=$($o.Failed) aside=$($o.AsidePath) message=$($o.Message)"
    }
    $nm = 'dump start-up restore: a sidecar whose DACL grants a non-admin is refused (not admin-only), renamed aside, registry unchanged'
    Invoke-ProbeVector $nm $probeSidecar {
      param($p)
      # Probe states only: the file is made Users-readable below, so it holds
      # nothing of the host's (the Original is a probe, not $dumpBefore).
      Write-DumpSidecar ([pscustomobject]@{ Original = (New-ProbeState $fv.Root); Set = (New-ProbeState $fv.Root) }) $p
      # Inside the admin-only directory: the extra allow rule is for BUILTIN\Users
      # and reaches nobody else.
      $fi = [IO.FileInfo]$p
      $acl = [IO.FileSystemAclExtensions]::GetAccessControl($fi, [Security.AccessControl.AccessControlSections]::Access)
      $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule([Security.Principal.SecurityIdentifier]'S-1-5-32-545', 'Read', 'Allow')))
      [IO.FileSystemAclExtensions]::SetAccessControl($fi, $acl)
      $o = Restore-DumpFileFromSidecar $p
      Vector $nm (Test-ProbeRefusal $o 'the file is not admin-only' $true $p $dumpBefore) "outcome=$($o.Action) failed=$($o.Failed) aside=$($o.AsidePath) message=$($o.Message)"
    }
    $nm = 'dump start-up restore: a sidecar that cannot be opened (held exclusively) is refused in place, not renamed, registry unchanged'
    if (-not $dumpHostOk) { Skip $nm 'the host DedicatedDumpFile is outside the sidecar shapes (counted above)' }
    else {
    Invoke-ProbeVector $nm $probeSidecar {
      param($p)
      Write-DumpSidecar ([pscustomobject]@{ Original = $dumpBefore; Set = (New-ProbeState $fv.Root) }) $p
      $held = New-Object IO.FileStream($p, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::None)
      try { $o = Restore-DumpFileFromSidecar $p } finally { $held.Dispose() }
      # 'it could not be read' is the file read's wording; the registry read's is
      # 'the registry could not be read'.
      Vector $nm (Test-ProbeRefusal $o 'it could not be read' $false $p $dumpBefore) "outcome=$($o.Action) failed=$($o.Failed) aside=$($o.AsidePath) message=$($o.Message)"
    }
    }
    $nm = 'dump start-up restore: a sidecar that cannot be deleted is RemoveFailed, kept in place, not renamed, registry unchanged'
    if (-not $dumpHostOk) { Skip $nm 'the host DedicatedDumpFile is outside the sidecar shapes (counted above)' }
    else {
    Invoke-ProbeVector $nm $probeSidecar {
      param($p)
      # Original is the current value, so the decision is RemoveOnly and the only
      # step left is the delete. A Read/Read handle lets the restore's own read
      # open it (FileShare.Read) but blocks the delete (no FileShare.Delete).
      Write-DumpSidecar ([pscustomobject]@{ Original = $dumpBefore; Set = (New-ProbeState $fv.Root) }) $p
      $held = New-Object IO.FileStream($p, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
      try { $o = Restore-DumpFileFromSidecar $p } finally { $held.Dispose() }
      Vector $nm ($o.Action -eq 'RemoveFailed' -and $o.Failed -and (Test-SidecarPresent $p) -and -not $o.AsidePath -and @(Get-ProbeAsides $p).Count -eq 0 -and (Test-DumpFileStateEqual $dumpBefore (Get-DumpFileState))) "outcome=$($o.Action) failed=$($o.Failed) aside=$($o.AsidePath) message=$($o.Message)"
    }
    }

    # Every kind of Original, restored for real, on a scratch key under HKCU:
    # HKLM is never written (a non-String Original is not a value the live sidecar
    # covers). The scratch value holds the sidecar's Set (a String), so the
    # decision is Restore; the Original must be written back, read back equal, and
    # the sidecar removed.
    $scratchSet = New-ProbeState $fv.Root
    $scratchOriginals = [ordered]@{
      'ExpandString' = [pscustomobject]@{ Existed = $true; Kind = 'ExpandString'; Value = '%SystemDrive%\windd-scratch.dmp' }
      'MultiString' = [pscustomobject]@{ Existed = $true; Kind = 'MultiString'; Value = @('C:\windd-a.dmp', 'D:\windd-b.dmp') }
      'Binary' = [pscustomobject]@{ Existed = $true; Kind = 'Binary'; Value = 'AQIDBA==' }
      'DWord' = [pscustomobject]@{ Existed = $true; Kind = 'DWord'; Value = 7 }
      'QWord' = [pscustomobject]@{ Existed = $true; Kind = 'QWord'; Value = 5000000000 }
      'absent' = [pscustomobject]@{ Existed = $false; Kind = ''; Value = $null }
      'String' = [pscustomobject]@{ Existed = $true; Kind = 'String'; Value = 'E:\' }
    }
    try {
      $null = New-Item -Path $scratchKey -Force
      foreach ($kindName in $scratchOriginals.Keys) {
        $nm = "dump start-up restore: a $kindName Original is restored and read back (scratch HKCU key, HKLM untouched)"
        Invoke-ProbeVector $nm $probeSidecar {
          param($p, $c)
          Set-DumpFileState $c.Set $c.Key
          Write-DumpSidecar ([pscustomobject]@{ Original = $c.Original; Set = $c.Set }) $p
          $o = Restore-DumpFileFromSidecar $p -KeyPath $c.Key
          Vector $c.Name ($o.Action -eq 'Restored' -and -not $o.Failed -and (Test-DumpFileStateEqual $c.Original (Get-DumpFileState $c.Key)) -and -not (Test-SidecarPresent $p) -and @(Get-ProbeAsides $p).Count -eq 0) "outcome=$($o.Action) failed=$($o.Failed) message=$($o.Message) now=$(ConvertTo-Json -InputObject (Get-DumpFileState $c.Key) -Compress)"
        } @{ Name = $nm; Original = $scratchOriginals[$kindName]; Set = $scratchSet; Key = $scratchKey }
      }
    } catch { Vector 'dump start-up restore: the scratch key vectors ran' $false "threw: $($_.Exception.Message)" }
    finally { Remove-Item -LiteralPath $scratchKey -Recurse -Force -ErrorAction SilentlyContinue }
  }

  # The state this run writes; the sidecar records it beside the original so a
  # later start-up restores only while the registry still holds it.
  $dumpSet = [pscustomobject]@{ Existed = $true; Kind = 'String'; Value = ($fv.Root + 'windd-dedicated.dmp') }
  $dumpRegChanged = $false
  try {
    $rbOk = $false
    if ($dumpHostOk) {
      Write-DumpSidecar ([pscustomobject]@{ Original = $dumpBefore; Set = $dumpSet })
      # Read back through the start-up reader (one handle, ACL check, shape check)
      # so the writer, reader and validator are joined on every run, before the
      # registry is touched.
      $rb = Read-DumpSidecarChecked
      $rbOk = $rb.Kind -eq 'Ok' -and (Test-DumpFileStateEqual $rb.State.Original $dumpBefore) -and (Test-DumpFileStateEqual $rb.State.Set $dumpSet)
      Vector 'dump: the sidecar reads back (admin-only, valid shape) as the original and the set value' $rbOk "kind=$($rb.Kind) problem=$($rb.Problem) wrote=$(ConvertTo-Json -InputObject ([pscustomobject]@{ Original = $dumpBefore; Set = $dumpSet }) -Compress)"
    } else {
      Skip 'dump vectors that write the registry' 'the host DedicatedDumpFile is outside the sidecar shapes (counted above)'
    }
    if ($rbOk) {
      # Set before any registry write: a write that throws part-way may still have
      # changed it. Every value the next vector can leave in HKLM is one the live
      # sidecar covers ($dumpBefore, its Original, or $dumpSet, its Set), so a
      # kill anywhere in it is restored or cleared at the next start-up; the
      # finally below covers an exception, not a kill.
      $dumpRegChanged = $true
      if ($probesOk) {
        # The Restore branch, for real. The registry holds $dumpBefore, so a probe
        # sidecar {Original = $dumpSet, Set = $dumpBefore} makes the restore write
        # $dumpSet; the registry is then returned to $dumpBefore. One counted line.
        $nm = 'dump start-up restore: a sidecar whose Set is the current value is restored (the Original written and read back), sidecar gone'
        $o = $null; $now = $null; $problem = $null
        try {
          Clear-Probe $probeSidecar
          Write-DumpSidecar ([pscustomobject]@{ Original = $dumpSet; Set = $dumpBefore }) $probeSidecar
          $o = Restore-DumpFileFromSidecar $probeSidecar
          $now = Get-DumpFileState
          Set-DumpFileState $dumpBefore
        } catch { $problem = "threw: $($_.Exception.Message)" }
        finally { Clear-Probe $probeSidecar }
        $restoredOk = $null -ne $o -and $o.Action -eq 'Restored' -and -not $o.Failed -and $null -ne $now -and (Test-DumpFileStateEqual $dumpSet $now)
        Vector $nm ($restoredOk -and -not $problem -and -not (Test-SidecarPresent $probeSidecar) -and @(Get-ProbeAsides $probeSidecar).Count -eq 0) "outcome=$(if ($o) { $o.Action } else { 'none' }) failed=$(if ($o) { $o.Failed } else { 'n/a' }) message=$(if ($o) { $o.Message }) problem=$problem registry=$(ConvertTo-Json -InputObject $now -Compress)"
        # RestoreFailed, with the setter injected so nothing is written: Original
        # is $dumpSet and Set is $dumpBefore (the current value), both values the
        # live sidecar covers, so a regression that ignored -Setter would leave
        # HKLM at a value this try's finally puts right.
        Test-RestoreFailedProbe 'dump start-up restore: a restore whose write throws is RestoreFailed (names the failure), sidecar kept in place, registry unchanged' `
          { param($s, $k) throw 'injected write failure' } 'the restore failed (injected write failure)' $probeSidecar $dumpSet $dumpBefore
        Test-RestoreFailedProbe 'dump start-up restore: a restore whose write does not read back is RestoreFailed (names the mismatch), sidecar kept in place, registry unchanged' `
          { param($s, $k) } 'the value read back is not the original' $probeSidecar $dumpSet $dumpBefore
      } else {
        Skip 'dump start-up restore: the Restore and RestoreFailed vectors' 'the probe fixture state fails the shape check (counted above)'
      }
      Set-DumpFileState $dumpSet
      $fRoles = @(Get-HostedRoles $nf)
      Vector "dump: Get-HostedRoles reads dump for disk $nf from DedicatedDumpFile" ($fRoles -contains 'dump') "roles=$($fRoles -join ', ')"
      $dumpWords = "the disk hosts $(Format-RolesWords $fRoles), which windd never writes"
      $r = Invoke-Windd 'dump disk' @("if=$small", "of=disk:$nf", '--allow-fixed')
      Vector "dump: disk:$nf exit 1 with 'refused (dump)' and '$dumpWords'" `
        ($r.Code -eq 1 -and $r.Output.Contains('refused (dump)') -and $r.Output.Contains($dumpWords)) "code=$($r.Code) output=$($r.Output.Trim())"
      Vector 'dump: probe role=dst, no prompt, no open role=dst, no lock' `
        ((Test-ProbeOf $r $nf) -and $null -eq (Get-PromptToken $r.Output) -and (Test-NoWrite $r)) "trace=$($r.Trace -join ' | ')"
      $r = Invoke-Windd 'dump list' @('list')
      Vector "dump: windd list shows GUARD dump for disk:$nf" `
        ($r.Code -eq 0 -and $r.Output -match "(?m)^disk:$nf\s.*\s(?:-|\d+(?:\.\d+)? [A-Za-z]+)\s+dump(?:\s|$)") "code=$($r.Code) output=$($r.Output.Trim())"
    }
  } finally {
    # Restored from the value this process read, not from the sidecar it wrote
    # (which the start-up validator could refuse); the sidecar is for a killed
    # run and goes only after the registry is verified back. The registry is
    # rewritten only when this run changed it (see $dumpRegChanged).
    $restoreProblem = $null
    if ($dumpRegChanged) {
      try {
        Set-DumpFileState $dumpBefore
        if (-not (Test-DumpFileStateEqual $dumpBefore (Get-DumpFileState))) { $restoreProblem = 'the value read back differs' }
      } catch { $restoreProblem = $_.Exception.Message }
    }
    if ($restoreProblem) {
      # Counted once, by the outer catch that the throw below reaches.
      $want = ConvertTo-Json -InputObject $dumpBefore -Compress
      Write-Host "FAIL dump: could not restore DedicatedDumpFile ($restoreProblem). Restore HKLM\SYSTEM\CurrentControlSet\Control\CrashControl DedicatedDumpFile by hand to: $want (sidecar kept at $dumpSidecar)"
      throw "DedicatedDumpFile not restored; stopping. Restore it by hand to: $want"
    }
    # A sidecar left behind would be judged at the next start-up, so a failed
    # delete is a failure now, not a silent continue.
    # A sidecar that was never written (Write-DumpSidecar threw, already counted)
    # is not a second failure.
    if (Test-SidecarPresent $dumpSidecar) {
      try { Remove-Item -LiteralPath $dumpSidecar -Force -ErrorAction Stop }
      catch {
        $did = if ($dumpRegChanged) { 'the registry is restored' } else { 'the registry was never changed' }
        Write-Host "FAIL dump: $did, but the sidecar could not be removed ($($_.Exception.Message)); delete $dumpSidecar by hand"
        $script:failures++
      }
    }
  }
  $dumpAfter = Get-DumpFileState
  Vector 'dump: DedicatedDumpFile is back to what it was (existence, type and value)' `
    (Test-DumpFileStateEqual $dumpBefore $dumpAfter) "before=$(ConvertTo-Json -InputObject $dumpBefore -Compress) after=$(ConvertTo-Json -InputObject $dumpAfter -Compress)"
  Vector 'F: known.bin intact after the dump vectors' (Test-KnownIntact)

  # ---------------- the places, against F ----------------
  $fSrc = $fv.Root + 'src.bin'
  Copy-Item -LiteralPath $small -Destination $fSrc -Force
  $r = Invoke-Windd 'source on the target volume' @("if=$fSrc", "of=disk:$nf", '--allow-fixed')
  Vector 'source on the target volume: exit 1, the source is on the target disk' `
    ($r.Code -eq 1 -and $r.Output.Contains('refused: the source is on the target disk')) "code=$($r.Code) output=$($r.Output.Trim())"
  Vector 'source on the target volume: no open role=dst, no lock' (Test-NoWrite $r) "trace=$($r.Trace -join ' | ')"
  Remove-Item -LiteralPath $fSrc -Force

  # A loopback SMB source (win32place placeOfNt -> shareLocalPath; placepath
  # isLoopbackServer): a share of a directory on F's volume, named by 127.0.0.1
  # and by this computer's name, resolves to its local path and so to the target
  # disk, the same refusal as the local spelling above.
  $smbOk = $false
  $smbWhy = $null
  $lmStarted = $false
  if (-not (Get-Command New-SmbShare -ErrorAction SilentlyContinue)) { $smbWhy = 'the SmbShare cmdlets are not available' }
  else {
    try {
      $lm = Get-Service -Name LanmanServer -ErrorAction Stop
      if ($lm.Status -ne 'Running') { Start-Service -Name LanmanServer -ErrorAction Stop; $lmStarted = $true; $lm.WaitForStatus('Running', [TimeSpan]::FromSeconds(30)) }
      $smbOk = $true
    } catch { $smbWhy = "the LanmanServer service is not running and could not be started ($($_.Exception.Message))" }
  }
  if (-not $smbOk) {
    Skip-OrFail 'loopback SMB source vectors' $smbWhy
  } else {
    # Sweep the shares a killed run left behind: only this test's prefix.
    foreach ($stale in @(Get-SmbShare -Name 'windd-e2e-*' -ErrorAction SilentlyContinue)) {
      try { Remove-SmbShare -Name $stale.Name -Force -ErrorAction Stop } catch { Write-Host "FAIL could not remove the stale SMB share $($stale.Name): $($_.Exception.Message); remove it by hand"; $script:failures++ }
    }
    $shareName = 'windd-e2e-' + [guid]::NewGuid().ToString('N').Substring(0, 12)
    $shareDir = $fv.Root + 'smbshare'
    try {
      $null = New-Item -ItemType Directory -Path $shareDir -Force
      Copy-Item -LiteralPath $small -Destination (Join-Path $shareDir 'src.bin') -Force
      $null = New-SmbShare -Name $shareName -Path $shareDir -ReadAccess 'Administrators' -ErrorAction Stop
      foreach ($server in @('127.0.0.1', $env:COMPUTERNAME)) {
        $unc = "\\$server\$shareName\src.bin"
        $r = Invoke-Windd "loopback SMB source via $server" @("if=$unc", "of=disk:$nf", '--allow-fixed', '--yes')
        Vector "loopback SMB source via ${server}: exit 1, the source is on the target disk" `
          ($r.Code -eq 1 -and $r.Output.Contains('refused: the source is on the target disk')) "code=$($r.Code) output=$($r.Output.Trim())"
        Vector "loopback SMB source via ${server}: no open role=dst, no lock" (Test-NoWrite $r) "trace=$($r.Trace -join ' | ')"
        Vector "loopback SMB source via ${server}: known.bin intact" (Test-KnownIntact)
      }
    } catch { Vector 'loopback SMB source vectors ran' $false "threw: $($_.Exception.Message)" }
    finally {
      # By lookup, not by a flag: a New-SmbShare that threw may still have made the share.
      if (Get-SmbShare -Name $shareName -ErrorAction SilentlyContinue) { try { Remove-SmbShare -Name $shareName -Force -ErrorAction Stop } catch { Write-Host "FAIL could not remove the SMB share ${shareName}: $($_.Exception.Message); remove it by hand"; $script:failures++ } }
      Remove-Item -LiteralPath $shareDir -Recurse -Force -ErrorAction SilentlyContinue
    }
  }
  # A LanmanServer this test started is stopped again, whether or not it came up.
  if ($lmStarted) { try { Stop-Service -Name LanmanServer -Force -ErrorAction Stop } catch { Write-Host "FAIL could not stop LanmanServer, which this test started: $($_.Exception.Message); stop it by hand"; $script:failures++ } }

  $r = Invoke-Windd 'trace on the target volume' @("if=$small", "of=disk:$nf", '--allow-fixed') -TraceDir $fv.Root
  Vector 'WINDD_TRACE on the target volume: exit 1, the trace file is on the target disk' `
    ($r.Code -eq 1 -and $r.Output.Contains('refused: the trace file is on the target disk')) "code=$($r.Code) output=$($r.Output.Trim())"
  Vector 'WINDD_TRACE on the target volume: no open role=dst, no lock' (Test-NoWrite $r) "trace=$($r.Trace -join ' | ')"

  $r = Invoke-Windd 'cwd on the target volume' @("if=$small", "of=disk:$nf", '--allow-fixed') -Cwd $fv.Root
  Vector 'cwd on the target volume: exit 1, the current directory is on the target disk' `
    ($r.Code -eq 1 -and $r.Output.Contains('refused: the current directory is on the target disk')) "code=$($r.Code) output=$($r.Output.Trim())"
  Vector 'cwd on the target volume: no open role=dst, no lock' (Test-NoWrite $r) "trace=$($r.Trace -join ' | ')"

  # The device-source place (s3b): the target disk itself as the source.
  $r = Invoke-Windd 'disk source on the target' @("if=disk:$nf", "of=disk:$nf", '--allow-fixed')
  $srcOpen = Get-TraceLine $r 'open role=src '
  Vector 'if=disk:F of=disk:F: exit 1, the source is on the target disk' `
    ($r.Code -eq 1 -and $r.Output.Contains('refused: the source is on the target disk')) "code=$($r.Code) output=$($r.Output.Trim())"
  Vector "if=disk:F of=disk:F: the source open line has place=disk:$nf; no open role=dst, no lock" `
    ($srcOpen.Count -eq 1 -and (Get-Field $srcOpen[0] 'place') -eq "disk:$nf" -and (Test-NoWrite $r)) "trace=$($r.Trace -join ' | ')"
  Vector 'F: known.bin intact after the place vectors' (Test-KnownIntact)

  # ---------------- the VHD host fact on a differencing chain (review R2) ----------------
  # The guard reads the system volume's VHD hosts from one
  # GetStorageDependencyInformation reply and takes it to name every volume
  # holding the chain; the docs do not say a differencing child's reply names
  # its parent's host. No runner native-boots a VHD, but an attach goes through
  # the same driver: a base on F's volume, a child in the temp folder (another
  # volume), the child attached, and windd's own query asked of its volume.
  $chainVer = (& $chainhosts --version | Out-String).Trim()
  $winddVer = (& $exe --version | Out-String).Trim() -replace '^windd ', ''
  Vector 'chain: chainhosts.exe is this build' ($chainVer -eq "chainhosts $winddVer") "chainhosts=$chainVer windd=$winddVer"
  function Get-ChainHosts([string] $Path) {
    $o = @(& $chainhosts $Path 2>&1 | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
    [pscustomobject]@{ Code = $LASTEXITCODE; Hosts = $o }
  }
  function Get-VolumeDevice([string] $Path) {
    $o = (& $chainhosts --device $Path | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or -not $o) { throw "chainhosts --device ${Path}: exit $LASTEXITCODE, $o" }
    $o
  }
  $tmpDev = Get-VolumeDevice $tmp
  $fDev = Get-VolumeDevice $fv.Root
  Write-Host "chain: temp folder on $tmpDev, F on $fDev"
  Vector 'chain: the temp folder and F are different volumes' ($tmpDev -ne $fDev) "tmp=$tmpDev F=$fDev"
  $plain = Get-ChainHosts $tmp
  Vector 'chain: a volume that is not a VHD''s names no host' ($plain.Code -eq 0 -and $plain.Hosts.Count -eq 0) "code=$($plain.Code) hosts=$($plain.Hosts -join ', ')"
  $fHosts = Get-ChainHosts $fv.Root
  Vector "chain: F's volume names its one host, the temp folder's volume" `
    ($fHosts.Code -eq 0 -and $fHosts.Hosts.Count -eq 1 -and $fHosts.Hosts[0] -eq $tmpDev) "code=$($fHosts.Code) hosts=$($fHosts.Hosts -join ', ')"
  $baseVhd = Join-Path $fv.Root 'chain-base.vhd'
  try {
    New-FormattedVhd -Path $baseVhd -SizeBytes 16MB -Label 'WINDDBASE' | Out-Null
    $dp = Join-Path $tmp 'chain-diskpart.txt'
    Set-Content -LiteralPath $dp -Encoding ascii -Value "create vdisk file=`"$childVhd`" parent=`"$baseVhd`""
    $dpOut = & diskpart.exe /s $dp | Out-String
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $childVhd)) { throw "diskpart could not create the differencing child: $dpOut" }
    $mc = Mount-TestVhd -Path $childVhd -ReadWrite
    $nc = $mc.Number
    $cd = Get-Disk -Number $nc
    if ($cd.IsOffline) { Set-Disk -Number $nc -IsOffline $false }
    $cv = Wait-FixtureVolume $nc
    Write-Host "chain: child attached as PhysicalDrive$nc, volume $($cv.Path) label '$($cv.Label)'"
    Vector "chain: the child's volume is the base's file system (label WINDDBASE)" ($cv.Label -eq 'WINDDBASE') "label=$($cv.Label)"
    $ch = Get-ChainHosts $cv.Path
    Write-Host "chain: chainhosts on the child's volume: code=$($ch.Code) hosts=$($ch.Hosts -join ', ')"
    Vector "chain: the reply is read" ($ch.Code -eq 0) "code=$($ch.Code) out=$($ch.Hosts -join ' ')"
    Vector "chain: the reply names the child's host volume (the temp folder's)" ($ch.Hosts -contains $tmpDev) "hosts=$($ch.Hosts -join ', ') want=$tmpDev"
    Vector "chain: the reply names the base's host volume (F), one reply covering the ancestor" ($ch.Hosts -contains $fDev) "hosts=$($ch.Hosts -join ', ') want=$fDev"
  } finally {
    try { Dismount-TestVhd -Path $childVhd } catch { Write-Host "warning: could not detach ${childVhd}: $($_.Exception.Message)" }
    try { Dismount-TestVhd -Path $baseVhd } catch { Write-Host "warning: could not detach ${baseVhd}: $($_.Exception.Message)" }
    Remove-Item -LiteralPath $childVhd, $baseVhd -Force -ErrorAction SilentlyContinue
  }
  Vector 'chain: F: known.bin intact after the chain vectors' (Test-KnownIntact)

  # ---------------- an image larger than F ----------------
  $big = Join-Path $tmp 'big.bin'
  New-ZeroFile $big ($fBytes + 1MB)
  Assert-VhdDisk -Path $fVhd -DiskNumber $nf -SizeBytes $fBytes
  $r = Invoke-Windd 'image larger than the disk' @("if=$big", "of=disk:$nf", '--allow-fixed', '--yes')
  Vector 'image larger than the disk: exit 1, the write needs more bytes than the target holds' `
    ($r.Code -eq 1 -and $r.Output -match "the write needs \d+ bytes of the target but it holds $fBytes") "code=$($r.Code) output=$($r.Output.Trim())"
  Vector 'image larger than the disk: no lock, no xfer, no flush' `
    ((Get-TraceLine $r 'lock ').Count -eq 0 -and (Get-TraceLine $r 'xfer ').Count -eq 0 -and (Get-TraceLine $r 'flush ').Count -eq 0) "trace=$($r.Trace -join ' | ')"
  Vector 'image larger than the disk: known.bin intact' (Test-KnownIntact)
  Remove-Item -LiteralPath $big -Force

  # ---------------- Set-Disk -IsReadOnly ----------------
  Assert-VhdDisk -Path $fVhd -DiskNumber $nf -SizeBytes $fBytes
  Set-Disk -Number $nf -IsReadOnly $true
  try {
    $r = Invoke-Windd 'read-only disk' @("if=$small", "of=disk:$nf", '--allow-fixed')
    Vector 'read-only disk: exit 1, refused (read-only), before any prompt' `
      ($r.Code -eq 1 -and $r.Output.Contains('refused (read-only)') -and $null -eq (Get-PromptToken $r.Output)) "code=$($r.Code) output=$($r.Output.Trim())"
    Vector 'read-only disk: no open role=dst, no lock' (Test-NoWrite $r) "trace=$($r.Trace -join ' | ')"
  } finally {
    Set-Disk -Number $nf -IsReadOnly $false
  }
  Set-FixtureWritable -Path $fVhd -Number $nf -SizeBytes $fBytes
  Vector 'read-only disk: known.bin intact once the disk is writable again' (Test-KnownIntact)

  # ---------------- the renumber race: A, then B in A's place ----------------
  # Windows gives the lowest free number to a new attach, so B normally gets A's
  # freed number, but that is not by contract: another disk attaching in the gap
  # or a slow release makes B take another number. The swap is retried up to
  # $raceMax times: five, because a miss is an occasional timing event (a second
  # miss is already unusual) and each attempt costs only an attach, a detach and
  # two short windd runs, about 15 s, so the worst case adds about a minute to a
  # script that has 300 s on the runner. If no attempt reproduces it the pin
  # vector cannot run: on the runner that is a failure (Skip-OrFail), locally a
  # skip. B's bytes are checked only after a reproduced race.
  $aBytes = 5MB
  $bBytes = 8MB
  $raceMax = 5
  $pa = New-Object byte[] $aBytes
  [Random]::new(4141).NextBytes($pa); $pa[510] = 0; $pa[511] = 0
  $pb = New-Object byte[] $bBytes
  [Random]::new(4242).NextBytes($pb); $pb[510] = 0; $pb[511] = 0
  $pbHash = Get-Hash $pb
  New-FixedVhd -Path $aVhd -Payload $pa | Out-Null
  New-FixedVhd -Path $bVhd -Payload $pb | Out-Null
  $imgA = Join-Path $tmp 'imageA.bin'
  $null = New-RandomImage $imgA 4343 $aBytes

  $reproduced = $false
  $attempt = 0
  $na = -1
  $nb = -1
  $attemptError = $null
  # Every setup failure, by attempt: a clean miss on a later attempt must not
  # hide an earlier attempt's failure when no attempt hit.
  $setupErrors = @()
  # An attempt that fails in its setup (an attach that times out, a prompt that is
  # never printed, a pty that never pauses) is a transient host event like a missed
  # swap: it is cleaned up and retried, and fails the run only when no attempt is
  # left (Get-RaceAttemptNext decides). A wrong answer from a step that did run
  # (B's payload, the pin vectors) is never retried: that Vector counts at once.
  do {
    $attempt++
    $attemptError = $null
    $reproduced = $false
    $sfx = if ($attempt -gt 1) { " [attempt $attempt]" } else { '' }
    try {
      $ma = Mount-TestVhd -Path $aVhd -ReadWrite
      $na = $ma.Number
      Set-FixtureWritable -Path $aVhd -Number $na -SizeBytes $aBytes
      $da = Get-Disk -Number $na
      Write-Host "A: PhysicalDrive$na, $aBytes bytes, serial '$($da.SerialNumber)'$sfx"
      # A's token, from the prompt of a wrong-token run.
      $r = Invoke-WinddPty 'A wrong token' @('--answer', 'wrong') @("if=$imgA", "of=disk:$na", '--allow-fixed')
      $prompt = Get-PromptToken $r.Output
      if ($r.Code -ne 1 -or -not $r.Output.Contains('not confirmed') -or $null -eq $prompt -or $prompt.Disk -ne $na) {
        throw "the wrong-token run for A did not end exit 1, not confirmed, with a prompt naming disk ${na}: code=$($r.Code) output=$($r.Output.Trim())"
      }
      Vector "A: a wrong token is exit 1, not confirmed, and the prompt names disk $na$sfx" $true
      $tokenA = $prompt.Token
      Write-Host "A: token '$tokenA'"

      # ptyrun pauses at A's prompt; the script swaps the disks; then the token.
      $resume = Join-Path $tmp "go$attempt"
      Assert-VhdDisk -Path $aVhd -DiskNumber $na -SizeBytes $aBytes
      $pty = Start-Run 'race' $ptyrun @('--answer', $tokenA, '--pause-at', 'to write disk', '--resume-file', $resume,
                                       '--timeout', "$runSeconds", '--', $exe, "if=$imgA", "of=disk:$na", '--allow-fixed')
      $deadline = [DateTime]::UtcNow.AddSeconds(60)
      while (-not (Test-Path -LiteralPath "$resume.paused") -and -not $pty.Process.HasExited -and [DateTime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 100 }
      if (-not (Test-Path -LiteralPath "$resume.paused")) {
        $r = Wait-Run $pty 10
        $pty = $null
        throw "the race run never reached the prompt: code=$($r.Code) output=$($r.Output.Trim()) trace=$($r.Trace -join ' | ')"
      }
      Vector "race: windd is paused at the prompt for A$sfx" $true

      Dismount-TestVhd -Path $aVhd
      $mb = Mount-TestVhd -Path $bVhd -ReadWrite
      $nb = $mb.Number
      Set-FixtureWritable -Path $bVhd -Number $nb -SizeBytes $bBytes
      $db = Get-Disk -Number $nb
      Write-Host "B: PhysicalDrive$nb, $bBytes bytes, serial '$($db.SerialNumber)' (A was PhysicalDrive$na)$sfx"
      Vector "race: B reads back its payload before the answer$sfx" ((Get-Hash (Read-PhysicalDisk $nb $bBytes)) -eq $pbHash)
      $same = ($nb -eq $na)
      New-Item -ItemType File -Path $resume | Out-Null
      $r = Wait-Run $pty
      $pty = $null
      $reproduced = $same
      if (-not $reproduced) {
        Write-Host "note: race not reproduced on attempt $attempt of $raceMax (A $na, B $nb); the run against the vanished disk $na ended with code=$($r.Code): $($r.Output.Trim())"
        Dismount-TestVhd -Path $bVhd
      }
    } catch {
      $attemptError = $_.Exception.Message
      $setupErrors += "attempt ${attempt}: $attemptError"
      Write-Host "note: race attempt $attempt of $raceMax failed in its setup: $attemptError"
      if ($pty -and -not $pty.Process.HasExited) {
        try { & taskkill.exe /T /F /PID $pty.Process.Id | Out-Null } catch { }
      }
      $pty = $null
      foreach ($v in @($aVhd, $bVhd)) {
        try { Dismount-TestVhd -Path $v } catch { Write-Host "warning: could not detach ${v}: $($_.Exception.Message)" }
      }
    }
    $next = Get-RaceAttemptNext $reproduced $attempt $raceMax
  } while ($next -eq 'Retry')

  if ($reproduced) {
    $raceNote = "race reproduced (B got A's number $na on attempt $attempt of $raceMax; the pin vector ran)"
    $detail = "code=$($r.Code) output=$($r.Output.Trim()) trace=$($r.Trace -join ' | ')"
    Vector 'race: exit 1, target changed while opening' ($r.Code -eq 1 -and $r.Output.Contains('target changed while opening')) $detail
    Vector 'race: the write handle was opened and the pin re-read, nothing locked, no xfer' `
      ((Get-TraceLine $r 'open role=dst').Count -eq 1 -and (Get-TraceLine $r 'lock ').Count -eq 0 -and (Get-TraceLine $r 'xfer ').Count -eq 0) $detail
    Vector "race: B's bytes are unchanged (PhysicalDrive$nb)" ((Get-Hash (Read-PhysicalDisk $nb $bBytes)) -eq $pbHash)
    Dismount-TestVhd -Path $bVhd
    Vector "race: B's bytes are unchanged (the VHD file after detach)" ((Get-Hash (Read-VhdSlice -Path $bVhd -Offset 0 -Length $bBytes)) -eq $pbHash)
  } elseif ($setupErrors.Count -gt 0) {
    $raceNote = "race not reproduced; $($setupErrors.Count) of $attempt attempts failed in their setup ($($setupErrors -join ' | '))"
    Vector 'race: no attempt reproduced it, and an attempt failed in its setup' $false "$($setupErrors.Count) of $attempt attempts failed in setup: $($setupErrors -join ' | ')"
  } else {
    $raceNote = "race NOT reproduced in $attempt attempts (last: A $na, B $nb; the pin vector did not run)"
    Skip-OrFail 'race: exit 1, target changed while opening' "race not reproduced in $attempt attempts (last: B got number $nb, A had $na)"
  }

  # ---------------- a second writer during a copy: C ----------------
  # 16 MiB at 512-byte writes runs about 40-60 s on a hosted runner (64 MiB took
  # 157-243 s across four runs, past the 240 s wait), still far longer than the
  # second writer's refusal needs.
  $cBytes = 16MB
  New-FixedVhd -Path $cVhd -ZeroBytes $cBytes | Out-Null
  $zeros = Join-Path $tmp 'zeros.bin'
  New-ZeroFile $zeros $cBytes
  $mc = Mount-TestVhd -Path $cVhd -ReadWrite
  $nc = $mc.Number
  Set-FixtureWritable -Path $cVhd -Number $nc -SizeBytes $cBytes
  Write-Host "C: PhysicalDrive$nc, $cBytes bytes"
  # 512-byte unbuffered writes keep the first copy on the disk for seconds.
  $first = Start-Run 'first copy on C' $exe @("if=$zeros", "of=disk:$nc", '--allow-fixed', '--yes', 'bs=512', '--transfer-size=512')
  $deadline = [DateTime]::UtcNow.AddSeconds(60)
  $copying = $false
  while (-not $copying -and -not $first.Process.HasExited -and [DateTime]::UtcNow -lt $deadline) {
    if ((Test-Path -LiteralPath $first.T.Path) -and @(Get-Content -LiteralPath $first.T.Path -ErrorAction SilentlyContinue | Where-Object { $_.StartsWith('xfer ') }).Count -gt 0) { $copying = $true }
    else { Start-Sleep -Milliseconds 50 }
  }
  Vector 'second writer: the first copy has opened the disk and is copying' $copying "exited=$($first.Process.HasExited)"
  $r = Invoke-Windd 'second writer on C' @("if=$small", "of=disk:$nc", '--allow-fixed', '--yes')
  $firstStillRunning = -not $first.Process.HasExited
  $detail = "code=$($r.Code) firstStillRunning=$firstStillRunning output=$($r.Output.Trim()) trace=$($r.Trace -join ' | ')"
  Vector 'second writer: exit 2, sharing violation (error 32)' ($r.Code -eq 2 -and $r.Output.Contains('(error 32)')) $detail
  Vector 'second writer: the probe saw the disk; no xfer, no flush' `
    ((Test-ProbeOf $r $nc) -and (Get-TraceLine $r 'xfer ').Count -eq 0 -and (Get-TraceLine $r 'flush ').Count -eq 0) $detail
  Vector 'second writer: the first copy was still running when the second was refused' $firstStillRunning $detail
  $r1 = Wait-Run $first 240
  $first = $null
  Write-Host ("second writer: the first copy took {0:N1} s" -f $r1.Seconds)
  Vector 'second writer: the first copy exits 0 with flush and update' `
    ($r1.Code -eq 0 -and (Get-TraceLine $r1 'flush role=dst').Count -eq 1 -and (Get-TraceLine $r1 "update disk=$nc").Count -eq 1) "code=$($r1.Code) stderr=$($r1.StdErr.Trim()) trace=$($r1.Trace -join ' | ')"
  Dismount-TestVhd -Path $cVhd
  Remove-Item -LiteralPath $zeros -Force

  # ---------------- Ctrl+C mid-copy on F ----------------
  # The last vector on F: the image's first sectors replace the partition table.
  $imgF = Join-Path $tmp 'imageF.bin'
  $null = New-RandomImage $imgF 5151 $fBytes
  Assert-VhdDisk -Path $fVhd -DiskNumber $nf -SizeBytes $fBytes
  Vector 'Ctrl+C: known.bin reads back before the copy' (Test-KnownIntact)
  $env:WINDD_PROGRESS_INTERVAL_MS = '1'
  try {
    $r = Invoke-WinddPty 'ctrl-c mid-copy' @('--ctrl-c-after', "$(4MB)") @("if=$imgF", "of=disk:$nf", '--allow-fixed', '--yes', 'bs=512', '--transfer-size=512', 'status=progress')
  } finally {
    if ($null -eq $savedInterval) { Remove-Item Env:\WINDD_PROGRESS_INTERVAL_MS -ErrorAction SilentlyContinue } else { $env:WINDD_PROGRESS_INTERVAL_MS = $savedInterval }
  }
  $detail = "code=$($r.Code) output=$($r.Output.Trim()) trace=$($r.Trace -join ' | ')"
  # A stop mid-copy prints only the summary (as t_interrupt's file vectors show:
  # exit 4 carries the meaning, `windd: interrupted` is only for a stop before
  # the copy starts), so the vector asks for exit 4 and a partial record count.
  $outRecs = -1
  if ($r.Output -match '(\d+)\+0 records out') { $outRecs = [long]$Matches[1] }
  Vector 'Ctrl+C mid-copy: exit 4 with a partial copy in the summary' `
    ($r.Code -eq 4 -and $outRecs -gt 0 -and $outRecs -lt ($fBytes / 512)) "records out=$outRecs $detail"
  $t = @($r.Trace)
  $iXfer = Get-TraceIndex $t 'xfer '
  $iLock = Get-TraceIndex $t 'lock '
  $iDis = Get-TraceIndex $t 'dismount '
  $iFlush = Get-TraceIndex $t 'flush role=dst'
  $iUpd = Get-TraceIndex $t "update disk=$nf"
  $iUnl = Get-TraceIndex $t 'unlock '
  $shape = $iXfer.Count -eq 1 -and $iLock.Count -ge 1 -and $iDis.Count -eq 1 -and $iFlush.Count -eq 1 -and $iUpd.Count -eq 1 -and $iUnl.Count -eq 1
  Vector 'Ctrl+C mid-copy: trace has xfer, a lock, one dismount, one flush, one update and one unlock' $shape $detail
  if ($shape) {
    $lockMax = ($iLock | Measure-Object -Maximum).Maximum
    Vector 'Ctrl+C mid-copy: lock and dismount before flush; flush before update (the volume table re-read); update before unlock' `
      ($iXfer[0] -lt $iLock[0] -and $lockMax -lt $iDis[0] -and $iDis[0] -lt $iFlush[0] -and $iFlush[0] -lt $iUpd[0] -and $iUpd[0] -lt $iUnl[0]) $detail
    $volsOk = $true
    foreach ($i in @($iLock + $iDis + $iUnl)) { if (-not (Test-VolFieldMatches (Get-Field $t[$i] 'vol') $fv.Guid)) { $volsOk = $false } }
    Vector "Ctrl+C mid-copy: the lock, dismount and unlock lines name F's volume" $volsOk $detail
  }
  Dismount-TestVhd -Path $fVhd

  # ---------------- opt-in: a real USB stick, d1's default-allow branch ----------------
  $usb = $env:WINDD_E2E_USB_DISK
  if (-not $usb) {
    Skip 'USB stick without --allow-fixed' 'WINDD_E2E_USB_DISK not set; opt-in, run locally before a release with a stick whose contents can go'
  } elseif ($usb -notmatch '^\d+$') {
    Vector 'USB stick without --allow-fixed' $false "WINDD_E2E_USB_DISK='$usb' is not a disk number"
  } else {
    $nu = [int] $usb
    $du = Get-Disk -Number $nu
    $usbOk = $du.BusType -eq 'USB' -and -not $du.IsSystem -and -not $du.IsBoot
    Vector "USB stick: disk $nu is a USB disk that is neither system nor boot" $usbOk "bus=$($du.BusType) system=$($du.IsSystem) boot=$($du.IsBoot) model='$($du.FriendlyName)'"
    if ($usbOk) {
      $usbBytes = 4MB
      $imgU = Join-Path $tmp 'imageU.bin'
      $imgUBytes = New-RandomImage $imgU 6161 $usbBytes
      Write-Host "USB stick: writing $usbBytes bytes of a random image to PhysicalDrive$nu ($($du.FriendlyName)); its partition table is gone afterwards"
      $r = Invoke-Windd 'USB stick' @("if=$imgU", "of=disk:$nu", '--yes')
      $detail = "code=$($r.Code) output=$($r.Output.Trim()) trace=$($r.Trace -join ' | ')"
      Vector 'USB stick without --allow-fixed: exit 0' ($r.Code -eq 0) $detail
      Vector 'USB stick without --allow-fixed: open role=dst, flush and update traced' `
        ((Get-TraceLine $r 'open role=dst').Count -eq 1 -and (Get-TraceLine $r 'flush role=dst').Count -eq 1 -and (Get-TraceLine $r "update disk=$nu").Count -eq 1) $detail
      Vector 'USB stick without --allow-fixed: the image reads back' ((Get-Hash (Read-PhysicalDisk $nu $usbBytes)) -eq (Get-Hash $imgUBytes))
    }
  }
} catch {
  Write-Host "FAIL exception: $($_.Exception.Message)"
  Write-Host $_.ScriptStackTrace
  $failures++
} finally {
  Remove-Item Env:\WINDD_TRACE -ErrorAction SilentlyContinue
  if ($null -eq $savedInterval) { Remove-Item Env:\WINDD_PROGRESS_INTERVAL_MS -ErrorAction SilentlyContinue } else { $env:WINDD_PROGRESS_INTERVAL_MS = $savedInterval }
  foreach ($h in @($pty, $first)) {
    if ($h -and -not $h.Process.HasExited) {
      try { & taskkill.exe /T /F /PID $h.Process.Id | Out-Null } catch { }
    }
  }
  foreach ($v in @(@($childVhd, $baseVhd) -ne $null) + @($fVhd, $aVhd, $bVhd, $cVhd)) {
    try { Dismount-TestVhd -Path $v } catch { Write-Host "warning: could not detach ${v}: $($_.Exception.Message)" }
  }
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

if ($failures -gt 0) { Write-Host "DEVICE-GUARD-E2E: FAIL ($failures)"; exit 1 }
Write-Host "DEVICE-GUARD-E2E: PASS ($skips skipped; $raceNote)"
