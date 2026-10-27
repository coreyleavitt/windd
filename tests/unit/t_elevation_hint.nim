## s17: when the "run from an elevated prompt" hint is added. The token query
## is injected, so the truth table runs without a token.

import std/unittest
import windd/errors

var asked = 0

proc tokenIs(v: bool): proc (): bool =
  result = proc (): bool =
    inc asked
    v

suite "wantsElevationHint":
  setup:
    asked = 0

  test "access denied on a device under a non-elevated token: hint":
    check wantsElevationHint(5, true, tokenIs(false))

  test "access denied on a device under an elevated token: no hint":
    check not wantsElevationHint(5, true, tokenIs(true))

  test "access denied on a file endpoint: no hint, whatever the token":
    check not wantsElevationHint(5, false, tokenIs(false))
    check not wantsElevationHint(5, false, tokenIs(true))

  test "other codes on a device: no hint":
    for code in [0'u32, 2, 3, 19, 32, 33, 87, 1117]:
      check not wantsElevationHint(code, true, tokenIs(false))

  test "the token is queried only when the other two conditions hold":
    discard wantsElevationHint(2, true, tokenIs(false))
    discard wantsElevationHint(5, false, tokenIs(false))
    check asked == 0
    discard wantsElevationHint(5, true, tokenIs(false))
    check asked == 1

suite "rendering the hint":
  test "the normal form is kept and the hint follows the code":
    let e = WinddError(op: opOpen, role: rSrc, endpoint: "\\\\.\\PhysicalDrive3",
                       code: 5, msg: "Access is denied", hint: elevationHint)
    check $e == "opening source \\\\.\\PhysicalDrive3: Access is denied (error 5); " &
                "run from an elevated prompt"

  test "no hint, no change":
    let e = WinddError(op: opOpen, role: rSrc, endpoint: "x", code: 5,
                       msg: "Access is denied")
    check $e == "opening source x: Access is denied (error 5)"
