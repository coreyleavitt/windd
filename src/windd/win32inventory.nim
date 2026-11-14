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
## that cannot be opened or queried is still listed, with the failing step
## and Win32 code (inventory.nim says where it goes); nothing enumerated is
## dropped silently. Failing to enumerate the device tree or the volume list
## at all is the error `windd list` reports (exit 2); a failure of one item is
## not: partial information is still the answer, so the listing prints it and
## the exit stays 0.
##
## Volumes that refuse the open. "Zero access" is a Win32 notion: CreateFileW
## with dwDesiredAccess = 0 still asks the kernel for SYNCHRONIZE |
## FILE_READ_ATTRIBUTES, which the I/O manager checks against the volume
## device object's security descriptor before any file system is involved.
## Fixed disks and their volumes carry the default descriptor (World: execute,
## which includes those two rights), but a VHD attached without an explicit
## descriptor gives its volumes the image file's ACL, so a VHD an
## administrator mounted from a protected folder denies a standard user with
## error 5. Such a volume is mapped without opening it: QueryDosDeviceW of its
## `Volume{GUID}` link gives its device object, the disks' partition tables
## (IOCTL_DISK_GET_DRIVE_LAYOUT_EX) give every partition's offset and length,
## and the `\Device\HarddiskN\PartitionM` links give the device object of the
## volume on each; inventory.extentsByPartition joins the two.
##
## The pin and the attributes (RFC-0002 Identity pin). Every disk's table is
## read, once, by whoever asks first (`enumerate` memoises the read): the
## fallback above takes the partitions from it, and describeDisk takes the
## layout identity from it for the disk's pin, so a disk's table is never read
## twice. IOCTL_DISK_GET_DRIVE_LAYOUT_EX and IOCTL_DISK_GET_DISK_ATTRIBUTES are
## both FILE_ANY_ACCESS, so the zero-access handle asks them. The length is
## the DiskSize describeDisk already read from the geometry. What could not be
## read leaves its Option none: unread, never "blank" or "not read-only".

include "warnings.inc"

import std/[algorithm, options, strutils]
import vendor/results
import devdesc, devquery, diskpin, elevation, errors, inventory, openinfo, printable, stop, units, wide, win32, win32error, win32own

{.push raises: [].}

proc openZero*(path: string): Result[Owned[WinFileHandle], Cause] =
  ## No access requested: enough for the IOCTLs that are FILE_ANY_ACCESS. The
  ## error code is taken before this proc returns: the wide name is freed on
  ## the way out, and the caller must not read GetLastError after that.
  let w = toWide(path)
  adopt(createFile(addr w[0], NO_ACCESS, FILE_SHARE_READ or FILE_SHARE_WRITE,
                   OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL))

proc readDiskPinOf*(disk: int; stop: StopSignal): Called[DiskPin] =
  ## The pin of `\\.\PhysicalDrive<disk>` through its own zero-access open: a
  ## volume target's disk, whose layout its volume handle cannot read. The one
  ## read of a disk's pin by its number, for the probe and the write session: a
  ## failed open is the cause, and so is a failed read; a stop is the stop.
  let z = openZero("\\\\.\\PhysicalDrive" & $disk)
  if z.isErr: return failed(z.error)
  readDiskPin(borrow(z.get), stop)

proc listError(code: Win32Code; what: string): ListFailure =
  ListFailure(step: what, cause: systemCause(code))

proc problemText(step: string; c: Cause): string =
  ## "reading extents: Access is denied (error 5)", as the other errors read.
  reason(ListFailure(step: step, cause: c))

const
  ioctlDriveLayoutEx = Ioctl[void, ReplyBytes](IOCTL_DISK_GET_DRIVE_LAYOUT_EX)

static: doAssert sizeof(DeviceNumber) == 12   # STORAGE_DEVICE_NUMBER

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

type
  DiskLayoutRead* = Result[DriveLayout, ListFailure]
  LayoutReader* = proc (n: int): DiskLayoutRead
    ## One disk's partition table. `enumerate` hands the same memoised reader
    ## to the fallback and to describeDisk.

