## RFC-0009 B6 and B7: the sudo state from the registry and the exe, the advice
## lines, the denial and launch-failure words, and the two carriers. Pure.

import std/unittest
import windd/[errors, role, sudoadvice, uac]

proc state(exe: bool; policy, setting: RegRead): SudoState =
  sudoStateOf(exe, policy, setting)

suite "sudoStateOf (microsoft/sudo get_allowed_mode)":
  test "no sudo.exe is absent, whatever the registry says":
    check state(false, rrAbsent, rrValue(3)) == ssAbsent
    check state(false, rrValue(0), rrAbsent) == ssAbsent
    check state(false, rrFailed, rrFailed) == ssAbsent

  test "the setting maps 0 to 3 onto the four modes when the policy is absent":
    check state(true, rrAbsent, rrValue(0)) == ssDisabled
    check state(true, rrAbsent, rrValue(1)) == ssNewWindow
    check state(true, rrAbsent, rrValue(2)) == ssInputClosed
    check state(true, rrAbsent, rrValue(3)) == ssInline

  test "a setting above 3 is clamped to 3":
    check state(true, rrAbsent, rrValue(4)) == ssInline
    check state(true, rrAbsent, rrValue(high(uint32))) == ssInline

  test "an absent setting is disabled, with or without a policy":
    check state(true, rrAbsent, rrAbsent) == ssDisabled
    check state(true, rrValue(3), rrAbsent) == ssDisabled

  test "an unreadable setting is disabled":
    check state(true, rrAbsent, rrFailed) == ssDisabled

  test "the policy is a cap: the mode is the minimum of the two":
    check state(true, rrValue(1), rrValue(3)) == ssNewWindow
    check state(true, rrValue(2), rrValue(3)) == ssInputClosed
    check state(true, rrValue(3), rrValue(1)) == ssNewWindow
    check state(true, rrValue(3), rrValue(3)) == ssInline
    check state(true, rrValue(9), rrValue(3)) == ssInline   # clamped to 3 first
    check state(true, rrValue(1), rrValue(9)) == ssNewWindow

  test "a policy of 0 is disabled by policy, over any setting":
    check state(true, rrValue(0), rrValue(3)) == ssPolicyOff
    check state(true, rrValue(0), rrAbsent) == ssPolicyOff
    check state(true, rrValue(0), rrValue(0)) == ssPolicyOff

  test "any other failure to read the policy is disabled by policy":
    check state(true, rrFailed, rrValue(3)) == ssPolicyOff
    check state(true, rrFailed, rrAbsent) == ssPolicyOff

const
  plain = "windd if=disk:2 of=out.img"
  pasteable = "sudo windd if=disk:2 of=out.img"
  fallback = "run the same command with `sudo` in front"
  enableOnce = "from an elevated prompt run \"sudo config --enable normal\" once"

suite "sudoAdvice":
  test "inline: the pasteable command":
    check sudoAdvice(ssInline, plain) == @["run: " & pasteable]

  test "new window and input closed: the mode cannot take the confirmation":
    for s in [ssNewWindow, ssInputClosed]:
      check sudoAdvice(s, plain) == @[
        "sudo for Windows is on, but its mode cannot take the confirmation",
        enableOnce & ", then \"" & pasteable & "\", or pass --yes"]

  test "disabled: installed but off":
    check sudoAdvice(ssDisabled, plain) == @[
      "sudo for Windows is installed but off", enableOnce]

  test "policy off and absent say to run from an elevated prompt, with no command":
    check sudoAdvice(ssPolicyOff, plain) == @[
      "sudo for Windows is disabled by policy; run windd from an elevated prompt"]
    check sudoAdvice(ssAbsent, plain) == @["run windd from an elevated prompt"]

  test "the invocation of the allowlist is pasteable: .\\windd.exe as invoked":
    check sudoAdvice(ssInline, ".\\windd.exe if=C:\\a\\b.img of=disk:2 bs=1M") ==
      @["run: sudo .\\windd.exe if=C:\\a\\b.img of=disk:2 bs=1M"]
    check sudoAdvice(ssInline, "windd a-b_c.d:e\\f/g=h+i") ==
      @["run: sudo windd a-b_c.d:e\\f/g=h+i"]

  test "a character off the allowlist makes the plain-words branch":
    for bad in ["windd \"my file\" of=disk:2", "windd if=a&b", "windd if=a|b",
                "windd if=a^b", "windd if=%TMP%", "windd <in", "windd >out",
                "windd (x", "windd a;b", "windd 'x'", "windd $x", "windd \xC3\xA9"]:
      check sudoAdvice(ssInline, bad) == @[fallback]
      check sudoAdvice(ssNewWindow, bad) == @[
        "sudo for Windows is on, but its mode cannot take the confirmation",
        enableOnce & ", then " & fallback & ", or pass --yes"]

  test "an empty invocation is not a pasteable command":
    check sudoAdvice(ssInline, "") == @[fallback]

  test "the states that print no command ignore the invocation":
    check sudoAdvice(ssAbsent, "windd &") == @["run windd from an elevated prompt"]
    check sudoAdvice(ssDisabled, "windd &") == @[
      "sudo for Windows is installed but off", enableOnce]

