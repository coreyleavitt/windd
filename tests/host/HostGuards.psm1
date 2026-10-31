# HostGuards.psm1 - the decisions the elevated host scripts and the dev driver
# take before they delete, trust or format something. Each is a function of its
# arguments (or of one directory it is pointed at), so HostGuards_selftest.ps1
# can pin it without elevation or a device.
#
#   Test-PathUnder -Path p -Root r
#       True when p, normalised, is r or lies below it. The boundary is a
#       path separator: C:\Windows.evil is not under C:\Windows.
#   Test-PubliclyReadable p
#       True under %SystemRoot% or a Program Files directory (a standard user
#       can already read and execute there).
#   New-DemoteDirectory -Base b [-WriterSid s]
#       Creates b\windd-demote-<guid> with an explicit, protected DACL in the
#       create call itself (no inherited ACEs, so nothing a directory above
#       grants to Users reaches it): FullControl for SYSTEM, Administrators and
#       the caller, Modify for the writer SID when one is named.
#   Get-DemoteDirFindings -Path p -Base b [-WriterSid s]
#       The reasons p is not safe for an elevated script to read from or
#       delete; empty when it is safe.
#   Remove-DemoteDirectory -Path p -Base b
#       Deletes a directory made by New-DemoteDirectory, after the path and
#       reparse-point checks, without following links inside it.
#   Read-DemoteOutput -Path f
#       Reads a file the demoted process wrote; refuses a link or a huge file.
#   Test-VhdDiskIdentity -Disk d -ImageNumber n -DiskNumber n -SizeBytes s
#       The reasons a disk is not the fixed VHD that was just attached; empty
#       when it is.
#   Get-DemotionRemoveAction / Get-DemotionLeftoverAction
#       Whether the demotion account may be deleted at cleanup, and what to do
#       with one found at setup (see Demote.psm1).

Set-StrictMode -Version Latest

$script:SidSystem = 'S-1-5-18'
$script:SidAdministrators = 'S-1-5-32-544'
$script:DemoteDirPattern = '^windd-demote-[0-9a-f]{32}$'
# Rights that let a principal change what the elevated script will read or
# delete: write data, append, write EA/attributes, delete, delete child,
# change permissions, take ownership, generic write and generic all.
$script:WriteMask = 0x116 -bor 0x40 -bor 0x10000 -bor 0x40000 -bor 0x80000 -bor 0x10000000 -bor 0x40000000
$script:MaxOutputBytes = 16MB

function Get-FullPathNoTrail([string] $Path) {
  $full = [IO.Path]::GetFullPath($Path)
  $root = [IO.Path]::GetPathRoot($full)
  if ($full.Length -gt $root.Length) { $full = $full.TrimEnd('\', '/') }
  $full
}

function Test-PathUnder {
  [CmdletBinding()]
  param([Parameter(Mandatory)][string] $Path, [Parameter(Mandatory)][string] $Root)
  $p = Get-FullPathNoTrail $Path
  $r = Get-FullPathNoTrail $Root
  if ($p.Equals($r, [StringComparison]::OrdinalIgnoreCase)) { return $true }
  $prefix = if ($r.EndsWith('\')) { $r } else { $r + '\' }
  $p.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)
}

function Test-PubliclyReadable {
  [CmdletBinding()]
  param([Parameter(Mandatory)][string] $Path,
        [string[]] $Roots = @($env:SystemRoot, $env:ProgramFiles, ${env:ProgramFiles(x86)}))
  foreach ($root in $Roots) {
    if ($root -and (Test-PathUnder -Path $Path -Root $root)) { return $true }
  }
  $false
}

function Get-TrustedSids([string] $WriterSid) {
  $me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
  $set = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
  foreach ($s in @($script:SidSystem, $script:SidAdministrators, $me, $WriterSid)) { if ($s) { [void] $set.Add($s) } }
  , $set
}

function New-DemoteDirectory {
  [CmdletBinding()]
  param([Parameter(Mandatory)][string] $Base, [string] $WriterSid)
  $path = Join-Path $Base ('windd-demote-' + [guid]::NewGuid().ToString('N'))
  $sec = [Security.AccessControl.DirectorySecurity]::new()
  $sec.SetAccessRuleProtection($true, $false)
  $inherit = [Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'
  $none = [Security.AccessControl.PropagationFlags]::None
  $allow = [Security.AccessControl.AccessControlType]::Allow
  $me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
  foreach ($s in @($script:SidSystem, $script:SidAdministrators, $me) | Select-Object -Unique) {
    $sec.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
      [Security.Principal.SecurityIdentifier]$s, 'FullControl', $inherit, $none, $allow))
  }
  if ($WriterSid) {
    $sec.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
      [Security.Principal.SecurityIdentifier]$WriterSid, 'Modify', $inherit, $none, $allow))
  }
  [void] [IO.FileSystemAclExtensions]::Create([IO.DirectoryInfo]::new($path), $sec)
  $bad = @(Get-DemoteDirFindings -Path $path -Base $Base -WriterSid $WriterSid)
  if ($bad.Count -gt 0) {
    Remove-DemoteDirectory -Path $path -Base $Base
    throw "demote directory $path is not safe: $($bad -join '; ')"
  }
  $path
}

