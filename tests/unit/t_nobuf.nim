## s19: the pure fallback rule and the wording of its notice.

import std/[strutils, unittest]
import windd/[endpoint, nobuf]

suite "fallback rule":
  test "open and probe fall back on 87 and 50 only":
    for phase in [phOpen, phProbe]:
      check fallsBack(87'u32, phase)
      check fallsBack(50'u32, phase)
      for code in [0'u32, 2, 3, 5, 32, 38, 112, 1117, 1784]:
        check not fallsBack(code, phase)

  test "a failure during the transfer never falls back":
    for code in [87'u32, 50, 5, 0, 1117]:
      check not fallsBack(code, phTransfer)

suite "direct refusal":
  test "names the operand of the role and keeps the system reason":
    check directRefusal(rSrc, "The parameter is incorrect") ==
      "the filesystem refused unbuffered I/O, which iflag=direct requires: " &
      "The parameter is incorrect"
    check directRefusal(rDst, "x").startsWith(
      "the filesystem refused unbuffered I/O, which oflag=direct requires")
    check directRefusal(rDst, "") ==
      "the filesystem refused unbuffered I/O, which oflag=direct requires"

suite "notice":
  test "names the role, the spelling and the reason":
    check bufferedNotice(rDst, r"D:\x.img", "The parameter is incorrect") ==
      r"windd: target D:\x.img was opened buffered (the filesystem refused " &
      "unbuffered I/O: The parameter is incorrect)"
    check bufferedNotice(rSrc, "s.bin", "The request is not supported").startsWith(
      "windd: source s.bin was opened buffered")
