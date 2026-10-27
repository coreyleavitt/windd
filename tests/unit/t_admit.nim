## The admission table: role x hint x probed kind, every cell.

import std/[options, strutils, unittest]
import vendor/results
import windd/[admit, endpoint, errors, spelling]

const
  devTarget = "device targets are not supported (planned: RFC-0002, safe device writes): X"
  streams = "pipes and character devices are not supported (planned: RFC-0006, streams): X"

proc routeOf(role: Role; hint: Hint; k: ObjectKind): Route =
  let r = admit(role, "X", hint, k)
  doAssert r.isOk, "refused: " & (if r.isErr: r.error.msg else: "")
  r.get

proc refusalOf(role: Role; hint: Hint; k: ObjectKind): string =
  let r = admit(role, "X", hint, k)
  doAssert r.isErr, "admitted as " & $r.get
  r.error.msg

suite "source admission":
  test "the hint does not change a source's route; the probe decides":
    for hint in Hint:
      check routeOf(rSrc, hint, okFile) == rtFile
      check routeOf(rSrc, hint, okAbsent) == rtFile   # fails to open, exit 2
      check routeOf(rSrc, hint, okStorageDevice) == rtDevice
      check refusalOf(rSrc, hint, okNull) == "nul is not a source: X"
      check refusalOf(rSrc, hint, okDirectory) == "source is a directory: X"
      check refusalOf(rSrc, hint, okPipe) == streams
      check refusalOf(rSrc, hint, okCharDevice) == streams

suite "target admission":
  test "a path target follows the probe":
    check routeOf(rDst, hkPath, okFile) == rtFile
    check routeOf(rDst, hkPath, okAbsent) == rtFile
    check routeOf(rDst, hkPath, okNull) == rtNull
    check refusalOf(rDst, hkPath, okStorageDevice) == devTarget
    check refusalOf(rDst, hkPath, okDirectory) == "target is a directory: X"
    check refusalOf(rDst, hkPath, okPipe) == streams
    check refusalOf(rDst, hkPath, okCharDevice) == streams

  test "disk: and vol: targets are refused whatever the probe found":
    for hint in [hkDisk, hkVolume]:
      for k in ObjectKind:
        check refusalOf(rDst, hint, k) == devTarget

  test "the spelling alone refuses a device target, and only a target":
    for hint in [hkDisk, hkVolume]:
      check spellingRefusal(rDst, "X", hint).get.msg == devTarget
      check spellingRefusal(rSrc, "X", hint).isNone
    check spellingRefusal(rDst, "X", hkPath).isNone
    check spellingRefusal(rSrc, "X", hkPath).isNone

  test "the device-target text is one string for both refusals":
    check refusalOf(rDst, hkPath, okStorageDevice) ==
          spellingRefusal(rDst, "X", hkDisk).get.msg

  test "refusals name the spelling the caller gave":
    let r = admit(rDst, "C:\\some dir", hkPath, okDirectory)
    check r.error.msg.endsWith(": C:\\some dir")
