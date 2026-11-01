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
import inventory

{.push raises: [], tags: [].}

# ---- device types (FILE_DEVICE_*) ----

type
  DeviceTypeClass* = enum
    dtPipe, dtNull, dtCdrom, dtStorage, dtChar

const
  fileDeviceCdRom = 0x02'u32
  fileDeviceCdRomFileSystem = 0x03'u32
  fileDeviceDvd = 0x33'u32
  fileDeviceNull = 0x15'u32
  fileDeviceNamedPipe = 0x11'u32
  # Disk, volume, partition, CD or DVD, or a filesystem (the research rule's
  # set: docs/research/0001-endpoint-classification.md), besides the CD types.
  storageTypes = [0x07'u32, 0x24, 0x1F, 0x2D, 0x08, 0x09, 0x14]

func deviceTypeClass*(deviceType: uint32): DeviceTypeClass =
  ## The one table: FileFsDeviceInformation's DeviceType, classified.
  ## Anything outside the pipe, null, CD-ROM and storage sets is a character
  ## device.
  if deviceType == fileDeviceNamedPipe: dtPipe
  elif deviceType == fileDeviceNull: dtNull
  elif deviceType in [fileDeviceCdRom, fileDeviceCdRomFileSystem, fileDeviceDvd]: dtCdrom
  elif deviceType in storageTypes: dtStorage
  else: dtChar

func isCdromType*(deviceType: uint32): bool =
  deviceTypeClass(deviceType) == dtCdrom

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

func isUnit*(n: uint32): bool = n >= 512 and n <= 65536 and (n and (n - 1)) == 0

func validBytes(b: openArray[byte]; returned: int): int =
  max(0, min(b.len, returned))

func declaredBytes(b: openArray[byte]; returned: int): int =
  ## The bytes of a STORAGE_DESCRIPTOR_HEADER-led reply that are the
  ## descriptor: the returned count, further bounded by the header's Size
  ## (@4). A reply too short to hold the header has none.
  let n = validBytes(b, returned)
  if n < 8: return 0
  min(n, int(min(u32At(b, 4), uint32(high(int32)))))

func u32Within(b: openArray[byte]; limit, off: int): Option[uint32] =
  if off + 4 <= limit: some(u32At(b, off)) else: none(uint32)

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
  if limit < 32: return none(DeviceDescriptor)
  var d = DeviceDescriptor(removable: b[10] != 0)
  d.vendor = asciiAt(b, limit, int(min(u32At(b, 12), uint32(high(int32)))))
  d.product = asciiAt(b, limit, int(min(u32At(b, 16), uint32(high(int32)))))
  d.serial = asciiAt(b, limit, int(min(u32At(b, 24), uint32(high(int32)))))
  let bus = u32At(b, 28)
  d.bus = if bus <= uint32(high(BusType)): BusType(bus) else: btUnknown
  some(d)

# ---- STORAGE_ACCESS_ALIGNMENT_DESCRIPTOR ----

type
  AccessAlignment* = object
    logicalSector*, physicalSector*: Option[uint32]   ## not yet checked with isUnit

func parseAccessAlignment*(b: openArray[byte]; returned: int): AccessAlignment =
  ## Version @0, Size @4, BytesPerCacheLine @8, BytesOffsetForCacheAlignment
  ## @12, BytesPerLogicalSector @16, BytesPerPhysicalSector @20,
  ## BytesOffsetForSectorAlignment @24.
  let limit = declaredBytes(b, returned)
  AccessAlignment(logicalSector: u32Within(b, limit, 16),
                  physicalSector: u32Within(b, limit, 20))

# ---- STORAGE_ADAPTER_DESCRIPTOR ----

type
  AdapterLimits* = object
    maxTransferLength*, maxPhysicalPages*: Option[uint32]   ## raw; 0 and 0xFFFFFFFF are the driver's "unbounded"

func parseAdapterDescriptor*(b: openArray[byte]; returned: int): AdapterLimits =
  ## Version @0, Size @4, MaximumTransferLength @8, MaximumPhysicalPages @12,
  ## AlignmentMask @16, AdapterUsesPio @20, ...
  let limit = declaredBytes(b, returned)
  AdapterLimits(maxTransferLength: u32Within(b, limit, 8),
                maxPhysicalPages: u32Within(b, limit, 12))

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
  if n >= 24: result.bytesPerSector = some(u32At(b, 20))
  if n >= 32: result.diskSize = some(i64At(b, 24))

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

# ---- STORAGE_DEVICE_NUMBER ----

type
  DeviceNumber* = object
    deviceType*, deviceNumber*, partitionNumber*: uint32

func parseDeviceNumber*(b: openArray[byte]; returned: int): Option[DeviceNumber] =
  ## DeviceType @0, DeviceNumber @4, PartitionNumber @8.
  if validBytes(b, returned) < 12: none(DeviceNumber)
  else: some(DeviceNumber(deviceType: u32At(b, 0), deviceNumber: u32At(b, 4),
                          partitionNumber: u32At(b, 8)))

func deviceMaxTransfer*(limits: AdapterLimits; pageSize, unit: int): int =
  ## The largest single ReadFile for a device: the adapter's
  ## min(MaximumTransferLength, MaximumPhysicalPages * page size), then the
  ## DWORD bound every ReadFile has, rounded down to a multiple of the unit.
  ## A term that is 0, 0xFFFFFFFF or absent (the driver did not return it) is
  ## unknown, and unknown means unbounded, exactly as when the whole query
  ## fails: the transfer is then limited only by the DWORD bound, and the
  ## device driver splits what the adapter cannot take.
  const dwordBound = 0xFFFFFFFF'u32
  var cap = int64(dwordBound)
  let mtl = limits.maxTransferLength.get(0)
  let mpp = limits.maxPhysicalPages.get(0)
  if mtl != 0 and mtl != dwordBound:
    cap = min(cap, int64(mtl))
  if mpp != 0 and mpp != dwordBound:
    cap = min(cap, int64(mpp) * int64(pageSize))
  int(cap div int64(unit) * int64(unit))
