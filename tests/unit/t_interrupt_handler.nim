## R2b (F52, F56): the console handler's logic, run in-process through
## `handleCtrl` (no console needed).
##
##  - the first press sets the flag and the event the engine and devquery wake
##    on, and holds the handler until the main thread is done;
##  - the first press reaches a thread blocked in a synchronous, non-overlapped
##    call (CancelSynchronousIo): a server pipe's ConnectNamedPipe with no
##    client is released with ERROR_OPERATION_ABORTED;
##  - a second press while the first is still being handled returns false at
##    once, which makes the system run the default handler and end the process.
##
## Presses run on their own threads, as the system runs the real handler, and
## every wait is bounded, so a regression fails red instead of hanging.

import std/[atomics, importutils, os, unittest]
import vendor/results
import windd/[errors, stop, stopwait, wide, win32, win32own]
import windd/interrupt {.all.}
import ../support/press

{.push stdcall, dynlib: "kernel32.dll".}
proc ConnectNamedPipe(h: WinFileHandle; ov: pointer): int32 {.importc.}
proc GetThreadIOPendingFlag(h: ThreadHandle; pending: ptr int32): int32 {.importc.}
{.pop.}

const
  boundMs = 5000'u32
    ## The longest any wait here is allowed for something that must happen: a
    ## liveness bound, so a regression fails red instead of hanging.
  absentPeriods = 10'u32
  absenceWindowMs = absentPeriods * cancelPeriodMs
    ## How long an absence is watched: `absentPeriods` periods of the handler's
    ## repeated cancel (interrupt.cancelPeriodMs), so a cancel that was going
    ## to reach the call has been tried that many times. The number is a
    ## heuristic, several handler periods: no contract states a cancel-latency
    ## bound, and an absence cannot be proved, only watched. Used only after
    ## `awaitInCall` has shown the call is in flight.


proc ownThreadHandle(): ThreadHandle =
  let me = getCurrentProcess()
  doAssert duplicateHandle(me, getCurrentThread(), me, addr result, 0, 0,
                           DUPLICATE_SAME_ACCESS) != 0

suite "the first press":
  test "sets the flag and the event, then holds until the main thread is done":
    initInterrupt(ownThreadHandle())
    let sig = stopSignal()
    check not sig.stopped
    check waitAny([sig.waitable], 0) == -1
    var p: Press
    pressAsync(addr p, CTRL_C_EVENT)
    check waitAny([sig.waitable], boundMs) == 0   # the event
    check sig.stopped                             # and the flag, set first
    check waitForSingleObject(waitable(p.done), 100) == WAIT_TIMEOUT   # still holding
    release(addr p)
    check p.result.load() == 1                    # handled: the process goes on to exit 4

  test "a press that is not a ctrl event is not handled and stops nothing":
    initInterrupt(ownThreadHandle())
    check not handleCtrl(5)                       # CTRL_LOGOFF_EVENT
    check not stopSignal().stopped
    interruptDone()

suite "the second press":
  test "while the first is being handled returns false at once":
    initInterrupt(ownThreadHandle())
    var first, second: Press
    pressAsync(addr first, CTRL_C_EVENT)
    check waitAny([stopSignal().waitable], boundMs) == 0
    pressAsync(addr second, CTRL_BREAK_EVENT)
    let answered = waitForSingleObject(waitable(second.done), boundMs)
    check answered == WAIT_OBJECT_0               # it did not wait for the main thread
    check second.result.load() == 0               # false: the default handler ends the process
    check waitForSingleObject(waitable(first.done), 0) == WAIT_TIMEOUT   # the first is still held
    interruptDone()
    joinThread(first.thread)
    joinThread(second.thread)
    discard closeHandle(first.done)
    discard closeHandle(second.done)
    check first.result.load() == 1

type Blocked = object
  ready: EventHandle      # set once the thread has published its handle
  done: EventHandle       # set when the blocking call returned
  handle: ThreadHandle        # a real handle to the blocked thread, owned by the test
  pipe: WinFileHandle
  code: Atomic[uint32]    # GetLastError after the call; 0 until it returned
  returned: Atomic[int]   # the call's result + 1; 0 until it returned
  thread: Thread[ptr Blocked]

