## The producer of the disk inventory (RFC-0001 Listing): what `windd list`
## prints. Every handle is opened with dwDesiredAccess = 0, so none of it needs
## elevation. The model and its rendering are inventory.nim's and pure; this
## is the I/O.
##
## Finding the disks. Probing \\.\PhysicalDrive0..N needs a guess at N, and
## disk numbers are sparse (a detached VHD leaves a hole), so the numbers come
## from the system instead: the disk class device interfaces
## (SetupDiGetClassDevsW with GUID_DEVINTERFACE_DISK, present devices), each
## opened with zero access and asked IOCTL_STORAGE_GET_DEVICE_NUMBER. Setup
## API only reads the device tree and works for a standard user. The disk
## numbers named by volume extents are added to that set, so a disk whose
## volume the OS reports is listed even if the device tree missed it. A disk
## that cannot be opened by the time its properties are read (removed in
## between) is left out; failing to enumerate the device tree at all is the
## error `windd list` reports.

import std/[algorithm, options, strutils]
import vendor/results
import errors, inventory, wide, win32, win32device, win32io

const
  fileDeviceDisk = 7'u32
  maxExtents = 4096

proc openZero(path: string): OsHandle =
  ## No access requested: enough for the IOCTLs that are FILE_ANY_ACCESS.
  let w = toWide(path)
  OsHandle(h: createFileW(addr w[0], 0, FILE_SHARE_READ or FILE_SHARE_WRITE, nil,
                          OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nil))

proc listError(code: DWORD; what: string): WinddError =
  win32Error(opList, rSrc, 0, code, context = what)

proc asciiAt(b: openArray[byte]; off: int): string =
  ## A NUL-terminated string at `off` in a property descriptor; 0 means absent.
  if off <= 0 or off >= b.len: return ""
  var i = off
  while i < b.len and b[i] != 0:
    result.add char(b[i])
    inc i
  result = result.strip

proc wideAt(b: openArray[byte]; off: int): string =
  ## A NUL-terminated UTF-16 string at byte offset `off`.
  var w: seq[uint16]
  var i = off
  while i + 1 < b.len:
    let c = uint16(b[i]) or (uint16(b[i + 1]) shl 8)
    if c == 0: break
    w.add c
    i += 2
  fromWide(w)

proc describeDisk(n: int): Option[DiskInfo] =
  let oh = openZero("\\\\.\\PhysicalDrive" & $n)
  let h = oh.h
  if h == invalidHandleValue: return none(DiskInfo)

  # DISK_GEOMETRY_EX: a 24 byte DISK_GEOMETRY, then DiskSize.
  var geo: array[256, byte]
  if not ioctl(h, IOCTL_DISK_GET_DRIVE_GEOMETRY_EX, nil, 0, addr geo[0], geo.len):
    return none(DiskInfo)
  var d = DiskInfo(number: n, size: i64At(geo, 24))

  # STORAGE_DEVICE_DESCRIPTOR: RemovableMedia @10, string offsets @12 (vendor),
  # @16 (product), @24 (serial), BusType @28.
  var q = StoragePropertyQuery(propertyId: StorageDeviceProperty,
                               queryType: PropertyStandardQuery)
  var desc: array[2048, byte]
  if ioctl(h, IOCTL_STORAGE_QUERY_PROPERTY, addr q, sizeof q, addr desc[0], desc.len):
    d.removable = desc[10] != 0
    d.vendor = asciiAt(desc, int(u32At(desc, 12)))
    d.product = asciiAt(desc, int(u32At(desc, 16)))
    d.serial = asciiAt(desc, int(u32At(desc, 24)))
    let bus = u32At(desc, 28)
    d.bus = if bus <= uint32(high(BusType)): BusType(bus) else: btUnknown

  let logical = sectorSize(h)
  d.logicalSector = logical.get(0)
  d.physicalSector = d.logicalSector
  # STORAGE_ACCESS_ALIGNMENT_DESCRIPTOR: BytesPerPhysicalSector @20.
  var aq = StoragePropertyQuery(propertyId: StorageAccessAlignmentProperty,
                                queryType: PropertyStandardQuery)
  var al: array[64, byte]
  if ioctl(h, IOCTL_STORAGE_QUERY_PROPERTY, addr aq, sizeof aq, addr al[0], al.len):
    let p = u32At(al, 20)
    if isUnit(p): d.physicalSector = int(p)
  d.maxTransfer = adapterMaxTransfer(h, max(d.logicalSector, 512))
  some(d)

