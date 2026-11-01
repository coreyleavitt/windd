## L4 (F83): the construction of a stop signal is checked where it is made.
##
##  - `stopSignal()` before `initInterrupt` has made the event is a programming
##    error (a signal that can never wake a wait, handed to code that blocks on
##    it), not a quiet wake-less value;
##  - `initStop`'s assertion names what it checks: a signal needs its flag.
##
## RFC-0007 s30a (F97): the region and the shield are the signal's, and each is
## held to what the handler reads of it. That the handler then cancels or does
## not is t_interrupt_handler's.
##
## This file must not call initInterrupt before the first test: the first
## test is the "before init" state of the process.

import std/[atomics, strutils, unittest]
import windd/[interrupt, stop, win32]
import ../support/teststop

var unregionedFlag: Atomic[bool]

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
    initInterrupt(ThreadHandle(me))
    check stopSignal().hasWake
    interruptDone()

suite "the region and the shield":
  proc mayCancelNow(r: var Region): bool =
    locked(r): result = r.mayCancel

  proc signalOn(r: var Region; flag: var Atomic[bool]): StopSignal =
    initRegion(r)
    initStop(addr flag, region = addr r)

  test "the handler may cancel only inside the region and outside every shield":
    var r: Region
    var flag: Atomic[bool]
    let sig = signalOn(r, flag)
    check not mayCancelNow(r)
    cancellable(sig):
      check mayCancelNow(r)
      sig.shielded(outer):
        check not mayCancelNow(r)
        sig.shielded(inner):
          check not mayCancelNow(r)
        check not mayCancelNow(r)     # one shield is still open
      check mayCancelNow(r)
    check not mayCancelNow(r)

  test "a Defect through a scope still closes it":
    var r: Region
    var flag: Atomic[bool]
    let sig = signalOn(r, flag)
    try:
      cancellable(sig):
        sig.shielded(quiet):
          raise newException(AssertionDefect, "test defect")
    except AssertionDefect:
      discard
    check not sig.isShielded
    check not mayCancelNow(r)

  test "isShielded is true for exactly the shield's scope":
    let ts = newTestStop()
    check not ts.sig.isShielded
    ts.sig.shielded(quiet):
      check ts.sig.isShielded
    check not ts.sig.isShielded

  test "`quiet` carries no stop, whatever the signal says":
    let ts = newTestStop()
    ts.trigger()
    ts.sig.shielded(quiet):
      check ts.sig.stopped
      check not quiet.stopped
      check not quiet.hasWake
      check not quiet.isShielded      # it has no region of its own

  test "a signal with no region runs its scopes and has no shield":
    for sig in [noStop(), initStop(addr unregionedFlag)]:
      var ran = 0
      cancellable(sig):
        sig.shielded(quiet):
          check not sig.isShielded
          inc ran
      check ran == 1
