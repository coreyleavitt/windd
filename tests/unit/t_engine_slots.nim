## R1h3, ported to the shell (RFC-0003 s13): the engine's arena and its single exit, against ManualEndpoint (records
## the test holds pending), plus the observer's payload view over memory.

import std/[options, sequtils, unittest]
import vendor/results
import windd/[endpoint, engine, errors, plan, shape, stop]
import ../support/[completions, manualendpoint, memendpoint, runcopy, shapes, teststop, window]

const
  cancelled = 995'u32
  lockViolation = 33'u32

type Rig = object
  src, dst: ManualEndpoint
  p: CopyPlan

proc run(p: CopyPlan; src, dst: Endpoint; stop: StopSignal; q = newScriptedCompletions()): Outcome =
  ## The shell at depth one over a queue the test completes records through
  ## (a ManualEndpoint posts to it); every record is reaped or the shell asserts.
  copyOver(q, p, src.asEnd(rSrc), dst.asEnd(rDst), depthOne, Taps(), stop)

proc rig(dstResizes = true): Rig =
  ## One staged transfer with a head merge: the engine issues the source read,
  ## then reads the target's first sector, so the source record is in flight
  ## while the target read runs.
  let src = newManualEndpoint(512, rSrc, some(4096'i64))
  let dst = newManualEndpoint(512, rDst, some(4096'i64),
                              if dstResizes: {cRead, cWrite, cResize} else: {cRead, cWrite})
  # The plan is made as for a resizable target either way; a target that then
  # does not resize is how a test keeps the final setEof from adding an error.
  var planned = dst.info
  planned.caps.incl cResize
  let p = plan(PlanRequest(dstOff: Pos[rDst](5), count: some(1000'i64), eof: eofKeep, transferSize: anyTransfer),
               src.info, planned).get
  Rig(src: src, dst: dst, p: p)

suite "the engine's single exit":
  test "a record held pending across an error is cancelled and finished":
    let r = rig()
    r.dst.onStart = proc (e: ManualEndpoint; io: Io) =
      if io.kind == ioRead: e.completeErr(io, lockViolation)
    let o = run(r.p, r.src, r.dst, noStop())
    check o.ending.kind == ekFailed
    check o.ending.error.cause.code == Win32Code(lockViolation)
    check r.src.log == @["start", "cancel", "finish"]
    check r.dst.log == @["start", "finish"]

  test "a Defect inside copy leaves every record completed":
    let r = rig()
    let q = newScriptedCompletions()
    r.dst.onStart = proc (e: ManualEndpoint; io: Io) =
      if io.kind == ioRead: raise newException(AssertionDefect, "test defect")
    var raised = false
    try:
      discard run(r.p, r.src, r.dst, noStop(), q)
    except AssertionDefect:
      raised = true
    check raised
    check Completions(q).outstanding == 0       # the backstop reaped every pended record
    check r.src.log == @["start", "cancel"]       # reaped (completed), not finished: D-drain promises no more

  test "stop during a pending read cancels it; 995 is a stop, not an error":
    let src = newManualEndpoint(512, rSrc, some(4096'i64))
    let dst = newManualEndpoint(512, rDst, some(4096'i64))
    let p = plan(PlanRequest(count: some(1024'i64), eof: eofKeep, transferSize: anyTransfer),
                 src.info, dst.info).get
    let ts = newTestStop()
    src.onStart = proc (e: ManualEndpoint; io: Io) =
      {.cast(gcsafe).}: ts.trigger()                 # the operator presses Ctrl+C mid-read
    let o = run(p, src, dst, ts.sig)
    check o.ending.kind != ekFailed
    check o.ending.kind == ekStopped
    check o.bytesOut == 0
    check src.log == @["start", "cancel", "finish"]
    check dst.log.len == 0

  test "a 995 read with no stop is an ordinary error, not a stop (F76)":
    let src = newManualEndpoint(512, rSrc, some(4096'i64))
    let dst = newManualEndpoint(512, rDst, some(4096'i64))
    let p = plan(PlanRequest(count: some(1024'i64), eof: eofKeep, transferSize: anyTransfer),
                 src.info, dst.info).get
    src.onStart = proc (e: ManualEndpoint; io: Io) =
      e.completeErr(io, cancelled)                    # an independent abort of the read
    let ts = newTestStop()                            # a stop exists, never set
    let o = run(p, src, dst, ts.sig)
    check o.ending.kind == ekFailed
    check o.ending.error.cause.code == Win32Code(cancelled)
    check o.ending.kind != ekStopped

  test "an error from a read the stop cancelled is kept in later, the ending stays a stop (R3c, D-error-key)":
    # The serial loop reported it (R3c): its wait raced the stop, so the failure was
    # the outcome. The pipeline latches a key only from an operation that completed
    # before the stop; what a cancel settles with after it is drained and kept in
    # `Outcome.later`, never reported.
    for onSource in [true, false]:
      let r = rig(dstResizes = false)         # no final setEof to add its own error
      let ts = newTestStop()
      let ep = if onSource: r.src else: r.dst
      ep.cancelCode = lockViolation
      ep.onStart = proc (e: ManualEndpoint; io: Io) =
        if io.kind == ioRead: {.cast(gcsafe).}: ts.trigger()
      if onSource:
        r.dst.onStart = proc (e: ManualEndpoint; io: Io) =
          if io.kind == ioRead: complete(io, io.len)
      let o = run(r.p, r.src, r.dst, ts.sig)
      check o.ending.kind == ekStopped
      check o.bytesOut == 0
      check o.later.len == 1
      if o.later.len == 1:
        check o.later[0].cause.code == Win32Code(lockViolation)

  test "a cancel that fails still leaves both records completed (F51)":
    let r = rig()
    let q = newScriptedCompletions()
    r.src.cancelFails = true
    r.dst.cancelFails = true
    r.dst.onStart = proc (e: ManualEndpoint; io: Io) =
      if io.kind == ioRead: raise newException(AssertionDefect, "test defect")
    var raised = false
    try:
      discard run(r.p, r.src, r.dst, noStop(), q)
    except AssertionDefect:
      raised = true
    check raised
    check Completions(q).outstanding == 0       # the backstop reaped every pended record
    check r.src.log == @["start", "cancel"]
    check r.dst.log == @["start", "cancel"]

  test "a stop whose cancel fails settles the record and is still a stop (F51)":
    let src = newManualEndpoint(512, rSrc, some(4096'i64))
    let dst = newManualEndpoint(512, rDst, some(4096'i64))
    src.cancelFails = true
    let p = plan(PlanRequest(count: some(1024'i64), eof: eofKeep, transferSize: anyTransfer),
                 src.info, dst.info).get
    let ts = newTestStop()
    src.onStart = proc (e: ManualEndpoint; io: Io) =
      {.cast(gcsafe).}: ts.trigger()
    let o = run(p, src, dst, ts.sig)
    check o.ending.kind != ekFailed
    check o.ending.kind == ekStopped
    check src.log == @["start", "cancel", "finish"]

  test "a read already complete when the stop lands is dropped, never written (D-error-key)":
    # The serial loop finished the transfer in hand (F55: the finished read still
    # counted). The pipeline's stop property is prefix consistency: a window read
    # and not yet written when the stop lands is dropped, so the target holds
    # exactly the confirmed prefix, here nothing, and the copy is a stop.
    let src = newManualEndpoint(512, rSrc, some(4096'i64))
    let dst = newManualEndpoint(512, rDst, some(4096'i64))
    let p = plan(PlanRequest(count: some(1024'i64), eof: eofKeep, transferSize: anyTransfer),
                 src.info, dst.info).get
    let ts = newTestStop()
    src.onStart = proc (e: ManualEndpoint; io: Io) =
      complete(io, io.len)
      {.cast(gcsafe).}: ts.trigger()                 # a stop is pending too
    dst.onStart = proc (e: ManualEndpoint; io: Io) =
      complete(io, io.len)
    let o = run(p, src, dst, ts.sig)
    check o.ending.kind == ekStopped
    check o.bytesOut == 0
    check dst.log.len == 0
    check src.log == @["start", "finish"]

suite "the observer's payload view":
  test "the payload is the bytes written, and the offset is the window's":
    var data = newSeq[byte](9000)
    for i in 0 ..< data.len: data[i] = byte((i * 7 + 3) mod 251)
    let src = newMemEndpoint(data, 512, role = rSrc)
    let dst = newMemEndpoint(newSeq[byte](12000), 512, role = rDst)
    let p = plan(PlanRequest(srcOff: Pos[rSrc](100), dstOff: Pos[rDst](700), count: some(8000'i64),
                             transferSize: 2048, eof: eofKeep),
                 src.info, dst.info).get
    var seen: seq[byte]
    var offs: seq[int64]
    let obs = proc (dstOff: Pos[rDst]; payload: openArray[byte]) {.closure, raises: [], gcsafe.} =
      {.cast(gcsafe).}:      # test-level vars are globals; the test is single-threaded
        offs.add int64(dstOff)
        for b in payload: seen.add b
    let o = copyInline(p, src.asEnd(rSrc), dst.asEnd(rDst), obs, noStop())
    check o.ending.kind != ekFailed
    check seen == data[100 ..< 8100]
    check offs[0] == 512
    check dst.contents[700 ..< 8700] == data[100 ..< 8100]

suite "a stop before the copy begins (R3a, F75)":
  test "an existing target is neither truncated nor extended, and the copy is a stop":
    let src = newMemEndpoint(newSeq[byte](4096), 512, role = rSrc)
    let dst = newMemEndpoint(newSeq[byte](16384), 512, role = rDst)
    let p = plan(PlanRequest(count: some(1024'i64), transferSize: anyTransfer), src.info, dst.info).get
    check p.eof == eofTruncate                    # without the stop this copy truncates
    let ts = newTestStop()
    ts.trigger()
    let o = copyInline(p, src.asEnd(rSrc), dst.asEnd(rDst), nil, ts.sig)
    check o.ending.kind == ekStopped
    check o.ending.kind != ekFailed
    check o.bytesOut == 0
    check dst.contents.len == 16384               # not truncated to the copy's end
    check dst.writeStarts == 0                    # the stop was up from the start: no write issued

suite "the single exit at depth (s17)":
  for depth in [2, 8]:
    test "at (" & $depth & ", " & $depth & ") every read is issued before the first completes; a stop cancels and finishes them all":
      let src = newManualEndpoint(512, rSrc, some(16384'i64))
      let dst = newManualEndpoint(512, rDst, some(16384'i64))
      let p = plan(PlanRequest(count: some(16384'i64), eof: eofKeep, transferSize: TransferSize(512)),
                   src.info, dst.info).get
      let ts = newTestStop()
      var started = 0
      src.onStart = proc (e: ManualEndpoint; io: Io) =
        inc started
        if started == depth: {.cast(gcsafe).}: ts.trigger()      # the last read of the first ring
      let o = copyOver(newScriptedCompletions(), p, src.asEnd(rSrc), dst.asEnd(rDst),
                       ringOf(Depth(depth), Depth(depth)), Taps(), ts.sig)
      check o.ending.kind == ekStopped
      check o.bytesOut == 0
      check started == depth
      check src.log.len == 3 * depth
      check src.log.count("start") == depth
      check src.log.count("cancel") == depth
      check src.log.count("finish") == depth
      check dst.log.len == 0
