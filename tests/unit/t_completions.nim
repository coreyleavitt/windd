## RFC-0003 s6: the Completions contract, one suite over every arm. A record of a
## queue never waits in finish; pend counts it, reap releases it and marks it
## completed, finish settles it. The arms are InlineCompletions (nothing
## pends), ScriptedCompletions (the test orders the releases) and
## DeferredCompletions (a pended start is issued at the next reap, the ring-API
## rule) and the real port (Win32Completions, over plain records posted to it).

import std/unittest
import vendor/results
import windd/[endpoint, faults, tracewriter, units, win32io]
import ../support/[completions, manualendpoint, memendpoint, rawoff, teststop]

type
  Stub = ref object of Endpoint
    ## A bare endpoint whose spelling carries the faults a decorator injects.
  Bare = ref object of Endpoint
    ## A decorator that overrides nothing.

proc newStub(spelling: string): Stub =
  result = Stub()
  result.init(OpenInfo(role: rSrc, spelling: spelling,
                       geo: Geometry(unit: Unit(512), maxTransfer: unlimited),
                       caps: {cRead, cWrite}))

proc started(e: Endpoint; q: Completions; n: int): seq[Io] =
  ## `n` records of `q`, each started (at offset i * 512).
  for i in 0 ..< n:
    let io = e.newIo(q).get
    doAssert e.rawStart(io, ioRead, int64(i) * 512, 512, nil).isPending
    result.add io

proc reapAll(q: Completions; n: int): seq[Io] =
  var batch: array[8, Io]
  let got = q.reap(batch)
  for i in 0 ..< got: result.add batch[i]

suite "an inline queue":
  test "a start that settles inside start is never reaped":
    let q = newInlineCompletions()
    let mem = newMemEndpoint(newSeq[byte](512), 512, role = rDst)
    let io = mem.newIo(q).get
    check io.queue == Completions(q)
    check mem.rawStart(io, ioRead, 0, 0, nil).isDone
    check q.outstanding == 0
    check io.state == ioSettled
    check mem.finish(io).get == 0
    q.drain()                        # nothing outstanding: it must not reap
    q.retire(io)
    q.close()

  test "reap on it is a Defect":
    let q = newInlineCompletions()
    var batch: array[1, Io]
    expect AssertionDefect:
      discard q.reap(batch)

proc wake(q: Completions) =
  if q of FakeCompletions: wake(FakeCompletions(q)) else: Win32Completions(q).postWake()
proc tableSize(q: Completions): int =
  if q of FakeCompletions: tableSize(FakeCompletions(q)) else: tableSize(Win32Completions(q))
proc closed(q: Completions): bool =
  if q of FakeCompletions: closed(FakeCompletions(q)) else: closed(Win32Completions(q))

template overArms(body: untyped) =
  ## The same test over the queues that can pend. `ordered` is true where the
  ## test names the release order (the port releases in post order, as deferred does).
  for arm in ["scripted", "deferred", "port"]:
    block:
      let ordered {.inject, used.} = arm == "scripted"
      let q {.inject.}: Completions =
        case arm
        of "scripted": Completions(newScriptedCompletions(batchMax = 3))
        of "deferred": Completions(newDeferredCompletions())
        else: Completions(quietQueue().get)
      let e {.inject.} = newManualEndpoint()
      body

