## RFC-0002 s9c: the join of the target's probe to its inventory row, and the
## guard over it. A probe that read a whole disk's number and a pin, with a row,
## reaches `guard` as that row with that pin; every other probe (no number, a
## partition's number, a CD-ROM's, no row, no pin) reaches it as unread and is
## refused, never accepted. Pure: nothing is read from the system.

import std/[options, strutils, unittest]
import vendor/results
import windd/[guard, inventory, openinfo, printable, probetypes, refusal, sysfacts, win32types]

const
  devA = "\\Device\\HarddiskVolume5"
  devX = "\\Device\\HarddiskVolume9"
  target = 3
  fileDeviceDisk = 0x07'u32
  fileDeviceCdRom = 0x02'u32
  rowPin = DiskPin(identity: DiskIdentity(kind: dikRaw), serial: "SN", size: 100)
  otherPin = DiskPin(identity: DiskIdentity(kind: dikRaw), serial: "SN", size: 200)

proc disk(number: int): DiskInfo =
  ## A USB stick with one volume, every fact read: the row that passes.
  DiskInfo(number: number, bus: btUsb, serial: lit("SN"), size: 100,
           volumes: @[VolumeInfo(guidPath: "\\\\?\\Volume{a}\\", device: devA,
                                 mountPoints: @[lit("E:\\")],
                                 extents: @[(disk: number, off: 0'i64, len: 10'i64)])],
           pin: some(rowPin), attrs: some(DiskAttrs()), writable: some(true), pool: some(pkNone))

let disks = @[disk(1), disk(target), disk(5)]

proc probed(number: uint32; partition = 0'u32; deviceType = fileDeviceDisk;
            pin = some(rowPin)): Probed =
  Probed(kind: obStorageDevice, deviceType: deviceType,
         deviceNumber: some(DeviceNumber(deviceType: deviceType, deviceNumber: number,
                                         partitionNumber: partition)),
         pin: pin)

let facts = SystemFacts(system: some(devX), boot: some(devX), pagefiles: some(@[devX]),
                        dump: some(none(string)), host: some(newSeq[string]()))
let nowhere = Place(kind: spNone)
let places: SourcePlace = [whSource: nowhere, whTrace: nowhere, whCwd: nowhere, whImage: nowhere]

proc judged(p: Probed): Result[Clearance, Refusal] =
  guardTarget(p, disks, [], places, facts, GuardFlags(), tkDisk)

proc words(r: Result[Clearance, Refusal]): string =
  doAssert r.isErr, "cleared"
  render(r.error, spelled("src.bin", "disk:3"))

suite "the join":
  test "a whole disk's number with a row and a pin is that row":
    let c = judged(probed(target))
    check c.isOk
    check c.get.disk.number == target
    check c.get.pin == rowPin
    check c.get.volumes.members.len == 1

  test "no device number is an unread row":
    let w = words(judged(Probed(kind: obStorageDevice)))
    check "refused (unread)" in w
    check "device number was not read" in w

  test "a partition's number is an unread row, never the disk's":
    let w = words(judged(probed(target, partition = 1)))
    check "refused (unread)" in w
    check "not a whole disk" in w

  test "a CD-ROM's number is an unread row, never the disk with that number":
    let w = words(judged(probed(target, deviceType = fileDeviceCdRom, pin = none(DiskPin))))
    check "refused (unread)" in w
    check "not a whole disk" in w

  test "a number with no row is an unread row":
    let w = words(judged(probed(7)))
    check "refused (unread)" in w
    check "disk 7 is not in the inventory" in w

  test "a probe that read no pin is refused as unread, and the hosts still rank first":
    let w = words(judged(probed(target, pin = none(DiskPin))))
    check "refused (unread)" in w
    check "its identity pin was not read" in w
    check "changed" notin w
    # the rest of the row is kept: the hosts still rank first
    let hosted = SystemFacts(system: some(devA), boot: some(devX), pagefiles: some(@[devX]),
                             dump: some(none(string)), host: some(newSeq[string]()))
    let h = guardTarget(probed(target, pin = none(DiskPin)), disks, [], places, hosted,
                        GuardFlags(), tkDisk)
    check "refused (system)" in render(h.error, spelled("", "disk:3"))