proc readDiskLayout*(n: int): DiskLayoutRead =
  ## Open PhysicalDrive`n` with no access and read its partition table.
  let name = "PhysicalDrive" & $n
  let z = openZero("\\\\.\\" & name)
  if z.isErr:
    return err(ListFailure(step: "opening " & name, cause: z.error))
  let layout = readLayout(proc (b: var seq[byte]): Result[int, Cause] {.raises: [], tags: [].} =
    callBytes(borrow(z.get), ioctlDriveLayoutEx, b))
  if layout.isErr:
    return err(ListFailure(step: "reading the partition table of " & name,
                           cause: layout.error))
  ok(layout.get)

proc describeDisk(n: int; elevated: Elevated; layoutOf: LayoutReader): DiskInfo =
  var d = DiskInfo(number: n)
  let z = openZero("\\\\.\\PhysicalDrive" & $n)
  if z.isErr:
    d.problem = printable(openProblem("opening PhysicalDrive" & $n, z.error,
                                      elevationHintFor(z.error, true, elevated).get("")))
    return d
  let h = borrow(z.get)

  var geo: array[256, byte]
  let geoQuery = callBytes(h, ioctlDriveGeometryEx, geo)
  if geoQuery.isErr:
    d.problem = printable(problemText("reading disk geometry", geoQuery.error))
    return d
  let size = parseGeometryEx(geo, geoQuery.get).diskSize
  if size.isNone:
    d.problem = printable(stepFailed("reading disk geometry", truncatedReply()))
    return d
  d.size = size.get

  var desc: array[2048, byte]
  let descQuery = queryProperty(h, spDevice, desc)
  let parsed = if descQuery.isOk: descQuery.get else: none(DeviceDescriptor)
  if parsed.isSome:
    let dd = parsed.get
    d.removable = dd.removable
    d.vendor = printable(dd.vendor)
    d.product = printable(dd.product)
    d.serial = printable(dd.serial)
    d.bus = dd.bus
  elif descQuery.isOk:
    d.problem = printable(stepFailed("reading device properties", truncatedReply()))
  else:
    # The row is kept: size and sectors may still be known. The alignment and
    # adapter queries below stay optional and silent, since USB bridges
    # legitimately lack them; the descriptor is the one every disk answers.
    d.problem = printable(problemText("reading device properties", descQuery.error))

  d.logicalSector = sectorSize(h)
  d.physicalSector = d.logicalSector
  var al: array[64, byte]
  let alQuery = queryProperty(h, spAccessAlignment, al)
  if alQuery.isOk:
    let p = alQuery.get.physicalSector
    if p.isSome:
      let u = toUnit(p.get)
      if u.isSome: d.physicalSector = u
  d.maxTransfer = some(boundedBytes(adapterMaxTransfer(h, d.logicalSector.get(defaultUnit))))

  var at: array[16, byte]
  let atQuery = callBytes(h, ioctlDiskAttributes, at)
  if atQuery.isOk: d.attrs = parseDiskAttributes(at, atQuery.get)
  d.writable = writableFrom(call(h, ioctlDiskIsWritable))

  # The pin needs all three parts: a layout identity, the serial (the
  # descriptor was read) and the length. NOT_READY media never get here (the
  # geometry above refused), so they leave it none.
  let layout = layoutOf(n)
  if layout.isOk: d.pool = layout.get.pool
  if layout.isOk and parsed.isSome:
    let identity = layout.get.identity
    if identity.isSome:
      d.pin = some(DiskPin(identity: identity.get, serial: parsed.get.serial, size: d.size))
  d

