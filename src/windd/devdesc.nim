## The pure half of the device-query module (devquery.nim is the I/O half):
## decoders for the kernel's device descriptors and the one table of device
## types. Every decoder takes the reply buffer and the byte count the driver
## returned. A field whose bytes were not returned (offset + size beyond
## `returned`, or beyond the descriptor's own Size field where the structure
## has one) is absent, never 0: a driver that answers short must not look like
## one that answered "unbounded" or "no sectors".

include "warnings.inc"
include "strict.inc"

import std/[options, strutils]
import vendor/results
import errors, inventory, layout, units, wincodes
from win32types import DeviceNumber, sdkLayout, StorageProperty, spDevice, spAdapter, GetDiskAttributes,
  DISK_ATTRIBUTE_OFFLINE, DISK_ATTRIBUTE_READ_ONLY, Ioctl, FILE_DEVICE_CD_ROM,
  FILE_DEVICE_CD_ROM_FILE_SYSTEM, FILE_DEVICE_DISK, FILE_DEVICE_DVD, FILE_DEVICE_NULL, FILE_DEVICE_NAMED_PIPE, IOCTL_STORAGE_GET_DEVICE_NUMBER

export DeviceNumber

{.push raises: [], tags: [], noSideEffect.}

# ---- device types (FILE_DEVICE_*) ----

type
  DeviceTypeClass* = enum
    dtPipe, dtNull, dtCdrom, dtStorage, dtChar

const
  # Disk, volume, partition, CD or DVD, or a filesystem (the research rule's
  # set: docs/research/0001-endpoint-classification.md), besides the CD types.
  storageTypes = [FILE_DEVICE_DISK, 0x24, 0x1F, 0x2D, 0x08, 0x09, 0x14]

func deviceTypeClass*(deviceType: uint32): DeviceTypeClass =
  ## The one table: FileFsDeviceInformation's DeviceType, classified.
  ## Anything outside the pipe, null, CD-ROM and storage sets is a character
  ## device.
  if deviceType == FILE_DEVICE_NAMED_PIPE: dtPipe
  elif deviceType == FILE_DEVICE_NULL: dtNull
  elif deviceType in [FILE_DEVICE_CD_ROM, FILE_DEVICE_CD_ROM_FILE_SYSTEM, FILE_DEVICE_DVD]: dtCdrom
  elif deviceType in storageTypes: dtStorage
  else: dtChar

func isDiskType*(deviceType: uint32): bool =
  deviceType == FILE_DEVICE_DISK

func isCdromType*(deviceType: uint32): bool =
  deviceTypeClass(deviceType) == dtCdrom

func isWholeDisk*(dn: DeviceNumber): bool =
  ## STORAGE_DEVICE_NUMBER of a disk's own device object (`\\.\PhysicalDriveN`):
  ## a disk type with partition number 0. A volume on the disk answers with the
  ## same disk number and its partition number, so it is told apart by that
  ## field, never by the number alone (RFC-0002 s9c). Only this value joins the
  ## probe to an inventory row.
  isDiskType(dn.deviceType) and dn.partitionNumber == 0

func isVolumeNumber*(dn: DeviceNumber): bool =
  ## STORAGE_DEVICE_NUMBER of a volume on a disk: a disk type with a partition
  ## number other than 0.
  isDiskType(dn.deviceType) and dn.partitionNumber != 0

# ---- field readers ----

func u32At*(b: openArray[byte]; off: int): uint32 =
  uint32(b[off]) or (uint32(b[off + 1]) shl 8) or (uint32(b[off + 2]) shl 16) or
    (uint32(b[off + 3]) shl 24)

func i64At*(b: openArray[byte]; off: int): int64 =
  ## A driver-returned 64-bit field. These are offsets, lengths and sizes, so
  ## a value with the top bit set is corrupt, not negative: it saturates at
  ## high(int64) rather than raising, because `list` prints partial data.
  let u = uint64(u32At(b, off)) or (uint64(u32At(b, off + 4)) shl 32)
  if u > uint64(high(int64)): high(int64) else: int64(u)

func validBytes(b: openArray[byte]; returned: int): int =
  max(0, min(b.len, returned))