function Get-DemoteDirFindings {
  [CmdletBinding()]
  param([Parameter(Mandatory)][string] $Path, [Parameter(Mandatory)][string] $Base, [string] $WriterSid)
  $found = [System.Collections.Generic.List[string]]::new()
  if (-not (Test-DemoteDirName -Path $Path -Base $Base)) {
    $found.Add("not a windd-demote-<guid> directory directly under $Base")
  }
  $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
  if (-not $item -or -not $item.PSIsContainer) { $found.Add('missing or not a directory'); return $found.ToArray() }
  if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { $found.Add('is a reparse point') }
  $trusted = Get-TrustedSids $WriterSid
  $acl = Get-Acl -LiteralPath $Path
  if (-not $acl.AreAccessRulesProtected) { $found.Add('inherits ACEs from its parent') }
  $owner = $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value
  if (-not $trusted.Contains($owner)) { $found.Add("owned by $owner") }
  foreach ($r in $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
    if ($r.AccessControlType -ne 'Allow') { continue }
    $sid = $r.IdentityReference.Value
    if ($trusted.Contains($sid)) { continue }
    if (([int]$r.FileSystemRights -band $script:WriteMask) -ne 0) {
      $found.Add("$sid is granted write access ($($r.FileSystemRights))")
    }
  }
  $found.ToArray()
}

# The name and location only: the one check Remove-DemoteDirectory insists on
# even for a directory whose ACL has been tampered with.
function Test-DemoteDirName {
  [CmdletBinding()]
  param([Parameter(Mandatory)][string] $Path, [Parameter(Mandatory)][string] $Base)
  $full = Get-FullPathNoTrail $Path
  $parent = Split-Path -Parent $full
  $leaf = Split-Path -Leaf $full
  ($leaf -cmatch $script:DemoteDirPattern) -and
    (Get-FullPathNoTrail $parent).Equals((Get-FullPathNoTrail $Base), [StringComparison]::OrdinalIgnoreCase)
}

function Remove-DemoteDirectory {
  [CmdletBinding()]
  param([Parameter(Mandatory)][string] $Path, [Parameter(Mandatory)][string] $Base)
  if (-not (Test-DemoteDirName -Path $Path -Base $Base)) {
    Write-Warning "Remove-DemoteDirectory: refusing to delete '$Path': not a windd-demote-<guid> directory directly under '$Base'"
    return
  }
  $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
  if (-not $item) { return }
  if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
    # A link in its place: remove the link, never what it points at.
    try { [IO.Directory]::Delete($Path, $false) } catch { Write-Warning "Remove-DemoteDirectory: $($_.Exception.Message)" }
    return
  }
  # The walk is ours: Directory.Delete(recursive) fails on a junction inside
  # the tree, and Remove-Item -Recurse has followed links in some versions.
  try { Remove-TreeNoFollow ([IO.DirectoryInfo]::new($Path)) } catch { Write-Warning "Remove-DemoteDirectory: $($_.Exception.Message)" }
}

