## RFC-0009 s4a (B4): the child's watcher. `watchStops` takes the duplicated parent
## stop event and the parent process handle and waits on them with a quit event of
## its own. The event or the parent's death raises the ordinary stop (an
## interrupt, with the source recorded); quit ends the watcher with no stop. The
## watcher leaves `handling` alone, so its stop never counts as a press the next
## one overrides. A press latched before registration is honoured by the
## synchronous check. The watcher owns its handles and closes them after the join.
##
## The parent handle and the event are stood in for by events the test makes: any
## waitable handle serves for what the watcher waits on, and a closed one is
## observable by a failed wait. Every wait is bounded.

import std/[atomics, importutils, unittest]
import vendor/results
import windd/[attach, stop, stopkind, stopwait, win32, win32own]
import windd/interrupt {.all.}
import ../support/press

privateAccess(Interrupt)

const boundMs = 5000'u32

proc ownThreadHandle(): ThreadHandle =
  let me = getCurrentProcess()
  doAssert duplicateHandle(me, getCurrentThread(), me, addr result, 0, 0,
                           DUPLICATE_SAME_ACCESS) != 0

proc anEvent(): EventHandle =
  result = createEventW(nil, 1, 0, nil)
  doAssert pointer(result) != nil

proc stoppedWithin(): bool = waitAny([stopSignal().waitable], boundMs) == 0

suite "the watcher raises the ordinary stop":
  test "the parent's death is an interrupt whose source is parent-death":
    initInterrupt(ownThreadHandle())
    let parent = anEvent()
    let ev = anEvent()
    check watchStops(mintAttachedHandles(OpenedProcess(pointer(parent)), ev)).isOk
    check not stopSignal().stopped
    discard setEvent(parent)
    check stoppedWithin()
    check stopSignal().kind == skInterrupt
    check stopVia() == svParentDeath
    check not state.handling.load()
    interruptDone()

  test "the parent's event is an interrupt whose source is parent-event":
    initInterrupt(ownThreadHandle())
    let parent = anEvent()
    let ev = anEvent()
    check watchStops(mintAttachedHandles(OpenedProcess(pointer(parent)), ev)).isOk
    discard setEvent(ev)
    check stoppedWithin()
    check stopSignal().kind == skInterrupt
    check stopVia() == svParentEvent
    check not state.handling.load()
    interruptDone()

  test "quit ends the watcher with no stop":
    initInterrupt(ownThreadHandle())
    check watchStops(mintAttachedHandles(OpenedProcess(pointer(anEvent())), anEvent())).isOk
    interruptDone()
    check not stopSignal().stopped
    check stopVia() == svNone

  test "the event never trips the hard-kill override: the first press after it is handled":
    initInterrupt(ownThreadHandle())
    let ev = anEvent()
    check watchStops(mintAttachedHandles(OpenedProcess(pointer(anEvent())), ev)).isOk
    discard setEvent(ev)
    check stoppedWithin()
    var p: Press
    pressAsync(addr p, CTRL_C_EVENT)
    # a first press drives and holds until the main thread is done: it has not returned FALSE
    let w = waitForSingleObject(waitable(p.done), 200)
    check w == WAIT_TIMEOUT
    release(addr p)
    check p.result.load() == 1

  test "a source that was up before registration is honoured at once":
    for which in 0 .. 1:
      initInterrupt(ownThreadHandle())
      let parent = anEvent()
      let ev = anEvent()
      discard setEvent(if which == 0: ev else: parent)
      check watchStops(mintAttachedHandles(OpenedProcess(pointer(parent)), ev)).isOk
      # no wait: the registration's own check raised it
      check stopSignal().stopped
      check stopVia() == (if which == 0: svParentEvent else: svParentDeath)
      interruptDone()

  test "the watcher closes both handles after the join":
    initInterrupt(ownThreadHandle())
    let parent = anEvent()
    let ev = anEvent()
    check watchStops(mintAttachedHandles(OpenedProcess(pointer(parent)), ev)).isOk
    check waitForSingleObject(Waitable(pointer(parent)), 0) == WAIT_TIMEOUT
    interruptDone()
    check waitForSingleObject(Waitable(pointer(parent)), 0) == WAIT_FAILED
    check waitForSingleObject(Waitable(pointer(ev)), 0) == WAIT_FAILED

  test "the console's first press is the source console":
    initInterrupt(ownThreadHandle())
    var p: Press
    pressAsync(addr p, CTRL_C_EVENT)
    check stoppedWithin()
    check stopVia() == svConsole
    release(addr p)