proc diskNumbersFromSetup(elevated: Elevated): Result[tuple[numbers: seq[int], unreadable: seq[Unreadable]], ListFailure] =
  # GUID_DEVINTERFACE_DISK {53f56307-b6bf-11d0-94f2-00a0c91efb8b}, little endian.
  var guid: array[16, byte] = [0x07'u8, 0x63, 0xf5, 0x53, 0xbf, 0xb6, 0xd0, 0x11,
                               0x94, 0xf2, 0x00, 0xa0, 0xc9, 0x1e, 0xfb, 0x8b]
  var made = adopt(setupDiGetClassDevsW(addr guid[0], nil, nil,
                                        DIGCF_PRESENT or DIGCF_DEVICEINTERFACE))
  if made.isErr:
    return err(ListFailure(step: "enumerating disk devices (SetupDiGetClassDevsW)",
                           cause: made.error))
  let owner = move(made.get)    # destroys the list on every way out
  let devs = borrow(owner)
  var numbers: seq[int]
  var bad: seq[Unreadable]
  var index = 0'u32
  while true:
    var ifd = SpDeviceInterfaceData(cbSize: uint32(sizeof SpDeviceInterfaceData))
    if setupDiEnumDeviceInterfaces(devs, nil, addr guid[0], index, addr ifd) == 0:
      let e = lastError()
      if e == errNoMoreItems: break
      return err(listError(e, "enumerating disk devices (SetupDiEnumDeviceInterfaces)"))
    inc index
    var need: DWORD
    discard setupDiGetDeviceInterfaceDetailW(devs, addr ifd, nil, 0, addr need, nil)
    if need < 8:
      let why = lastCause()
      bad.add unreadableOf("disk interface " & $(index - 1),
                         problemText("reading the interface path", why))
      continue
    # The path follows the head, whose cbSize is the head's size, not the buffer's.
    var detail = newSeq[byte](int(need))
    var head = SpDeviceInterfaceDetail(cbSize: uint32(sizeof SpDeviceInterfaceDetail))
    copyMem(addr detail[0], addr head, sizeof SpDeviceInterfaceDetail)
    if setupDiGetDeviceInterfaceDetailW(devs, addr ifd, addr detail[0], need,
                                        nil, nil) == 0:
      let why = lastCause()
      bad.add unreadableOf("disk interface " & $(index - 1),
                         problemText("reading the interface path", why))
      continue
    let path = wideAt(detail, offsetOf(SpDeviceInterfaceDetail, devicePath))
    let z = openZero(path)
    if z.isErr:
      bad.add unreadableOf(path,
                         openProblem("opening", z.error,
                                              elevationHintFor(z.error, true, elevated).get("")))
      continue
    let sdnQuery = call(borrow(z.get), ioctlDeviceNumber)
    if sdnQuery.isErr:
      bad.add unreadableOf(path,
                         problemText("reading the device number", sdnQuery.error))
      continue
    let dn = sdnQuery.get
    if isDiskType(dn.deviceType):
      let num = int(dn.deviceNumber)
      if num notin numbers: numbers.add num
  ok((numbers: numbers, unreadable: bad))

proc diskExtents(h: WinFileHandle): tuple[extents: Extents, problem: string] =
  readExtents(proc (b: var seq[byte]): Result[int, Cause] {.raises: [], tags: [].} =
    callBytes(h, ioctlVolumeDiskExtents, b))


proc mountPoints(volumeName: string): tuple[points: seq[string], problem: string] =
  ## GetVolumePathNamesForVolumeNameW, two calls; `volumeName` ends in a
  ## backslash. The result is a double-NUL-terminated list.
  let name = toWide(volumeName)
  var need: DWORD
  var buf = newSeq[uint16](260)
  var ok = getVolumePathNamesForVolumeNameW(addr name[0], addr buf[0], DWORD(buf.len),
                                            addr need) != 0
  if not ok and lastError() == errMoreData and need > 0:
    buf = newSeq[uint16](int(need) + 1)
    ok = getVolumePathNamesForVolumeNameW(addr name[0], addr buf[0], DWORD(buf.len),
                                          addr need) != 0
  if not ok:
    result.problem = problemText("reading mount points", lastCause())
    return
  var start = 0
  for i in 0 ..< buf.len:
    if buf[i] == 0:
      if i == start: break
      result.points.add fromWide(buf.toOpenArray(start, i - 1))
      start = i + 1

proc symbolicLinkTarget*(name: string): Result[string, ListFailure] =
  ## What the object manager link `name` points at. "" when there is no such
  ## link (a partition without a volume has none); any other refusal is the
  ## failure, so the row can say what the mapping could not read.
  var w = toWide(name)
  var us = UnicodeString(length: uint16((w.len - 1) * 2), maximumLength: uint16(w.len * 2),
                         buffer: addr w[0])
  var oa = ObjectAttributes(length: uint32(sizeof ObjectAttributes), objectName: addr us,
                            attributes: OBJ_CASE_INSENSITIVE)
  let step = "reading the link " & name
  var h: LinkHandle
  let opened = ntOpenSymbolicLinkObject(addr h, SYMBOLIC_LINK_QUERY, addr oa)
  if ntFailed(opened):
    if opened == STATUS_OBJECT_NAME_NOT_FOUND or opened == STATUS_OBJECT_PATH_NOT_FOUND:
      return ok("")
    return err(ListFailure(step: step, cause: ntCause("NtOpenSymbolicLinkObject", opened)))
  let owner = adopt(h)    # closes the link on every way out
  if owner.isErr: return err(ListFailure(step: step, cause: owner.error))
  var target = newSeq[uint16](1024)
  var ts = UnicodeString(maximumLength: uint16(target.len * 2), buffer: addr target[0])
  var need: uint32
  let queried = ntQuerySymbolicLinkObject(borrow(owner.get), addr ts, addr need)
  if ntFailed(queried):
    return err(ListFailure(step: step, cause: ntCause("NtQuerySymbolicLinkObject", queried)))
  ok(fromWide(target.toOpenArray(0, int(ts.length div 2) - 1)))

