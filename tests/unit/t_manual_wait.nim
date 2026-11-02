## R1h2: the executor's primitives (waitAny, poll, finish, cancel) against an
## endpoint whose completions the test orders, with no kernel in the way.

import std/unittest
import vendor/results
import windd/[endpoint, stopwait, win32io]
import ../support/[manualendpoint, rawoff]

const
  n = 4
  timeoutMs = 5000'u32
  cancelled = 995'u32

proc fleet(e: ManualEndpoint): seq[Io] =
  ## A `check` inside a helper does not fail the test; doAssert does.
  for i in 0 ..< n:
    let io = e.newIo().get
    doAssert e.start(io, ioRead, rawOff(int64(i) * 512), 512, nil) == stPending
    result.add io

proc wakesOf(ios: seq[Io]; idx: openArray[int]): seq[Waitable] =
  for i in idx: result.add ios[i].wake

suite "waitAny, poll and finish over records the test completes":
  test "records complete in a chosen order and are found by waitAny":
    let e = newManualEndpoint()
    let ios = fleet(e)
    for i in 0 ..< n:
      check not e.poll(ios[i])
    check waitAny(wakesOf(ios, [0, 1, 2, 3]), 0) == -1        # none yet: timeout
    let order = [2, 0, 3, 1]
    var live = @[0, 1, 2, 3]
    for step, which in order:
      complete(ios[which], 100 + which)
      let k = waitAny(wakesOf(ios, live), timeoutMs)
      check k >= 0
      check live[k] == which                                   # only one is signalled
      check e.poll(ios[which])
      let r = e.finish(ios[which])
      check r.isOk
      if r.isOk: check r.get == 100 + which
      live.delete k
      for other in live: check not e.poll(ios[other])

  test "finish is idempotent once settled, and a record re-arms":
    let e = newManualEndpoint()
    let io = e.newIo().get
    check e.start(io, ioWrite, rawOff(0), 512, nil) == stPending
    complete(io, 512)
    check e.finish(io).get == 512
    check e.finish(io).get == 512
    check io.state == ioSettled
    check e.start(io, ioRead, rawOff(512), 512, nil) == stPending      # re-armed
    check io.state == ioPending
    check not e.poll(io)
    check waitAny([io.wake], 0) == -1                          # the event was reset
    complete(io, 7)
    check e.finish(io).get == 7

  test "cancel completes a pending record with the cancelled code":
    let e = newManualEndpoint()
    let io = e.newIo().get
    check e.start(io, ioRead, rawOff(0), 512, nil) == stPending
    e.cancel(io)
    check waitAny([io.wake], timeoutMs) == 0
    let r = e.finish(io)
    check r.isErr
    if r.isErr: check r.error.cause.code == Win32Code(cancelled)
