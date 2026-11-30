## RFC-0009 s4a (B4): the parent yields its stop to the elevated child. `yieldStop`
## puts the handler in waiter mode and mints the `Yielded` the relaunch carries; a
## stop already latched is an err (no launch, exit 4). In waiter mode the handler
## raises the stop and returns at once (TRUE for Ctrl+C and Ctrl+Break, FALSE for a
## close) without the cancel and wake rounds, and never reaches the `handling`
## hard-kill override.
##
## Presses run on their own threads, as the system runs the real handler, and every
## wait is bounded, so a regression fails red instead of hanging.

import std/[atomics, importutils, unittest]
import vendor/results
import windd/[stop, stopwait, win32, win32own]
import windd/interrupt {.all.}
import ../support/press

privateAccess(Interrupt)

const boundMs = 5000'u32

proc ownThreadHandle(): ThreadHandle =
  let me = getCurrentProcess()
  doAssert duplicateHandle(me, getCurrentThread(), me, addr result, 0, 0,
                           DUPLICATE_SAME_ACCESS) != 0

suite "yieldStop":
  test "a press latched before it is a stop: err, and no waiter mode":
    initInterrupt(ownThreadHandle())
    var p: Press
    pressAsync(addr p, CTRL_C_EVENT)
    check waitAny([stopSignal().waitable], boundMs) == 0
    check yieldStop().isErr
    release(addr p)
    check p.result.load() == 1

  test "with no press it is ok and carries the process's stop event":
    initInterrupt(ownThreadHandle())
    let y = yieldStop()
    check y.isOk
    check pointer(y.get.stopEvent) == pointer(stopSignal().waitable)
    check not stopSignal().stopped
    interruptDone()

proc yielded() =
  ## Initialise and yield: the state a parent is in while it waits for the child.
  initInterrupt(ownThreadHandle())
  doAssert yieldStop().isOk

proc pressed(kind: uint32; p: var Press): bool =
  ## Press on a thread of its own and take the handler's answer. In waiter mode
  ## it returns at once; a handler that drives the stop instead holds until
  ## `interruptDone`, which fails the bounded wait.
  pressAsync(addr p, kind)
  waitForSingleObject(waitable(p.done), boundMs) == WAIT_OBJECT_0

suite "the waiter handler":
  test "Ctrl+C and Ctrl+Break raise the stop, return TRUE at once and drive nothing":
    for kind in [CTRL_C_EVENT, CTRL_BREAK_EVENT]:
      yielded()
      var p: Press
      let returned = pressed(kind, p)
      check returned
      check stopSignal().stopped
      check stopSignal().kind == skInterrupt
      check waitAny([stopSignal().waitable], 0) == 0
      check cancelRounds() == 0
      check p.result.load() == 1
      release(addr p)

  test "a close raises the stop as a close and returns FALSE at once":
    yielded()
    var p: Press
    let returned = pressed(CTRL_CLOSE_EVENT, p)
    check returned
    check stopSignal().stopped
    check stopSignal().kind == skClose
    check waitAny([stopSignal().waitable], 0) == 0
    check cancelRounds() == 0
    check p.result.load() == 0
    release(addr p)

  test "presses in waiter mode never trip the hard-kill override":
    yielded()
    var a, b, c: Press
    check pressed(CTRL_C_EVENT, a)
    check pressed(CTRL_BREAK_EVENT, b)
    check pressed(CTRL_C_EVENT, c)
    check a.result.load() == 1 and b.result.load() == 1 and c.result.load() == 1
    check not state.handling.load()
    joinThread(a.thread)
    joinThread(b.thread)
    discard closeHandle(a.done)
    discard closeHandle(b.done)
    release(addr c)

  test "a press in waiter mode that no yieldStop saw first is still seen by it":
    yielded()
    var p: Press
    check pressed(CTRL_C_EVENT, p)
    check yieldStop().isErr
    release(addr p)

  test "a stop seen by yieldStop leaves waiter mode":
    initInterrupt(ownThreadHandle())
    var p: Press
    pressAsync(addr p, CTRL_C_EVENT)
    check waitAny([stopSignal().waitable], boundMs) == 0
    check yieldStop().isErr
    check not state.waiter.load()
    release(addr p)

  test "initInterrupt leaves waiter mode":
    yielded()
    initInterrupt(ownThreadHandle())
    check not state.waiter.load()
    interruptDone()