# Deletes the directory and everything in it. A symlink or junction (to a file
# or a directory) is removed as a link and never entered.
function Remove-TreeNoFollow([IO.DirectoryInfo] $Dir) {
  foreach ($c in $Dir.EnumerateFileSystemInfos()) {
    $isLink = [bool]($c.Attributes -band [IO.FileAttributes]::ReparsePoint)
    if ($c -is [IO.DirectoryInfo]) {
      if ($isLink) { [IO.Directory]::Delete($c.FullName, $false) } else { Remove-TreeNoFollow $c }
    } else {
      if ($c.Attributes -band [IO.FileAttributes]::ReadOnly) { $c.Attributes = [IO.FileAttributes]::Normal }
      [IO.File]::Delete($c.FullName)
    }
  }
  [IO.Directory]::Delete($Dir.FullName, $false)
}

function Read-DemoteOutput {
  [CmdletBinding()]
  param([Parameter(Mandatory)][string] $Path)
  $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
  if (-not $item) { return '' }
  if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
    throw "demoted output '$Path' is a link or a directory; not reading it"
  }
  if ($item.Length -gt $script:MaxOutputBytes) {
    throw "demoted output '$Path' is $($item.Length) bytes, over the $($script:MaxOutputBytes) limit"
  }
  [IO.File]::ReadAllText($Path)
}

# $Disk needs Number, BusType and Size (what Get-Disk returns). ImageNumber is
# the disk number Get-DiskImage reports for the VHD file (or $null if it is not
# attached). All three must agree before anything is written to the disk.
function Test-VhdDiskIdentity {
  [CmdletBinding()]
  param([Parameter(Mandatory)] $Disk, $ImageNumber, [Parameter(Mandatory)][int] $DiskNumber, [Parameter(Mandatory)][uint64] $SizeBytes)
  $found = [System.Collections.Generic.List[string]]::new()
  if ($null -eq $ImageNumber) { $found.Add('the VHD file is not attached') }
  elseif ([int]$ImageNumber -ne $DiskNumber) { $found.Add("the VHD file is disk $ImageNumber, not disk $DiskNumber") }
  if ([int]$Disk.Number -ne $DiskNumber) { $found.Add("queried disk is $($Disk.Number), not $DiskNumber") }
  if ("$($Disk.BusType)" -ne 'File Backed Virtual') { $found.Add("disk $DiskNumber bus type is '$($Disk.BusType)', not a file-backed virtual disk") }
  if ([uint64]$Disk.Size -ne $SizeBytes) { $found.Add("disk $DiskNumber is $($Disk.Size) bytes, the VHD payload is $SizeBytes") }
  $found.ToArray()
}

# Whether Remove-DemotionUser may delete the local account. $Account is what
# Get-LocalUser returned for the fixed name (Description, SID) or $null.
# $CreatedSid is the SID of the account this session created, or $null when it
# created none. Deletes only an account this session created (same SID) that
# still carries the marker description; a real account of that name is never
# deleted, whether or not a run created one this session.
#   'absent' - no such account; 'delete' - ours; 'keep' - not ours, leave it.
function Get-DemotionRemoveAction {
  [CmdletBinding()]
  param($Account, [string] $CreatedSid, [Parameter(Mandatory)][string] $Marker)
  if (-not $Account) { return 'absent' }
  if (-not $CreatedSid) { return 'keep' }
  $sid = if ($Account.SID -is [string]) { $Account.SID } else { "$($Account.SID.Value)" }
  if (-not $sid.Equals($CreatedSid, [StringComparison]::OrdinalIgnoreCase)) { return 'keep' }
  if ($Account.Description -cne $Marker) { return 'keep' }
  'delete'
}

# What Initialize-DemotionUser does about an account that already has the fixed
# name: 'create' when there is none, 'replace' for one left by a killed run (it
# carries the marker description), 'refuse' for any other.
function Get-DemotionLeftoverAction {
  [CmdletBinding()]
  param($Account, [Parameter(Mandatory)][string] $Marker)
  if (-not $Account) { return 'create' }
  if ($Account.Description -ceq $Marker) { return 'replace' }
  'refuse'
}

Export-ModuleMember -Function Test-PathUnder, Test-PubliclyReadable, New-DemoteDirectory,
  Get-DemoteDirFindings, Test-DemoteDirName, Remove-DemoteDirectory, Read-DemoteOutput, Test-VhdDiskIdentity,
  Get-DemotionRemoveAction, Get-DemotionLeftoverAction