# The fixed-header descriptors are declared as the SDK lays them out, and a
# field is read by name (layout.nim): where it ends is the least a reply must
# reach for it to be present. BOOLEAN members are bytes. Only the members a
# decoder reads, and those before them, are declared.
type
  StorageDescriptorHeader = object
    version, size: uint32
  StorageDeviceDescriptorRaw = object
    header: StorageDescriptorHeader
    deviceType, deviceTypeModifier, removableMedia, commandQueueing: byte
    vendorIdOffset, productIdOffset, productRevisionOffset, serialNumberOffset: uint32
    busType: uint32
  StorageAccessAlignmentRaw = object
    header: StorageDescriptorHeader
    bytesPerCacheLine, bytesOffsetForCacheAlignment: uint32
    bytesPerLogicalSector, bytesPerPhysicalSector: uint32
  StorageAdapterRaw = object
    header: StorageDescriptorHeader
    maximumTransferLength, maximumPhysicalPages: uint32
  DiskGeometryExRaw = object
    cylinders: uint64
    mediaType, tracksPerCylinder, sectorsPerTrack, bytesPerSector: uint32
    diskSize: uint64

# The members a decoder reads, at the offsets winioctl.h gives them (a C
# program's offsetof against the container's SDK; the Nim names drop nothing
# but the capital). DiskGeometryExRaw flattens DISK_GEOMETRY_EX.Geometry, whose
# members are at their DISK_GEOMETRY offsets. Not asserted, as nothing reads
# them: version, deviceType, deviceTypeModifier, commandQueueing,
# productRevisionOffset, and the cache-line members, cylinders, mediaType,
# tracksPerCylinder and sectorsPerTrack.
sdkLayout(StorageDescriptorHeader, size, 4, 4)
sdkLayout(StorageDeviceDescriptorRaw, removableMedia, 10, 1)
sdkLayout(StorageDeviceDescriptorRaw, vendorIdOffset, 12, 4)
sdkLayout(StorageDeviceDescriptorRaw, productIdOffset, 16, 4)
sdkLayout(StorageDeviceDescriptorRaw, serialNumberOffset, 24, 4)
sdkLayout(StorageDeviceDescriptorRaw, busType, 28, 4)
sdkLayout(StorageAccessAlignmentRaw, bytesPerLogicalSector, 16, 4)
sdkLayout(StorageAccessAlignmentRaw, bytesPerPhysicalSector, 20, 4)
sdkLayout(StorageAdapterRaw, maximumTransferLength, 8, 4)
sdkLayout(StorageAdapterRaw, maximumPhysicalPages, 12, 4)
sdkLayout(DiskGeometryExRaw, bytesPerSector, 20, 4)   # Geometry.BytesPerSector
sdkLayout(DiskGeometryExRaw, diskSize, 24, 8)         # DiskSize

template optField(b: openArray[byte]; limit: int; T: typedesc; f: untyped): untyped =
  ## The field `f` of `T` when it lies inside `limit`, else none.
  if present(limit, T, f): some(read(b, T, f)) else: none(typeof(default(T).f))

func declaredBytes(b: openArray[byte]; returned: int): int =
  ## The bytes of a STORAGE_DESCRIPTOR_HEADER-led reply that are the
  ## descriptor: the returned count, further bounded by the header's Size. A
  ## reply too short to hold the header has none. Never more than the bytes
  ## returned, whatever Size claims.
  let n = validBytes(b, returned)
  if not present(n, StorageDescriptorHeader, size): return 0
  min(n, int(min(read(b, StorageDescriptorHeader, size), uint32(high(int32)))))

func stringOffset(v: uint32): int =
  ## A string offset a driver reported, as an index; one past int32 is already
  ## past any buffer, so it saturates there.
  int(min(v, uint32(high(int32))))

# ---- STORAGE_DEVICE_DESCRIPTOR ----

type
  DeviceDescriptor* = object
    removable*: bool
    vendor*, product*, serial*: string   ## "" where absent
    bus*: BusType

func asciiAt(b: openArray[byte]; limit, off: int): string =
  ## A NUL-terminated string at `off` in a property descriptor; 0 means
  ## absent, as does an offset the reply did not reach.
  if off <= 0 or off >= limit: return ""
  var i = off
  result = ""
  while i < limit and b[i] != 0:
    result.add char(b[i])
    inc i
  result = result.strip

