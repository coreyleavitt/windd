## s17: when the "run from an elevated prompt" hint is added. The token query
## is the pure predicate below; the token query lives in win32error.elevationHintFor.

import std/unittest
import windd/errors

suite "elevationHintApplies":
  test "access denied on a device endpoint: applies":
    check elevationHintApplies(5, true)

  test "access denied on a file endpoint: does not apply":
    check not elevationHintApplies(5, false)

  test "other codes on a device: do not apply":
    for code in [0'u32, 2, 3, 19, 32, 33, 87, 1117]:
      check not elevationHintApplies(code, true)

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
