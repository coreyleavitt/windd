## RFC-0002 s1a gate: the disk pin (layout identity, serial, length) and the
## disk attributes, decoded from hand-built reply images. The images follow
## DRIVE_LAYOUT_INFORMATION_EX (PartitionStyle @0, PartitionCount @4, the
## style union @8..48) and GET_DISK_ATTRIBUTES (Version @0, Reserved1 @4,
## Attributes @8; 16 bytes) byte for byte, written out, not derived.

import std/[options, strutils, unittest]
import vendor/results
import windd/[devdesc, errors, inventory, wincodes]

proc put32(b: var seq[byte]; off: int; v: uint32) =
  for i in 0 ..< 4: b[off + i] = byte((v shr (8 * i)) and 0xFF)

proc put64(b: var seq[byte]; off: int; v: uint64) =
  put32(b, off, uint32(v and 0xFFFFFFFF'u64))
  put32(b, off + 4, uint32(v shr 32))

const guidBytes = [0x33'u8, 0x22, 0x11, 0x00, 0x55, 0x44, 0x77, 0x66,
                   0x88, 0x99, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]

proc mbrImage(sig: uint32; entries = 0): seq[byte] =
  result = newSeq[byte](48 + 144 * entries)
  put32(result, 0, 0)            # PartitionStyleMBR
  put32(result, 4, uint32(entries))
  put32(result, 8, sig)          # Mbr.Signature
  put32(result, 12, 0xDEADBEEF'u32)   # Mbr.CheckSum, not the identity

proc gptImage(): seq[byte] =
  result = newSeq[byte](48)
  put32(result, 0, 1)            # PartitionStyleGPT
  for i in 0 ..< 16: result[8 + i] = guidBytes[i]   # Gpt.DiskId
  put64(result, 24, 34)          # StartingUsableOffset

proc rawImage(): seq[byte] =
  result = newSeq[byte](48)
  put32(result, 0, 2)            # PartitionStyleRAW

proc attrImage(attrs: uint64; size = 16): seq[byte] =
  result = newSeq[byte](size)
  if size >= 4: put32(result, 0, 16)   # Version
  if size >= 16: put64(result, 8, attrs)

suite "parseDiskIdentity":
  test "an MBR layout is its signature":
    let id = parseDiskIdentity(mbrImage(0xCAFEBABE'u32), 48)
    check id.isSome
    check id.get == DiskIdentity(kind: dikMbr, signature: 0xCAFEBABE'u32)
  test "a GPT layout is its disk GUID":
    let id = parseDiskIdentity(gptImage(), 48)
    check id.isSome
    check id.get.kind == dikGpt
    check id.get.guid == guidBytes
  test "a blank disk is its own arm, not an error":
    let id = parseDiskIdentity(rawImage(), 48)
    check id.isSome
    check id.get.kind == dikRaw
  test "an MBR disk with signature 0 is still the MBR arm":
    check parseDiskIdentity(mbrImage(0), 48).get.kind == dikMbr
  test "the byte count bounds the read, not the buffer":
    check parseDiskIdentity(gptImage(), 23).isNone     # GUID not whole
    check parseDiskIdentity(gptImage(), 24).isSome
    check parseDiskIdentity(mbrImage(7), 11).isNone    # signature not whole
    check parseDiskIdentity(mbrImage(7), 12).isSome
    check parseDiskIdentity(rawImage(), 3).isNone      # style not whole
    check parseDiskIdentity(rawImage(), 4).isSome
    check parseDiskIdentity(rawImage(), 0).isNone
    check parseDiskIdentity(rawImage(), -1).isNone
  test "an unknown partition style is unread, never raw":
    var b = rawImage()
    put32(b, 0, 3)
    check parseDiskIdentity(b, 48).isNone
  test "entries after the header do not change the identity":
    check parseDiskIdentity(mbrImage(0x11223344'u32, 4), 48 + 144 * 4).get ==
      DiskIdentity(kind: dikMbr, signature: 0x11223344'u32)

suite "VolumePin":
  test "equality compares the disk, the offset and the length, each on its own (AC5)":
    let p = VolumePin(disk: 3, off: 1024, len: 4096)
    check p == VolumePin(disk: 3, off: 1024, len: 4096)
    check p != VolumePin(disk: 4, off: 1024, len: 4096)
    check p != VolumePin(disk: 3, off: 2048, len: 4096)
    check p != VolumePin(disk: 3, off: 1024, len: 8192)

suite "DiskPin":
  let mbr = DiskIdentity(kind: dikMbr, signature: 5)
  let gpt = DiskIdentity(kind: dikGpt, guid: guidBytes)
  let raw = DiskIdentity(kind: dikRaw)
  test "equality compares identity, serial and length":
    let p = DiskPin(identity: mbr, serial: "SN1", size: 1000)
    check p == DiskPin(identity: mbr, serial: "SN1", size: 1000)
    check p != DiskPin(identity: DiskIdentity(kind: dikMbr, signature: 6), serial: "SN1", size: 1000)
    check p != DiskPin(identity: mbr, serial: "SN2", size: 1000)
    check p != DiskPin(identity: mbr, serial: "SN1", size: 1001)
  test "identities of different kinds never match":
    check mbr != gpt
    check gpt != raw
    check raw != mbr
    check raw == DiskIdentity(kind: dikRaw)
    var other = guidBytes
    other[15] = 0
    check gpt != DiskIdentity(kind: dikGpt, guid: other)
  test "the compact rendering names the arm":
    check $mbr == "mbr:00000005"
    check $gpt == "gpt:{00112233-4455-6677-8899-aabbccddeeff}"
    check $raw == "raw"
    check $DiskPin(identity: mbr, serial: "SN1", size: 1000) == "mbr:00000005/SN1/1000"

suite "writableFrom":
  test "success is writable, error 19 is protected, any other error is unread":
    check writableFrom(Result[void, Cause].ok()) == some(true)
    check writableFrom(Result[void, Cause].err(win32Cause(errWriteProtect))) == some(false)
    check writableFrom(Result[void, Cause].err(win32Cause(Win32Code(5)))) == none(bool)

suite "isWeak":
  test "a blank disk with no serial holds nothing that tells it from a same-sized one":
    check DiskPin(identity: DiskIdentity(kind: dikRaw), serial: "", size: 100).isWeak
  test "a serial, or a layout identity, makes the pin strong":
    check not DiskPin(identity: DiskIdentity(kind: dikRaw), serial: "SN", size: 100).isWeak
    check not DiskPin(identity: DiskIdentity(kind: dikMbr, signature: 5), serial: "", size: 100).isWeak
    check not DiskPin(identity: DiskIdentity(kind: dikGpt, guid: guidBytes), serial: "", size: 100).isWeak

suite "spannedCount":
  proc reply(count: uint32): seq[byte] =
    result = newSeq[byte](32)
    put32(result, 0, count)
  test "a success naming several extents, or ERROR_MORE_DATA, is spanned":
    check spannedCount(reply(2), Result[int, Cause].ok(32)) == some(2)
    check spannedCount(reply(3), Result[int, Cause].err(win32Cause(errMoreData))) == some(3)
  test "one extent, any other failure, and a reply too short for the count are not":
    check spannedCount(reply(1), Result[int, Cause].ok(32)).isNone
    check spannedCount(reply(2), Result[int, Cause].err(win32Cause(Win32Code(5)))).isNone
    check spannedCount(reply(2), Result[int, Cause].ok(4)).isNone

suite "parseDiskAttributes":
  test "neither flag":
    check parseDiskAttributes(attrImage(0), 16).get == DiskAttrs(readOnly: false, offline: false)
  test "offline is bit 0, read-only is bit 1":
    check parseDiskAttributes(attrImage(1), 16).get == DiskAttrs(readOnly: false, offline: true)
    check parseDiskAttributes(attrImage(2), 16).get == DiskAttrs(readOnly: true, offline: false)
    check parseDiskAttributes(attrImage(3), 16).get == DiskAttrs(readOnly: true, offline: true)
  test "other attribute bits are not these flags":
    check parseDiskAttributes(attrImage(0xFFFFFFFFFFFFFFFC'u64), 16).get ==
      DiskAttrs(readOnly: false, offline: false)
  test "a short reply is unread, not false":
    check parseDiskAttributes(attrImage(3), 15).isNone
    check parseDiskAttributes(attrImage(3, 8), 8).isNone
    check parseDiskAttributes(attrImage(3), 0).isNone

suite "readLayout carries the identity with the partitions":
  proc canned(img: seq[byte]): BytesCall =
    result = proc (buf: var seq[byte]): Result[int, Cause] {.raises: [], tags: [].} =
      for i in 0 ..< min(buf.len, img.len): buf[i] = img[i]
      ok(img.len)
  test "one read yields both":
    let r = readLayout(canned(mbrImage(0xAB, 0)))
    check r.isOk
    check r.get.identity.get == DiskIdentity(kind: dikMbr, signature: 0xAB)
    check r.get.parts.len == 0
    check r.get.pool == some(pkNone)
  test "the same read carries the pool membership":
    var b = mbrImage(0xAB, 1)
    b[48 + 24] = 1                  # PartitionNumber
    b[48 + 32] = 0x42               # MBR type: LDM
    let r = readLayout(canned(b))
    check r.get.pool == some(pkLdm)
  test "a layout with no readable identity is still a layout":
    var b = rawImage()
    put32(b, 0, 9)
    let r = readLayout(canned(b))
    check r.isOk
    check r.get.identity.isNone