proc dosDeviceTarget*(name: string): Result[string, ListFailure] =
  ## The current target of the `\??\` link `name` (QueryDosDeviceW's first
  ## string). "" when there is no such link; any other failure is carried.
  let w = toWide(name)
  let r = readDosTarget(proc (b: var seq[uint16]): Result[int, Cause] {.raises: [], tags: [].} =
    let n = queryDosDeviceW(addr w[0], addr b[0], DWORD(b.len))
    if n > 0: ok(int(n)) else: err(systemCause(lastError())))
  if r.isErr:
    return err(ListFailure(step: "reading the DOS device " & name, cause: r.error))
  ok(fromWide(r.get))

type
  PartitionTable* = object
    parts*: seq[PartitionEntry]
    failures*: seq[ListFailure]   ## what could not be read, in disk order

  Partitions* = proc (): PartitionTable

proc partitionTable*(disks: openArray[int]; layoutOf: LayoutReader = readDiskLayout): PartitionTable =
  ## Every used partition of the given disks with the device its link names. A
  ## disk that cannot be opened or queried, or a link that cannot be read,
  ## contributes no partition and one failure: the volumes on it stay unmapped,
  ## and their row says why. Disks are read in number order, so the failures
  ## come in the same order on every run.
  var order = @disks
  order.sort()
  for n in order:
    let layout = layoutOf(n)
    if layout.isErr:
      result.failures.add layout.error
      continue
    for p in layout.get.parts:
      let link = symbolicLinkTarget(partitionLinkName(n, p.number))
      var device = ""
      if link.isOk: device = link.get
      else: result.failures.add link.error
      result.parts.add PartitionEntry(disk: n, number: p.number, off: p.off, len: p.len,
                                      device: device)

proc mapRefused*(guidPath: string; open: Cause; partitions: Partitions;
                 elevated: Elevated): tuple[extents: Extents, problem: string] =
  ## A volume that refused the zero-access open (`open` is why), mapped through
  ## the object namespace and the partition tables instead. A volume that stays
  ## unmapped carries the refusal, then what the mapping could not read, then
  ## the elevation hint.
  var fallback: seq[ListFailure]
  let link = dosDeviceTarget(volumeLinkName(guidPath))
  var device = ""
  if link.isOk: device = link.get
  else: fallback.add link.error
  let table = partitions()
  result.extents = extentsByPartition(device, table.parts)
  if result.extents.len == 0:
    fallback.add table.failures
    let hint = elevationHintFor(open, true, elevated)
    result.problem = refusedProblem(ListFailure(step: "opening volume", cause: open),
                                    fallback, hint.get(""))

