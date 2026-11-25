## RFC-0003 s11, s13: the executor shell (`copy`). Over
## t_engine_fuzz's cases it must agree with the serial model (s4) byte for byte:
## outcome, bytesIn, bytesOut and the target, at shapes (1,1,3) and (1,1,1), on
## every arm of the Completions contract: Inline (Mem completes inside start),
## Scripted (a pended record is released in post order, one or two per reap) and
## Deferred (a pended record is issued by the next reap). The pending arms run Mem
## with `pends`, so the pipeline's depth is real: at (1,1,3) the next window's
## read is in flight while the previous write is.
##
## A stop is held to prefix consistency, not equality: the pipeline drops a window
## that is read and not yet written when the stop lands (D-error-key), where the
## serial loop finishes the transfer in hand. So with a stop the confirmed prefix
## is at most the model's, the target is exactly that prefix, and a failure is
## reported only where the model has it.
##
## Also: a Defect from a tap or from an endpoint mid-copy leaves every record
## completed (the backstop), the filled tap fires in plan order, and a stop that
## lands while the shell waits in reap turns a read the handler aborted in the
## same batch into a stopped ending, not a failure (the s11 trap).

import std/[atomics, options, unittest]
import vendor/results
import ../../vendor/nelli/nelli/[strategy, engine, datasource]
import ../../vendor/nelli/nelli/int128
import windd/[endpoint, errors, plan, shape, stop]
import windd/engine as copyengine
import ../support/[completions, enginecase, manualendpoint, memendpoint, serialmodel, teststop]

const
  seed = 0x57494e444442'u64
  examples = 300               # per arm and shape
  targetShorterMsg = "target shorter than planned (changed during the copy?)"

type
  Arm = enum aInline, aScripted1, aScripted2, aDeferred

  Seen = ref object
    ## What the taps saw: the window's target offset and payload length.
    filled, confirmed: seq[tuple[off: int64, n: int]]

proc shapeOf(slots: int): Shape =
  Shape(readDepth: 1, writeDepth: 1, slots: slots)

proc newQueue(arm: Arm): Completions =
  case arm
  of aInline: Completions(newInlineCompletions())
  of aScripted1: Completions(newScriptedCompletions(1))
  of aScripted2: Completions(newScriptedCompletions(2))
  of aDeferred: Completions(newDeferredCompletions())

proc seenTaps(s: Seen): Taps =
  result.filled = proc (off: Pos[rDst]; payload: openArray[byte]) =
    s.filled.add (off: int64(off), n: payload.len)
  result.confirmed = proc (off: Pos[rDst]; payload: openArray[byte]) =
    s.confirmed.add (off: int64(off), n: payload.len)

proc script(c: Case): SerialScript =
  result.srcFail = if c.srcFail.isSome: some(int64(c.srcFail.get)) else: none(int64)
  result.dstFail = if c.dstFail.isSome: some(int64(c.dstFail.get)) else: none(int64)
  result.stop = case c.stop
    of CaseStop.skNone: ssNone
    of CaseStop.skBefore: ssBefore
    of CaseStop.skAfterWrite: ssAfterWrite
    of CaseStop.skInSrcRead: ssInSrcRead
    of CaseStop.skInDstRead: ssInDstRead
  result.stopAt = c.stopAt

proc prefixTarget(c: Case; p: CopyPlan; done: int64): seq[byte] =
  ## The target when `done` payload bytes are confirmed and nothing else was
  ## written (a stop before the copy touches nothing).
  result = pattern(c.oldLen, 7)
  if c.stop == CaseStop.skBefore: return
  if c.resize and p.eof == eofTruncate: result.setLen(c.dstOff)
  if done > 0:
    let src = pattern(c.srcLen)
    let endAt = c.dstOff + int(done)
    if result.len < endAt: result.setLen(endAt)
    for i in 0 ..< int(done): result[c.dstOff + i] = src[c.srcOff + i]
  if c.resize: result.setLen(int(int64(finalEof(p, done))))

var executions, refusals = 0