func parseDeviceDescriptor*(b: openArray[byte]; returned: int): Option[DeviceDescriptor] =
  ## STORAGE_DEVICE_DESCRIPTOR (winioctl.h): Version @0, Size @4, DeviceType
  ## @8, DeviceTypeModifier @9, RemovableMedia @10, CommandQueueing @11,
  ## VendorIdOffset @12, ProductIdOffset @16, ProductRevisionOffset @20,
  ## SerialNumberOffset @24, BusType @28, RawPropertiesLength @32. None unless
  ## the reply reaches BusType; the strings are read only from the bytes the
  ## descriptor declares.
  let limit = declaredBytes(b, returned)
  # busType is the last member read, and the members before it end sooner.
  if not present(limit, StorageDeviceDescriptorRaw, busType): return none(DeviceDescriptor)
  var d = DeviceDescriptor(removable: read(b, StorageDeviceDescriptorRaw, removableMedia) != 0)
  d.vendor = asciiAt(b, limit, stringOffset(read(b, StorageDeviceDescriptorRaw, vendorIdOffset)))
  d.product = asciiAt(b, limit, stringOffset(read(b, StorageDeviceDescriptorRaw, productIdOffset)))
  d.serial = asciiAt(b, limit, stringOffset(read(b, StorageDeviceDescriptorRaw, serialNumberOffset)))
  let bus = read(b, StorageDeviceDescriptorRaw, busType)
  d.bus = if bus <= uint32(high(BusType)): BusType(bus) else: btUnknown
  some(d)

# ---- STORAGE_ACCESS_ALIGNMENT_DESCRIPTOR ----

type
  AccessAlignment* = object
    logicalSector*, physicalSector*: Option[uint32]   ## not yet checked with toUnit

func parseAccessAlignment*(b: openArray[byte]; returned: int): AccessAlignment =
  ## Version @0, Size @4, BytesPerCacheLine @8, BytesOffsetForCacheAlignment
  ## @12, BytesPerLogicalSector @16, BytesPerPhysicalSector @20,
  ## BytesOffsetForSectorAlignment @24.
  let limit = declaredBytes(b, returned)
  AccessAlignment(logicalSector: optField(b, limit, StorageAccessAlignmentRaw, bytesPerLogicalSector),
                  physicalSector: optField(b, limit, StorageAccessAlignmentRaw, bytesPerPhysicalSector))

# ---- STORAGE_ADAPTER_DESCRIPTOR ----

type
  AdapterLimits* = object
    maxTransferLength*, maxPhysicalPages*: Option[uint32]   ## raw; 0 and 0xFFFFFFFF are the driver's "unbounded"

func parseAdapterDescriptor*(b: openArray[byte]; returned: int): AdapterLimits =
  ## Version @0, Size @4, MaximumTransferLength @8, MaximumPhysicalPages @12,
  ## AlignmentMask @16, AdapterUsesPio @20, ...
  let limit = declaredBytes(b, returned)
  AdapterLimits(maxTransferLength: optField(b, limit, StorageAdapterRaw, maximumTransferLength),
                maxPhysicalPages: optField(b, limit, StorageAdapterRaw, maximumPhysicalPages))

# ---- the reply of each storage property ----

func parseProperty*(p: static StorageProperty; b: openArray[byte];
                    returned: int): auto =
  ## The decoder of the reply to a query for `p`: the one place a property
  ## meets its decoder, and so its reply type.
  when p == spDevice: parseDeviceDescriptor(b, returned)
  elif p == spAdapter: parseAdapterDescriptor(b, returned)
  else: parseAccessAlignment(b, returned)

template PropertyReply*(p: static StorageProperty): typedesc =
  ## What a query for `p` parses to.
  typeof(parseProperty(p, default(array[0, byte]), 0))

# ---- DISK_GEOMETRY_EX ----

type
  GeometryEx* = object
    bytesPerSector*: Option[uint32]
    diskSize*: Option[int64]