suite "the guard over the probe":
  test "a whole disk with a row, a matching pin and clean facts is cleared":
    let c = judged(probed(target))
    check c.isOk
    check c.get.disk.number == target
    check c.get.pin == rowPin

  test "a probe whose pin is not the row's is the target changed":
    check words(judged(probed(target, pin = some(otherPin)))).startsWith("target changed")

  test "a probe with no pin is refused as unread, not as changed":
    let w = words(judged(probed(target, pin = none(DiskPin))))
    check "refused (unread)" in w
    check "its identity pin was not read" in w
    check "changed" notin w

  test "a probe with no device number is refused as unread":
    check "refused (unread)" in words(judged(Probed(kind: obStorageDevice)))

  test "a partition's number is refused as unread":
    check "refused (unread)" in words(judged(probed(target, partition = 1)))

  test "a number with no row is refused as unread":
    check "refused (unread)" in words(judged(probed(7)))

  test "every refusal names the target's spelling":
    for p in [Probed(kind: obStorageDevice), probed(target, partition = 2), probed(7),
              probed(target, pin = none(DiskPin)), probed(target, pin = some(otherPin))]:
      # the target-changed refusal alone closes with its "nothing was written" tail
      # (tests/golden/error-target-changed.txt); the spelling ends every other
      check words(judged(p)).replace("; nothing was written", "").endsWith(": disk:3")

  test "the flags and the places reach the guard":
    var fixed = disk(target)
    fixed.bus = btNvme
    let rows = @[fixed]
    let refused = guardTarget(probed(target), rows, [], places, facts, GuardFlags(), tkDisk)
    check "refused (fixed)" in render(refused.error, spelled("", "disk:3"))
    check guardTarget(probed(target), rows, [], places, facts, GuardFlags(allowFixed: true), tkDisk).isOk
    let onTarget: SourcePlace = [whSource: Place(kind: spFile, device: devA), whTrace: nowhere,
                                 whCwd: nowhere, whImage: nowhere]
    let hit = guardTarget(probed(target), disks, [], onTarget, facts, GuardFlags(), tkDisk)
    check "is on the target disk" in render(hit.error, spelled("", "disk:3"))

# ---- the volume route (RFC-0002 s13a) ----------------------------------------------

const
  extentA = VolumePin(disk: target, off: 0, len: 10)      ## disk(target)'s one volume
  elsewhere = VolumePin(disk: target, off: 4096, len: 10) ## no volume there

func one(p: VolumePin): Option[ProbedExtent] = some(ProbedExtent(kind: peOne, pin: p))

proc volumeProbe(number: uint32 = uint32(target); partition = 1'u32;
                 extent = one(extentA); pin = some(rowPin)): Probed =
  Probed(kind: obStorageDevice, deviceType: fileDeviceDisk,
         deviceNumber: some(DeviceNumber(deviceType: fileDeviceDisk, deviceNumber: number,
                                         partitionNumber: partition)),
         pin: pin, extent: extent)

proc judgedVolume(p: Probed; rows: openArray[DiskInfo] = disks): Result[Clearance, Refusal] =
  guardTarget(p, rows, [], places, facts, GuardFlags(), tkVolume)

suite "the volume join":
  test "a partition's number with its disk's row, an extent at a volume and a pin is that row":
    let c = judgedVolume(volumeProbe())
    check c.isOk
    check c.get.disk.number == target
    check c.get.pin == rowPin
    check c.get.volumes.members.len == 1

  test "a whole disk's number is not a volume: an unread row":
    let w = words(judgedVolume(volumeProbe(partition = 0)))
    check "refused (unread)" in w
    check "not a volume" in w

  test "no device number, no extent, no row at the number, or no volume at the extent: an unread row":
    check "device number was not read" in words(judgedVolume(Probed(kind: obStorageDevice)))
    check "extent was not read" in words(judgedVolume(volumeProbe(extent = none(ProbedExtent))))
    check "disk 7 is not in the inventory" in words(judgedVolume(volumeProbe(number = 7)))
    check "volume was not found on disk 3" in
      words(judgedVolume(volumeProbe(extent = one(elsewhere))))

  test "a volume probe that read no pin is refused as unread, and the hosts still rank first":
    let w = words(judgedVolume(volumeProbe(pin = none(DiskPin))))
    check "refused (unread)" in w
    check "its identity pin was not read" in w
    check "changed" notin w
    let hosted = SystemFacts(system: some(devA), boot: some(devX), pagefiles: some(@[devX]),
                             dump: some(none(string)), host: some(newSeq[string]()))
    let h = guardTarget(volumeProbe(pin = none(DiskPin)), disks, [], places, hosted,
                        GuardFlags(), tkVolume)
    check "refused (system)" in render(h.error, spelled("", "vol:E"))

  test "two volumes claiming one extent is an unread row":
    var twin = disk(target)
    twin.volumes.add VolumeInfo(guidPath: "\\\\?\\Volume{b}\\", device: "\\Device\\HarddiskVolume6",
                                extents: @[(disk: target, off: 0'i64, len: 10'i64)])
    check "volume was not found on disk 3" in words(judgedVolume(volumeProbe(), [twin]))

