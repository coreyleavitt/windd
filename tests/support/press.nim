## A console press run the way the system runs the real handler: `handleCtrl` on
## a thread of its own, so the test's thread stays free to be the one the handler
## cancels. `release` lets a handler still waiting for the main thread finish.

import std/atomics
import windd/[interrupt, win32]

type
  Press* = object
    kind: uint32
    result*: Atomic[int]    # -1 pending, 0 false, 1 true
    done*: EventHandle      # manual-reset, set when handleCtrl returned
    thread*: Thread[ptr Press]

proc pressMain(p: ptr Press) {.thread.} =
  p.result.store(if handleCtrl(p.kind): 1 else: 0)
  discard setEvent(p.done)

proc pressAsync*(p: ptr Press; kind: uint32) =
  p.kind = kind
  p.result.store(-1)
  p.done = createEventW(nil, 1, 0, nil)
  createThread(p.thread, pressMain, p)

proc release*(p: ptr Press) =
  ## Release a handler still waiting for the main thread, then join.
  interruptDone()
  joinThread(p.thread)
  discard closeHandle(p.done)