proc diskNumbersFromSetup(): Result[seq[int], WinddError] =
  # GUID_DEVINTERFACE_DISK {53f56307-b6bf-11d0-94f2-00a0c91efb8b}, little endian.
  var guid: array[16, byte] = [0x07'u8, 0x63, 0xf5, 0x53, 0xbf, 0xb6, 0xd0, 0x11,
                               0x94, 0xf2, 0x00, 0xa0, 0xc9, 0x1e, 0xfb, 0x8b]
  let devs = setupDiGetClassDevsW(addr guid[0], nil, nil,
                                  DIGCF_PRESENT or DIGCF_DEVICEINTERFACE)
  if devs == invalidHandleValue:
    return err(listError(getLastError(), "enumerating disk devices (SetupDiGetClassDevsW)"))
  defer: discard setupDiDestroyDeviceInfoList(devs)
  var numbers: seq[int]
  var index = 0'u32
  while true:
    # SP_DEVICE_INTERFACE_DATA is 32 bytes on x64; cbSize is its first DWORD.
    var ifd: array[32, byte]
    ifd[0] = 32
    if setupDiEnumDeviceInterfaces(devs, nil, addr guid[0], index, addr ifd[0]) == 0:
      let e = getLastError()
      if e == ERROR_NO_MORE_ITEMS: break
      return err(listError(e, "enumerating disk devices (SetupDiEnumDeviceInterfaces)"))
    inc index
    var need: DWORD
    discard setupDiGetDeviceInterfaceDetailW(devs, addr ifd[0], nil, 0, addr need, nil)
    if need < 8: continue
    # SP_DEVICE_INTERFACE_DETAIL_DATA_W: cbSize (8 on x64), then the path.
    var detail = newSeq[byte](int(need))
    detail[0] = 8
    if setupDiGetDeviceInterfaceDetailW(devs, addr ifd[0], addr detail[0], need,
                                        nil, nil) == 0:
      continue
    let oh = openZero(wideAt(detail, 4))
    if oh.h == invalidHandleValue: continue
    # STORAGE_DEVICE_NUMBER: DeviceType, DeviceNumber, PartitionNumber.
    var sdn: array[12, byte]
    if ioctl(oh.h, IOCTL_STORAGE_GET_DEVICE_NUMBER, nil, 0, addr sdn[0], sdn.len) and
       u32At(sdn, 0) == fileDeviceDisk:
      let num = int(u32At(sdn, 4))
      if num notin numbers: numbers.add num
  ok(numbers)

proc diskExtents(h: Handle): seq[tuple[disk: int, off, len: int64]] =
  ## IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS, two calls: a buffer for one extent
  ## first; ERROR_MORE_DATA still reports NumberOfDiskExtents, then the sized
  ## buffer. Empty when the volume is not on a disk (CD-ROM, network).
  var buf = newSeq[byte](8 + 24)
  for attempt in 0 .. 2:
    var returned: DWORD
    if deviceIoControl(h, IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS, nil, 0, addr buf[0],
                       DWORD(buf.len), addr returned, nil) != 0:
      let n = int(u32At(buf, 0))
      # VOLUME_DISK_EXTENTS: count @0, DISK_EXTENT[] @8; each is DiskNumber @0,
      # StartingOffset @8, ExtentLength @16 (24 bytes).
      for i in 0 ..< n:
        let o = 8 + 24 * i
        if o + 24 > buf.len: break
        result.add (disk: int(u32At(buf, o)), off: i64At(buf, o + 8),
                    len: i64At(buf, o + 16))
      return
    if getLastError() != ERROR_MORE_DATA: return @[]
    let n = int(u32At(buf, 0))
    if n < 1 or n > maxExtents: return @[]
    buf = newSeq[byte](8 + 24 * n)