proc blockedMain(b: ptr Blocked) {.thread.} =
  b.handle = ownThreadHandle()
  discard setEvent(b.ready)
  # A server end with no client: a synchronous ConnectNamedPipe waits for one.
  let r = ConnectNamedPipe(b.pipe, nil)
  b.code.store(if r == 0: getLastErrorRaw() else: 0)
  b.returned.store(int(r) + 1)
  discard setEvent(b.done)

proc awaitInCall(b: var Blocked) =
  ## Block until the thread is inside its synchronous call: the kernel lists the
  ## call's request against the thread (GetThreadIOPendingFlag), which is the
  ## very request CancelSynchronousIo cancels. Without this an absence below
  ## would hold just as well of a thread that never got there.
  let t0 = getTickCount64()
  var inCall = 0'i32
  while inCall == 0:
    doAssert GetThreadIOPendingFlag(b.handle, addr inCall) != 0
    if inCall == 0:
      doAssert getTickCount64() - t0 < uint64(boundMs), "the thread never entered its call"
      sleep(1)

type Scenario = enum
  inRegion          ## the main thread is inside the cancellable region
  outOfRegion       ## the main thread is in no region
  inShield          ## inside the region, in a shielded step
  afterLeave        ## the region was entered and has been left again

proc during(sc: Scenario; body: proc ()) =
  ## Run `body` with the process's signal's region in the state `sc` names.
  let sig = stopSignal()
  case sc
  of inRegion: cancellable(sig, body())
  of outOfRegion: body()
  of inShield:
    cancellable(sig):
      sig.shielded(quiet): body()
  of afterLeave:
    cancellable(sig): discard
    body()

proc pressedAgainstBlocked(sc: Scenario; attempts, waitMs: int;
                           code: var uint32; returned: var int): bool =
  ## A thread blocks in a synchronous ConnectNamedPipe; the main thread is in
  ## scenario `sc` and the first press arrives. True when the thread was
  ## released by the press (the call's last error in `code`). A cancel that
  ## lands before the thread is inside the call is lost, so the press is
  ## repeated, each time on a fresh state and a fresh duplicate of the
  ## thread's handle, until the thread comes out or the attempts run out.
  let name = toWide(r"\\.\pipe\windd-r3a-sync-" & $getCurrentProcessId() & "-" & $int(sc))
  var b: Blocked
  b.ready = createEventW(nil, 1, 0, nil)
  b.done = createEventW(nil, 1, 0, nil)
  b.pipe = createNamedPipeW(unsafeAddr name[0], PIPE_ACCESS_INBOUND,   # not overlapped
                            PIPE_TYPE_BYTE or PIPE_WAIT, 1, 512, 512, 0, nil)
  doAssert pointer(b.pipe) != invalidHandleValue
  createThread(b.thread, blockedMain, addr b)
  doAssert waitForSingleObject(waitable(b.ready), boundMs) == WAIT_OBJECT_0
  awaitInCall(b)
  var released = false
  for attempt in 1 .. attempts:
    let me = getCurrentProcess()
    var dup: ThreadHandle
    doAssert duplicateHandle(me, b.handle, me, addr dup, 0, 0, DUPLICATE_SAME_ACCESS) != 0
    initInterrupt(ThreadHandle(dup))
    var p: Press
    during(sc, proc () =
      pressAsync(addr p, CTRL_C_EVENT)
      released = waitForSingleObject(waitable(b.done), uint32(waitMs)) == WAIT_OBJECT_0)
    release(addr p)
    if released: break
  if not released:
    # Unblock the thread so it can be joined: connect a client.
    let c = createFile(unsafeAddr name[0], GENERIC_WRITE, NO_SHARE, OPEN_EXISTING, NO_FLAGS)
    discard closeHandle(c)
    discard waitForSingleObject(waitable(b.done), boundMs)
  joinThread(b.thread)
  code = b.code.load()
  returned = b.returned.load()
  for ev in [b.ready, b.done]: discard closeHandle(ev)
  discard closeHandle(b.handle)
  discard closeHandle(b.pipe)
  released