suite "the guard over a volume probe":
  test "cleared: the disk's pin, the set of that one volume, and its extent":
    let c = judgedVolume(volumeProbe())
    check c.isOk
    check c.get.disk.number == target
    check c.get.pin == rowPin
    let t = c.get.target
    check t.kind == tkVolume
    case t.kind
    of tkVolume:
      check t.extent == extentA
      check t.member.guidPath == "\\\\?\\Volume{a}\\"
    of tkDisk: discard
    check c.get.volumes.disk == target
    check c.get.volumes.members.len == 1
    check c.get.volumes.members[0].guidPath == "\\\\?\\Volume{a}\\"
    check c.get.volumes.members[0].letter == some('E')

  test "a disk target's clearance is the disk kind with the whole set":
    let c = judged(probed(target))
    let t = c.get.target
    check t.kind == tkDisk

  test "the target carries its disk number for both kinds":
    check judged(probed(target)).get.diskNumber == target
    check judgedVolume(volumeProbe()).get.diskNumber == target

  test "a volume asked of a probe with no extent is refused as unread, never the disk's clearance":
    let r = judgedVolume(volumeProbe(extent = none(ProbedExtent)))
    check r.isErr
    check "refused (unread)" in words(r)
    check "the target volume's extent was not read" in words(r)
    check judged(probed(target)).isOk
    check judgedVolume(volumeProbe()).isOk

  test "the disk's refusals apply: a changed pin, a fixed disk, the source on another volume of it":
    check words(judgedVolume(volumeProbe(pin = some(otherPin)))).startsWith("target changed")
    var fixed = disk(target)
    fixed.bus = btNvme
    check "refused (fixed)" in render(judgedVolume(volumeProbe(), [fixed]).error, spelled("", "vol:E"))
    let onTarget: SourcePlace = [whSource: Place(kind: spFile, device: devA), whTrace: nowhere,
                                 whCwd: nowhere, whImage: nowhere]
    let hit = guardTarget(volumeProbe(), disks, [], onTarget, facts, GuardFlags(), tkVolume)
    check "is on the target disk" in render(hit.error, spelled("", "vol:E"))

  test "a volume the probe found spanned is refused as spanned, not as unread":
    let spanned = some(ProbedExtent(kind: peSpanned, count: 2))
    let w = words(judgedVolume(volumeProbe(extent = spanned)))
    check "refused (spanned)" in w
    check "unread" notin w
    # The hosts still rank first, and no row is no row.
    let hosted = SystemFacts(system: some(devA), boot: some(devX), pagefiles: some(@[devX]),
                             dump: some(none(string)), host: some(newSeq[string]()))
    let h = guardTarget(volumeProbe(extent = spanned), disks, [], places, hosted,
                        GuardFlags(), tkVolume)
    check "refused (system)" in render(h.error, spelled("", "vol:E"))
    check "disk 7 is not in the inventory" in
      words(judgedVolume(volumeProbe(number = 7, extent = spanned)))

  test "a source on a sibling volume of the disk does not refuse a volume target":
    var two = disk(target)
    two.volumes.add VolumeInfo(guidPath: "\\\\?\\Volume{b}\\", device: "\\Device\\HarddiskVolume6",
                               mountPoints: @[lit("F:\\")],
                               extents: @[(disk: target, off: 4096'i64, len: 10'i64)])
    let onSibling: SourcePlace = [whSource: Place(kind: spFile, device: "\\Device\\HarddiskVolume6"),
                                  whTrace: nowhere, whCwd: nowhere, whImage: nowhere]
    check guardTarget(volumeProbe(), [two], [], onSibling, facts, GuardFlags(), tkVolume).isOk
    # The whole disk is still the target of a disk write, and a handle on the
    # disk itself is on every volume of it.
    check "is on the target disk" in render(
      guardTarget(probed(target), [two], [], onSibling, facts, GuardFlags(), tkDisk).error,
      spelled("", "disk:3"))
    let onDisk: SourcePlace = [whSource: Place(kind: spDisk, disk: target), whTrace: nowhere,
                               whCwd: nowhere, whImage: nowhere]
    check "is on the target disk" in render(
      guardTarget(volumeProbe(), [two], [], onDisk, facts, GuardFlags(), tkVolume).error,
      spelled("", "vol:E"))

  test "the unread fallbacks are refused as unread, never cleared":
    for p in [Probed(kind: obStorageDevice), volumeProbe(partition = 0), volumeProbe(number = 7),
              volumeProbe(extent = none(ProbedExtent)), volumeProbe(extent = one(elsewhere)),
              volumeProbe(pin = none(DiskPin))]:
      let w = words(judgedVolume(p))
      check "refused (unread)" in w
      check "changed" notin w

  test "the prompt names the volume and its disk; the token is the disk's":
    let c = judgedVolume(volumeProbe()).get
    check token(c) == token(judged(probed(target)).get)
    check targetWords(c) == "volume E: on disk 3"
    check targetWords(judged(probed(target)).get) == "disk 3"
    check promptText(c, 80).endsWith("Type SN to write volume E: on disk 3:\n")
    var noLetter = disk(target)
    noLetter.volumes[0].mountPoints = @[]
    let g = judgedVolume(volumeProbe(), [noLetter]).get
    check targetWords(g) == "volume \\\\?\\Volume{a}\\ on disk 3"
