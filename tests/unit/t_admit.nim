## The admission table: role x spelling kind x probed kind, every cell.

import std/[options, strutils, unittest]
import vendor/results
import windd/[admit, endpoint, identity, probetypes, refusal, spelling]

const
  devTarget = "device targets are not supported (planned: RFC-0002, safe device writes): X"
  streams = "pipes and character devices are not supported (planned: RFC-0006, streams): X"

proc admitted(k: ObjectKind): Result[DstRoute, Refusal] =
  admitTarget("X", Probed(kind: k))

proc srcRouteOf(k: ObjectKind): SrcRoute =
  let r = admitSource("X", k)
  doAssert r.isOk, "refused: " & (if r.isErr: render(r.error) else: "")
  r.get

proc dstRouteOf(k: ObjectKind): DstKind =
  let r = admitted(k)
  doAssert r.isOk, "refused: " & (if r.isErr: render(r.error) else: "")
  r.get.kind

proc srcRefusalOf(k: ObjectKind): string =
  let r = admitSource("X", k)
  doAssert r.isErr, "admitted as " & $r.get
  render(r.error)

proc dstRefusalOf(k: ObjectKind): string =
  let r = admitted(k)
  doAssert r.isErr, "admitted as " & $r.get.kind
  render(r.error)

suite "source admission":
  test "the probe decides a source's route":
    check srcRouteOf(okFile) == srFile
    check srcRouteOf(okAbsent) == srFile   # fails to open, exit 2
    check srcRouteOf(okStorageDevice) == srDevice
    check srcRefusalOf(okNull) == "nul is not a source: X"
    check srcRefusalOf(okDirectory) == "source is a directory: X"
    check srcRefusalOf(okPipe) == streams
    check srcRefusalOf(okCharDevice) == streams

suite "target admission":
  test "a target follows the probe":
    check dstRouteOf(okFile) == dsFile
    check dstRouteOf(okAbsent) == dsFile
    check dstRouteOf(okNull) == dsNull
    check dstRefusalOf(okStorageDevice) == devTarget
    check dstRefusalOf(okDirectory) == "target is a directory: X"
    check dstRefusalOf(okPipe) == streams
    check dstRefusalOf(okCharDevice) == streams

  test "a file route carries the pin of what the probe saw":
    check admitted(okAbsent).get.pin.seen == pkAbsent
    check admitted(okFile).get.pin.seen == pkUnidentified
    let id = FileIdentity(volume: 7, source: idFileId)
    let pin = admitTarget("X", Probed(kind: okFile, id: some(id))).get.pin
    check pin.seen == pkIdentified
    check pin.id.volume == 7

  test "the spelling alone refuses a disk: or vol: target, with or without a probe":
    check refusedBySpelling(esDisk) and refusedBySpelling(esVolume)
    check not refusedBySpelling(esPath)
    # The refusal takes no probe result: it is the same whatever the probe of
    # the trace found, or whether it failed.
    check render(deviceTargetRefusal("X")) == devTarget

  test "one decision: a probed device behind a path spelling gets the same text":
    check dstRefusalOf(okStorageDevice) == devTarget

  test "refusals name the spelling the caller gave":
    let r = admitTarget("C:\\some dir", Probed(kind: okDirectory))
    check render(r.error).endsWith(": C:\\some dir")