suite "CancelSynchronousIo":
  test "inside the region the first press releases a blocked synchronous call with 995":
    var code: uint32
    var returned: int
    check pressedAgainstBlocked(inRegion, 20, 250, code, returned)
    check returned == 1                           # ConnectNamedPipe returned FALSE
    check code == uint32(errOperationAborted)

  test "outside the region the press cancels nothing":
    var code: uint32
    var returned: int
    check not pressedAgainstBlocked(outOfRegion, 1, int(absenceWindowMs), code, returned)

  test "after the region was left the press cancels nothing":
    var code: uint32
    var returned: int
    check not pressedAgainstBlocked(afterLeave, 1, int(absenceWindowMs), code, returned)

  test "inside a shielded step (the write probe's restore) the press cancels nothing":
    var code: uint32
    var returned: int
    check not pressedAgainstBlocked(inShield, 1, int(absenceWindowMs), code, returned)

  test "the press still sets the flag and the event outside the region":
    initInterrupt(ownThreadHandle())
    var p: Press
    pressAsync(addr p, CTRL_C_EVENT)
    check waitAny([stopSignal().waitable], boundMs) == 0
    check stopSignal().stopped
    release(addr p)

suite "what the handler reads outlives the owner":
  ## The system can start the handler at any moment until the process is gone, so
  ## no close may race it: the events stay open to the end, and the thread handle
  ## goes under the region lock, where the handler reads it.

  test "a press after interruptDone finds both events open, and is released at once":
    initInterrupt(ownThreadHandle())
    let sig = stopSignal()
    interruptDone()
    check handleCtrl(CTRL_C_EVENT)
    check waitAny([sig.waitable], 0) == 0         # set, not a closed handle (waitFailed)

  test "an owner going away closes neither event, as a global's end at process exit would":
    let ev = createEventW(nil, 1, 0, nil)
    block:
      privateAccess(Interrupt)
      var s: Interrupt
      var made = adopt(ev)
      s.finished = move(made.get)
    check waitForSingleObject(waitable(ev), 0) == WAIT_TIMEOUT
    discard closeHandle(ev)

  test "interruptDone closes the adopted thread handle, once":
    let t = ownThreadHandle()
    initInterrupt(ThreadHandle(t))
    interruptDone()
    check waitForSingleObject(Waitable(t), 0) == WAIT_FAILED
    interruptDone()                               # nothing left to close

  test "a later initInterrupt closes the events it replaces":
    initInterrupt(ownThreadHandle())
    let replaced = stopSignal().waitable
    initInterrupt(ownThreadHandle())
    check waitAny([replaced], 0) == waitFailed
    check waitAny([stopSignal().waitable], 0) == -1
    interruptDone()

suite "installing the handler (R3c, F77)":
  test "a thread handle that cannot be duplicated is an install failure, reported by code":
    # The success path is proved through windd.exe (t_interrupt): its cancel
    # reaches the main thread only through the duplicate installInterrupt made.
    let installed = installInterruptFor(ThreadHandle(nil))
    check installed.isErr
    check isWin32(installed.error, errInvalidHandle)
    interruptDone()