proc mountPoints(volumeName: string): seq[string] =
  ## GetVolumePathNamesForVolumeNameW, two calls; `volumeName` ends in a
  ## backslash. The result is a double-NUL-terminated list.
  let name = toWide(volumeName)
  var need: DWORD
  var buf = newSeq[uint16](260)
  var ok = getVolumePathNamesForVolumeNameW(addr name[0], addr buf[0], DWORD(buf.len),
                                            addr need) != 0
  if not ok and getLastError() == ERROR_MORE_DATA and need > 0:
    buf = newSeq[uint16](int(need) + 1)
    ok = getVolumePathNamesForVolumeNameW(addr name[0], addr buf[0], DWORD(buf.len),
                                          addr need) != 0
  if not ok: return @[]
  var start = 0
  for i in 0 ..< buf.len:
    if buf[i] == 0:
      if i == start: break
      result.add fromWide(buf.toOpenArray(start, i - 1))
      start = i + 1

proc enumerateVolumes(): Result[seq[VolumeInfo], WinddError] =
  var name = newSeq[uint16](260)
  let fh = findFirstVolumeW(addr name[0], DWORD(name.len))
  if fh == invalidHandleValue:
    let e = getLastError()
    if e == ERROR_NO_MORE_FILES or e == ERROR_FILE_NOT_FOUND: return ok(newSeq[VolumeInfo]())
    return err(listError(e, "enumerating volumes (FindFirstVolumeW)"))
  var vols: seq[VolumeInfo]
  while true:
    var n = 0
    while n < name.len and name[n] != 0: inc n
    let guidPath = fromWide(name.toOpenArray(0, n - 1))     # \\?\Volume{GUID}\
    var bare = guidPath
    bare.removeSuffix('\\')                                  # the device, not its root
    let oh = openZero(bare)
    if oh.h != invalidHandleValue:
      let ex = diskExtents(oh.h)
      if ex.len > 0:
        vols.add VolumeInfo(guidPath: guidPath, mountPoints: mountPoints(guidPath),
                            extents: ex)
    if findNextVolumeW(fh, addr name[0], DWORD(name.len)) == 0:
      let e = getLastError()
      discard findVolumeClose(fh)
      if e != ERROR_NO_MORE_FILES:
        return err(listError(e, "enumerating volumes (FindNextVolumeW)"))
      break
  ok(vols)

proc firstOffset(v: VolumeInfo; disk: int): int64 =
  result = high(int64)
  for e in v.extents:
    if e.disk == disk: result = min(result, e.off)

proc enumerate*(): Result[seq[DiskInfo], WinddError] =
  let setup = diskNumbersFromSetup()
  if setup.isErr: return err(setup.error)
  let vols = enumerateVolumes()
  if vols.isErr: return err(vols.error)
  var numbers = setup.get
  for v in vols.get:
    for e in v.extents:
      if e.disk notin numbers: numbers.add e.disk
  numbers.sort()
  var disks: seq[DiskInfo]
  for num in numbers:
    let n = num
    let d = describeDisk(n)
    if d.isNone: continue
    var info = d.get
    for v in vols.get:
      if firstOffset(v, n) != high(int64): info.volumes.add v
    info.volumes.sort(proc (a, b: VolumeInfo): int =
      result = cmp(firstOffset(a, n), firstOffset(b, n))
      if result == 0: result = cmp(a.guidPath, b.guidPath))
    disks.add info
  ok(disks)
