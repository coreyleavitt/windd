## s17: when the "run from an elevated prompt" hint is added. The token query
## is the pure predicate below; the token query lives in win32error.elevationHintFor.

import std/unittest
import windd/errors

const
  ntDenied = NtStatus(0xC0000022'u32)   # STATUS_ACCESS_DENIED

suite "elevationHintApplies":
  test "access denied on a device endpoint: applies":
    check elevationHintApplies(win32Cause(Win32Code(5)), true)

  test "an NT access denial on a device endpoint: applies (F31)":
    check elevationHintApplies(ntCause("NtQueryInformationFile", ntDenied), true)

  test "access denied on a file endpoint: does not apply":
    check not elevationHintApplies(win32Cause(Win32Code(5)), false)
    check not elevationHintApplies(ntCause("NtQueryInformationFile", ntDenied), false)

  test "other codes on a device: do not apply":
    for code in [0'u32, 2, 3, 19, 32, 33, 87, 1117]:
      check not elevationHintApplies(win32Cause(Win32Code(code)), true)

  test "other statuses on a device: do not apply":
    for status in [NtStatus(0xC00000BB'u32), NtStatus(0xC0000120'u32)]:
      check not elevationHintApplies(ntCause("NtQueryInformationFile", status), true)

  test "each number means a denial only in its own origin, and windd's words are never one":
    check not elevationHintApplies(win32Cause(Win32Code(uint32(ntDenied))), true)
    check not elevationHintApplies(ntCause("NtQueryInformationFile", NtStatus(5)), true)
    check not elevationHintApplies(ownCause("access denied"), true)

suite "rendering the hint":
  test "the normal form is kept and the hint follows the code":
    let e = WinddError(op: opOpen, role: rSrc, endpoint: "\\\\.\\PhysicalDrive3",
                       cause: win32Cause(Win32Code(5), "Access is denied"), hint: elevationHint)
    check $e == "opening source \\\\.\\PhysicalDrive3: Access is denied (error 5); " &
                "run from an elevated prompt"

  test "the hint follows an NTSTATUS the same way":
    let e = WinddError(op: opOpen, role: rSrc, endpoint: "\\\\.\\PhysicalDrive3",
                       cause: ntCause("NtQueryInformationFile", ntDenied), hint: elevationHint)
    check $e == "opening source \\\\.\\PhysicalDrive3: NtQueryInformationFile failed " &
                "(NTSTATUS 0xC0000022); run from an elevated prompt"

  test "no hint, no change":
    let e = WinddError(op: opOpen, role: rSrc, endpoint: "x",
                       cause: win32Cause(Win32Code(5), "Access is denied"))
    check $e == "opening source x: Access is denied (error 5)"
