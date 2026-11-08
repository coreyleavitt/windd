## s17: when the "run from an elevated prompt" hint is added. The token query
## is the pure predicate below; the token query lives in elevation.elevationHintFor.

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

import windd/elevation

proc yes(): bool {.nimcall, raises: [].} = true
proc no(): bool {.nimcall, raises: [].} = false
proc neverAsked(): bool {.nimcall, raises: [].} = raise newException(Defect, "token asked")

suite "withWriteHint (s9d)":
  let denied = win32Cause(errAccessDenied, "Access is denied")
  let open = WinddError(op: opOpen, role: rDst, cause: denied)

  test "an elevated refused open gains the policy hint; a non-elevated one is left to the elevation hint":
    check withWriteHint(open, true, true, yes).hint == removableWritePolicyHint
    check withWriteHint(open, true, true, no).hint == ""

  test "an existing hint is kept":
    var h = open
    h.hint = elevationHint
    check withWriteHint(h, true, true, yes).hint == elevationHint

  test "the token is asked only for an access-denied open":
    let w = WinddError(op: opWrite, role: rDst, cause: denied)
    check withWriteHint(w, true, true, neverAsked).hint == controlledFolderAccessHint
    let p = WinddError(op: opWrite, role: rDst, cause: win32Cause(errWriteProtect))
    check withWriteHint(p, true, false, neverAsked).hint == writeProtectHint
    check withWriteHint(w, false, true, neverAsked).hint == ""
