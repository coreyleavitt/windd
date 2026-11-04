## The words of every admit and spelling refusal, pinned as literals: what the
## user reads is the contract, and the reasons behind them are data that
## `render` turns into these words. Plan refusals are t_plan_refusal_text's.

import std/[strutils, unittest]
import vendor/results
import windd/[admit, errors, probetypes, refusal, spelling]

const
  streams = "pipes and character devices are not supported (planned: RFC-0006, streams and images): X"

proc sourceRefusal(k: ObjectKind): string =
  let r = admitSource(k)
  doAssert r.isErr
  render(r.error, spelled("X", "X"))

proc targetRefusal(k: ObjectKind): string =
  let r = admitTarget(Probed(kind: k))
  doAssert r.isErr
  render(r.error, spelled("X", "X"))

proc spellingRefusal(s: string): string =
  let r = classify(s)
  doAssert r.isErr
  render(aboutSide(r.error, rSrc), spelled(s, ""))

suite "admission refusals read as they always have":
  test "a source":
    check sourceRefusal(obNull) == "nul is not a source: X"
    check sourceRefusal(obDirectory) == "source is a directory: X"
    check sourceRefusal(obPipe) == streams
    check sourceRefusal(obCharDevice) == streams

  test "a target":
    check targetRefusal(obStorageDevice) ==
      "device targets are not supported (planned: RFC-0002, safe device writes): X"
    check render(deviceTargetRefusal(), spelled("", "disk:1")) ==
      "device targets are not supported (planned: RFC-0002, safe device writes): disk:1"
    check targetRefusal(obDirectory) == "target is a directory: X"
    check targetRefusal(obPipe) == streams
    check targetRefusal(obCharDevice) == streams

suite "spelling refusals read as they always have":
  test "each malformed spelling":
    check spellingRefusal("-") ==
      "'-' (standard streams) is not supported yet (planned: RFC-0006, streams and images)"
    check spellingRefusal("disk:x") ==
      "bad disk number in 'disk:x' (expected disk:N, e.g. disk:0)"
    check spellingRefusal("DISK:12345") ==
      "bad disk number in 'DISK:12345' (expected disk:N, e.g. disk:0)"
    check spellingRefusal("vol:CD") ==
      "bad volume in 'vol:CD' (expected vol:X, vol:X: or vol:{GUID})"
    check spellingRefusal("c:") ==
      "'c:' is a drive-relative path on Windows, not the volume; use vol:C for the volume"

suite "a refusal names its operand by its role, and only so":
  test "the spelling is the role's side, inline or appended":
    for why in [Why(kind: wBadDisk), Why(kind: wTargetChanged), Why(kind: wSourceDirectory)]:
      let onSrc = render(aboutSide(why, rSrc), spelled("S", "D"))
      let onDst = render(aboutSide(why, rDst), spelled("S", "D"))
      check "S" in onSrc and "D" notin onSrc
      check "D" in onDst and "S" notin onDst