suite "a queue that pends":
  test "pend counts a record, reap releases it, finish settles it":
    overArms:
      let ios = e.started(q, 1)
      check q.outstanding == 1
      check ios[0].state == ioPending
      complete(ios[0], 512)
      if ordered: ScriptedCompletions(q).script(ios)
      let got = reapAll(q, 1)
      check got.len == 1
      check got[0] == ios[0]
      check q.outstanding == 0
      check ios[0].state == ioCompleted
      check e.finish(ios[0]).get == 512
      check ios[0].state == ioSettled

  test "a scripted release is reaped in the scripted order":
    let q = newScriptedCompletions(batchMax = 1)
    let e = newManualEndpoint()
    let ios = e.started(q, 3)
    q.script([ios[2], ios[0], ios[1]])
    for i in 0 ..< 3: complete(ios[i], 100 + i)       # posted 0, 1, 2
    check q.outstanding == 3
    for want in [2, 0, 1]:
      let got = reapAll(q, 1)
      check got.len == 1
      check got[0] == ios[want]
      check e.finish(got[0]).get == 100 + want
    check q.outstanding == 0

  test "a batch is settled whole":
    overArms:
      let ios = e.started(q, 3)
      for i in 0 ..< 3: complete(ios[i], 10 + i)
      if ordered: ScriptedCompletions(q).script(ios)
      let got = reapAll(q, 3)
      check got.len == 3
      check q.outstanding == 0
      for io in got: check io.state == ioCompleted
      for i in 0 ..< 3: check e.finish(got[i]).get == 10 + i

  test "a deferred start is issued only by the next reap":
    let q = newDeferredCompletions()
    let e = newManualEndpoint()
    let ios = e.started(q, 2)
    for io in ios: complete(io, 512)
    check q.issued == 0
    check q.outstanding == 2
    check reapAll(q, 2).len == 2
    check q.issued == 2

  test "a wake returns 0 and is never outstanding":
    overArms:
      let ios = e.started(q, 1)
      q.wake()
      check reapAll(q, 1).len == 0
      check q.outstanding == 1                        # the pended record, not the wake
      complete(ios[0], 512)
      if ordered: ScriptedCompletions(q).script(ios)
      check reapAll(q, 1).len == 1
      check q.outstanding == 0

  test "drain returns at outstanding 0 and never dequeues with none":
    overArms:
      q.drain()                                       # nothing outstanding: a reap would be a Defect
      let ios = e.started(q, 3)
      for i in 0 ..< 3: complete(ios[i], 512)
      if ordered: ScriptedCompletions(q).script(ios)
      q.drain()
      check q.outstanding == 0
      for io in ios: check io.state == ioCompleted
      q.drain()

  test "the table is empty after retire":
    overArms:
      let ios = e.started(q, 3)
      check q.tableSize == 3
      for io in ios: complete(io, 512)
      if ordered: ScriptedCompletions(q).script(ios)
      q.drain()
      for io in ios:
        discard e.finish(io)
        q.retire(io)
      check q.tableSize == 0
      q.close()
      check q.closed

  test "close with a record outstanding is a Defect":
    let q = newScriptedCompletions()
    let e = newManualEndpoint()
    discard e.started(q, 1)
    expect AssertionDefect:
      q.close()

  test "pend on a record already pended is a Defect":
    let q = newScriptedCompletions()
    let io = newManualEndpoint().newIo(q).get
    io.arm(rawXfer(ioRead, 0, 512, nil))
    discard io.pend()
    expect AssertionDefect:
      discard io.pend()

  test "the tag is the shell's, opaque here":
    let q = newScriptedCompletions()
    let io = newManualEndpoint().newIo(q).get.tagged(7)
    check io.tag == 7

suite "decorators":
  test "a decorator-pended record is counted and drained after a Defect":
    let q = newScriptedCompletions()
    let d = withFaults(newStub("src.hang.bin"), fileSink(""))
    let io = d.newIo(q).get
    check d.rawStart(io, ioRead, 0, 512, nil).isPending
    check q.outstanding == 1                          # pend counted it, though nothing was issued
    try:                                              # a Defect unwinds the copy ...
      doAssert false, "a Defect in the loop"
    except AssertionDefect:
      discard
    d.cancel(io)                                      # ... and the backstop cancels and drains
    q.drain()
    check q.outstanding == 0
    let r = d.finish(io)
    check r.isErr
    check io.state == ioSettled

  test "finish forwards through a decorator, and never waits":
    let q = newScriptedCompletions()
    let inner = newManualEndpoint()
    let d = Bare()
    d.decorate(inner)
    let ios = d.started(q, 1)
    check q.outstanding == 1
    complete(ios[0], 256)
    q.script(ios)
    check reapAll(q, 1).len == 1
    check d.finish(ios[0]).get == 256
    check d.finish(ios[0]).get == 256                 # idempotent once settled

  test "over the port, a decorator-pended record is released by the cancel's post":
    let q = quietQueue().get
    let d = withFaults(newStub("src.hang.bin"), fileSink(""))
    let io = d.newIo(q).get
    check d.rawStart(io, ioRead, 0, 512, nil).isPending
    check q.outstanding == 1
    d.cancel(io)
    q.drain()
    check q.outstanding == 0
    check d.finish(io).isErr
    q.retire(io)
    q.close()

type
  Misuser = ref object of Endpoint
    ## Answers `start` wrongly on purpose: `mode` picks how.
    mode: int
    other: Io

method start(e: Misuser; io: Io; rq: Xfer): Started =
  io.arm(rq)
  case e.mode
  of 0:                              # pends, then claims it settled
    discard io.pend()
    result = stDone(io)
  of 1:                              # answers with another record's pend
    e.other.arm(rq)
    result = e.other.pend()
  else:                              # a second pend on the same start
    discard io.pend()
    result = io.pend()

suite "misusing Started is caught at the call (R2-4)":
  proc misuse(mode: int) =
    let q = newScriptedCompletions()
    let e = Misuser(mode: mode)
    e.init(OpenInfo(role: rSrc, geo: Geometry(unit: Unit(512), maxTransfer: unlimited),
                    caps: {cRead}))
    let io = e.newIo(q).get
    e.other = e.newIo(q).get
    discard issueRead(e.asEnd(rSrc), io, Pos[rSrc](0), 512, nil)

  test "pend then stDone is a Defect at stDone":
    expect AssertionDefect: misuse(0)

  test "another record's pend is a Defect at the issuer":
    expect AssertionDefect: misuse(1)

  test "pending a record twice is a Defect at the second pend":
    expect AssertionDefect: misuse(2)

  test "a record attaches to a queue once":
    let q = newScriptedCompletions()
    let io = newRecord(q)
    expect AssertionDefect: discard io.attach(q)
