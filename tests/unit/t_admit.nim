## The admission table: role x spelling kind x probed kind, every cell.

import std/[options, strutils, unittest]
import vendor/results
import windd/[admit, endpoint, identity, probetypes, refusal, spelling, win32types]

const
  volTarget = "volume targets are not supported (planned: RFC-0002, safe device writes): X"
  streams = "pipes and character devices are not supported (planned: RFC-0006, streams and images): X"
  fileDeviceDisk = 0x07'u32

proc admitted(k: ObjectKind; spec = esPath): Result[DstRoute, Refusal] =
  admitTarget(Probed(kind: k), spec)

proc srcRouteOf(k: ObjectKind): SrcRoute =
  let r = admitSource(k)
  doAssert r.isOk, "refused: " & (if r.isErr: render(r.error, spelled("X", "X")) else: "")
  r.get

proc dstRouteOf(k: ObjectKind; spec = esPath): DstKind =
  let r = admitted(k, spec)
  doAssert r.isOk, "refused: " & (if r.isErr: render(r.error, spelled("X", "X")) else: "")
  r.get.kind

proc srcRefusalOf(k: ObjectKind): string =
  let r = admitSource(k)
  doAssert r.isErr, "admitted as " & $r.get
  render(r.error, spelled("X", "X"))

proc dstRefusalOf(k: ObjectKind; spec = esPath): string =
  let r = admitted(k, spec)
  doAssert r.isErr, "admitted as " & $r.get.kind
  render(r.error, spelled("X", "X"))

proc device(partition: uint32; deviceType = fileDeviceDisk): Probed =
  Probed(kind: obStorageDevice,
         deviceNumber: some(DeviceNumber(deviceType: deviceType, deviceNumber: 2,
                                         partitionNumber: partition)))

suite "source admission":
  test "the probe decides a source's route":
    check srcRouteOf(obFile) == srFile
    check srcRouteOf(obAbsent) == srFile   # fails to open, exit 2
    check srcRouteOf(obStorageDevice) == srDevice
    check srcRefusalOf(obNull) == "nul is not a source: X"
    check srcRefusalOf(obDirectory) == "source is a directory: X"
    check srcRefusalOf(obPipe) == streams
    check srcRefusalOf(obCharDevice) == streams

suite "target admission":
  test "a target follows the probe":
    check dstRouteOf(obFile) == dsFile
    check dstRouteOf(obAbsent) == dsFile
    check dstRouteOf(obNull) == dsNull
    check dstRefusalOf(obDirectory) == "target is a directory: X"
    check dstRefusalOf(obPipe) == streams
    check dstRefusalOf(obCharDevice) == streams

  test "a file route carries the pin of what the probe saw":
    check admitted(obAbsent).get.pin.seen == pkAbsent
    check admitted(obFile).get.pin.seen == pkUnidentified
    let id = FileIdentity(volume: 7, source: idFileId)
    let pin = admitTarget(Probed(kind: obFile, id: some(id)), esPath).get.pin
    check pin.seen == pkIdentified
    check pin.id.volume == 7

  test "a disk: spelling takes the disk route, whatever the probe read of it (RFC-0002 s9c)":
    check dstRouteOf(obStorageDevice, esDisk) == dsDisk
    check admitTarget(device(0), esDisk).get.kind == dsDisk
    # The guard, not admission, refuses a probe with no number or pin.
    check admitTarget(Probed(kind: obStorageDevice), esDisk).get.kind == dsDisk

  test "a vol: spelling is refused as a volume target, whatever the probe read":
    check dstRefusalOf(obStorageDevice, esVolume) == volTarget
    check render(admitTarget(device(0), esVolume).error, spelled("", "X")) == volTarget

  test "a path spelling is told apart by the device number: a whole disk is a disk":
    check admitTarget(device(0), esPath).get.kind == dsDisk

  test "a path spelling whose device number names a partition is a volume":
    for part in [1'u32, 7, 0xFFFFFFFF'u32]:
      check render(admitTarget(device(part), esPath).error, spelled("", "X")) == volTarget

  test "a path spelling with no device number, or not a disk's, is the disk route (the guard refuses it as unread)":
    check dstRouteOf(obStorageDevice, esPath) == dsDisk
    check admitTarget(device(0, deviceType = 0x02), esPath).get.kind == dsDisk   # a CD-ROM

  test "refusals name the spelling the caller gave":
    let r = admitTarget(Probed(kind: obDirectory), esPath)
    check render(r.error, spelled("", "C:\\some dir")).endsWith(": C:\\some dir")
    let v = admitTarget(Probed(kind: obStorageDevice), esVolume)
    check render(v.error, spelled("", "vol:C")).endsWith(": vol:C")