proc check1(c: Case; arm: Arm; slots: int) =
  inc executions
  let (src, dst) = endpoints(c)
  let planned = plan(request(c), src.info, dst.info)
  if planned.isErr:
    inc refusals
    return
  let p = planned.get
  let where = "\n  arm: " & $arm & ", slots: " & $slots & "\n  case: " & lit(c)
  let model = serialModel(p, pattern(c.srcLen), pattern(c.oldLen, 7), c.resize, script(c))
  src.pends = arm != aInline
  dst.pends = arm != aInline

  var flag: Atomic[bool]
  flag.store(c.stop == CaseStop.skBefore)
  let at = c.stopAt
  let flagPtr = addr flag
  case c.stop
  of CaseStop.skNone, CaseStop.skBefore: discard
  of CaseStop.skAfterWrite:
    dst.onWrite = proc (e: MemEndpoint; writes: int) =
      if writes == at: flagPtr[].store(true)
  of CaseStop.skInSrcRead:
    src.onRead = proc (e: MemEndpoint; reads: int) =
      if reads == at: flagPtr[].store(true)
  of CaseStop.skInDstRead:
    dst.onRead = proc (e: MemEndpoint; reads: int) =
      if reads == at: flagPtr[].store(true)

  let q = newQueue(arm)
  let seen = Seen()
  let o = copy(p, src.asEnd(rSrc), dst.asEnd(rDst), shapeOf(slots), q, seenTaps(seen),
                        initStop(addr flag))
  doAssert q.outstanding == 0, "records left outstanding" & where
  doAssert FakeCompletions(q).tableSize == 0, "records left in the queue's table" & where
  q.close()

  # The ending, as far as the stop lets it be held.
  let exact = c.stop in {CaseStop.skNone, CaseStop.skBefore}
  if exact:
    doAssert o.ending.kind == model.kind, "ending " & $o.ending.kind & ", model " & $model.kind & where
    doAssert o.bytesIn == model.bytesIn, "bytesIn " & $o.bytesIn & ", model " & $model.bytesIn & where
    doAssert o.bytesOut == model.bytesOut, "bytesOut " & $o.bytesOut & ", model " & $model.bytesOut & where
  else:
    doAssert o.bytesOut <= model.bytesOut, "bytesOut " & $o.bytesOut & " past the model's " & $model.bytesOut & where
    doAssert o.bytesIn >= o.bytesOut, "bytesOut past bytesIn" & where
  if o.ending.kind == ekFailed:
    doAssert model.kind == ekFailed, "a failure the model does not have" & where
    let e = o.ending.error
    doAssert (e.op, e.role, e.at) == (model.op, model.role, model.at),
             "error at " & $e.op & "/" & $e.role & "/" & $e.at & ", model " &
             $model.op & "/" & $model.role & "/" & $model.at & where
    case model.why
    of mwFault: doAssert e.cause.isWin32(errLockViolation), "cause " & e.cause.text & where
    of mwSrcShort: doAssert e.cause.text == sourceShorterMsg, "cause " & e.cause.text & where
    of mwDstShort: doAssert e.cause.text == targetShorterMsg, "cause " & e.cause.text & where
  elif exact:
    doAssert model.kind != ekFailed, "the model fails and the shell does not" & where

  # The target: the model's, or exactly the confirmed prefix.
  let got = dst.contents
  let want = if exact: model.target else: prefixTarget(c, p, o.bytesOut)
  doAssert got.len == want.len, "target length " & $got.len & ", want " & $want.len & where
  doAssert got == want, "target bytes differ" & where

  # The taps: filled in plan order, confirmed the same order and its payload the prefix.
  var windows: seq[int64]
  for t in transfers(p): windows.add int64(t.dstOff)
  doAssert seen.filled.len <= windows.len, "more filled taps than windows" & where
  for i, f in seen.filled:
    doAssert f.off == windows[i], "filled tap " & $i & " out of plan order" & where
  doAssert seen.confirmed.len <= seen.filled.len, "a confirmed tap before its filled one" & where
  var sum = 0'i64
  for i, f in seen.confirmed:
    doAssert f.off == seen.filled[i].off, "confirmed tap " & $i & " out of order" & where
    sum += int64(f.n)
  doAssert sum == o.bytesOut, "confirmed payload " & $sum & ", bytesOut " & $o.bytesOut & where

proc gate(arm: Arm; slots: int) =
  executions = 0
  refusals = 0
  let r = forAll(cases(), proc (c: Case) = check1(c, arm, slots),
                 Settings(maxExamples: examples, seed: seed, printEvents: false))
  if r.outcome != otPassed:
    if r.counterexample.isSome: echo "seed case: ", lit(r.counterexample.get)
    doAssert false, repro(r)
  echo "    engine shell ", arm, " slots ", slots, ": ", executions, " runs, ", refusals,
       " refused by the planner"

suite "the shell against the serial model":
  for arm in Arm:
    for slots in [3, 1]:
      test "arm " & $arm & ", shape (1, 1, " & $slots & ")":
        gate(arm, slots)

# ---- the backstop -------------------------------------------------------------

