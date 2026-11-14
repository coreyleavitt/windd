## s14 gate: the disk inventory renderer is pure, its layout is stable, and
## every spelling it prints is accepted by the spelling layer as the disk or
## volume it names (pasteability is the contract).

import std/[options, sequtils, strutils, unittest]
from std/unicode import runeLen, validateUtf8
import vendor/results
import windd/[devdesc, errors, guard, holderwords, inventory, openinfo, printable, refusal, spelling, sysfacts, units, wincodes]

const
  guidA = "{11111111-2222-3333-4444-555555555555}"
  guidB = "{aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee}"
  guidC = "{01234567-89ab-cdef-0123-456789abcdef}"

proc vol(guid: string; mounts: seq[string];
         extents: seq[tuple[disk: int, off, len: int64]]): VolumeInfo =
  VolumeInfo(guidPath: "\\\\?\\Volume" & guid & "\\", mountPoints: printables(mounts), extents: extents)

proc disk(n: int; size: int64; bus = btSata; removable = false; vendor = "ACME";
          product = "Disk"; serial = "SN1"; vols: seq[VolumeInfo] = @[]): DiskInfo =
  DiskInfo(number: n, vendor: printable(vendor), product: printable(product), serial: printable(serial), size: size,
           bus: bus, removable: removable, logicalSector: some(Unit(512)), physicalSector: some(Unit(4096)),
           maxTransfer: some(boundedBytes(1048576)), volumes: vols)

proc rend(disks: seq[DiskInfo]; width: int; unmapped: seq[VolumeInfo] = @[];
          unreadable: seq[Unreadable] = @[]): string =
  ## render with every disk's GUARD word "ok"; the GUARD suite calls render itself.
  render(disks, width, newSeqWith(disks.len, "ok"), unmapped, unreadable)

proc linesOf(s: string): seq[string] =
  result = s.splitLines
  if result.len > 0 and result[^1] == "": result.setLen(result.len - 1)

proc firstToken(line: string): string = line.strip(trailing = false).split(' ')[0]

proc rowLines(text: string): tuple[disks, vols: seq[string]] =
  for l in linesOf(text):
    if l.startsWith("disk:"): result.disks.add l
    elif l.startsWith("  vol:"): result.vols.add l

proc isDiskSpelling(tok: string; n: int): bool =
  let r = classify(tok)
  r.isOk and r.get.kind == esDisk and qualify(r.get).path == "\\\\.\\PhysicalDrive" & $n

proc isLetterSpelling(tok: string; letter: char): bool =
  let r = classify(tok)
  r.isOk and r.get.kind == esVolume and qualify(r.get).path == "\\\\.\\" & letter & ":"

proc isGuidSpelling(tok, guid: string): bool =
  let r = classify(tok)
  r.isOk and r.get.kind == esVolume and qualify(r.get).path == "\\\\?\\Volume" & guid

let mib64 = 64'i64 * 1024 * 1024

# The words the list prints in the BUS column, keyed by member: a typo in an
# enum's string is seen here, and an array keyed by the enum cannot omit one.
const busWords: array[BusType, string] = [
  btUnknown: "Unknown", btScsi: "SCSI", btAtapi: "ATAPI", btAta: "ATA",
  btFirewire: "1394", btSsa: "SSA", btFibre: "Fibre", btUsb: "USB",
  btRaid: "RAID", btIscsi: "iSCSI", btSas: "SAS", btSata: "SATA", btSd: "SD",
  btMmc: "MMC", btVirtual: "Virtual", btFileBackedVirtual: "FileVirt",
  btSpaces: "Spaces", btNvme: "NVMe", btScm: "SCM", btUfs: "UFS"]

