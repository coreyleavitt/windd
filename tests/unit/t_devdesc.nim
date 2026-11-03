## The kernel descriptor decoders, on fixture buffers laid out as the SDK
## structures are (winioctl.h, ntddstor.h). Each has a truncated reply: a
## field the driver did not return is absent, never 0.

import std/[options, unittest]
import windd/[devdesc, inventory, units, win32types]

proc put32(b: var seq[byte]; off: int; v: uint32) =
  for i in 0 ..< 4: b[off + i] = byte((v shr (8 * i)) and 0xFF)

proc put64(b: var seq[byte]; off: int; v: int64) =
  put32(b, off, uint32(uint64(v) and 0xFFFFFFFF'u64))
  put32(b, off + 4, uint32(uint64(v) shr 32))

proc putStr(b: var seq[byte]; off: int; s: string) =
  for i, c in s: b[off + i] = byte(c)

proc header(size: int; descSize: uint32): seq[byte] =
  ## A STORAGE_DESCRIPTOR_HEADER: Version @0 (= the struct size), Size @4.
  result = newSeq[byte](size)
  put32(result, 0, descSize)
  put32(result, 4, descSize)

suite "STORAGE_DEVICE_DESCRIPTOR":
  # Header 36 bytes, then the strings: vendor @40, product @48, serial @64.
  proc fixture(): seq[byte] =
    var b = header(96, 96)
    b[10] = 1                        # RemovableMedia
    put32(b, 12, 40)                 # VendorIdOffset
    put32(b, 16, 48)                 # ProductIdOffset
    put32(b, 24, 64)                 # SerialNumberOffset
    put32(b, 28, 7)                  # BusType = BusTypeUsb
    putStr(b, 40, "ACME  ")
    putStr(b, 48, "Widget Drive")
    putStr(b, 64, "SN123")
    b
  test "decodes the flags, the strings and the bus":
    let b = fixture()
    let d = parseDeviceDescriptor(b, b.len).get
    check d.removable
    check d.vendor == "ACME"
    check d.product == "Widget Drive"
    check d.serial == "SN123"
    check d.bus == btUsb
  test "an offset of 0 is an absent string; an unknown bus is btUnknown":
    var b = fixture()
    put32(b, 24, 0)
    put32(b, 28, 99)
    let d = parseDeviceDescriptor(b, b.len).get
    check d.serial == ""
    check d.bus == btUnknown
  test "a reply that stops before BusType is absent":
    let b = fixture()
    check parseDeviceDescriptor(b, 28).isNone
    check parseDeviceDescriptor(b, 0).isNone
    check parseDeviceDescriptor(b, 31).isNone
    check parseDeviceDescriptor(b, 32).isSome
  test "strings past the returned bytes are absent":
    let b = fixture()
    let d = parseDeviceDescriptor(b, 52).get      # the product string is cut
    check d.vendor == "ACME"
    check d.serial == ""
  test "the descriptor's own Size bounds the strings":
    var b = fixture()
    put32(b, 4, 50)
    let d = parseDeviceDescriptor(b, b.len).get
    check d.vendor == "ACME"
    check d.serial == ""

suite "STORAGE_ACCESS_ALIGNMENT_DESCRIPTOR":
  # Version, Size, BytesPerCacheLine @8, BytesOffsetForCacheAlignment @12,
  # BytesPerLogicalSector @16, BytesPerPhysicalSector @20,
  # BytesOffsetForSectorAlignment @24: 28 bytes.
  proc fixture(): seq[byte] =
    var b = header(28, 28)
    put32(b, 16, 512)
    put32(b, 20, 4096)
    b
  test "decodes both sector sizes":
    let b = fixture()
    let a = parseAccessAlignment(b, b.len)
    check a.logicalSector == some(512'u32)
    check a.physicalSector == some(4096'u32)
  test "truncated replies lose the fields they do not reach":
    let b = fixture()
    let cut = parseAccessAlignment(b, 20)
    check cut.logicalSector == some(512'u32)
    check cut.physicalSector.isNone
    let empty = parseAccessAlignment(b, 16)
    check empty.logicalSector.isNone
    check empty.physicalSector.isNone
    check parseAccessAlignment(b, 0).logicalSector.isNone
  test "the Size field bounds the fields":
    var b = fixture()
    put32(b, 4, 16)
    let a = parseAccessAlignment(b, b.len)
    check a.logicalSector.isNone
    check a.physicalSector.isNone

suite "STORAGE_ADAPTER_DESCRIPTOR":
  # Version, Size, MaximumTransferLength @8, MaximumPhysicalPages @12,
  # AlignmentMask @16, then the flag bytes: 32 bytes on x64.
  proc fixture(): seq[byte] =
    var b = header(32, 32)
    put32(b, 8, 262144)
    put32(b, 12, 33)
    b
  test "decodes the limits":
    let b = fixture()
    let l = parseAdapterDescriptor(b, b.len)
    check l.maxTransferLength == some(262144'u32)
    check l.maxPhysicalPages == some(33'u32)
  test "a short reply leaves the limit absent, not 0":
    let b = fixture()
    let half = parseAdapterDescriptor(b, 12)
    check half.maxTransferLength == some(262144'u32)
    check half.maxPhysicalPages.isNone
    let empty = parseAdapterDescriptor(b, 8)
    check empty.maxTransferLength.isNone
    check empty.maxPhysicalPages.isNone
  test "a truncated reply caps the transfer as a failed query does":
    let b = fixture()
    check deviceMaxTransfer(parseAdapterDescriptor(b, 8), 4096, Unit(512)) ==
          deviceMaxTransfer(AdapterLimits(), 4096, Unit(512))
  test "a driver that reports 0 stays 0, which deviceMaxTransfer reads as unbounded":
    var b = fixture()
    put32(b, 8, 0)
    check parseAdapterDescriptor(b, b.len).maxTransferLength == some(0'u32)

suite "DISK_GEOMETRY_EX":
  # DISK_GEOMETRY (Cylinders @0, MediaType @8, TracksPerCylinder @12,
  # SectorsPerTrack @16, BytesPerSector @20), DiskSize @24, then Data.
  proc fixture(): seq[byte] =
    var b = newSeq[byte](64)
    put32(b, 20, 512)
    put64(b, 24, 0x1_0000_0000'i64 * 3 + 7)
    b
  test "decodes the sector size and the 64-bit disk size":
    let b = fixture()
    let g = parseGeometryEx(b, b.len)
    check g.bytesPerSector == some(512'u32)
    check g.diskSize == some(0x1_0000_0000'i64 * 3 + 7)
  test "truncated replies lose what they do not reach":
    let b = fixture()
    check parseGeometryEx(b, 31).diskSize.isNone
    check parseGeometryEx(b, 31).bytesPerSector == some(512'u32)
    check parseGeometryEx(b, 23).bytesPerSector.isNone
    check parseGeometryEx(b, 0).diskSize.isNone

suite "PARTITION_INFORMATION_EX and DRIVE_LAYOUT_INFORMATION_EX":
  # Entry: PartitionStyle @0, StartingOffset @8, PartitionLength @16,
  # PartitionNumber @24, ... 144 bytes. Layout: PartitionStyle @0,
  # PartitionCount @4, the style union to @48, then the entries.
  proc entry(b: var seq[byte]; o: int; off, len: int64; number: uint32) =
    put64(b, o + 8, off)
    put64(b, o + 16, len)
    put32(b, o + 24, number)

  proc layout(): seq[byte] =
    var b = newSeq[byte](48 + 144 * 3)
    put32(b, 4, 3)
    entry(b, 48, 1048576, 100_000_000, 1)
    entry(b, 48 + 144, 0, 0, 0)               # an unused slot
    entry(b, 48 + 288, 101_048_576, 5_000_000_000'i64, 2)
    b
  test "a single entry":
    var b = newSeq[byte](144)
    entry(b, 0, 0, 1_000_000, 0)
    let p = parsePartitionInfo(b, b.len).get
    check p.off == 0
    check p.len == 1_000_000
  test "a single entry cut before PartitionNumber is absent":
    var b = newSeq[byte](144)
    check parsePartitionInfo(b, 27).isNone
    check parsePartitionInfo(b, 28).isSome
  test "the layout yields the used partitions":
    let b = layout()
    let ps = parseDriveLayout(b, b.len)
    check ps.len == 2
    check ps[0].number == 1 and ps[0].off == 1048576 and ps[0].len == 100_000_000
    check ps[1].number == 2 and ps[1].len == 5_000_000_000'i64
  test "entries cut by the returned count are dropped, not half-read":
    let b = layout()
    check parseDriveLayout(b, 48 + 144 * 3 - 1).len == 1
    check parseDriveLayout(b, 48 + 143).len == 0
    check parseDriveLayout(b, 47).len == 0
    check parseDriveLayout(b, 0).len == 0
  test "a count beyond the buffer does not read past it":
    var b = layout()
    put32(b, 4, 100_000)
    check parseDriveLayout(b, b.len).len == 2

suite "VOLUME_DISK_EXTENTS":
  # NumberOfDiskExtents @0, DISK_EXTENT[] @8: DiskNumber @0, StartingOffset
  # @8, ExtentLength @16 (24 bytes).
  proc fixture(): seq[byte] =
    var b = newSeq[byte](8 + 48)
    put32(b, 0, 2)
    put32(b, 8, 3)
    put64(b, 16, 1048576)
    put64(b, 24, 500_000)
    put32(b, 32, 4)
    put64(b, 40, 0)
    put64(b, 48, 750_000)
    b
  test "decodes every extent":
    let b = fixture()
    let v = parseDiskExtents(b, b.len).get
    check v.count == 2
    check v.extents.len == 2
    check v.extents[0] == (disk: 3, off: 1048576'i64, len: 500_000'i64)
    check v.extents[1] == (disk: 4, off: 0'i64, len: 750_000'i64)
  test "a cut extent is dropped; the count stays as the driver reported it":
    let b = fixture()
    let v = parseDiskExtents(b, 8 + 24 + 23).get
    check v.count == 2
    check v.extents.len == 1
  test "a reply without the count is absent":
    let b = fixture()
    check parseDiskExtents(b, 7).isNone
    check parseDiskExtents(b, 8).get.extents.len == 0
  test "an implausible count does not read past the buffer":
    var b = fixture()
    put32(b, 0, 0xFFFFFFFF'u32)
    check parseDiskExtents(b, b.len).get.extents.len == 2

suite "returned beyond the buffer":
  test "a byte count larger than the buffer is clamped, never read past":
    var b = newSeq[byte](12)
    put32(b, 4, 3)
    check parseGeometryEx(b, 1000).diskSize.isNone
    check parseDriveLayout(b, 1000).len == 0
    check parseDiskExtents(b, 1000).get.extents.len == 0

suite "one byte short of each field":
  # The end of each field the decoders read, from the SDK structures: a reply
  # that stops one byte before it has not returned the field.
  test "STORAGE_DEVICE_DESCRIPTOR: nothing decodes until BusType (ends @32) is returned":
    var b = header(96, 96)
    put32(b, 12, 40)
    put32(b, 28, 7)
    for fieldEnd in [11, 16, 20, 28]:            # RemovableMedia, the offsets, then BusType
      check parseDeviceDescriptor(b, fieldEnd - 1).isNone
    check parseDeviceDescriptor(b, 31).isNone
    check parseDeviceDescriptor(b, 32).get.bus == btUsb
  test "STORAGE_ACCESS_ALIGNMENT_DESCRIPTOR: BytesPerLogicalSector ends @20, BytesPerPhysicalSector @24":
    var b = header(28, 28)
    put32(b, 16, 512)
    put32(b, 20, 4096)
    check parseAccessAlignment(b, 19).logicalSector.isNone
    check parseAccessAlignment(b, 20).logicalSector == some(512'u32)
    check parseAccessAlignment(b, 23).physicalSector.isNone
    check parseAccessAlignment(b, 24).physicalSector == some(4096'u32)
  test "STORAGE_ADAPTER_DESCRIPTOR: MaximumTransferLength ends @12, MaximumPhysicalPages @16":
    var b = header(32, 32)
    put32(b, 8, 262144)
    put32(b, 12, 33)
    check parseAdapterDescriptor(b, 11).maxTransferLength.isNone
    check parseAdapterDescriptor(b, 12).maxTransferLength == some(262144'u32)
    check parseAdapterDescriptor(b, 15).maxPhysicalPages.isNone
    check parseAdapterDescriptor(b, 16).maxPhysicalPages == some(33'u32)
  test "DISK_GEOMETRY_EX: BytesPerSector ends @24, DiskSize @32":
    var b = newSeq[byte](64)
    put32(b, 20, 512)
    put64(b, 24, 1_000_000)
    check parseGeometryEx(b, 23).bytesPerSector.isNone
    check parseGeometryEx(b, 24).bytesPerSector == some(512'u32)
    check parseGeometryEx(b, 31).diskSize.isNone
    check parseGeometryEx(b, 32).diskSize == some(1_000_000'i64)

suite "a device-reported Size never widens the limit":
  test "a Size past the buffer is bounded by the bytes returned":
    var b = header(40, 0xFFFFFFFF'u32)
    put32(b, 8, 262144)
    put32(b, 12, 33)
    let l = parseAdapterDescriptor(b, 12)
    check l.maxTransferLength == some(262144'u32)
    check l.maxPhysicalPages.isNone
  test "a Size past the buffer, a returned count past the buffer":
    var b = header(40, 0xFFFFFFFF'u32)
    put32(b, 28, 7)
    check parseDeviceDescriptor(b, 100000).get.bus == btUsb
    check parseDeviceDescriptor(b, 31).isNone

suite "a storage property is decoded by its own decoder":
  test "the numbers are the SDK's STORAGE_PROPERTY_ID":
    check uint32(spDevice) == 0'u32           # StorageDeviceProperty
    check uint32(spAdapter) == 1'u32          # StorageAdapterProperty
    check uint32(spAccessAlignment) == 6'u32  # StorageAccessAlignmentProperty
  test "each property's reply is read as that property's descriptor":
    var b = header(96, 96)
    put32(b, 8, 262144)                       # MaximumTransferLength
    put32(b, 16, 512)                         # BytesPerLogicalSector
    put32(b, 20, 4096)                        # BytesPerPhysicalSector
    put32(b, 28, 7)                           # BusType
    check parseProperty(spAdapter, b, b.len).maxTransferLength == some(262144'u32)
    check parseProperty(spAccessAlignment, b, b.len).physicalSector == some(4096'u32)
    check parseProperty(spDevice, b, b.len).get.bus == btUsb
    check parseProperty(spAdapter, b, 8).maxTransferLength.isNone   # a short reply is absent

