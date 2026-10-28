## The admission table: role x hint x probed kind, every cell.

import std/[options, strutils, unittest]
import vendor/results
import windd/[admit, endpoint, errors, spelling]

const
  devTarget = "device targets are not supported (planned: RFC-0002, safe device writes): X"
  streams = "pipes and character devices are not supported (planned: RFC-0006, streams): X"

proc srcRouteOf(k: ObjectKind): SrcRoute =
  let r = admitSource("X", k)
  doAssert r.isOk, "refused: " & (if r.isErr: r.error.msg else: "")
  r.get

proc dstRouteOf(k: ObjectKind): DstRoute =
  let r = admitTarget("X", hkPath, some(k))
  doAssert r.isOk, "refused: " & (if r.isErr: r.error.msg else: "")
  r.get

proc srcRefusalOf(k: ObjectKind): string =
  let r = admitSource("X", k)
  doAssert r.isErr, "admitted as " & $r.get
  r.error.msg

proc dstRefusalOf(k: ObjectKind): string =
  let r = admitTarget("X", hkPath, some(k))
  doAssert r.isErr, "admitted as " & $r.get
  r.error.msg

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

  test "the spelling alone refuses a disk: or vol: target, with or without a probe":
    check refusedBySpelling(hkDisk) and refusedBySpelling(hkVolume)
    check not refusedBySpelling(hkPath)
    for hint in [hkDisk, hkVolume]:
      # absent (refused before any probe, or the trace probe failed) ...
      check admitTarget("X", hint, none(ObjectKind)).error.msg == devTarget
      # ... or present, whatever the probe found: the spelling already decided.
      for k in ObjectKind:
        let r = admitTarget("X", hint, some(k))
        check r.isErr
        check r.error.msg == devTarget

  test "one decision: a probed device behind a path spelling gets the same text":
    check dstRefusalOf(okStorageDevice) == devTarget

  test "refusals name the spelling the caller gave":
    let r = admitTarget("C:\\some dir", hkPath, some(okDirectory))
    check r.error.msg.endsWith(": C:\\some dir")