suite "BusType strings are the list words":
  test "every member prints its word and the row carries it":
    for b in BusType:
      check $b == busWords[b]
      let row = rowLines(rend(@[disk(1, 64'i64 * 1024 * 1024, bus = b)], 200)).disks[0]
      check busWords[b] in row.splitWhitespace
  test "the numeric order is the Windows STORAGE_BUS_TYPE order":
    check ord(btUsb) == 7
    check ord(btNvme) == 17
    check ord(btUfs) == 19

suite "render: shapes":
  test "no disks says so":
    check rend(@[], 120) == "no disks found\n"

  test "one disk with no volumes: header and one row":
    let t = rend(@[disk(3, mib64)], 200)
    let ls = linesOf(t)
    check ls.len == 2
    check ls[0].startsWith("DISK")
    check ls[1].startsWith("disk:3 ")
    check "64 MiB" in ls[1]
    check "67108864" in ls[1]
    check "SATA" in ls[1]
    check "512" in ls[1] and "4096" in ls[1]
    check "1.0 MiB" in ls[1]
    check "ACME" in ls[1] and "Disk" in ls[1] and "SN1" in ls[1]
    check not t.endsWith("\n\n")

  test "empty vendor, product and serial render as -":
    let t = rend(@[disk(1, mib64, bus = btUsb, removable = true, vendor = "",
                          product = "", serial = "")], 200)
    let ls = linesOf(t)
    check ls[1].splitWhitespace[^3 .. ^1] == @["-", "-", "-"]
    check "USB" in ls[1]
    check "yes" in ls[1]

  test "a removable USB disk with a product but no serial":
    let t = rend(@[disk(2, mib64, bus = btUsb, removable = true, vendor = "Kingston",
                          product = "DataTraveler", serial = "")], 200)
    let l = linesOf(t)[1]
    check l.splitWhitespace[^3 .. ^1] == @["Kingston", "DataTraveler", "-"]

  test "disk columns are aligned across rows":
    let t = rend(@[disk(0, 500'i64 * 1000 * 1000 * 1000, bus = btNvme),
                     disk(12, mib64)], 200)
    let rs = rowLines(t).disks
    check rs.len == 2
    # Left-aligned columns start at the same offset in the header and both rows.
    let hdr = linesOf(t)[0]
    let busAt = hdr.find("BUS")
    check rs[0][busAt ..< busAt + 4] == "NVMe"
    check rs[1][busAt ..< busAt + 4] == "SATA"
    let vendAt = hdr.find("VENDOR")
    check rs[0][vendAt ..< vendAt + 4] == "ACME"
    check rs[1][vendAt ..< vendAt + 4] == "ACME"
    # Right-aligned columns end at the same offset.
    let bytesEnd = hdr.find("BYTES") + 5
    check rs[0][bytesEnd - 12 ..< bytesEnd] == "500000000000"
    check rs[1][bytesEnd - 8 ..< bytesEnd] == "67108864"
    check rs[1][bytesEnd - 9] == ' '

suite "render: volumes":
  test "a lettered and a letterless volume sit under their disk":
    let d = disk(1, mib64, vols = @[
      vol(guidA, @["E:\\"], @[(disk: 1, off: 1048576'i64, len: 66060288'i64)]),
      vol(guidB, @[], @[(disk: 1, off: 67108864'i64, len: 1048576'i64)])])
    let t = rend(@[d], 200)
    let r = rowLines(t)
    check r.disks.len == 1
    check r.vols.len == 2
    check r.vols[0].firstToken == "vol:E"
    check "1048576" in r.vols[0] and "66060288" in r.vols[0]
    check "E:\\" in r.vols[0]
    check r.vols[1].firstToken == "vol:" & guidB
    check r.vols[1].endsWith("-")
    # The volumes follow their disk row, not the other way round.
    let ls = linesOf(t)
    check ls.find(r.disks[0]) < ls.find(r.vols[0])
    check ls.find(r.vols[0]) < ls.find(r.vols[1])

  test "a volume with a letter and a folder mount lists both mount points":
    let d = disk(4, mib64, vols = @[
      vol(guidA, @["F:\\", "C:\\mnt\\fixture\\"],
          @[(disk: 4, off: 1048576'i64, len: 1048576'i64)])])
    let r = rowLines(rend(@[d], 200))
    check r.vols.len == 1
    check r.vols[0].firstToken == "vol:F"
    check "F:\\" in r.vols[0]
    check "C:\\mnt\\fixture\\" in r.vols[0]

  test "a folder-mounted volume without a letter is spelled by its GUID":
    let d = disk(4, mib64, vols = @[
      vol(guidC, @["C:\\mnt\\only\\"], @[(disk: 4, off: 0'i64, len: 1048576'i64)])])
    let r = rowLines(rend(@[d], 200))
    check r.vols[0].firstToken == "vol:" & guidC

  test "a spanned volume appears under each disk it touches, marked":
    let sp = vol(guidA, @["S:\\"], @[(disk: 1, off: 1048576'i64, len: 1000'i64),
                                     (disk: 2, off: 0'i64, len: 2000'i64)])
    let t = rend(@[disk(1, mib64, vols = @[sp]), disk(2, mib64, vols = @[sp])], 200)
    let r = rowLines(t)
    check r.vols.len == 2
    check "spanned with disk 2" in r.vols[0]
    check "1048576" in r.vols[0] and "1000" in r.vols[0]
    check "2000" notin r.vols[0]
    check "spanned with disk 1" in r.vols[1]
    check "2000" in r.vols[1]

  test "an unspanned volume carries no spanned marker":
    let d = disk(1, mib64, vols = @[
      vol(guidA, @["E:\\"], @[(disk: 1, off: 0'i64, len: 1000'i64)])])
    check "spanned" notin rend(@[d], 200)

suite "render: width":
  let wide = @[disk(0, mib64, vendor = "A very long vendor name",
                    product = "An even longer product description string",
                    serial = "0123456789ABCDEF0123456789ABCDEF",
                    vols = @[vol(guidA, @["E:\\", "C:\\a\\very\\long\\folder\\mount\\point\\"],
                                 @[(disk: 0, off: 1048576'i64, len: 66060288'i64)])])]

  test "at 200 nothing is truncated":
    let t = rend(wide, 200)
    check "~" notin t
    check "0123456789ABCDEF0123456789ABCDEF" in t
    for l in linesOf(t): check l.len <= 200

  test "at 60 no line exceeds the width and a visible marker shows the cut":
    let t = rend(wide, 60)
    for l in linesOf(t): check l.len <= 60
    check "~" in t

  test "at 60 the spelling column is intact on every row":
    let r = rowLines(rend(wide, 60))
    check r.disks.len == 1 and r.vols.len == 1
    check r.disks[0].firstToken == "disk:0"
    check r.vols[0].firstToken == "vol:E"

  test "at 100 the long text fields are shortened, not the numbers":
    let t = rend(wide, 100)
    for l in linesOf(t): check l.len <= 100
    check "67108864" in t
    check "~" in t

  test "a cut never splits a multi-byte mount point and counts characters":
    # 20 two-byte characters: 40 bytes, 20 characters.
    let name = "\xC3\xA9".repeat(20)
    let d = disk(0, mib64, vols = @[
      vol(guidA, @["C:\\mnt\\" & name & "\\"], @[(disk: 0, off: 0'i64, len: 1000'i64)])])
    let r = rowLines(rend(@[d], 60))
    check r.vols.len == 1
    check validateUtf8(r.vols[0]) == -1
    check r.vols[0].endsWith("~")
    check r.vols[0].runeLen == 60

  test "a text column byte above 0x7f is shown as ? and the output is valid UTF-8":
    let t = rend(@[disk(0, mib64, vendor = "AC\xC9ME", product = "\xFFDisk")], 200)
    check validateUtf8(t) == -1
    check "AC?ME" in t
    check "?Disk" in t

  test "a spelling wider than the width is still printed whole":
    let d = disk(0, mib64, vols = @[
      vol(guidA, @[], @[(disk: 0, off: 0'i64, len: 1000'i64)])])
    let r = rowLines(rend(@[d], 10))
    check r.vols[0].firstToken == "vol:" & guidA

  test "rows are never wrapped: one line per disk, one per extent, plus the header":
    let t = rend(wide, 60)
    check linesOf(t).len == 3

suite "pasteability":
  test "every spelling the renderer emits classifies as the source it names":
    let sp = vol(guidA, @["S:\\"], @[(disk: 1, off: 1048576'i64, len: 1000'i64),
                                     (disk: 2, off: 0'i64, len: 2000'i64)])
    let disks = @[
      disk(0, mib64),
      disk(1, mib64, vols = @[
        sp,
        vol(guidB, @[], @[(disk: 1, off: 8388608'i64, len: 1000'i64)]),
        vol(guidC, @["c:\\", "D:\\mnt\\x\\"], @[(disk: 1, off: 9437184'i64, len: 1000'i64)])]),
      disk(2, mib64, vols = @[sp]),
      disk(17, mib64, bus = btUsb, removable = true, serial = "")]
    for w in [10, 60, 120, 200]:
      let r = rowLines(rend(disks, w))
      check r.disks.len == 4
      check r.vols.len == 4
      check isDiskSpelling(r.disks[0].firstToken, 0)
      check isDiskSpelling(r.disks[1].firstToken, 1)
      check isDiskSpelling(r.disks[2].firstToken, 2)
      check isDiskSpelling(r.disks[3].firstToken, 17)
      check isLetterSpelling(r.vols[0].firstToken, 'S')
      check isGuidSpelling(r.vols[1].firstToken, guidB)
      check isLetterSpelling(r.vols[2].firstToken, 'C')
      check isLetterSpelling(r.vols[3].firstToken, 'S')

  test "the GUID spelling opens the volume device, not its root directory":
    # A trailing backslash would open the file system root; the spelling must
    # map to the bare \\?\Volume{GUID} device name.
    let d = disk(0, mib64, vols = @[
      vol(guidB, @[], @[(disk: 0, off: 0'i64, len: 1000'i64)])])
    let tok = rowLines(rend(@[d], 200)).vols[0].firstToken
    check not tok.endsWith("\\")
    check qualify(classify(tok).get).path == "\\\\?\\Volume" & guidB

suite "render: golden":
  test "a lettered and a letterless volume, width 200":
    let d = disk(1, mib64, vols = @[
      vol(guidA, @["E:\\"], @[(disk: 1, off: 1048576'i64, len: 66060288'i64)]),
      vol(guidB, @[], @[(disk: 1, off: 67108864'i64, len: 1048576'i64)])])
    check rend(@[d], 200) ==
      "DISK      SIZE     BYTES  BUS   REM  LOG  PHYS  MAXXFER  GUARD  VENDOR  PRODUCT  SERIAL\n" &
      "disk:1  64 MiB  67108864  SATA  no   512  4096  1.0 MiB  ok     ACME    Disk     SN1\n" &
      "  vol:E                                       off  1048576  len 66060288  E:\\\n" &
      "  vol:" & guidB & "  off 67108864  len  1048576  -\n"

suite "render: failures are listed, never dropped":
  test "an unmapped volume with an error gets a trailing section and a pasteable spelling":
    let bad = VolumeInfo(guidPath: "\\\\?\\Volume" & guidC & "\\", mountPoints: @[lit("E:\\")],
                         problem: lit("reading extents: Access is denied (error 5)"))
    let t = rend(@[disk(1, mib64)], 200, @[bad])
    let ls = linesOf(t)
    let at = ls.find("volumes not mapped to a disk:")
    check at > 0
    check ls[at - 1] == ""
    check ls.len == at + 2
    check ls[at + 1] ==
      "  vol:E  E:\\  reading extents: Access is denied (error 5)"
    check isLetterSpelling(firstToken(ls[at + 1]), 'E')

  test "an unmapped letterless volume is spelled by its GUID":
    let bad = VolumeInfo(guidPath: "\\\\?\\Volume" & guidC & "\\",
                         problem: lit("opening volume: Access is denied (error 5)"))
    let ls = linesOf(rend(@[disk(1, mib64)], 200, @[bad]))
    check ls[^1] == "  vol:" & guidC & "  -  opening volume: Access is denied (error 5)"
    check isGuidSpelling(firstToken(ls[^1]), guidC)

  test "a volume that is simply not on a disk says so":
    let cd = VolumeInfo(guidPath: "\\\\?\\Volume" & guidA & "\\", mountPoints: @[lit("D:\\")])
    let ls = linesOf(rend(@[disk(1, mib64)], 200, @[cd]))
    check ls[^1] == "  vol:D  D:\\  not on a disk"

  test "no section when nothing is unmapped":
    check "not mapped" notin rend(@[disk(1, mib64)], 200)

  test "a disk with an error keeps its row, dashes for the unknown, and the reason":
    let bad = DiskInfo(number: 7, problem: lit("opening PhysicalDrive7: Access is denied (error 5)"))
    let ls = linesOf(rend(@[disk(1, mib64), bad], 200))
    let r = rowLines(rend(@[disk(1, mib64), bad], 200))
    check r.disks.len == 2
    check r.disks[1].startsWith("disk:7 ")
    check isDiskSpelling(firstToken(r.disks[1]), 7)
    check "64 MiB" notin r.disks[1]
    check ls[^1] == "  ! opening PhysicalDrive7: Access is denied (error 5)"

  test "a disk with a size and a problem keeps size and sectors, the ! line follows (s27)":
    # The state describeDisk reaches when only the device-descriptor query fails.
    var d = disk(3, mib64)
    d.problem = lit("querying the device descriptor: Access is denied (error 5)")
    let t = rend(@[d], 200)
    let ls = linesOf(t)
    let r = rowLines(t)
    check r.disks.len == 1
    check isDiskSpelling(firstToken(r.disks[0]), 3)
    check "64 MiB" in r.disks[0] and "67108864" in r.disks[0]
    check "512" in r.disks[0] and "4096" in r.disks[0]
    let at = ls.find(r.disks[0])
    check at >= 0 and at + 1 < ls.len
    check ls[at + 1] ==
      "  ! querying the device descriptor: Access is denied (error 5)"

  test "a volume with a mount point problem stays under its disk, with the reason":
    let v = VolumeInfo(guidPath: "\\\\?\\Volume" & guidA & "\\",
                       extents: @[(disk: 1, off: 0'i64, len: 4096'i64)],
                       problem: lit("reading mount points: Access is denied (error 5)"))
    let r = rowLines(rend(@[disk(1, mib64, vols = @[v])], 300))
    check r.vols.len == 1
    check r.vols[0].endsWith("! reading mount points: Access is denied (error 5)")

  test "an unreadable disk interface is listed with its path and reason":
    let u = Unreadable(name: lit("\\\\?\\scsi#disk&ven_x#1"),
                      problem: lit("opening: Access is denied (error 5)"))
    let ls = linesOf(rend(@[disk(1, mib64)], 200, @[], @[u]))
    check "disk interfaces that could not be read:" in ls
    check ls[^1] == "  \\\\?\\scsi#disk&ven_x#1  opening: Access is denied (error 5)"

  test "failures alone still produce output, not 'no disks found' alone":
    let bad = VolumeInfo(guidPath: "\\\\?\\Volume" & guidA & "\\", problem: lit("x (error 5)"))
    let t = rend(@[], 120, @[bad])
    check t.startsWith("no disks found\n")
    check "volumes not mapped to a disk:" in t

suite "refusedProblem: why a volume that refused the open stays unmapped":
  let open = ListFailure(step: "opening volume",
                         cause: win32Cause(Win32Code(5), "Access is denied"))
  let table = ListFailure(step: "opening PhysicalDrive2",
                          cause: win32Cause(Win32Code(2), "The system cannot find the file specified"))
  let link = ListFailure(step: "reading \\Device\\Harddisk2\\Partition1",
                         cause: ntCause("NtOpenSymbolicLinkObject", NtStatus(0xC0000024'u32)))

  test "the open alone reads as the unmapped row always did":
    check refusedProblem(open, [], "") == "opening volume: Access is denied (error 5)"

  test "the hint follows the open":
    check refusedProblem(open, [], elevationHint) ==
      "opening volume: Access is denied (error 5); run from an elevated prompt"

  test "each fallback failure follows the open, in the order given, the hint last":
    check refusedProblem(open, [table, link], elevationHint) ==
      "opening volume: Access is denied (error 5); " &
      "opening PhysicalDrive2: The system cannot find the file specified (error 2); " &
      "reading \\Device\\Harddisk2\\Partition1: " &
      "NtOpenSymbolicLinkObject failed (NTSTATUS 0xC0000024); run from an elevated prompt"
    check refusedProblem(open, [link, table], "") !=
      refusedProblem(open, [table, link], "")

  test "a failure with no system text keeps the step (error N) shape":
    let bare = ListFailure(step: "opening PhysicalDrive3", cause: win32Cause(Win32Code(31)))
    check refusedProblem(open, [bare], "") ==
      "opening volume: Access is denied (error 5); opening PhysicalDrive3 (error 31)"

  test "the row renders under the unmapped header":
    let bad = VolumeInfo(guidPath: "\\\\?\\Volume" & guidC & "\\",
                         problem: printable(refusedProblem(open, [], elevationHint)))
    check linesOf(rend(@[], 200, @[bad]))[^1] ==
      "  vol:" & guidC & "  -  opening volume: Access is denied (error 5); " &
      "run from an elevated prompt"

suite "openProblem: a refused disk or interface open carries the hint it is given":
  let denied = win32Cause(Win32Code(5), "Access is denied")

  test "a hint follows the cause":
    check openProblem("opening PhysicalDrive2", denied, elevationHint) ==
      "opening PhysicalDrive2: Access is denied (error 5); run from an elevated prompt"

  test "no hint reads as it always did":
    check openProblem("opening", denied, "") ==
      "opening: Access is denied (error 5)"

suite "render: a corrupt driver extent":
  test "corrupt extent still prints partial data":
    # Two extents whose lengths are 2^64-1 and 2^63: neither fits int64. They
    # saturate instead of raising, and the disk keeps its row.
    var b = newSeq[byte](8 + 48)
    b[0] = 2
    for i in 0 ..< 8:
      b[24 + i] = 0xFF
      b[48 + i] = (if i == 7: 0x80 else: 0)
    b[32] = 1          # second extent: DiskNumber 1
    let ex = parseDiskExtents(b, b.len).get
    check ex.extents.len == 2
    check ex.extents[0].len == high(int64)
    check ex.extents[1].len == high(int64)
    var geo = newSeq[byte](32)
    for i in 24 ..< 32: geo[i] = 0xFF
    let size = parseGeometryEx(geo, geo.len).diskSize.get
    check size == high(int64)
    let v = vol(guidA, @["E:\\"], ex.extents)
    let t = rend(@[disk(0, size, vols = @[v])], 300)
    check "9223372036854775807" in t
    check rowLines(t).vols.len == 1

# The calls behind the producer, answered from a script. A reply the machine
# cannot be made to give (a volume that spans two disks cannot be built here:
# `convert dynamic` is refused on a file-backed VHD) is a vector instead; the
# real two-call path stays unproven on a real span (RFC-0001, Listing).

type
  Reply = tuple[fill: seq[byte], res: Result[int, Cause]]
  Script = ref object
    replies: seq[Reply]
    asked: seq[int]       ## the buffer length each ask was made with

proc u32le(v: uint32): seq[byte] =
  @[byte(v and 0xFF), byte((v shr 8) and 0xFF), byte((v shr 16) and 0xFF), byte(v shr 24)]

proc extentBytes(list: openArray[(uint32, uint32, uint32)]): seq[byte] =
  ## NumberOfDiskExtents, padding, then DiskNumber / StartingOffset / ExtentLength
  ## (offset and length below 2^32, so the high words are zero).
  result = u32le(uint32(list.len)) & u32le(0)
  for (d, o, l) in list:
    result.add u32le(d) & u32le(0) & u32le(o) & u32le(0) & u32le(l) & u32le(0)

proc fails(code: Win32Code; fill: seq[byte] = @[]): Reply =
  (fill, Result[int, Cause].err(win32Cause(code, "reply " & $int(code))))

proc answers(n: int; fill: seq[byte] = @[]): Reply = (fill, Result[int, Cause].ok(n))

proc next(s: Script; size: int; copyTo: var openArray[byte]): Result[int, Cause] =
  s.asked.add size
  let r = s.replies[min(s.asked.len, s.replies.len) - 1]
  for i in 0 ..< min(r.fill.len, copyTo.len): copyTo[i] = r.fill[i]
  r.res

proc bytesCall(s: Script): BytesCall =
  result = proc (buf: var seq[byte]): Result[int, Cause] {.raises: [], tags: [].} =
    s.next(buf.len, buf)

proc scripted(replies: varargs[Reply]): Script = Script(replies: @replies)

suite "readExtents: the two-call path over injected replies":
  test "ERROR_MORE_DATA then the sized reply gives every extent":
    let two = extentBytes([(0'u32, 1'u32, 100'u32), (1'u32, 0'u32, 50'u32)])
    let s = scripted(fails(errMoreData, u32le(2) & u32le(0)),
                     answers(two.len, two))
    let r = readExtents(bytesCall(s))
    check r.problem == ""
    check r.extents == @[(disk: 0, off: 1'i64, len: 100'i64), (disk: 1, off: 0'i64, len: 50'i64)]
    check s.asked == @[8 + 24, 8 + 48]

  test "one extent is answered by the first call":
    let one = extentBytes([(3'u32, 4096'u32, 8192'u32)])
    let s = scripted(answers(one.len, one))
    let r = readExtents(bytesCall(s))
    check r.problem == ""
    check r.extents.len == 1
    check s.asked == @[8 + 24]

  test "a count of zero is implausible":
    let s = scripted(fails(errMoreData, u32le(0) & u32le(0)))
    check readExtents(bytesCall(s)).problem == "reading extents: implausible extent count 0"

  test "a count past the bound is implausible":
    let s = scripted(fails(errMoreData, u32le(4097) & u32le(0)))
    check readExtents(bytesCall(s)).problem == "reading extents: implausible extent count 4097"

  test "the largest plausible count is sized for, not refused":
    let s = scripted(fails(errMoreData, u32le(4096) & u32le(0)), answers(8, u32le(0) & u32le(0)))
    discard readExtents(bytesCall(s))
    check s.asked == @[8 + 24, 8 + 24 * 4096]

  test "a count that keeps changing stops after three asks":
    let s = scripted(fails(errMoreData, u32le(2) & u32le(0)))
    let r = readExtents(bytesCall(s))
    check r.problem == "reading extents: the extent count kept changing"
    check r.extents.len == 0
    check s.asked == @[8 + 24, 8 + 48, 8 + 48]

  test "ERROR_MORE_DATA that names no count is implausible, not a retry":
    let s = scripted(fails(errMoreData))
    check readExtents(bytesCall(s)).problem == "reading extents: implausible extent count 0"

  test "a success that did not return the count is a truncated reply":
    let s = scripted(answers(4, u32le(1)))
    check readExtents(bytesCall(s)).problem.startsWith("reading extents: ")

  test "a success whose count and entries disagree is a problem, not a shorter list":
    let one = extentBytes([(3'u32, 4096'u32, 8192'u32)])
    var claimsTwo = one
    claimsTwo[0] = 2
    let r = readExtents(bytesCall(scripted(answers(one.len, claimsTwo))))
    check r.problem == "reading extents: the reply names 2 extents and holds 1"
    check r.extents.len == 0
    let cut = extentBytes([(3'u32, 4096'u32, 8192'u32), (4'u32, 0'u32, 1'u32)])
    let s = scripted(fails(errMoreData, u32le(2) & u32le(0)), answers(8 + 24 + 10, cut))
    check readExtents(bytesCall(s)).problem == "reading extents: the reply names 2 extents and holds 1"

  test "a volume the ioctl does not apply to has no extents and no problem":
    let r = readExtents(bytesCall(scripted(fails(errInvalidFunction))))
    check r.problem == ""
    check r.extents.len == 0

  test "any other refusal is the problem, as the rows print it":
    let r = readExtents(bytesCall(scripted(fails(errAccessDenied))))
    check r.problem == "reading extents: reply 5 (error 5)"

suite "readLayout: the partition-table read over injected replies":
  test "a buffer that is too small is doubled and asked again":
    let s = scripted(fails(errInsufficientBuffer), fails(errMoreData), answers(0))
    check readLayout(bytesCall(s)).isOk
    check s.asked == @[48 + 144 * 128, 2 * (48 + 144 * 128), 4 * (48 + 144 * 128)]

  test "a layout that keeps growing is a failure after three asks":
    let s = scripted(fails(errInsufficientBuffer))
    let r = readLayout(bytesCall(s))
    check r.isErr
    check reason(ListFailure(step: "reading the partition table of PhysicalDrive0", cause: r.error)) ==
      "reading the partition table of PhysicalDrive0: the layout kept growing"
    check s.asked.len == 3

  test "any other refusal ends the asking and is carried":
    let s = scripted(fails(errAccessDenied))
    let r = readLayout(bytesCall(s))
    check r.isErr
    check r.error.isWin32(errAccessDenied)
    check s.asked.len == 1

proc wideCall(replies: seq[(int, Cause, seq[uint16])]): (WideCall, ref seq[int]) =
  var sizes = new(seq[int])
  let r = replies
  result = (proc (buf: var seq[uint16]): Result[int, Cause] {.raises: [], tags: [].} =
    sizes[].add buf.len
    let (n, why, fill) = r[min(sizes[].len, r.len) - 1]
    for i in 0 ..< min(fill.len, buf.len): buf[i] = fill[i]
    if n > 0: ok(n) else: err(why), sizes)

suite "readDosTarget: the DOS device query over injected replies":
  let none = ownCause("unused")
  let units = @[uint16('a'), uint16('b'), 0, uint16('c'), 0, 0]

  test "the first string is the target":
    let (c, _) = wideCall(@[(units.len, none, units)])
    check readDosTarget(c).get == @[uint16('a'), uint16('b')]

  test "no such link is an empty target":
    let (c, _) = wideCall(@[(0, win32Cause(errFileNotFound), newSeq[uint16]())])
    check readDosTarget(c).get.len == 0

  test "a refusal is carried":
    let (c, sizes) = wideCall(@[(0, win32Cause(errAccessDenied, "Access is denied"), newSeq[uint16]())])
    let r = readDosTarget(c)
    check r.isErr
    check r.error.isWin32(errAccessDenied)
    check sizes[] == @[512]

  test "a small buffer grows fourfold, and the third failure is the buffer's":
    let (c, sizes) = wideCall(@[(0, win32Cause(errInsufficientBuffer), newSeq[uint16]())])
    let r = readDosTarget(c)
    check r.isErr
    check reason(ListFailure(step: "reading the DOS device X", cause: r.error)) ==
      "reading the DOS device X: the target did not fit the buffer"
    check sizes[] == @[512, 2048, 8192]

  test "a reply that fits after growing is the target":
    let (c, _) = wideCall(@[(0, win32Cause(errInsufficientBuffer), newSeq[uint16]()), (units.len, none, units)])
    check readDosTarget(c).get == @[uint16('a'), uint16('b')]

suite "render: the GUARD column":
  let mib64g = 64'i64 * 1024 * 1024

  test "the header names GUARD after MAXXFER and before the free text":
    let hdr = linesOf(render(@[disk(1, mib64g)], 200, ["fixed"]))[0]
    check hdr.find("MAXXFER") < hdr.find("GUARD")
    check hdr.find("GUARD") < hdr.find("VENDOR")

  test "each disk carries its own word, in order":
    let t = render(@[disk(0, mib64g), disk(1, mib64g), disk(2, mib64g)], 200,
                   ["system", "read-only", "ok"])
    let r = rowLines(t)
    check "system" in r.disks[0]
    check "read-only" in r.disks[1]
    check "ok" in r.disks[2] and "system" notin r.disks[2]

  test "right-clipping keeps the word and trims the free text first":
    let d = disk(1, mib64g, vendor = "A very long vendor name",
                 product = "A very long product name", serial = "S" & repeat('9', 40))
    let t = render(@[d], 70, ["pagefile"])
    let r = rowLines(t)
    check "pagefile" in r.disks[0]
    check "GUARD" in linesOf(t)[0]

  test "a disk that could not be read renders unread, never ok":
    let d = DiskInfo(number: 1, size: 0, problem: lit("reading device properties: Access is denied (error 5)"))
    let word = guardWord[verdict(d, [], SystemFacts(), GuardFlags()).kind]
    check word == "unread"
    check "unread" in rowLines(render(@[d], 200, [word])).disks[0]
    check "ok" notin rowLines(render(@[d], 200, [word])).disks[0]

suite "hostile names":
  const esc = "\x1b]0;pwned\x07\xe2\x80\xae\xc2\x9b"
  proc clean(s: string): bool =
    for c in s:
      if (c < ' ' and c != '\n') or c == '\x7f': return false
    "\xe2\x80\xae" notin s and "\xc2\x9b" notin s and validateUtf8(s) == -1
  test "mount points, unreadable names and problems print without control runes":
    # The renderer prints system text as it is: the fields are `Printable`, so
    # the only way to fill them is `printable` (or `unreadableOf`, which calls it).
    let v = vol(guidA, @["E:\\", "F:\\dir" & esc & "\\"], @[(disk: 1, off: 0'i64, len: 4096'i64)])
    var um = vol(guidB, @["G:\\m" & esc & "\\"], @[])
    um.problem = printable("mapping" & esc)
    let u = unreadableOf("\\\\?\\usb" & esc, "opening" & esc)
    var dk = disk(1, mib64, vols = @[v])
    dk.problem = printable("geometry" & esc)
    for width in [0, 80, 300]:
      let t = rend(@[dk], width, @[um], @[u])
      check clean(t)
    check "dir?]0;pwned???" in rend(@[disk(1, mib64, vols = @[v])], 0)
  test "an identity shown through its spelling is printable, and the identity is kept":
    var v = vol(guidA, @[], @[])
    v.guidPath = "\\\\?\\usb" & esc
    check clean($volumeSpelling(v))
    check v.guidPath == "\\\\?\\usb" & esc
    check clean($memberWord(VolumeMember(guidPath: v.guidPath, device: "\\Device\\X")))
    check "?" notin $memberWord(VolumeMember(guidPath: guidA, device: "\\Device\\X"))
  test "a volume's device name stays byte-exact":
    var v = vol(guidA, @[], @[])
    v.device = "\\Device\\HarddiskVolume1" & esc
    check v.device == "\\Device\\HarddiskVolume1" & esc
  test "display-only fields take only Printable: raw system text does not compile":
    check not compiles(VolumeInfo(problem: "raw"))
    check compiles(VolumeInfo(problem: printable("ok")))
    check not compiles(VolumeInfo(mountPoints: @["E:\\"]))
    check compiles(VolumeInfo(mountPoints: @[lit("E:\\")]))
    check not compiles(DiskInfo(problem: "raw"))
    check compiles(DiskInfo(problem: printable("ok")))
    check not compiles(Unreadable(name: "raw"))
    check compiles(Unreadable(name: printable("ok")))
    check not compiles(Unread(kind: ukDisk, item: "raw"))
    check compiles(Unread(kind: ukDisk, item: printable("ok")))
    check not compiles(Holder(image: "raw"))
    check compiles(Holder(image: printable("ok")))
    check not compiles(Holder(paths: @["raw"]))
    check compiles(Holder(paths: @[printable("ok")]))
    check not compiles(Uninspectable(image: "raw"))
    check compiles(Uninspectable(image: printable("ok")))
  test "a Printable cannot be built from raw text outside printable.nim":
    check not compiles(Printable("raw"))
    check not compiles(Printable(text: "raw"))
    check compiles(printable("raw"))
    check compiles(lit("constant"))
    check compiles($printable("raw"))
