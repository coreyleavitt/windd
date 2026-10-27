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

import std/[atomics, os, unittest]
import windd/[interrupt, stop, wide, win32, win32io]

{.push stdcall, dynlib: "kernel32.dll".}
proc ConnectNamedPipe(h: pointer; ov: pointer): int32 {.importc.}
{.pop.}

const boundMs = 5000'u32

type
  Press = object
    kind: uint32
    result: Atomic[int]     # -1 pending, 0 false, 1 true
    done: Handle            # manual-reset, set when handleCtrl returned
    thread: Thread[ptr Press]

proc pressMain(p: ptr Press) {.thread.} =
  p.result.store(if handleCtrl(p.kind): 1 else: 0)
  discard setEvent(p.done)

proc pressAsync(p: ptr Press; kind: uint32) =
  p.kind = kind
  p.result.store(-1)
  p.done = createEventW(nil, 1, 0, nil)
  createThread(p.thread, pressMain, p)

proc release(p: ptr Press) =
  ## Release a handler still waiting for the main thread, then join.
  interruptDone()
  joinThread(p.thread)
  discard closeHandle(p.done)

proc ownThreadHandle(): Handle =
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
    check waitForSingleObject(p.done, 100) == WAIT_TIMEOUT   # still holding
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
    let answered = waitForSingleObject(second.done, boundMs)
    check answered == WAIT_OBJECT_0               # it did not wait for the main thread
    check second.result.load() == 0               # false: the default handler ends the process
    check waitForSingleObject(first.done, 0) == WAIT_TIMEOUT   # the first is still held
    interruptDone()
    joinThread(first.thread)
    joinThread(second.thread)
    discard closeHandle(first.done)
    discard closeHandle(second.done)
    check first.result.load() == 1

type Blocked = object
  ready: Handle           # set once the thread has published its handle
  done: Handle            # set when the blocking call returned
  handle: Handle          # a real handle to the blocked thread, owned by the test
  pipe: Handle
  code: Atomic[uint32]    # GetLastError after the call; 0 until it returned
  returned: Atomic[int]   # the call's result + 1; 0 until it returned
  thread: Thread[ptr Blocked]

proc blockedMain(b: ptr Blocked) {.thread.} =
  b.handle = ownThreadHandle()
  discard setEvent(b.ready)
  # A server end with no client: a synchronous ConnectNamedPipe waits for one.
  let r = ConnectNamedPipe(b.pipe, nil)
  b.code.store(if r == 0: getLastError() else: 0)
  b.returned.store(int(r) + 1)
  discard setEvent(b.done)

suite "CancelSynchronousIo":
  test "the first press releases a thread blocked in a synchronous call with 995":
    let name = toWide(r"\\.\pipe\windd-r2b-sync-" & $getCurrentProcessId())
    var b: Blocked
    b.ready = createEventW(nil, 1, 0, nil)
    b.done = createEventW(nil, 1, 0, nil)
    b.pipe = createNamedPipeW(unsafeAddr name[0], PIPE_ACCESS_INBOUND,   # not overlapped
                              PIPE_TYPE_BYTE or PIPE_WAIT, 1, 512, 512, 0, nil)
    check b.pipe != invalidHandleValue
    createThread(b.thread, blockedMain, addr b)
    check waitForSingleObject(b.ready, boundMs) == WAIT_OBJECT_0
    # A cancel that lands before the thread is inside the call is lost, and the
    # thread then blocks for good. So the press is repeated, each time on a
    # fresh state and a fresh duplicate of the thread's handle, until the
    # thread comes out; with the cancel missing it never does, and the test
    # fails after the last attempt instead of hanging.
    var released = false
    for attempt in 1 .. 20:
      let me = getCurrentProcess()
      var dup: Handle
      doAssert duplicateHandle(me, b.handle, me, addr dup, 0, 0, DUPLICATE_SAME_ACCESS) != 0
      initInterrupt(dup)
      var p: Press
      pressAsync(addr p, CTRL_C_EVENT)
      released = waitForSingleObject(b.done, 250) == WAIT_OBJECT_0
      release(addr p)
      if released: break
    if not released:
      # Unblock the thread so it can be joined: connect a client.
      let c = createFileW(unsafeAddr name[0], GENERIC_WRITE, 0, nil, OPEN_EXISTING, 0, nil)
      discard closeHandle(c)
      discard waitForSingleObject(b.done, boundMs)
    joinThread(b.thread)
    check released
    check b.returned.load() == 1                  # ConnectNamedPipe returned FALSE
    check b.code.load() == ERROR_OPERATION_ABORTED
    for h in [b.ready, b.done, b.handle, b.pipe]: discard closeHandle(h)