proc enumerateVolumes(partitions: Partitions; elevated: Elevated):
    Result[seq[VolumeInfo], ListFailure] =
  ## `partitions` is consulted only for a volume that refused the open.
  var name = newSeq[uint16](260)
  var made = adopt(findFirstVolumeW(addr name[0], DWORD(name.len)))
  if made.isErr:
    let e = made.error
    if e.isWin32(errNoMoreFiles) or e.isWin32(errFileNotFound): return ok(newSeq[VolumeInfo]())
    return err(ListFailure(step: "enumerating volumes (FindFirstVolumeW)", cause: e))
  let owner = move(made.get)    # closes the search on every way out
  let fh = borrow(owner)
  var vols: seq[VolumeInfo]
  while true:
    var n = 0
    while n < name.len and name[n] != 0: inc n
    let guidPath = fromWide(name.toOpenArray(0, n - 1))     # \\?\Volume{GUID}\
    var bare = guidPath
    bare.removeSuffix('\\')                              # the device, not its root
    var v = VolumeInfo(guidPath: guidPath)
    let dev = dosDeviceTarget(volumeLinkName(guidPath))
    var deviceProblem = ""
    if dev.isOk: v.device = dev.get
    else: deviceProblem = reason(dev.error)
    if v.device.len == 0 and deviceProblem.len == 0:
      deviceProblem = "reading the DOS device: no such link"
    let mp = mountPoints(guidPath)
    v.mountPoints = printables(mp.points)
    var problem = ""
    let z = openZero(bare)
    if z.isErr:
      let m = mapRefused(guidPath, z.error, partitions, elevated)
      v.extents = m.extents
      problem = m.problem
    else:
      let ex = diskExtents(borrow(z.get))
      v.extents = ex.extents
      problem = ex.problem
    if problem.len == 0: problem = mp.problem
    elif mp.problem.len > 0: problem.add "; " & mp.problem
    if deviceProblem.len > 0:
      if problem.len == 0: problem = deviceProblem
      else: problem.add "; " & deviceProblem
    v.problem = printable(problem)
    vols.add v
    if findNextVolumeW(fh, addr name[0], DWORD(name.len)) == 0:
      let e = lastError()
      if e != errNoMoreFiles:
        return err(listError(e, "enumerating volumes (FindNextVolumeW)"))
      break
  ok(vols)

proc firstOffset(v: VolumeInfo; disk: int): int64 =
  result = high(int64)
  for e in v.extents:
    if e.disk == disk: result = min(result, e.off)

proc volumesOn*(disk: int; elevated: Elevated = processIsElevated): Result[seq[VolumeInfo], ListFailure] =
  ## Every volume with an extent on `disk`, in the enumeration's order: what the
  ## write session (RFC-0002 s8b, s13a) compares with the confirmed set once the
  ## locks are held (the GUID set for a disk target; the volume at the confirmed
  ## extent for a volume target). Only `disk`'s partition table is read for a
  ## volume that refuses the zero-access open (a locked, dismounted one may), so
  ## a refused volume of another disk maps to nothing here, which is not on
  ## `disk` either way. A volume whose extents could not be read is on no disk,
  ## so a set that lost one reads as changed: the check fails closed.
  var table: PartitionTable
  var tableRead = false
  let partitions: Partitions = proc (): PartitionTable =
    if not tableRead:
      table = partitionTable([disk])
      tableRead = true
    table
  let vols = enumerateVolumes(partitions, elevated)
  if vols.isErr: return err(vols.error)
  var found: seq[VolumeInfo] = @[]
  for v in vols.get:
    if firstOffset(v, disk) != high(int64): found.add v
  ok(found)

proc enumerate*(elevated: Elevated = processIsElevated): Result[Inventory, ListFailure] =
  let setup = diskNumbersFromSetup(elevated)
  if setup.isErr: return err(setup.error)
  var table: PartitionTable
  var tableRead = false
  var reads: seq[tuple[disk: int, read: DiskLayoutRead]]
  let layoutOf: LayoutReader = proc (n: int): DiskLayoutRead =
    for r in reads:
      if r.disk == n: return r.read
    let fresh = readDiskLayout(n)
    reads.add (disk: n, read: fresh)
    fresh
  let diskNumbers = setup.get.numbers
  let partitions: Partitions = proc (): PartitionTable =
    if not tableRead:
      table = partitionTable(diskNumbers, layoutOf)
      tableRead = true
    table
  let vols = enumerateVolumes(partitions, elevated)
  if vols.isErr: return err(vols.error)
  var inv = Inventory(unreadable: setup.get.unreadable)
  var numbers = setup.get.numbers
  for v in vols.get:
    if v.extents.len == 0:
      inv.unmapped.add v          # no disk to list it under: failed, or not on a disk
    for e in v.extents:
      if e.disk notin numbers: numbers.add e.disk
  numbers.sort()
  for num in numbers:
    let n = num
    var info = describeDisk(n, elevated, layoutOf)
    for v in vols.get:
      if firstOffset(v, n) != high(int64): info.volumes.add v
    info.volumes.sort(proc (a, b: VolumeInfo): int =
      result = cmp(firstOffset(a, n), firstOffset(b, n))
      if result == 0: result = cmp(a.guidPath, b.guidPath))
    inv.disks.add info
  ok(inv)