suite "the press repeats its cancel (R4a, F89)":
  ## One cancel per press leaves a gap: a blocking call that starts after it
  ## (between a stop check and the call it guards, or after a shielded step
  ## ends) is not reached, and nothing else would release it. While the main
  ## thread is not done the handler cancels again on a short period.

  test "the shield holds, and a call the shield was hiding is cancelled when it ends":
    let name = toWide(r"\\.\pipe\windd-r4a-shield-" & $getCurrentProcessId())
    var b: Blocked
    b.ready = createEventW(nil, 1, 0, nil)
    b.done = createEventW(nil, 1, 0, nil)
    b.pipe = createNamedPipeW(unsafeAddr name[0], PIPE_ACCESS_INBOUND,
                              PIPE_TYPE_BYTE or PIPE_WAIT, 1, 512, 512, 0, nil)
    doAssert pointer(b.pipe) != invalidHandleValue
    createThread(b.thread, blockedMain, addr b)
    doAssert waitForSingleObject(waitable(b.ready), boundMs) == WAIT_OBJECT_0
    awaitInCall(b)
    let me = getCurrentProcess()
    var dup: ThreadHandle
    doAssert duplicateHandle(me, b.handle, me, addr dup, 0, 0, DUPLICATE_SAME_ACCESS) != 0
    initInterrupt(ThreadHandle(dup))
    let sig = stopSignal()
    var p: Press
    var heldBack, released = false
    cancellable(sig):
      sig.shielded(quiet):
        pressAsync(addr p, CTRL_C_EVENT)
        check waitAny([sig.waitable], boundMs) == 0
        # Several periods of the handler's loop pass with the shield held.
        heldBack = waitForSingleObject(waitable(b.done), absenceWindowMs) == WAIT_TIMEOUT
      released = waitForSingleObject(waitable(b.done), boundMs) == WAIT_OBJECT_0
    release(addr p)
    if not released:
      let c = createFile(unsafeAddr name[0], GENERIC_WRITE, NO_SHARE, OPEN_EXISTING, NO_FLAGS)
      discard closeHandle(c)
      discard waitForSingleObject(waitable(b.done), boundMs)
    joinThread(b.thread)
    let code = b.code.load()
    for ev in [b.ready, b.done]: discard closeHandle(ev)
    discard closeHandle(b.handle)
    discard closeHandle(b.pipe)
    check heldBack                              # the shield held
    check released                              # a later cancel reached the call
    check code == uint32(errOperationAborted)

  test "CTRL_CLOSE_EVENT stops waiting for the main thread after the bound, and is handled":
    initInterrupt(ownThreadHandle())
    setCloseWaitMs(1000)
    var p: Press
    let t0 = getTickCount64()
    pressAsync(addr p, CTRL_CLOSE_EVENT)
    check waitForSingleObject(waitable(p.done), 8000) == WAIT_OBJECT_0   # bounded, though never released
    let took = getTickCount64() - t0
    check took >= 900 and took < 4000
    check p.result.load() == 1
    release(addr p)

suite "the handler's wait for the main thread (L4, F45)":
  test "the product's close bound is 4.5 s, below the system's five":
    check closeWaitDefaultMs() == 4500'u32
    initInterrupt(ownThreadHandle())
    interruptDone()

  test "CTRL_C_EVENT has no bound: it is still held past the CTRL_CLOSE bound":
    initInterrupt(ownThreadHandle())
    setCloseWaitMs(1000)
    var p: Press
    pressAsync(addr p, CTRL_C_EVENT)
    # 2.5 s is past the shortened close bound (1 s); only the finished event releases it.
    check waitForSingleObject(waitable(p.done), 2500) == WAIT_TIMEOUT
    release(addr p)
    check p.result.load() == 1

  test "CTRL_CLOSE_EVENT keeps holding after the main thread is done, to the bound":
    initInterrupt(ownThreadHandle())
    setCloseWaitMs(3500)
    var p: Press
    let t0 = getTickCount64()
    pressAsync(addr p, CTRL_CLOSE_EVENT)
    check waitAny([stopSignal().waitable], boundMs) == 0
    check waitForSingleObject(waitable(p.done), 300) == WAIT_TIMEOUT    # held while unfinished
    interruptDone()
    # Done does not release it: main's own exit must end the process first.
    check waitForSingleObject(waitable(p.done), 1000) == WAIT_TIMEOUT
    check waitForSingleObject(waitable(p.done), 12000) == WAIT_OBJECT_0
    let took = getTickCount64() - t0
    check took >= 3400 and took < 8000
    joinThread(p.thread)
    discard closeHandle(p.done)
    check p.result.load() == 1

# RFC-0003 s10 (D-stop-kind, D-waker): the stop's kind and the one waker.

var wakes: Atomic[int]

proc countWake(env: int) {.nimcall, raises: [], gcsafe.} =
  discard wakes.fetchAdd(env)

type Spy = object
  seen: Atomic[int]       # the kind a thread read the moment it saw the flag, +1; 0 not yet
  thread: Thread[ptr Spy]

proc spyMain(s: ptr Spy) {.thread.} =
  let sig = stopSignal()
  while not sig.stopped: discard
  s.seen.store(int(sig.kind) + 1)