suite "denialWords":
  test "one reason per Denied":
    check denialWords(dnySwitch) == "elevation is turned off for this run"
    check denialWords(dnyNoConsole) ==
      "this session has no console to approve the prompt at"
    check denialWords(dnyNoDesktop) ==
      "this session has no visible desktop to show the approval prompt on"
    check denialWords(dnyRelaunched) ==
      "the elevated run did not receive administrator rights"

suite "launchFailureWords":
  test "the four codes and the rest":
    check launchFailureWords(1223) == "the elevation prompt was declined"
    check launchFailureWords(1260) ==
      "a software restriction or AppLocker policy blocked the elevation"
    check launchFailureWords(225) == "an antivirus program blocked the file"
    check launchFailureWords(8235) ==
      "the policy that elevates only signed and validated executables blocked " &
      "it; windd.exe is unsigned"
    check launchFailureWords(5) == "the elevation could not start (error 5)"
    check launchFailureWords(0) == "the elevation could not start (error 0)"

  test "a 1223 refused by policy has its own words; other codes ignore the flag":
    check launchFailureWords(1223, policyRefused = true) ==
      "the elevation was refused by policy without a prompt " &
      "(ConsentPromptBehaviorUser=0 denies a standard user's elevation requests)"
    check launchFailureWords(1223, policyRefused = false) == launchFailureWords(1223)
    check launchFailureWords(1260, policyRefused = true) == launchFailureWords(1260)

suite "the carriers":
  test "a denial is an open failure, exit 2, with the reason then the advice":
    var e = deniedError(rDst, dnySwitch, sudoAdvice(ssInline, plain))
    check failureClass(e) == ecOpen
    check exitCode(failureClass(e)) == 2
    check e.op == opOpen
    check e.role == rDst
    check e.cause.origin == oOwn
    check e.cause.text == "needs administrator rights"
    e.endpoint = "disk:2"
    check $e == "opening target disk:2: needs administrator rights; " &
                "elevation is turned off for this run\n  run: " & pasteable

  test "a denial about the source names the source":
    let e = deniedError(rSrc, dnyNoConsole, @[])
    check e.role == rSrc
    check $e == "opening source: needs administrator rights; " &
                "this session has no console to approve the prompt at"

  test "a launch failure carries its Win32 code, exit 2":
    let e = launchError(rDst, 1223, @[])
    check failureClass(e) == ecOpen
    check e.op == opOpen
    check e.role == rDst
    check e.cause.origin == oWin32
    check e.cause.code == Win32Code(1223)
    check $e == "opening target: the elevation prompt was declined (error 1223)"

  test "a policy refusal keeps the Win32 code 1223 beside its words":
    let e = launchError(rDst, 1223, @[], policyRefused = true)
    check e.cause.origin == oWin32
    check e.cause.code == Win32Code(1223)
    check $e == "opening target: the elevation was refused by policy without a prompt " &
                "(ConsentPromptBehaviorUser=0 denies a standard user's elevation requests) " &
                "(error 1223)"

  test "an unlisted launch code states its code once, in windd's words":
    let e = launchError(rSrc, 5, @["run windd from an elevated prompt"])
    check failureClass(e) == ecOpen
    check e.cause.origin == oOwn
    check $e == "opening source: the elevation could not start (error 5); " &
                "run windd from an elevated prompt"
