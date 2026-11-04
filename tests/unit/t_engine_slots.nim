## R1h3: the engine's slots and its single exit, against ManualEndpoint (records
## the test holds pending), plus the observer's payload view over memory.

import std/[options, unittest]
import vendor/results
import windd/[endpoint, engine, errors, plan, stop]
import ../support/[window, manualendpoint, memendpoint, teststop]

const
  cancelled = 995'u32
  lockViolation = 33'u32

type Rig = object
  src, dst: ManualEndpoint
  p: CopyPlan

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
    let o = copy(r.p, r.src.asEnd(rSrc), r.dst.asEnd(rDst), nil, noStop())
    check o.ending.kind == ekFailed
    check o.ending.error.cause.code == Win32Code(lockViolation)
    check r.src.log == @["start", "cancel", "finish"]
    check r.dst.log == @["start", "finish"]

  test "a Defect inside copy leaves every record finished":
    let r = rig()
    r.dst.onStart = proc (e: ManualEndpoint; io: Io) =
      if io.kind == ioRead: raise newException(AssertionDefect, "test defect")
    var raised = false
    try:
      discard copy(r.p, r.src.asEnd(rSrc), r.dst.asEnd(rDst), nil, noStop())
    except AssertionDefect:
      raised = true
    check raised
    check r.src.log == @["start", "cancel", "finish"]

  test "stop during a pending read cancels it; 995 is a stop, not an error":
    let src = newManualEndpoint(512, rSrc, some(4096'i64))
    let dst = newManualEndpoint(512, rDst, some(4096'i64))
    let p = plan(PlanRequest(count: some(1024'i64), eof: eofKeep, transferSize: anyTransfer),
                 src.info, dst.info).get
    let ts = newTestStop()
    src.onStart = proc (e: ManualEndpoint; io: Io) =
      {.cast(gcsafe).}: ts.trigger()                 # the operator presses Ctrl+C mid-read
    let o = copy(p, src.asEnd(rSrc), dst.asEnd(rDst), nil, ts.sig)
    check o.ending.kind != ekFailed
    check o.ending.kind == ekStopped
    check o.bytesOut == 0
    check src.log == @["start", "poll", "cancel", "finish"]
    check dst.log.len == 0

  test "a 995 read with no stop is an ordinary error, not a stop (F76)":
    let src = newManualEndpoint(512, rSrc, some(4096'i64))
    let dst = newManualEndpoint(512, rDst, some(4096'i64))
    let p = plan(PlanRequest(count: some(1024'i64), eof: eofKeep, transferSize: anyTransfer),
                 src.info, dst.info).get
    src.onStart = proc (e: ManualEndpoint; io: Io) =
      e.completeErr(io, cancelled)                    # an independent abort of the read
    let ts = newTestStop()                            # a stop exists, never set
    let o = copy(p, src.asEnd(rSrc), dst.asEnd(rDst), nil, ts.sig)
    check o.ending.kind == ekFailed
    check o.ending.error.cause.code == Win32Code(cancelled)
    check o.ending.kind != ekStopped

  test "a real error from the cancelled read is reported, not hidden by the stop (R3c)":
    # The stop wins the wait, the engine cancels, and the read settles with a
    # genuine failure (the device died first): that error is the outcome.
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
      let o = copy(r.p, r.src.asEnd(rSrc), r.dst.asEnd(rDst), nil, ts.sig)
      check o.ending.kind == ekFailed
      if o.ending.kind == ekFailed:
        check o.ending.error.cause.code == Win32Code(lockViolation)
      check o.ending.kind != ekStopped

  test "a cancel that fails still leaves both records finished (F51)":
    let r = rig()
    r.src.cancelFails = true
    r.dst.cancelFails = true
    r.dst.onStart = proc (e: ManualEndpoint; io: Io) =
      if io.kind == ioRead: raise newException(AssertionDefect, "test defect")
    var raised = false
    try:
      discard copy(r.p, r.src.asEnd(rSrc), r.dst.asEnd(rDst), nil, noStop())
    except AssertionDefect:
      raised = true
    check raised
    check r.src.log == @["start", "cancel", "finish"]
    check r.dst.log == @["start", "cancel", "finish"]

  test "a stop whose cancel fails settles the record and is still a stop (F51)":
    let src = newManualEndpoint(512, rSrc, some(4096'i64))
    let dst = newManualEndpoint(512, rDst, some(4096'i64))
    src.cancelFails = true
    let p = plan(PlanRequest(count: some(1024'i64), eof: eofKeep, transferSize: anyTransfer),
                 src.info, dst.info).get
    let ts = newTestStop()
    src.onStart = proc (e: ManualEndpoint; io: Io) =
      {.cast(gcsafe).}: ts.trigger()
    let o = copy(p, src.asEnd(rSrc), dst.asEnd(rDst), nil, ts.sig)
    check o.ending.kind != ekFailed
    check o.ending.kind == ekStopped
    check src.log == @["start", "poll", "cancel", "finish"]

  test "a wait the OS refuses becomes a poll: the read completes, no stop (F88)":
    # The source's record has no usable wake (a nil handle), so waitAny reports
    # waitFailed. A stop exists and is never set: the failed wait must not be
    # taken for the stop's index, and the read must still be finished.
    let src = newManualEndpoint(512, rSrc, some(4096'i64))
    let dst = newManualEndpoint(512, rDst, some(4096'i64))
    src.blindPoll = true                    # the first poll says pending, so the engine waits
    let p = plan(PlanRequest(count: some(1024'i64), eof: eofKeep, transferSize: anyTransfer),
                 src.info, dst.info).get
    src.onStart = proc (e: ManualEndpoint; io: Io) =
      if io.kind == ioRead:
        io.setWake(Waitable(nil))
        complete(io, io.len)
    dst.onStart = proc (e: ManualEndpoint; io: Io) =
      if io.kind == ioWrite: complete(io, io.len)
    let ts = newTestStop()
    let o = copy(p, src.asEnd(rSrc), dst.asEnd(rDst), nil, ts.sig)
    check o.ending.kind != ekFailed
    check o.ending.kind != ekStopped
    check o.bytesOut == 1024
    check "cancel" notin src.log

  test "a read already complete is finished without entering the wait (F55)":
    let src = newManualEndpoint(512, rSrc, some(4096'i64))
    let dst = newManualEndpoint(512, rDst, some(4096'i64))
    let p = plan(PlanRequest(count: some(1024'i64), eof: eofKeep, transferSize: anyTransfer),
                 src.info, dst.info).get
    let ts = newTestStop()
    src.onStart = proc (e: ManualEndpoint; io: Io) =
      complete(io, io.len)
      {.cast(gcsafe).}: ts.trigger()                 # a stop is pending too: the finished read still counts
    dst.onStart = proc (e: ManualEndpoint; io: Io) =
      complete(io, io.len)
    let o = copy(p, src.asEnd(rSrc), dst.asEnd(rDst), nil, ts.sig)
    check o.ending.kind != ekFailed
    check o.ending.kind != ekStopped
    check o.bytesOut == 1024
    check src.log == @["start", "poll", "finish"]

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
    let o = copy(p, src.asEnd(rSrc), dst.asEnd(rDst), obs, noStop())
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
    let o = copy(p, src.asEnd(rSrc), dst.asEnd(rDst), nil, ts.sig)
    check o.ending.kind == ekStopped
    check o.ending.kind != ekFailed
    check o.bytesOut == 0
    check dst.contents.len == 16384               # not truncated to the copy's end
