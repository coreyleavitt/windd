# HostGuards_selftest.ps1 - unelevated check of HostGuards.psm1 (F39, F40,
# F41, F44): the path boundary, the directory an elevated script may read from
# and delete, and the check that a disk number is the VHD. Temp directories
# only; no device and no elevation.
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'HostGuards.psm1') -Force

$failures = 0
function Check([string] $what, $got, $want) {
  if ("$got" -ne "$want") { Write-Host "FAIL $what : got $got, want $want"; $script:failures++ }
  else { Write-Host "ok   $what" }
}
function Outcome([scriptblock] $b) { try { & $b } catch { 'threw' } }
$usersSid = 'S-1-5-32-545'

# ---- Test-PathUnder -----------------------------------------------------------
Check 'child is under its root' (Test-PathUnder 'C:\Windows\System32' 'C:\Windows') True
Check 'the root itself is under the root' (Test-PathUnder 'C:\Windows' 'C:\Windows') True
Check 'a trailing separator on the root is ignored' (Test-PathUnder 'C:\Windows\x' 'C:\Windows\') True
Check 'case is ignored' (Test-PathUnder 'c:\WINDOWS\system32' 'C:\Windows') True
Check 'a sibling that shares the prefix is not under it (.evil)' (Test-PathUnder 'C:\Windows.evil\x' 'C:\Windows') False
Check 'a sibling that shares the prefix is not under it (X)' (Test-PathUnder 'C:\WindowsX' 'C:\Windows') False
Check 'dot-dot cannot climb out' (Test-PathUnder 'C:\Windows\..\Evil' 'C:\Windows') False
Check 'dot-dot inside the root stays in' (Test-PathUnder 'C:\a\b\..\c' 'C:\a') True
Check 'a drive root contains its children' (Test-PathUnder 'C:\x' 'C:\') True

$roots = @('C:\Program Files', '', $null)
Check 'publicly readable: under a listed root' (Test-PubliclyReadable 'C:\Program Files\x\y.exe' -Roots $roots) True
Check 'publicly readable: a sibling sharing the prefix is not' (Test-PubliclyReadable 'C:\Program Files Evil\y.exe' -Roots $roots) False

# ---- the demote directory -----------------------------------------------------
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('windd-guards-' + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($tmp) | Out-Null
$outside = Join-Path $tmp 'outside'
[IO.Directory]::CreateDirectory($outside) | Out-Null
Set-Content -LiteralPath (Join-Path $outside 'precious.txt') -Value keep
try {
  $name = 'windd-demote-' + ('a' * 32)
  Check 'name: windd-demote-<32 hex> directly under the base' (Test-DemoteDirName (Join-Path $tmp $name) $tmp) True
  Check 'name: wrong leaf' (Test-DemoteDirName (Join-Path $tmp 'precious') $tmp) False
  Check 'name: upper-case hex' (Test-DemoteDirName (Join-Path $tmp ('windd-demote-' + ('A' * 32))) $tmp) False
  Check 'name: one level too deep' (Test-DemoteDirName (Join-Path $tmp "x\$name") $tmp) False
  Check 'name: other base' (Test-DemoteDirName (Join-Path $tmp $name) $outside) False

  # A directory made by New-DemoteDirectory is safe, and says so.
  $d = New-DemoteDirectory -Base $tmp -WriterSid $usersSid
  Check 'new directory: no findings (writer declared)' (@(Get-DemoteDirFindings -Path $d -Base $tmp -WriterSid $usersSid).Count) 0
  $acl = Get-Acl -LiteralPath $d
  Check 'new directory: ACL is protected from inheritance' $acl.AreAccessRulesProtected True
  $users = @($acl.GetAccessRules($true, $false, [Security.Principal.SecurityIdentifier]) | Where-Object { $_.IdentityReference.Value -eq $usersSid })
  Check 'new directory: the writer has exactly one explicit ACE' $users.Count 1
  Check 'new directory: the writer ACE is Modify (and not FullControl)' `
    "$(([int]$users[0].FileSystemRights -band 0x1301BF) -eq 0x1301BF) $(([int]$users[0].FileSystemRights -band 0x40000) -eq 0)" 'True True'
  # Undeclared, the same writer is a finding (the F39 hole: Users could write).
  $f = @(Get-DemoteDirFindings -Path $d -Base $tmp)
  Check 'undeclared writer is a finding' ($f -match "$usersSid is granted write").Count 1

  # A planted junction inside is deleted as a link; its target survives.
  New-Item -ItemType Junction -Path (Join-Path $d 'j') -Target $outside | Out-Null
  Set-Content -LiteralPath (Join-Path $d 'out.txt') -Value hello
  Check 'read: a regular output file' ((Read-DemoteOutput (Join-Path $d 'out.txt')).Trim()) 'hello'
  Check 'read: a missing file is empty' (Read-DemoteOutput (Join-Path $d 'nope.txt')) ''
  Check 'read: a junction is refused' (Outcome { Read-DemoteOutput (Join-Path $d 'j') }) 'threw'
  Remove-DemoteDirectory -Path $d -Base $tmp
  Check 'remove: the directory is gone' (Test-Path -LiteralPath $d) False
  Check 'remove: the junction target is untouched' (Test-Path -LiteralPath (Join-Path $outside 'precious.txt')) True

  # An ordinary directory (inherits its parent's ACEs) with Users able to write.
  $d2 = Join-Path $tmp ('windd-demote-' + [guid]::NewGuid().ToString('N'))
  [IO.Directory]::CreateDirectory($d2) | Out-Null
  & icacls.exe $d2 /grant "*${usersSid}:(OI)(CI)M" | Out-Null
  $f = @(Get-DemoteDirFindings -Path $d2 -Base $tmp)
  Check 'inherited ACL is a finding' ($f -match 'inherits').Count 1
  Check 'a Users write ACE is a finding' ($f -match "$usersSid is granted write").Count 1
  Remove-DemoteDirectory -Path $d2 -Base $tmp

  # A read-only grant to Users is not a write finding.
  $d3 = New-DemoteDirectory -Base $tmp
  & icacls.exe $d3 /grant "*${usersSid}:(OI)(CI)RX" | Out-Null
  Check 'a Users read ACE is not a finding' (@(Get-DemoteDirFindings -Path $d3 -Base $tmp).Count) 0
  Remove-DemoteDirectory -Path $d3 -Base $tmp

  # A directory made in place of the expected one by a link is not safe.
  $d4 = Join-Path $tmp ('windd-demote-' + [guid]::NewGuid().ToString('N'))
  New-Item -ItemType Junction -Path $d4 -Target $outside | Out-Null
  Check 'a junction in place of the directory is a finding' ((@(Get-DemoteDirFindings -Path $d4 -Base $tmp) -match 'reparse').Count) 1
  Remove-DemoteDirectory -Path $d4 -Base $tmp
  Check 'remove of a junction leaves its target' (Test-Path -LiteralPath (Join-Path $outside 'precious.txt')) True

  # Remove refuses anything that is not a windd-demote-<guid> under the base.
  $keep = Join-Path $tmp 'keepme'
  [IO.Directory]::CreateDirectory($keep) | Out-Null
  Set-Content -LiteralPath (Join-Path $keep 'a.txt') -Value x
  Remove-DemoteDirectory -Path $keep -Base $tmp -WarningAction SilentlyContinue
  Check 'remove refuses a directory with another name' (Test-Path -LiteralPath (Join-Path $keep 'a.txt')) True
} finally {
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

# ---- Test-VhdDiskIdentity -----------------------------------------------------
$size = 64MB
$disk = [pscustomobject]@{ Number = 7; BusType = 'File Backed Virtual'; Size = [uint64]$size }
function Ident($d, $img, $n, $s) { @(Test-VhdDiskIdentity -Disk $d -ImageNumber $img -DiskNumber $n -SizeBytes $s).Count }
Check 'disk identity: the VHD passes' (Ident $disk 7 7 $size) 0
Check 'disk identity: the image is another disk number' (Ident $disk 8 7 $size) 1
Check 'disk identity: the image is not attached' (Ident $disk $null 7 $size) 1
Check 'disk identity: the queried disk is another number' (Ident ([pscustomobject]@{ Number = 3; BusType = 'File Backed Virtual'; Size = [uint64]$size }) 7 7 $size) 1
Check 'disk identity: a physical bus type fails' (Ident ([pscustomobject]@{ Number = 7; BusType = 'NVMe'; Size = [uint64]$size }) 7 7 $size) 1
Check 'disk identity: a different size fails' (Ident ([pscustomobject]@{ Number = 7; BusType = 'File Backed Virtual'; Size = [uint64]1TB }) 7 7 $size) 1
Check 'disk identity: a disk that is wrong in every way reports every reason' (Ident ([pscustomobject]@{ Number = 3; BusType = 'SATA'; Size = [uint64]1TB }) 9 7 $size) 4

# ---- the demotion account (F111) ----------------------------------------------
$marker = 'windd host tests (temporary)'
$mine = 'S-1-5-21-1-2-3-1001'
function Acct($sid, $desc) { [pscustomobject]@{ SID = [pscustomobject]@{ Value = $sid }; Description = $desc } }
function RemAct($acct, $created) { Get-DemotionRemoveAction -Account $acct -CreatedSid $created -Marker $marker }
Check 'remove: no account is absent' (RemAct $null $mine) absent
Check 'remove: no account and nothing created is absent' (RemAct $null $null) absent
Check 'remove: the account this run created is deleted' (RemAct (Acct $mine $marker) $mine) delete
Check 'remove: SID compare ignores case' (RemAct (Acct $mine.ToLower() $marker) $mine.ToUpper()) delete
Check 'remove: nothing created this session, marker present, is kept' (RemAct (Acct $mine $marker) $null) keep
Check 'remove: nothing created this session, real account, is kept' (RemAct (Acct $mine 'Corey') $null) keep
Check 'remove: created a user, but the real account has another description, is kept' (RemAct (Acct $mine 'Corey') $mine) keep
Check 'remove: empty description is kept' (RemAct (Acct $mine '') $mine) keep
Check 'remove: same name, different SID (recreated by someone else), is kept' (RemAct (Acct 'S-1-5-21-9-9-9-1002' $marker) $mine) keep
Check 'remove: marker is case-sensitive' (RemAct (Acct $mine $marker.ToUpper()) $mine) keep
function Lo($acct) { Get-DemotionLeftoverAction -Account $acct -Marker $marker }
Check 'leftover: none means create' (Lo $null) create
Check 'leftover: a killed run (marker) is replaced' (Lo (Acct $mine $marker)) replace
Check 'leftover: a real account is refused' (Lo (Acct $mine 'Corey')) refuse
Check 'leftover: an empty description is refused' (Lo (Acct $mine '')) refuse
Check 'leftover: a null description is refused' (Lo (Acct $mine $null)) refuse

if ($failures -gt 0) { Write-Host "HOSTGUARDS-SELFTEST: FAIL ($failures)"; exit 1 }
Write-Host 'HOSTGUARDS-SELFTEST: PASS'
