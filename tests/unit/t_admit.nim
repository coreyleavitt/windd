## The admission table: role x spelling kind x probed kind, every cell.

import std/[options, strutils, unittest]
import vendor/results
import windd/[admit, endpoint, errors, identity, probetypes, refusal, spelling]

const
  devTarget = "device targets are not supported (planned: RFC-0002, safe device writes): X"
  streams = "pipes and character devices are not supported (planned: RFC-0006, streams and images): X"

proc admitted(k: ObjectKind): Result[DstRoute, Refusal] =
  admitTarget(Probed(kind: k))

proc srcRouteOf(k: ObjectKind): SrcRoute =
  let r = admitSource(k)
  doAssert r.isOk, "refused: " & (if r.isErr: render(r.error, spelled("X", "X")) else: "")
  r.get

proc dstRouteOf(k: ObjectKind): DstKind =
  let r = admitted(k)
  doAssert r.isOk, "refused: " & (if r.isErr: render(r.error, spelled("X", "X")) else: "")
  r.get.kind

proc srcRefusalOf(k: ObjectKind): string =
  let r = admitSource(k)
  doAssert r.isErr, "admitted as " & $r.get
  render(r.error, spelled("X", "X"))

proc dstRefusalOf(k: ObjectKind): string =
  let r = admitted(k)
  doAssert r.isErr, "admitted as " & $r.get.kind
  render(r.error, spelled("X", "X"))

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
    check dstRefusalOf(obStorageDevice) == devTarget
    check dstRefusalOf(obDirectory) == "target is a directory: X"
    check dstRefusalOf(obPipe) == streams
    check dstRefusalOf(obCharDevice) == streams

  test "a file route carries the pin of what the probe saw":
    check admitted(obAbsent).get.pin.seen == pkAbsent
    check admitted(obFile).get.pin.seen == pkUnidentified
    let id = FileIdentity(volume: 7, source: idFileId)
    let pin = admitTarget(Probed(kind: obFile, id: some(id))).get.pin
    check pin.seen == pkIdentified
    check pin.id.volume == 7

  test "the spelling alone refuses a disk: or vol: target, with or without a probe":
    check refusedBySpelling(esDisk) and refusedBySpelling(esVolume)
    check not refusedBySpelling(esPath)
    # The refusal takes no probe result: it is the same whatever the probe of
    # the trace found, or whether it failed.
    check render(deviceTargetRefusal(), spelled("", "X")) == devTarget

  test "one decision: a probed device behind a path spelling gets the same text":
    check dstRefusalOf(obStorageDevice) == devTarget

  test "refusals name the spelling the caller gave":
    let r = admitTarget(Probed(kind: obDirectory))
    check render(r.error, spelled("", "C:\\some dir")).endsWith(": C:\\some dir")
