# DiskOracle.psm1 - independent oracles for `windd` disk facts (device_e2e,
# list_e2e). Raw IOCTLs through P/Invoke, sharing no code with windd.
#
#   Get-AdapterCap -Number n -Unit u    the RFC s8 transfer cap of PhysicalDriveN
#   Get-DeviceRemovable -Number n       StorageDeviceProperty RemovableMedia
#   Get-DiskAttributes -Number n        IOCTL_DISK_GET_DISK_ATTRIBUTES: Attributes, Offline, ReadOnly

if (-not ('WinddTest.Adapter' -as [type])) {
  Add-Type -Namespace WinddTest -Name Adapter -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = true)]
public static extern System.IntPtr CreateFileW(string name, uint access, uint share, System.IntPtr sa, uint disp, uint flags, System.IntPtr tmpl);
[System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)]
public static extern bool DeviceIoControl(System.IntPtr h, uint code, byte[] inBuf, uint inSize, byte[] outBuf, uint outSize, ref uint returned, System.IntPtr ov);
[System.Runtime.InteropServices.DllImport("kernel32.dll")]
public static extern bool CloseHandle(System.IntPtr h);
'@
}

# IOCTL_STORAGE_QUERY_PROPERTY (standard query) for a property id on the
# physical drive; returns the output buffer.
function Get-StorageProperty([int] $Number, [byte] $PropertyId) {
  $path = '\\.\PhysicalDrive' + $Number
  $h = [WinddTest.Adapter]::CreateFileW($path, 0, 3, [IntPtr]::Zero, 3, 0, [IntPtr]::Zero)
  if ($h -eq [IntPtr](-1)) { throw "oracle: cannot open $path" }
  try {
    $q = New-Object byte[] 12
    $q[0] = $PropertyId   # PropertyId; QueryType 0 = standard
    $o = New-Object byte[] 1024
    [uint32] $ret = 0
    if (-not [WinddTest.Adapter]::DeviceIoControl($h, 0x2D1400, $q, 12, $o, 1024, [ref]$ret, [IntPtr]::Zero)) {
      throw "oracle: IOCTL_STORAGE_QUERY_PROPERTY($PropertyId) failed on $path"
    }
  } finally { [void][WinddTest.Adapter]::CloseHandle($h) }
  , $o
}

# StorageAdapterProperty on the physical drive, then the RFC s8 cap (min of
# MaximumTransferLength and MaximumPhysicalPages * page size, 0 and 0xFFFFFFFF
# unbounded, the DWORD bound, rounded down to a unit multiple).
function Get-AdapterCap([int] $Number, [int64] $Unit) {
  $o = Get-StorageProperty $Number 1
  $mtl = [BitConverter]::ToUInt32($o, 8)
  $mpp = [BitConverter]::ToUInt32($o, 12)
  $page = [int64][Environment]::SystemPageSize
  Write-Host "oracle: PhysicalDrive$Number MaximumTransferLength=$mtl MaximumPhysicalPages=$mpp page=$page"
  [int64] $cap = 4294967295
  if ($mtl -ne 0 -and $mtl -ne 4294967295) { $cap = [Math]::Min($cap, [int64]$mtl) }
  if ($mpp -ne 0 -and $mpp -ne 4294967295) { $cap = [Math]::Min($cap, [int64]$mpp * $page) }
  $cap - ($cap % $Unit)
}

# StorageDeviceProperty (id 0): STORAGE_DEVICE_DESCRIPTOR.RemovableMedia, the
# BOOLEAN at offset 10.
function Get-DeviceRemovable([int] $Number) {
  $o = Get-StorageProperty $Number 0
  $o[10] -ne 0
}

# IOCTL_DISK_GET_DISK_ATTRIBUTES (0x700F0, FILE_ANY_ACCESS, so a zero-access
# handle answers) on the physical drive: partmgr's attribute word, the fact
# windd's guard reads as read-only and offline (RFC-0002 s1a, DiskAttrs).
# GET_DISK_ATTRIBUTES is Version, Reserved1, then the 64-bit Attributes at
# offset 8: offline is bit 0, read-only bit 1. This is not Get-Disk's
# IsReadOnly, which also reports a write-protected medium (a VHD attached
# read-only, diskpart's "Current Read-only State") while the attribute is
# clear.
function Get-DiskAttributes([int] $Number) {
  $path = '\\.\PhysicalDrive' + $Number
  $h = [WinddTest.Adapter]::CreateFileW($path, 0, 3, [IntPtr]::Zero, 3, 0, [IntPtr]::Zero)
  if ($h -eq [IntPtr](-1)) { throw "oracle: cannot open $path" }
  try {
    $o = New-Object byte[] 16
    [uint32] $ret = 0
    if (-not [WinddTest.Adapter]::DeviceIoControl($h, 0x700F0, $null, 0, $o, 16, [ref]$ret, [IntPtr]::Zero)) {
      throw "oracle: IOCTL_DISK_GET_DISK_ATTRIBUTES failed on $path (error $([Runtime.InteropServices.Marshal]::GetLastWin32Error()))"
    }
    if ($ret -lt 16) { throw "oracle: IOCTL_DISK_GET_DISK_ATTRIBUTES returned $ret bytes on $path" }
  } finally { [void][WinddTest.Adapter]::CloseHandle($h) }
  $a = [BitConverter]::ToUInt64($o, 8)
  [pscustomobject]@{ Attributes = $a; Offline = ($a -band 1) -ne 0; ReadOnly = ($a -band 2) -ne 0 }
}

Export-ModuleMember -Function Get-AdapterCap, Get-DeviceRemovable, Get-DiskAttributes
