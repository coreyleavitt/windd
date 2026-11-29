## s17: when the "run from an elevated prompt" hint is added. The token query
## is the pure predicate below; the token query lives in elevation.elevationHintFor.

import std/unittest
import windd/errors, windd/role, windd/uac, windd/guard
import vendor/results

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

const
  allSubsets = [set[Role]({}), {rSrc}, {rDst}, {rSrc, rDst}]
  yesNo = [false, true]

suite "elevatedOf":
  test "only a limited token is not elevated; an unknown one proceeds as elevated":
    check elevatedOf(tkElevated)
    check not elevatedOf(tkLimited)
    check elevatedOf(tkUnknown)

suite "sessionOf":
  test "neither stream a console: no console, whatever the session":
    for sid in [0'u32, 1, 2]:
      for vis in yesNo:
        check sessionOf(false, false, sid, vis) == seNoConsole

  test "the three console vectors":
    check sessionOf(true, false, 1, true) == seInteractive    # 2>NUL alone
    check sessionOf(false, true, 1, true) == seInteractive    # <NUL alone
    check sessionOf(false, false, 1, true) == seNoConsole     # both

  test "with a console: session 0 or an invisible window station has no desktop":
    for si in yesNo:
      for se in yesNo:
        if si or se:
          check sessionOf(si, se, 0, true) == seNoDesktop
          check sessionOf(si, se, 0, false) == seNoDesktop
          check sessionOf(si, se, 1, false) == seNoDesktop
          check sessionOf(si, se, 1, true) == seInteractive
          check sessionOf(si, se, 7, true) == seInteractive

suite "recourse":
  test "every origin, policy and session, rows tried in order":
    for origin in RunOrigin:
      for policy in ElevatePolicy:
        for session in Session:
          let r = recourse(origin, policy, session)
          if origin == orRelaunched:
            check r.isErr and r.error == dnyRelaunched
          elif policy == epDeny:
            check r.isErr and r.error == dnySwitch
          else:
            case session
            of seNoConsole: check r.isErr and r.error == dnyNoConsole
            of seNoDesktop: check r.isErr and r.error == dnyNoDesktop
            of seInteractive: check r.isOk

suite "elevation":
  test "every token, every subset of needs, both recourse outcomes":
    for token in TokenState:
      for ns in allSubsets:
        for why in Denied:
          for rec in [Result[void, Denied].ok(), Result[void, Denied].err(why)]:
            let v = elevation(ns, token, rec)
            if token != tkLimited or ns == {}:
              check v.kind == evProceed
            elif rec.isErr:
              check v.kind == evDenied
              check v.why == why
              check v.about == (if rDst in ns: rDst else: rSrc)
            else:
              check v.kind == evRelaunch

suite "aboutOf":
  test "the target when it needs rights, else the source":
    check aboutOf({rDst}) == rDst
    check aboutOf({rSrc, rDst}) == rDst
    check aboutOf({rSrc}) == rSrc

suite "needs":
  test "every token and every SideNeed combination":
    func side(bits: int): SideNeed =
      SideNeed(device: (bits and 1) != 0, probeDenied: (bits and 2) != 0,
               opens: (bits and 4) != 0)
    for token in TokenState:
      for sb in 0 ..< 8:
        for db in 0 ..< 8:
          let src = side(sb)
          let dst = side(db)
          var want: set[Role]
          if token == tkLimited:
            if dst.device: want.incl rDst
            if src.device and (src.probeDenied or not src.opens): want.incl rSrc
          check needs(token, src, dst) == want

suite "relaunchable":
  test "only a limited token, a user run that may ask, in an interactive session":
    for token in TokenState:
      for origin in RunOrigin:
        for policy in ElevatePolicy:
          for session in Session:
            check relaunchable(token, origin, policy, session) ==
              (token == tkLimited and origin == orUser and policy == epAsk and
               session == seInteractive)

suite "answerable":
  test "--yes or a console stdin answers; neither does not":
    check answerable(true, false)
    check answerable(false, true)
    check answerable(true, true)
    check not answerable(false, false)