proc manyWindows(): tuple[src, dst: MemEndpoint, p: CopyPlan] =
  ## Eight windows of one unit: enough for a ring of three to hold records pending.
  let src = newMemEndpoint(pattern(8 * 512), 512, role = rSrc, caps = {cRead})
  let dst = newMemEndpoint(newSeq[byte](8 * 512), 512, role = rDst, caps = {cWrite, cResize})
  src.pends = true
  dst.pends = true
  let p = plan(PlanRequest(transferSize: TransferSize(512), eof: eofTruncate),
               src.info, dst.info).get
  (src: src, dst: dst, p: p)

type Box = ref object
  count, pending: int

proc defectTaps(q: Completions; b: Box; confirmed: bool): Taps =
  let tap = proc (off: Pos[rDst]; payload: openArray[byte]) =
    inc b.count
    if b.count == 2:
      b.pending = q.outstanding
      raise newException(AssertionDefect, "test defect")
  if confirmed: result.confirmed = tap else: result.filled = tap

proc defectOnRead(e: MemEndpoint; q: Completions; b: Box) =
  e.onRead = proc (e: MemEndpoint; reads: int) =
    if reads == 4:
      b.pending = q.outstanding
      raise newException(AssertionDefect, "test defect")

suite "a Defect leaves every record completed":
  for arm in [aScripted1, aDeferred]:
    for confirmed in [false, true]:
      test "from the " & (if confirmed: "confirmed" else: "filled") & " tap, arm " & $arm:
        let (src, dst, p) = manyWindows()
        let q = newQueue(arm)
        let b = Box(pending: -1)
        let taps = defectTaps(q, b, confirmed)
        expect AssertionDefect:
          discard copy(p, src.asEnd(rSrc), dst.asEnd(rDst), shapeOf(3), q, taps, noStop())
        # A queue that releases in post order has the next read pended at a confirmed tap.
        if arm == aScripted1 and confirmed: check b.pending > 0
        check q.outstanding == 0
        check FakeCompletions(q).tableSize == 0
        q.close()

    test "from an endpoint's read hook, arm " & $arm:
      let (src, dst, p) = manyWindows()
      let q = newQueue(arm)
      let b = Box(pending: -1)
      defectOnRead(src, q, b)
      expect AssertionDefect:
        discard copy(p, src.asEnd(rSrc), dst.asEnd(rDst), shapeOf(3), q, Taps(), noStop())
      check b.pending > 0
      check q.outstanding == 0
      q.close()

# ---- the stop and the queue (R2-6) --------------------------------------------

suite "copy polls only the stop its queue wakes on":
  proc smallCopy(): tuple[src, dst: MemEndpoint, p: CopyPlan] = manyWindows()

  test "a louder stop than the queue's is a Defect before any I/O":
    let (src, dst, p) = smallCopy()
    let q = quietQueue().get
    let ts = newTestStop()
    expect AssertionDefect:
      discard copy(p, src.asEnd(rSrc), dst.asEnd(rDst), shapeOf(3), q, Taps(), ts.sig)
    check dst.writeLog.len == 0
    q.close()

  test "the queue's own signal, and a quieter view of it, are accepted":
    for quiet in [false, true]:
      let (src, dst, p) = smallCopy()
      let ts = newTestStop()
      let q = queueOn(ts.sig).get
      let o = copy(p, src.asEnd(rSrc), dst.asEnd(rDst), shapeOf(3), q, Taps(),
                   if quiet: noStop() else: ts.sig)
      check o.ending.kind == ekEnded
      q.close()

# ---- the stop that lands in reap ----------------------------------------------

proc pressOnReap(q: ScriptedCompletions; ts: TestStop) =
  q.beforeReap = proc () = ts.trigger()

suite "the stop that lands in reap":
  test "a read the handler aborted in the same batch is a stop, not a failure":
    let src = newManualEndpoint(512, rSrc, some(4096'i64), {cRead})
    let dst = newMemEndpoint(newSeq[byte](4096), 512, role = rDst, caps = {cWrite, cResize})
    let p = plan(PlanRequest(count: some(1024'i64), eof: eofKeep, transferSize: TransferSize(512)),
                 src.info, dst.info).get
    let ts = newTestStop()
    let q = newScriptedCompletions(4)
    pressOnReap(q, ts)
    # The read is pended, and the handler's cancel has aborted it before the shell
    # looks: the packet is queued, the stop comes up inside reap.
    src.onStart = proc (e: ManualEndpoint; io: Io) = e.completeErr(io, 995)
    let o = copy(p, src.asEnd(rSrc), dst.asEnd(rDst), shapeOf(3), q, Taps(), ts.sig)
    check o.ending.kind == ekStopped
    check o.bytesOut == 0
    check q.outstanding == 0
    q.close()
