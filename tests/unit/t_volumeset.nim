## RFC-0002 s3a gate: the volumes of a disk, as the set a write must lock, and
## the reasons a disk has no such set: a volume whose device or extents were
## not read (here or anywhere in the unmapped list), and a volume that spans
## another disk. Hand-built inventories; nothing is read from the system.

import std/[options, strutils, unittest]
import vendor/results
import windd/[errors, inventory, openinfo, printable, refusal]

proc vol(guid: string; device: string; extents: openArray[(int, int64, int64)];
         mounts: openArray[string] = []; problem = ""): VolumeInfo =
  result = VolumeInfo(guidPath: "\\\\?\\Volume{" & guid & "}\\", device: device,
                      problem: printable(problem))
  for m in mounts: result.mountPoints.add printable(m)
  for e in extents: result.extents.add (disk: e[0], off: e[1], len: e[2])

proc disk(n: int; vols: openArray[VolumeInfo]): DiskInfo =
  result = DiskInfo(number: n)
  for v in vols: result.volumes.add v

const
  devA = "\\Device\\HarddiskVolume5"
  devB = "\\Device\\HarddiskVolume6"
  none0: array[0, VolumeInfo] = []

func words(r: Refusal): string = render(r, spelled("SRCNAME", "disk:3"))

func kindWord(r: Refusal; k: GuardKind): bool =
  guardWord[k] in words(r)

suite "spansOtherDisks":
  test "a volume wholly on the disk does not span":
    check not spansOtherDisks(vol("a", devA, [(3, 0'i64, 10'i64)]), 3)
  test "an extent on another disk makes it span, from either side":
    let v = vol("a", devA, [(3, 0'i64, 10'i64), (4, 0'i64, 10'i64)])
    check spansOtherDisks(v, 3)
    check spansOtherDisks(v, 4)
  test "a volume with no extents spans nothing":
    check not spansOtherDisks(vol("a", devA, []), 3)

suite "volumeSet":
  test "a disk with no volumes has an empty set":
    let s = volumeSet(disk(3, []), none0)
    check s.isOk
    check s.get.disk == 3
    check s.get.members.len == 0
    check s.get.guids.len == 0
  test "members come in the inventory's order, the GUID list sorted":
    let d = disk(3, [vol("bbbb", devB, [(3, 0'i64, 10'i64)], ["E:\\"]),
                     vol("aaaa", devA, [(3, 20'i64, 10'i64)], ["F:\\", "G:\\"])])
    let s = volumeSet(d, none0)
    check s.isOk
    check s.get.members.len == 2
    check s.get.members[0].guidPath == "\\\\?\\Volume{bbbb}\\"
    check s.get.members[0].device == devB
    check s.get.members[0].letter == some('E')
    check s.get.members[1].device == devA
    check s.get.members[1].letter == some('F')
    check s.get.guids == @["\\\\?\\Volume{aaaa}\\", "\\\\?\\Volume{bbbb}\\"]
  test "a volume mounted only on a folder has no letter":
    let d = disk(3, [vol("a", devA, [(3, 0'i64, 10'i64)], ["C:\\mnt\\x\\"])])
    check volumeSet(d, none0).get.members[0].letter.isNone
  test "a volume with no mount point has no letter":
    let d = disk(3, [vol("a", devA, [(3, 0'i64, 10'i64)])])
    check volumeSet(d, none0).get.members[0].letter.isNone
  test "a volume whose device is unread refuses the disk as unread, sided dst":
    let d = disk(3, [vol("a", "", [(3, 0'i64, 10'i64)])])
    let s = volumeSet(d, none0)
    check s.isErr
    check kindWord(s.error, gkUnread)
    check "disk:3" in words(s.error)       # sided dst: the target is named
    check "SRCNAME" notin words(s.error)
  test "a volume with a problem refuses the disk as unread":
    let d = disk(3, [vol("a", devA, [(3, 0'i64, 10'i64)], problem = "reading mount points")])
    check volumeSet(d, none0).isErr
    check kindWord(volumeSet(d, none0).error, gkUnread)
  test "any unmapped volume that could not be read refuses every disk as unread":
    let bad = vol("z", devB, [], problem = "opening volume: Access is denied (error 5)")
    let s = volumeSet(disk(3, [vol("a", devA, [(3, 0'i64, 10'i64)])]), [bad])
    check s.isErr
    check kindWord(s.error, gkUnread)
  test "an unmapped volume with no problem is not on any disk, and passes":
    let cd = vol("z", devB, [])
    check volumeSet(disk(3, [vol("a", devA, [(3, 0'i64, 10'i64)])]), [cd]).isOk
  test "an unmapped volume on an optical or floppy device is never on a disk, problem or not":
    let d = disk(3, [vol("a", devA, [(3, 0'i64, 10'i64)])])
    for dev in ["\\Device\\CdRom0", "\\Device\\cdrom3", "\\Device\\Floppy0"]:
      let v = vol("z", dev, [], problem = "reading extents: x (error 1)")
      check not unmappedUnread(v)
      check volumeSet(d, [v]).isOk
    check unmappedUnread(vol("z", devB, [], problem = "x"))
    check unmappedUnread(vol("z", "", [], problem = "x"))        # no device: could be anywhere
    check not unmappedUnread(vol("z", "", []))
  test "a spanned volume refuses the disk":
    let d = disk(3, [vol("a", devA, [(3, 0'i64, 10'i64), (4, 0'i64, 10'i64)])])
    let s = volumeSet(d, none0)
    check s.isErr
    check kindWord(s.error, gkSpanned)
  test "unread outranks spanned, whichever volume comes first":
    let d = disk(3, [vol("a", devA, [(3, 0'i64, 10'i64), (4, 0'i64, 10'i64)]),
                     vol("b", "", [(3, 20'i64, 10'i64)])])
    check kindWord(volumeSet(d, none0).error, gkUnread)
    let bad = vol("z", devB, [], problem = "x")
    let d2 = disk(3, [vol("a", devA, [(3, 0'i64, 10'i64), (4, 0'i64, 10'i64)])])
    check kindWord(volumeSet(d2, [bad]).error, gkUnread)

