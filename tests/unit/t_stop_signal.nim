## L4 (F83): the construction of a stop signal is checked where it is made.
##
##  - `stopSignal()` before `initInterrupt` has made the event is a programming
##    error (a signal that can never wake a wait, handed to code that blocks on
##    it), not a quiet wake-less value;
##  - `initStop`'s assertion names what it checks: a signal needs its flag.
##
## This file must not call initInterrupt before the first test: the first
## test is the "before init" state of the process.

import std/[strutils, unittest]
import windd/[interrupt, stop, win32]

suite "constructing a stop signal":
  test "stopSignal before initInterrupt is refused with its reason":
    var msg = ""
    try:
      discard stopSignal()
    except AssertionDefect as e:
      msg = e.msg
    check "initInterrupt" in msg

  test "initStop without a flag says a signal needs its flag":
    var msg = ""
    try:
      discard initStop(nil)
    except AssertionDefect as e:
      msg = e.msg
    check "needs its flag" in msg
    check "wake" notin msg                  # the old text blamed a wake that is optional

  test "after initInterrupt the signal has a wake":
    var me: Handle
    let p = getCurrentProcess()
    doAssert duplicateHandle(p, getCurrentThread(), p, addr me, 0, 0,
                             DUPLICATE_SAME_ACCESS) != 0
    initInterrupt(me)
    check stopSignal().hasWake
    interruptDone()