func parseGeometryEx*(b: openArray[byte]; returned: int): GeometryEx =
  ## DISK_GEOMETRY (Cylinders @0 (8), MediaType @8, TracksPerCylinder @12,
  ## SectorsPerTrack @16, BytesPerSector @20; 24 bytes), then DiskSize @24.
  result = default(GeometryEx)
  let n = validBytes(b, returned)
  result.bytesPerSector = optField(b, n, DiskGeometryExRaw, bytesPerSector)
  if present(n, DiskGeometryExRaw, diskSize):
    # A size with the top bit set is corrupt, not negative (i64At).
    let u = read(b, DiskGeometryExRaw, diskSize)
    result.diskSize = some(if u > uint64(high(int64)): high(int64) else: int64(u))

# ---- PARTITION_INFORMATION_EX, DRIVE_LAYOUT_INFORMATION_EX ----

type
  PartitionSpan* = object
    number*: int
    off*, len*: int64

const
  partitionEntrySize = 144
  layoutHeaderSize = 48

func partitionAt(b: openArray[byte]; o: int): PartitionSpan =
  ## PARTITION_INFORMATION_EX: PartitionStyle @0, StartingOffset @8,
  ## PartitionLength @16, PartitionNumber @24 (the entry is 144 bytes).
  PartitionSpan(off: i64At(b, o + 8), len: i64At(b, o + 16),
                number: int(u32At(b, o + 24)))

func parsePartitionInfo*(b: openArray[byte]; returned: int): Option[PartitionSpan] =
  ## IOCTL_DISK_GET_PARTITION_INFO_EX's single entry; none unless the reply
  ## reaches PartitionNumber.
  if validBytes(b, returned) < 28: none(PartitionSpan)
  else: some(partitionAt(b, 0))

