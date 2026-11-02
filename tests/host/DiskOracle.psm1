# DiskOracle.psm1 - independent oracles for `windd` disk facts (device_e2e,
# list_e2e). Raw IOCTLs through P/Invoke, sharing no code with windd.
#
#   Get-AdapterCap -Number n -Unit u    the RFC s8 transfer cap of PhysicalDriveN
#   Get-DeviceRemovable -Number n       StorageDeviceProperty RemovableMedia
#   Get-VolumeExtents -Letter L         a volume's extents: Disk, Offset, Length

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

# IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS, one call with a buffer that holds any
# count a test fixture makes: NumberOfDiskExtents at offset 0, then entries of
# 24 bytes from offset 8 (DiskNumber, StartingOffset at 8, ExtentLength at 16).
function Get-VolumeExtents([string] $Letter) {
  $path = '\\.\' + $Letter + ':'
  $h = [WinddTest.Adapter]::CreateFileW($path, 0, 3, [IntPtr]::Zero, 3, 0, [IntPtr]::Zero)
  if ($h -eq [IntPtr](-1)) { throw "oracle: cannot open $path" }
  try {
    $o = New-Object byte[] 4096
    [uint32] $ret = 0
    if (-not [WinddTest.Adapter]::DeviceIoControl($h, 0x560000, $null, 0, $o, 4096, [ref]$ret, [IntPtr]::Zero)) {
      throw "oracle: IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS failed on $path"
    }
  } finally { [void][WinddTest.Adapter]::CloseHandle($h) }
  $n = [BitConverter]::ToUInt32($o, 0)
  , @(for ($i = 0; $i -lt $n; $i++) {
    $e = 8 + 24 * $i
    [pscustomobject]@{
      Disk = [int] [BitConverter]::ToUInt32($o, $e)
      Offset = [BitConverter]::ToInt64($o, $e + 8)
      Length = [BitConverter]::ToInt64($o, $e + 16)
    }
  })
}

Export-ModuleMember -Function Get-AdapterCap, Get-DeviceRemovable, Get-VolumeExtents
