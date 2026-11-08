## RFC-0002 s9c: the join of the target's probe to its inventory row, and the
## guard over it. A probe that read a whole disk's number and a pin, with a row,
## reaches `guard` as that row with that pin; every other probe (no number, a
## partition's number, a CD-ROM's, no row, no pin) reaches it as unread and is
## refused, never accepted. Pure: nothing is read from the system.

import std/[options, strutils, unittest]
import vendor/results
import windd/[guard, inventory, openinfo, probetypes, refusal, sysfacts, win32types]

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
  DiskInfo(number: number, bus: btUsb, serial: "SN", size: 100,
           volumes: @[VolumeInfo(guidPath: "\\\\?\\Volume{a}\\", device: devA,
                                 mountPoints: @["E:\\"],
                                 extents: @[(disk: number, off: 0'i64, len: 10'i64)])],
           pin: some(rowPin), attrs: some(DiskAttrs()), pool: some(pkNone))

let disks = @[disk(1), disk(target), disk(5)]

proc probed(number: uint32; partition = 0'u32; deviceType = fileDeviceDisk;
            pin = some(rowPin)): Probed =
  Probed(kind: obStorageDevice, deviceType: deviceType,
         deviceNumber: some(DeviceNumber(deviceType: deviceType, deviceNumber: number,
                                         partitionNumber: partition)),
         pin: pin)

let facts = SystemFacts(system: some(devX), boot: some(devX), pagefiles: some(@[devX]),
                        dump: some(none(string)), host: some(none(string)))
let nowhere = Place(kind: spNone)
let places: SourcePlace = [whSource: nowhere, whTrace: nowhere, whCwd: nowhere, whImage: nowhere]

proc judged(p: Probed): Result[Clearance, Refusal] =
  guardTarget(p, disks, [], places, facts, GuardFlags())

proc words(r: Result[Clearance, Refusal]): string =
  doAssert r.isErr, "cleared"
  render(r.error, spelled("src.bin", "disk:3"))

suite "the join":
  test "a whole disk's number with a row and a pin is that row":
    let row = targetRow(probed(target), disks)
    check row.number == target
    check row.pin == some(rowPin)
    check row.problem == ""
    check row.volumes.len == 1

  test "no device number is an unread row":
    let row = targetRow(Probed(kind: obStorageDevice), disks)
    check row.problem.len > 0
    check row.pin.isNone and row.attrs.isNone and row.pool.isNone

  test "a partition's number is an unread row, never the disk's":
    let row = targetRow(probed(target, partition = 1), disks)
    check row.problem.len > 0
    check row.volumes.len == 0

  test "a CD-ROM's number is an unread row, never the disk with that number":
    let row = targetRow(probed(target, deviceType = fileDeviceCdRom, pin = none(DiskPin)), disks)
    check row.problem.len > 0
    check row.volumes.len == 0

  test "a number with no row is an unread row":
    let row = targetRow(probed(7), disks)
    check row.number == 7
    check "7" in row.problem
    check row.pin.isNone

  test "a row joined by a probe that read no pin has its pin cleared":
    let row = targetRow(probed(target, pin = none(DiskPin)), disks)
    check row.number == target
    check row.pin.isNone
    check row.volumes.len == 1   # the rest of the row is kept: the hosts still rank first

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
      check words(judged(p)).endsWith(": disk:3")

  test "the flags and the places reach the guard":
    var fixed = disk(target)
    fixed.bus = btNvme
    let rows = @[fixed]
    let refused = guardTarget(probed(target), rows, [], places, facts, GuardFlags())
    check "refused (fixed)" in render(refused.error, spelled("", "disk:3"))
    check guardTarget(probed(target), rows, [], places, facts, GuardFlags(allowFixed: true)).isOk
    let onTarget: SourcePlace = [whSource: Place(kind: spFile, device: devA), whTrace: nowhere,
                                 whCwd: nowhere, whImage: nowhere]
    let hit = guardTarget(probed(target), disks, [], onTarget, facts, GuardFlags())
    check "is on the target disk" in render(hit.error, spelled("", "disk:3"))