func parseDriveLayout*(b: openArray[byte]; returned: int): seq[PartitionSpan] =
  ## DRIVE_LAYOUT_INFORMATION_EX: PartitionStyle @0, PartitionCount @4, the
  ## style union to @48, then PARTITION_INFORMATION_EX entries. The used
  ## partitions (PartitionNumber 0 is an unused MBR slot or an extended
  ## container) whose whole entry was returned.
  result = @[]
  let n = validBytes(b, returned)
  if n < layoutHeaderSize: return
  for i in 0 ..< int(min(u32At(b, 4), 1024'u32)):
    let o = layoutHeaderSize + partitionEntrySize * i
    if o + partitionEntrySize > n: break
    let p = partitionAt(b, o)
    if p.number != 0: result.add p

const
  mbrLdmType = 0x42'u8
  # GPT partition type GUIDs as the kernel lays them out in memory (Data1..3
  # little endian). LDM metadata 5808C8AA-7E8F-42E0-85D2-E1E90434CFB3, LDM
  # data AF9B60A0-1431-4F62-BC68-3311714A69AD, Storage Spaces
  # E75CAF8F-F680-4CEE-AFA3-B001E56EFC2D.
  gptLdmMetadata = [0xAA'u8, 0xC8, 0x08, 0x58, 0x8F, 0x7E, 0xE0, 0x42,
                    0x85, 0xD2, 0xE1, 0xE9, 0x04, 0x34, 0xCF, 0xB3]
  gptLdmData = [0xA0'u8, 0x60, 0x9B, 0xAF, 0x31, 0x14, 0x62, 0x4F,
                0xBC, 0x68, 0x33, 0x11, 0x71, 0x4A, 0x69, 0xAD]
  gptSpaces = [0x8F'u8, 0xAF, 0x5C, 0xE7, 0x80, 0xF6, 0xEE, 0x4C,
               0xAF, 0xA3, 0xB0, 0x01, 0xE5, 0x6E, 0xFC, 0x2D]

func gptTypeIs(b: openArray[byte]; o: int; g: array[16, byte]): bool =
  for k in 0 ..< 16:
    if b[o + k] != g[k]: return false
  true

func parsePoolKind*(b: openArray[byte]; returned: int): Option[PoolKind] =
  ## Whether the disk is a dynamic (LDM) disk or a Storage Spaces pool member,
  ## from every entry's partition type (PARTITION_INFORMATION_EX: PartitionStyle
  ## @0, then the union at @32: the MBR PartitionType byte, or the GPT
  ## PartitionType GUID). Every declared entry must have been returned whole
  ## and of a known style, or the answer is unread (none): a membership that
  ## could not be seen is never "not a member". Unused slots are read too (an
  ## unused MBR slot has type 0).
  let n = validBytes(b, returned)
  if n < layoutHeaderSize: return none(PoolKind)
  let count = u32At(b, 4)
  if count > 1024'u32: return none(PoolKind)
  var found = pkNone
  for i in 0 ..< int(count):
    let o = layoutHeaderSize + partitionEntrySize * i
    if o + partitionEntrySize > n: return none(PoolKind)
    let style = u32At(b, o)
    if style == 0'u32:  # PartitionStyleMBR
      if b[o + 32] == mbrLdmType and found == pkNone: found = pkLdm
    elif style == 1'u32:  # PartitionStyleGPT
      if gptTypeIs(b, o + 32, gptSpaces): found = pkSpaces
      elif (gptTypeIs(b, o + 32, gptLdmMetadata) or gptTypeIs(b, o + 32, gptLdmData)) and
           found == pkNone: found = pkLdm
    else:
      return none(PoolKind)
  some(found)

# ---- the disk's identity: the head of DRIVE_LAYOUT_INFORMATION_EX ----

type
  DriveLayoutMbrRaw = object       # PartitionStyle, PartitionCount, Mbr.Signature
    partitionStyle, partitionCount, signature: uint32
  DriveLayoutGptRaw = object       # PartitionStyle, PartitionCount, Gpt.DiskId
    partitionStyle, partitionCount: uint32
    diskId: array[16, byte]

sdkLayout(DriveLayoutMbrRaw, partitionStyle, 0, 4)   # PartitionStyle
sdkLayout(DriveLayoutMbrRaw, partitionCount, 4, 4)   # PartitionCount
sdkLayout(DriveLayoutMbrRaw, signature, 8, 4)        # Mbr.Signature
sdkLayout(DriveLayoutGptRaw, diskId, 8, 16)          # Gpt.DiskId

const
  partitionStyleMbr = 0'u32
  partitionStyleGpt = 1'u32
  partitionStyleRaw = 2'u32

func parseDiskIdentity*(b: openArray[byte]; returned: int): Option[DiskIdentity] =
  ## The layout identity of the disk: its MBR signature, its GPT disk GUID, or
  ## the raw arm for a disk with no table. None when the style, or the field
  ## the style names, was not returned, and for a style this does not know:
  ## unread is never read as raw.
  let n = validBytes(b, returned)
  if not present(n, DriveLayoutMbrRaw, partitionStyle): return none(DiskIdentity)
  let style = read(b, DriveLayoutMbrRaw, partitionStyle)
  if style == partitionStyleMbr:
    if present(n, DriveLayoutMbrRaw, signature):
      return some(DiskIdentity(kind: dikMbr, signature: read(b, DriveLayoutMbrRaw, signature)))
  elif style == partitionStyleGpt:
    if present(n, DriveLayoutGptRaw, diskId):
      return some(DiskIdentity(kind: dikGpt, guid: read(b, DriveLayoutGptRaw, diskId)))
  elif style == partitionStyleRaw:
    return some(DiskIdentity(kind: dikRaw))
  none(DiskIdentity)

# ---- GET_DISK_ATTRIBUTES ----

func parseDiskAttributes*(b: openArray[byte]; returned: int): Option[DiskAttrs] =
  ## The read-only and offline flags; none unless the Attributes field was
  ## returned whole, so a short reply is unread and never "neither flag".
  let n = validBytes(b, returned)
  if not present(n, GetDiskAttributes, attributes): return none(DiskAttrs)
  let a = read(b, GetDiskAttributes, attributes)
  some(DiskAttrs(readOnly: (a and DISK_ATTRIBUTE_READ_ONLY) != 0,
                 offline: (a and DISK_ATTRIBUTE_OFFLINE) != 0))

# ---- IS_WRITABLE ----

func writableFrom*(r: Result[void, Cause]): Option[bool] =
  ## IOCTL_DISK_IS_WRITABLE's answer: success is writable, ERROR_WRITE_PROTECT
  ## is a write-protected medium, and any other error is unread, never writable.
  if r.isOk: some(true)
  elif r.error.isWin32(errWriteProtect): some(false)
  else: none(bool)

# ---- VOLUME_DISK_EXTENTS ----

type
  DiskExtent* = tuple[disk: int, off, len: int64]
  VolumeExtents* = object
    count*: int                  ## NumberOfDiskExtents, as the driver reports it
    extents*: seq[DiskExtent]    ## those whose whole entry was returned

func parseDiskExtents*(b: openArray[byte]; returned: int): Option[VolumeExtents] =
  ## VOLUME_DISK_EXTENTS: NumberOfDiskExtents @0, DISK_EXTENT[] @8; each is
  ## DiskNumber @0, StartingOffset @8, ExtentLength @16 (24 bytes). None when
  ## the count itself was not returned.
  let n = validBytes(b, returned)
  if n < 8: return none(VolumeExtents)
  var v = VolumeExtents(count: int(min(u32At(b, 0), uint32(high(int32)))))
  for i in 0 ..< v.count:
    let o = 8 + 24 * i
    if o + 24 > n: break
    v.extents.add (disk: int(u32At(b, o)), off: i64At(b, o + 8), len: i64At(b, o + 16))
  some(v)

func spannedCount*(b: openArray[byte]; reply: Result[int, Cause]): Option[int] =
  ## The extent count of a volume that has more than one, from the reply to the
  ## one-extent ask: a success that returned the count, or ERROR_MORE_DATA, which
  ## fills NumberOfDiskExtents although it reports no byte count. None for a
  ## volume of one extent, for any other failure, and for a reply too short to
  ## hold the count.
  let ex =
    if reply.isOk: parseDiskExtents(b, reply.get)
    elif reply.error.isWin32(errMoreData): parseDiskExtents(b, b.len)
    else: none(VolumeExtents)
  if ex.isSome and ex.get.count > 1: some(ex.get.count) else: none(int)

func spannedWords*(count: int): string =
  ## The one spelling of a volume with more than one extent.
  "the volume has " & $count & " extents, not one"

func notOneExtent*(ex: VolumeExtents): Option[Cause] =
  ## Why a volume's extent reply is not the one extent a pin is made of: none when
  ## it is. A count other than one says so; a count of one whose entry the reply
  ## did not hold (a short reply) says that, not that the volume has several.
  if ex.count != 1:
    some(ownCause(spannedWords(ex.count)))
  elif ex.extents.len != 1:
    some(ownCause("the extent reply names 1 extent and holds " & $ex.extents.len))
  else:
    none(Cause)

# ---- the calls behind them, as injected replies ----
#
# win32inventory asks the kernel; what it does with the answers (the growing
# buffer, the retry bound, the failures that are not failures) is here, over a
# call it is handed, so a reply the machine cannot be made to give is a vector.

type
  BytesCall* = proc (buf: var seq[byte]): Result[int, Cause] {.raises: [], tags: [].}
    ## One ask with the caller's buffer: the byte count, or why not.
  WideCall* = proc (buf: var seq[uint16]): Result[int, Cause] {.raises: [], tags: [].}
    ## The same over UTF-16 units: the count of units written.
  Extents* = seq[DiskExtent]

const maxExtents = 4096

proc readExtents*(call: BytesCall): tuple[extents: Extents, problem: string] =
  ## IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS, two calls: a buffer for one extent
  ## first; ERROR_MORE_DATA still reports NumberOfDiskExtents, then the sized
  ## buffer. No extents and no problem when the volume is not on a disk
  ## (CD-ROM: the ioctl is not supported there, which is not a failure to list).
  const step = "reading extents"
  result = (extents: @[], problem: "")
  var buf = newSeq[byte](8 + 24)
  for attempt in 0 .. 2:
    let q = call(buf)
    if q.isOk:
      let ex = parseDiskExtents(buf, q.get)
      if ex.isNone:
        result.problem = stepFailed(step, truncatedReply())
      elif ex.get.count != ex.get.extents.len:
        # A reply that names more entries than it holds is a driver that did not
        # say what the volume spans: a shorter list would read as fewer disks.
        result.problem = step & ": the reply names " & $ex.get.count & " extents and holds " &
                         $ex.get.extents.len
      else:
        result.extents = ex.get.extents
      return
    let e = q.error
    if not e.isWin32(errMoreData):
      if not e.isWin32(errInvalidFunction):
        result.problem = stepFailed(step, e)
      return
    # The failed call reports no byte count, but fills NumberOfDiskExtents.
    let more = parseDiskExtents(buf, buf.len)
    let n = if more.isSome: more.get.count else: 0
    if n < 1 or n > maxExtents:
      result.problem = step & ": implausible extent count " & $n
      return
    buf = newSeq[byte](8 + 24 * n)
  result.problem = step & ": the extent count kept changing"

type
  DriveLayout* = object
    ## One read of the partition table: who the disk is (none when the head was
    ## not returned or names no known style) and its used partitions.
    identity*: Option[DiskIdentity]
    parts*: seq[PartitionSpan]
    pool*: Option[PoolKind]   ## none when an entry's type was not returned

proc readLayout*(call: BytesCall): Result[DriveLayout, Cause] =
  ## IOCTL_DISK_GET_DRIVE_LAYOUT_EX into a buffer that doubles while the
  ## driver says it is too small, three asks at most.
  var buf = newSeq[byte](48 + 144 * 128)
  for attempt in 0 .. 2:
    let q = call(buf)
    if q.isOk:
      return ok(DriveLayout(identity: parseDiskIdentity(buf, q.get),
                            parts: parseDriveLayout(buf, q.get),
                            pool: parsePoolKind(buf, q.get)))
    let e = q.error
    if not e.isWin32(errInsufficientBuffer) and not e.isWin32(errMoreData):
      return err(e)
    buf = newSeq[byte](buf.len * 2)
  err(ownCause("the layout kept growing"))

proc readDosTarget*(call: WideCall): Result[seq[uint16], Cause] =
  ## QueryDosDeviceW's first string, as the units before its NUL. Empty when
  ## there is no such link; any other failure is carried, and so is a target
  ## that does not fit after the buffer has grown twice.
  var buf = newSeq[uint16](512)
  for attempt in 0 .. 2:
    let q = call(buf)
    if q.isOk:
      var e = 0
      while e < min(q.get, buf.len) and buf[e] != 0: inc e
      return ok(buf[0 ..< e])
    if q.error.isWin32(errFileNotFound): return ok(newSeq[uint16]())
    if not q.error.isWin32(errInsufficientBuffer): return err(q.error)
    buf = newSeq[uint16](buf.len * 4)
  err(ownCause("the target did not fit the buffer"))

# ---- STORAGE_DEVICE_NUMBER ----

const ioctlDeviceNumber* = Ioctl[void, DeviceNumber](IOCTL_STORAGE_GET_DEVICE_NUMBER)

const dwordMax = 0xFFFFFFFF'i64

func dwordBound*(unit: Unit): int =
  ## ReadFile and WriteFile take the length as a DWORD, so one call moves at
  ## most 0xFFFFFFFF bytes: the largest multiple of the unit within that. A file
  ## open reads it; deviceMaxTransfer reaches the same value through roundedDown
  ## when no adapter limit applies, and t_devicecap holds the two equal.
  roundedDown(dwordMax, unit)

func deviceMaxTransfer*(limits: AdapterLimits; pageSize: int; unit: Unit): int =
  ## The largest single ReadFile for a device: the adapter's
  ## min(MaximumTransferLength, MaximumPhysicalPages * page size), then the
  ## DWORD bound every ReadFile has, rounded down to a multiple of the unit.
  ## A term that is 0, 0xFFFFFFFF or absent (the driver did not return it) is
  ## unknown, and unknown means unbounded, exactly as when the whole query
  ## fails: the transfer is then limited only by the DWORD bound, and the
  ## device driver splits what the adapter cannot take.
  var cap = dwordMax
  let mtl = limits.maxTransferLength.get(0)
  let mpp = limits.maxPhysicalPages.get(0)
  if mtl != 0 and int64(mtl) != dwordMax:
    cap = min(cap, int64(mtl))
  if mpp != 0 and int64(mpp) != dwordMax:
    cap = min(cap, int64(mpp) * int64(pageSize))
  roundedDown(cap, unit)