suite "the stop's kind and waker (RFC-0003 D-stop-kind, D-waker)":
  test "a press stores its kind, and the kind is there when the flag is seen":
    for kind in [CTRL_CLOSE_EVENT, CTRL_C_EVENT, CTRL_BREAK_EVENT]:
      for round in 1 .. 50:
        initInterrupt(ownThreadHandle())
        setCloseWaitMs(20)   # 50 close rounds: the product bound would sleep each out
        check stopSignal().kind == skNone
        var spy: Spy
        createThread(spy.thread, spyMain, addr spy)
        var p: Press
        pressAsync(addr p, kind)
        joinThread(spy.thread)
        let want = if kind == CTRL_CLOSE_EVENT: skClose else: skInterrupt
        check spy.seen.load() == int(want) + 1
        check stopSignal().kind == want
        release(addr p)

  test "each round of a held press calls the waker once, inside the cancel loop":
    initInterrupt(ownThreadHandle())
    wakes.store(0)
    setWaker(stopSignal(), 1, countWake)
    var p: Press
    pressAsync(addr p, CTRL_C_EVENT)
    let t0 = getTickCount64()
    while cancelRounds() < 4 and getTickCount64() - t0 < uint64(boundMs): sleep(5)
    let rounds = cancelRounds()
    check rounds >= 4
    # The waker runs before the round is counted, so it is at most one ahead.
    check wakes.load() >= rounds
    check wakes.load() <= rounds + 1
    release(addr p)
    clearWaker(stopSignal())

  test "a signal with no waker, or a cleared one, wakes nothing":
    initInterrupt(ownThreadHandle())
    wakes.store(0)
    setWaker(stopSignal(), 1, countWake)
    clearWaker(stopSignal())
    var p: Press
    pressAsync(addr p, CTRL_C_EVENT)
    while cancelRounds() < 2: sleep(5)
    check wakes.load() == 0
    release(addr p)

  test "a second waker is refused until the first is cleared":
    var r: Region
    initRegion(r)
    setWaker(r, 1, countWake)
    expect AssertionDefect:
      setWaker(r, 2, countWake)
    clearWaker(r)
    setWaker(r, 2, countWake)
    clearWaker(r)

  test "a close during a Ctrl+C escalates the kind and waits closeWaitMs, not terminating":
    initInterrupt(ownThreadHandle())
    setCloseWaitMs(1000)
    var first, close: Press
    pressAsync(addr first, CTRL_C_EVENT)
    check waitAny([stopSignal().waitable], boundMs) == 0
    check stopSignal().kind == skInterrupt
    let t0 = getTickCount64()
    pressAsync(addr close, CTRL_CLOSE_EVENT)
    check waitForSingleObject(waitable(close.done), 8000) == WAIT_OBJECT_0
    let took = getTickCount64() - t0
    check took >= 900 and took < 4000             # waited as a close does
    check close.result.load() == 1                # handled, not terminated
    check stopSignal().kind == skClose
    check waitForSingleObject(waitable(first.done), 0) == WAIT_TIMEOUT   # the Ctrl+C is still held
    interruptDone()
    joinThread(first.thread)
    joinThread(close.thread)
    discard closeHandle(first.done)
    discard closeHandle(close.done)

  test "a second close, or a Ctrl+C after a close, is still the override":
    initInterrupt(ownThreadHandle())
    setCloseWaitMs(500)
    var first, again, c: Press
    pressAsync(addr first, CTRL_CLOSE_EVENT)
    check waitAny([stopSignal().waitable], boundMs) == 0
    pressAsync(addr again, CTRL_CLOSE_EVENT)
    check waitForSingleObject(waitable(again.done), boundMs) == WAIT_OBJECT_0
    check again.result.load() == 0
    pressAsync(addr c, CTRL_C_EVENT)
    check waitForSingleObject(waitable(c.done), boundMs) == WAIT_OBJECT_0
    check c.result.load() == 0
    interruptDone()
    joinThread(first.thread)
    joinThread(again.thread)
    joinThread(c.thread)
    for pr in [addr first, addr again, addr c]: discard closeHandle(pr.done)

  test "a Ctrl+C after a Ctrl+C never lowers or changes the kind":
    initInterrupt(ownThreadHandle())
    var first: Press
    pressAsync(addr first, CTRL_BREAK_EVENT)
    check waitAny([stopSignal().waitable], boundMs) == 0
    check not handleCtrl(CTRL_C_EVENT)
    check stopSignal().kind == skInterrupt
    release(addr first)
