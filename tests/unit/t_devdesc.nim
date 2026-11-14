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

suite "pool membership from the partition types":
  # PARTITION_INFORMATION_EX: PartitionStyle @0 (0 MBR, 1 GPT), the union at
  # @32: MBR PartitionType (a byte), GPT PartitionType (a GUID, in memory
  # order: Data1..3 little endian, then 8 bytes). Written out, not derived.
  const
    ldmMetadata = [0xAA'u8, 0xC8, 0x08, 0x58, 0x8F, 0x7E, 0xE0, 0x42,
                   0x85, 0xD2, 0xE1, 0xE9, 0x04, 0x34, 0xCF, 0xB3]
    ldmData = [0xA0'u8, 0x60, 0x9B, 0xAF, 0x31, 0x14, 0x62, 0x4F,
               0xBC, 0x68, 0x33, 0x11, 0x71, 0x4A, 0x69, 0xAD]
    spaces = [0x8F'u8, 0xAF, 0x5C, 0xE7, 0x80, 0xF6, 0xEE, 0x4C,
              0xAF, 0xA3, 0xB0, 0x01, 0xE5, 0x6E, 0xFC, 0x2D]
    basicData = [0xA2'u8, 0xA0, 0xD0, 0xEB, 0xE5, 0xB9, 0x33, 0x44,
                 0x87, 0xC0, 0x68, 0xB6, 0xB7, 0x26, 0x99, 0xC7]

  proc image(entries: int): seq[byte] =
    result = newSeq[byte](48 + 144 * entries)
    put32(result, 4, uint32(entries))

  proc mbrEntry(b: var seq[byte]; i: int; typ: byte; number: uint32 = 1) =
    let o = 48 + 144 * i
    put32(b, o, 0)
    put32(b, o + 24, number)
    b[o + 32] = typ

  proc gptEntry(b: var seq[byte]; i: int; typ: openArray[byte]; number: uint32 = 1) =
    let o = 48 + 144 * i
    put32(b, o, 1)
    put32(b, o + 24, number)
    for k in 0 ..< 16: b[o + 32 + k] = typ[k]

  test "an MBR NTFS disk and a GPT basic data disk are not members":
    var m = image(2)
    mbrEntry(m, 0, 0x07)
    mbrEntry(m, 1, 0x0B, 2)
    check parsePoolKind(m, m.len) == some(pkNone)
    var g = image(1)
    gptEntry(g, 0, basicData)
    check parsePoolKind(g, g.len) == some(pkNone)
  test "a blank disk with no entries is not a member":
    let b = image(0)
    check parsePoolKind(b, b.len) == some(pkNone)
  test "MBR type 0x42 is a dynamic (LDM) disk, wherever the entry sits":
    var m = image(3)
    mbrEntry(m, 0, 0x07)
    mbrEntry(m, 1, 0x00, 0)          # an unused slot
    mbrEntry(m, 2, 0x42, 2)
    check parsePoolKind(m, m.len) == some(pkLdm)
  test "the LDM metadata and data GUIDs are a dynamic disk":
    var a = image(1)
    gptEntry(a, 0, ldmMetadata)
    check parsePoolKind(a, a.len) == some(pkLdm)
    var d = image(2)
    gptEntry(d, 0, basicData)
    gptEntry(d, 1, ldmData, 2)
    check parsePoolKind(d, d.len) == some(pkLdm)
  test "the Storage Spaces GUID is a pool member":
    var b = image(2)
    gptEntry(b, 0, spaces)
    gptEntry(b, 1, spaces, 2)
    check parsePoolKind(b, b.len) == some(pkSpaces)
  test "GUID bytes under an MBR style entry are not read as a GUID":
    var b = image(1)
    mbrEntry(b, 0, 0x07)
    for k in 0 ..< 16: b[48 + 32 + k] = spaces[k]    # beyond the one MBR byte
    check parsePoolKind(b, b.len) == some(pkNone)
  test "an entry the reply did not fully return leaves the answer unread":
    var b = image(2)
    gptEntry(b, 0, basicData)
    check parsePoolKind(b, b.len - 1).isNone
    check parsePoolKind(b, 47).isNone
    check parsePoolKind(b, 0).isNone
  test "an unknown partition style is unread, never not-a-member":
    var b = image(1)
    put32(b, 48, 7)
    check parsePoolKind(b, b.len).isNone
  test "a count beyond the buffer is unread, and does not read past it":
    var b = image(1)
    put32(b, 4, 100_000)
    check parsePoolKind(b, b.len).isNone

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

  test "one extent is one; several are named; a count of one with its entry cut short says the reply was short":
    var b = fixture()
    put32(b, 0, 1)
    check notOneExtent(parseDiskExtents(b, 8 + 24).get).isNone
    let several = notOneExtent(parseDiskExtents(fixture(), 8 + 48).get)
    check several.isSome and several.get.text == "the volume has 2 extents, not one"
    let cut = notOneExtent(parseDiskExtents(b, 8 + 23).get)
    check cut.isSome and cut.get.text == "the extent reply names 1 extent and holds 0"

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


suite "STORAGE_DEVICE_NUMBER: a whole disk and a volume (RFC-0002 s9c)":
  const fileDeviceCdRom = 0x02'u32
  test "a disk type with partition number 0 is the whole disk":
    let dn = DeviceNumber(deviceType: fileDeviceDisk, deviceNumber: 3, partitionNumber: 0)
    check isWholeDisk(dn)
    check not isVolumeNumber(dn)
  test "a disk type with a partition number is a volume on that disk, not the disk":
    for part in [1'u32, 2, 0xFFFFFFFF'u32]:
      let dn = DeviceNumber(deviceType: fileDeviceDisk, deviceNumber: 3, partitionNumber: part)
      check not isWholeDisk(dn)
      check isVolumeNumber(dn)
  test "a device that is not a disk type is neither":
    let dn = DeviceNumber(deviceType: fileDeviceCdRom, deviceNumber: 0, partitionNumber: 0)
    check not isWholeDisk(dn)
    check not isVolumeNumber(dn)
