## s14 gate: the disk inventory renderer is pure, its layout is stable, and
## every spelling it prints is accepted by the spelling layer as the disk or
## volume it names (pasteability is the contract).

import std/[options, strutils, unittest]
from std/unicode import runeLen, validateUtf8
import vendor/results
import windd/[devdesc, elevation, errors, inventory, spelling]

const
  guidA = "{11111111-2222-3333-4444-555555555555}"
  guidB = "{aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee}"
  guidC = "{01234567-89ab-cdef-0123-456789abcdef}"

proc vol(guid: string; mounts: seq[string];
         extents: seq[tuple[disk: int, off, len: int64]]): VolumeInfo =
  VolumeInfo(guidPath: "\\\\?\\Volume" & guid & "\\", mountPoints: mounts, extents: extents)

proc disk(n: int; size: int64; bus = btSata; removable = false; vendor = "ACME";
          product = "Disk"; serial = "SN1"; vols: seq[VolumeInfo] = @[]): DiskInfo =
  DiskInfo(number: n, vendor: vendor, product: product, serial: serial, size: size,
           bus: bus, removable: removable, logicalSector: 512, physicalSector: 4096,
           maxTransfer: 1048576, volumes: vols)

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
      let row = rowLines(render(@[disk(1, 64'i64 * 1024 * 1024, bus = b)], 200)).disks[0]
      check busWords[b] in row.splitWhitespace
  test "the numeric order is the Windows STORAGE_BUS_TYPE order":
    check ord(btUsb) == 7
    check ord(btNvme) == 17
    check ord(btUfs) == 19

suite "render: shapes":
  test "no disks says so":
    check render(@[], 120) == "no disks found\n"

  test "one disk with no volumes: header and one row":
    let t = render(@[disk(3, mib64)], 200)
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
    let t = render(@[disk(1, mib64, bus = btUsb, removable = true, vendor = "",
                          product = "", serial = "")], 200)
    let ls = linesOf(t)
    check ls[1].splitWhitespace[^3 .. ^1] == @["-", "-", "-"]
    check "USB" in ls[1]
    check "yes" in ls[1]

  test "a removable USB disk with a product but no serial":
    let t = render(@[disk(2, mib64, bus = btUsb, removable = true, vendor = "Kingston",
                          product = "DataTraveler", serial = "")], 200)
    let l = linesOf(t)[1]
    check l.splitWhitespace[^3 .. ^1] == @["Kingston", "DataTraveler", "-"]

  test "disk columns are aligned across rows":
    let t = render(@[disk(0, 500'i64 * 1000 * 1000 * 1000, bus = btNvme),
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
    let t = render(@[d], 200)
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
    let r = rowLines(render(@[d], 200))
    check r.vols.len == 1
    check r.vols[0].firstToken == "vol:F"
    check "F:\\" in r.vols[0]
    check "C:\\mnt\\fixture\\" in r.vols[0]

  test "a folder-mounted volume without a letter is spelled by its GUID":
    let d = disk(4, mib64, vols = @[
      vol(guidC, @["C:\\mnt\\only\\"], @[(disk: 4, off: 0'i64, len: 1048576'i64)])])
    let r = rowLines(render(@[d], 200))
    check r.vols[0].firstToken == "vol:" & guidC

  test "a spanned volume appears under each disk it touches, marked":
    let sp = vol(guidA, @["S:\\"], @[(disk: 1, off: 1048576'i64, len: 1000'i64),
                                     (disk: 2, off: 0'i64, len: 2000'i64)])
    let t = render(@[disk(1, mib64, vols = @[sp]), disk(2, mib64, vols = @[sp])], 200)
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
    check "spanned" notin render(@[d], 200)

suite "render: width":
  let wide = @[disk(0, mib64, vendor = "A very long vendor name",
                    product = "An even longer product description string",
                    serial = "0123456789ABCDEF0123456789ABCDEF",
                    vols = @[vol(guidA, @["E:\\", "C:\\a\\very\\long\\folder\\mount\\point\\"],
                                 @[(disk: 0, off: 1048576'i64, len: 66060288'i64)])])]

  test "at 200 nothing is truncated":
    let t = render(wide, 200)
    check "~" notin t
    check "0123456789ABCDEF0123456789ABCDEF" in t
    for l in linesOf(t): check l.len <= 200

  test "at 60 no line exceeds the width and a visible marker shows the cut":
    let t = render(wide, 60)
    for l in linesOf(t): check l.len <= 60
    check "~" in t

  test "at 60 the spelling column is intact on every row":
    let r = rowLines(render(wide, 60))
    check r.disks.len == 1 and r.vols.len == 1
    check r.disks[0].firstToken == "disk:0"
    check r.vols[0].firstToken == "vol:E"

  test "at 100 the long text fields are shortened, not the numbers":
    let t = render(wide, 100)
    for l in linesOf(t): check l.len <= 100
    check "67108864" in t
    check "~" in t

  test "a cut never splits a multi-byte mount point and counts characters":
    # 20 two-byte characters: 40 bytes, 20 characters.
    let name = "\xC3\xA9".repeat(20)
    let d = disk(0, mib64, vols = @[
      vol(guidA, @["C:\\mnt\\" & name & "\\"], @[(disk: 0, off: 0'i64, len: 1000'i64)])])
    let r = rowLines(render(@[d], 60))
    check r.vols.len == 1
    check validateUtf8(r.vols[0]) == -1
    check r.vols[0].endsWith("~")
    check r.vols[0].runeLen == 60

  test "a text column byte above 0x7f is shown as ? and the output is valid UTF-8":
    let t = render(@[disk(0, mib64, vendor = "AC\xC9ME", product = "\xFFDisk")], 200)
    check validateUtf8(t) == -1
    check "AC?ME" in t
    check "?Disk" in t

  test "a spelling wider than the width is still printed whole":
    let d = disk(0, mib64, vols = @[
      vol(guidA, @[], @[(disk: 0, off: 0'i64, len: 1000'i64)])])
    let r = rowLines(render(@[d], 10))
    check r.vols[0].firstToken == "vol:" & guidA

  test "rows are never wrapped: one line per disk, one per extent, plus the header":
    let t = render(wide, 60)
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
      let r = rowLines(render(disks, w))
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
    let tok = rowLines(render(@[d], 200)).vols[0].firstToken
    check not tok.endsWith("\\")
    check qualify(classify(tok).get).path == "\\\\?\\Volume" & guidB

suite "render: golden":
  test "a lettered and a letterless volume, width 200":
    let d = disk(1, mib64, vols = @[
      vol(guidA, @["E:\\"], @[(disk: 1, off: 1048576'i64, len: 66060288'i64)]),
      vol(guidB, @[], @[(disk: 1, off: 67108864'i64, len: 1048576'i64)])])
    check render(@[d], 200) ==
      "DISK      SIZE     BYTES  BUS   REM  LOG  PHYS  MAXXFER  VENDOR  PRODUCT  SERIAL\n" &
      "disk:1  64 MiB  67108864  SATA  no   512  4096  1.0 MiB  ACME    Disk     SN1\n" &
      "  vol:E                                       off  1048576  len 66060288  E:\\\n" &
      "  vol:" & guidB & "  off 67108864  len  1048576  -\n"

suite "render: failures are listed, never dropped":
  test "an unmapped volume with an error gets a trailing section and a pasteable spelling":
    let bad = VolumeInfo(guidPath: "\\\\?\\Volume" & guidC & "\\", mountPoints: @["E:\\"],
                         problem: "reading extents: Access is denied (error 5)")
    let t = render(@[disk(1, mib64)], 200, @[bad])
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
                         problem: "opening volume: Access is denied (error 5)")
    let ls = linesOf(render(@[disk(1, mib64)], 200, @[bad]))
    check ls[^1] == "  vol:" & guidC & "  -  opening volume: Access is denied (error 5)"
    check isGuidSpelling(firstToken(ls[^1]), guidC)

  test "a volume that is simply not on a disk says so":
    let cd = VolumeInfo(guidPath: "\\\\?\\Volume" & guidA & "\\", mountPoints: @["D:\\"])
    let ls = linesOf(render(@[disk(1, mib64)], 200, @[cd]))
    check ls[^1] == "  vol:D  D:\\  not on a disk"

  test "no section when nothing is unmapped":
    check "not mapped" notin render(@[disk(1, mib64)], 200)

  test "a disk with an error keeps its row, dashes for the unknown, and the reason":
    let bad = DiskInfo(number: 7, problem: "opening PhysicalDrive7: Access is denied (error 5)")
    let ls = linesOf(render(@[disk(1, mib64), bad], 200))
    let r = rowLines(render(@[disk(1, mib64), bad], 200))
    check r.disks.len == 2
    check r.disks[1].startsWith("disk:7 ")
    check isDiskSpelling(firstToken(r.disks[1]), 7)
    check "64 MiB" notin r.disks[1]
    check ls[^1] == "  ! opening PhysicalDrive7: Access is denied (error 5)"

  test "a disk with a size and a problem keeps size and sectors, the ! line follows (s27)":
    # The state describeDisk reaches when only the device-descriptor query fails.
    var d = disk(3, mib64)
    d.problem = "querying the device descriptor: Access is denied (error 5)"
    let t = render(@[d], 200)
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
                       problem: "reading mount points: Access is denied (error 5)")
    let r = rowLines(render(@[disk(1, mib64, vols = @[v])], 300))
    check r.vols.len == 1
    check r.vols[0].endsWith("! reading mount points: Access is denied (error 5)")

  test "an unreadable disk interface is listed with its path and reason":
    let u = Unreadable(name: "\\\\?\\scsi#disk&ven_x#1", problem: "opening: Access is denied (error 5)")
    let ls = linesOf(render(@[disk(1, mib64)], 200, @[], @[u]))
    check "disk interfaces that could not be read:" in ls
    check ls[^1] == "  \\\\?\\scsi#disk&ven_x#1  opening: Access is denied (error 5)"

  test "failures alone still produce output, not 'no disks found' alone":
    let bad = VolumeInfo(guidPath: "\\\\?\\Volume" & guidA & "\\", problem: "x (error 5)")
    let t = render(@[], 120, @[bad])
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
                         problem: refusedProblem(open, [], elevationHint))
    check linesOf(render(@[], 200, @[bad]))[^1] ==
      "  vol:" & guidC & "  -  opening volume: Access is denied (error 5); " &
      "run from an elevated prompt"

suite "openProblem: a refused disk or interface open carries the elevation hint":
  proc notElevated(): bool {.nimcall, raises: [].} = false
  proc elevated(): bool {.nimcall, raises: [].} = true

  let denied = win32Cause(Win32Code(5), "Access is denied")
  let missing = win32Cause(Win32Code(2), "The system cannot find the file specified")

  test "access denied under a token that is not elevated gets the hint":
    check openProblem("opening PhysicalDrive2", denied,
                      elevationHintFor(denied, true, notElevated).get("")) ==
      "opening PhysicalDrive2: Access is denied (error 5); run from an elevated prompt"

  test "a cause the hint does not speak to reads as it always did":
    check openProblem("opening PhysicalDrive2", missing,
                      elevationHintFor(missing, true, notElevated).get("")) ==
      "opening PhysicalDrive2: The system cannot find the file specified (error 2)"

  test "an elevated token adds none even to a denial":
    check openProblem("opening", denied,
                      elevationHintFor(denied, true, elevated).get("")) ==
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
    let t = render(@[disk(0, size, vols = @[v])], 300)
    check "9223372036854775807" in t
    check rowLines(t).vols.len == 1
