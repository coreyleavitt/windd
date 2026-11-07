## RFC-0002 s3a gate: the volumes of a disk, as the set a write must lock, and
## the reasons a disk has no such set: a volume whose device or extents were
## not read (here or anywhere in the unmapped list), and a volume that spans
## another disk. Hand-built inventories; nothing is read from the system.

import std/[options, strutils, unittest]
import vendor/results
import windd/[errors, inventory, refusal]

proc vol(guid: string; device: string; extents: openArray[(int, int64, int64)];
         mounts: openArray[string] = []; problem = ""): VolumeInfo =
  result = VolumeInfo(guidPath: "\\\\?\\Volume{" & guid & "}\\", device: device,
                      problem: problem)
  for m in mounts: result.mountPoints.add m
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