suite "the words":
  test "each reason is worded, names the guard word and the disk":
    let d = disk(3, [vol("a", "", [(3, 0'i64, 10'i64)])])
    let unread = words(volumeSet(d, none0).error)
    check guardWord[gkUnread] in unread
    check "disk:3" in unread
    let span = disk(3, [vol("a", devA, [(3, 0'i64, 10'i64), (4, 0'i64, 10'i64)])])
    let spanned = words(volumeSet(span, none0).error)
    check guardWord[gkSpanned] in spanned
    check "disk:3" in spanned
    check unread != spanned
  test "the guard words are those the GUARD column will print":
    check guardWord[gkUnread] == "unread"
    check guardWord[gkSpanned] == "spanned"
    check guardWord[gkOk] == "ok"
  test "a clearance verdict cannot be a refusal":
    expect AssertionDefect:
      discard aboutSide(Why(kind: wGuard, guard: GuardVerdict(kind: gkOk)), rDst)

# ---- RFC-0002 s3b: where the source lives ----

const devA3 = "\\Device\\HarddiskVolume3"

func fileAt(dev: string): Place = Place(kind: spFile, device: dev)
func diskAt(n: int): Place = Place(kind: spDisk, disk: n)

proc places(src, trace, cwd, image: Place): SourcePlace =
  [whSource: src, whTrace: trace, whCwd: cwd, whImage: image]

proc setOf(n: int): VolumeSet =
  let d = disk(n, [vol("a", devA, [(n, 0'i64, 10'i64)]), vol("b", devB, [(n, 20'i64, 10'i64)])])
  volumeSet(d, none0).get

suite "Place":
  test "a place nobody read is unread, the default":
    check Place().kind == spUnread
    check ord(spUnread) == 0
    var p: SourcePlace
    for w in What: check p[w].kind == spUnread
  test "a place is worded for the trace":
    check $fileAt(devA) == devA
    check $diskAt(3) == "disk:3"
    check $Place(kind: spNone) == "none"
    check $Place() == "unread"
  test "the volume device of an NT path is its first two components":
    check ntVolumeDevice("\\Device\\HarddiskVolume3\\a\\b.txt") == devA3
    check ntVolumeDevice("\\Device\\HarddiskVolume3") == devA3
    check ntVolumeDevice("\\Device\\HarddiskVolume3\\") == devA3
    check ntVolumeDevice("\\Device\\Mup\\srv\\share") == "\\Device\\Mup"
    check ntVolumeDevice("") == ""
    check ntVolumeDevice("\\Device") == ""
    check ntVolumeDevice("\\Device\\") == ""
    check ntVolumeDevice("C:\\x") == ""
    check ntVolumeDevice("\\\\?\\C:\\x") == ""

suite "sourceOnTarget":
  let s = setOf(3)
  test "nothing is a hit when every place is elsewhere, none or unread":
    check sourceOnTarget(places(fileAt("\\Device\\HarddiskVolume9"), Place(kind: spNone),
                                diskAt(4), Place()), s).isNone
    check sourceOnTarget(default(SourcePlace), s).isNone
  test "a file on any member's device is a hit, any case":
    check sourceOnTarget(places(fileAt(devA), Place(), Place(), Place()), s) == some(whSource)
    check sourceOnTarget(places(fileAt(devB.toUpperAscii), Place(), Place(), Place()), s) ==
      some(whSource)
  test "a disk place is a hit on the disk number only":
    check sourceOnTarget(places(diskAt(3), Place(), Place(), Place()), s) == some(whSource)
    check sourceOnTarget(places(diskAt(2), Place(), Place(), Place()), s).isNone
  test "each What is found, and the first in order wins":
    check sourceOnTarget(places(Place(), fileAt(devA), Place(), Place()), s) == some(whTrace)
    check sourceOnTarget(places(Place(), Place(), fileAt(devA), Place()), s) == some(whCwd)
    check sourceOnTarget(places(Place(), Place(), Place(), fileAt(devA)), s) == some(whImage)
    check sourceOnTarget(places(Place(), Place(), diskAt(3), fileAt(devA)), s) == some(whCwd)
  test "a disk with no volumes still has a disk place to hit":
    let empty = volumeSet(disk(3, []), none0).get
    check sourceOnTarget(places(fileAt(devA), Place(), Place(), Place()), empty).isNone
    check sourceOnTarget(places(diskAt(3), Place(), Place(), Place()), empty) == some(whSource)

suite "wSourceOnTarget":
  test "each What has its own words, sided on the target":
    var seen: seq[string]
    for w in What:
      let r = aboutSide(Why(kind: wSourceOnTarget, what: w), rDst)
      let t = render(r, spelled("SRCNAME", "disk:3"))
      check "disk:3" in t
      check "SRCNAME" notin t
      check t notin seen
      seen.add t
    check "the source" in render(aboutSide(Why(kind: wSourceOnTarget, what: whSource), rDst),
                                  spelled("SRCNAME", "disk:3"))
  test "the whats are named in order":
    check $whSource == "the source"
    check $whTrace == "the trace file"
    check $whCwd == "the current directory"
    check $whImage == "windd.exe's own image"
