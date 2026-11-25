## The pipeline (RFC-0003 s5): `pipeline.nim` driven by a pure shell
## (tests/support/pipesim.nim) over enumerated and randomised completion
## orders, inline and deferred. The shell checks the per-command invariants as
## it runs: source reads and writes in plan order, write k only after the joins
## 0..k, in flight per side within the shape (merge reads on the target's
## depth), the ring within its slots, the taps in plan order over the right
## bytes, liveness and nothing in flight at the end. This file holds what is
## compared afterwards: D-error-key's three properties against s4's serial
## model (failures, stops, a close) and a same-file copy against a Mem oracle.

import std/[options, unittest]
import vendor/results
import ../../vendor/nelli/nelli/[strategy, engine, datasource]
import ../../vendor/nelli/nelli/int128
import windd/[endpoint, pipeline]
import ../support/[memendpoint, enginecase, serialmodel, pipesim]

const
  seed = 0x504950454c4e'u64
  gateExamples = 20000
  shapes = [Shape(readDepth: 1, writeDepth: 1, slots: 3),
            Shape(readDepth: 1, writeDepth: 1, slots: 1),
            Shape(readDepth: 2, writeDepth: 2, slots: 5),
            Shape(readDepth: 8, writeDepth: 8, slots: 17),
            Shape(readDepth: 1, writeDepth: 1, slots: 2),
            Shape(readDepth: 4, writeDepth: 1, slots: 3),
            Shape(readDepth: 2, writeDepth: 4, slots: 9)]
  targetShorter = "target shorter than planned (changed during the copy?)"

type
  Draw = object
    c: Case
    shape: int
    mode: Mode
    early, cancelMayComplete: bool
    halt: StopKind
    haltAt: int
    order: int               # the completion order's seed

proc lit(d: Draw): string =
  "Draw(c: " & lit(d.c) & ", shape: " & $d.shape & ", mode: " & $d.mode & ", early: " & $d.early &
    ", cancelMayComplete: " & $d.cancelMayComplete & ", halt: " & $d.halt & ", haltAt: " & $d.haltAt &
    ", order: " & $d.order & ")"

proc drawI(src: var DataSource; lo, hi: int): int = generate(integers(lo, hi), src)

proc draws(): Strategy[Draw] =
  newStrategy(proc (src: var DataSource): Draw =
    result.c = generate(cases(), src)
    result.shape = drawI(src, 0, shapes.high)
    result.mode = Mode(drawI(src, 0, ord(high(Mode))))
    result.early = drawI(src, 0, 1) == 1
    result.cancelMayComplete = drawI(src, 0, 2) == 0
    result.halt = [StopKind.skNone, StopKind.skNone, skInterrupt, skClose][drawI(src, 0, 3)]
    result.haltAt = drawI(src, 0, 40)
    result.order = drawI(src, 0, 1 shl 30))

proc chooser(seed: int): proc (n: int): int =
  ## A seeded completion order: which pending transfer finishes next.
  var state = uint64(seed) * 6364136223846793005'u64 + 1442695040888963407'u64
  result = proc (n: int): int =
    state = state * 6364136223846793005'u64 + 1442695040888963407'u64
    int((state shr 33) mod uint64(n))

func inWindows(ws: openArray[IssuedWindow]; i: int64): bool =
  for w in ws:
    if i >= w.off and i < w.off + int64(w.len): return true
  false

proc script(c: Case): SerialScript =
  SerialScript(srcFail: (if c.srcFail.isSome: some(int64(c.srcFail.get)) else: none(int64)),
               dstFail: (if c.dstFail.isSome: some(int64(c.dstFail.get)) else: none(int64)),
               stop: ssNone)

proc optsOf(d: Draw): SimOpts =
  SimOpts(shape: shapes[d.shape], mode: d.mode, earlyData: d.early,
          cancelMayComplete: d.cancelMayComplete, halt: d.halt, haltAt: d.haltAt,
          srcFail: script(d.c).srcFail, dstFail: script(d.c).dstFail)

proc checkCommon(p: CopyPlan; r: SimResult; shape: Shape; where: string) =
  ## What holds at every ending.
  let o = r.outcome
  var prefix = 0'i64
  var k = 0
  for t in transfers(p):
    if k < r.confirmed: prefix += int64(t.how.payload)
    inc k
  doAssert o.bytesOut == prefix, "bytesOut " & $o.bytesOut & " is not the confirmed prefix " & $prefix & where
  doAssert o.bytesIn >= o.bytesOut, "bytesIn below bytesOut" & where
  doAssert o.beyond == r.issued.len - r.confirmed, "beyond " & $o.beyond & where
  # A slow write holds the confirmed prefix while later ones land, so the ring,
  # not the write depth, bounds the windows beyond it.
  doAssert o.beyond <= int(shape.slots), "more windows beyond than the ring holds" & where
  let reported = if o.ending.kind == ekFailed: 1 else: 0
  doAssert o.later.len == r.counted - reported,
           "later holds " & $o.later.len & " of " & $r.counted & " failures" & where
  if o.ending.kind == ekEnded:
    doAssert r.confirmed == r.windows and o.bytesOut == p.len and o.bytesIn == p.len,
             "ended short of the plan" & where

proc checkFailure(p: CopyPlan; r: SimResult; model: ModelOutcome; shape: Shape; resizable: bool;
                  where: string) =
  ## D-error-key, failures: with no stop the error, bytesIn and bytesOut are the
  ## serial model's under any completion order, and so is the target on the
  ## confirmed prefix and outside every issued window.
  let o = r.outcome
  doAssert o.ending.kind == model.kind, "ending " & $o.ending.kind & ", model " & $model.kind & where
  doAssert o.bytesIn == model.bytesIn, "bytesIn " & $o.bytesIn & ", model " & $model.bytesIn & where
  doAssert o.bytesOut == model.bytesOut, "bytesOut " & $o.bytesOut & ", model " & $model.bytesOut & where
  if model.kind == ekFailed:
    let e = o.ending.error
    doAssert (e.op, e.role, e.at) == (model.op, model.role, model.at),
             "error at " & $e.op & "/" & $e.role & "/" & $e.at & ", model " &
             $model.op & "/" & $model.role & "/" & $model.at & where
    case model.why
    of mwFault: doAssert e.cause.isWin32(errLockViolation), "cause " & e.cause.text & where
    of mwSrcShort: doAssert e.cause.text == sourceShorterMsg, "cause " & e.cause.text & where
    of mwDstShort: doAssert e.cause.text == targetShorter, "cause " & e.cause.text & where
  # The pipeline issues the model's writes, in its order, and past a failed
  # one at most the rest of the ring.
  doAssert r.issued.len >= model.issued.len, "fewer writes than the model issued" & where
  for i, w in model.issued:
    doAssert r.issued[i] == w, "write " & $i & " differs from the model" & where
  doAssert r.issued.len - model.issued.len <= int(shape.slots) - 1,
           "writes past the failure beyond the ring" & where
  if shape.writeDepth == 1:
    doAssert r.issued.len == model.issued.len, "write depth 1 wrote past the failure" & where
  # Whole where nothing unconfirmed can be left on the target: one write in
  # flight, or a truncating copy, whose final cut removes the windows beyond.
  if shape.writeDepth == 1 or (resizable and p.eof == eofTruncate):
    doAssert r.target == model.target, "target differs from the model" & where
  else:
    let beyond = r.issued[r.confirmed .. ^1]
    for i in 0'i64 ..< int64(max(r.target.len, model.target.len)):
      if inWindows(beyond, i): continue
      doAssert i < r.target.len and i < model.target.len and r.target[int(i)] == model.target[int(i)],
               "target differs from the model at " & $i & ", outside every unconfirmed window" & where

proc checkStop(p: CopyPlan; r: SimResult; src: seq[byte]; halt: StopKind; where: string) =
  ## D-error-key, stops: bytesOut is a confirmed prefix (checkCommon) on which
  ## the target holds the serial windows, nothing outside an issued window is
  ## touched, and the ending is failed only for a failure fed before the stop.
  ## No transfer issues after the stop, a close cancels the pending writes and
  ## an interrupt none: the shell checked those as it ran.
  let o = r.outcome
  if r.errorsBeforeHalt > 0:
    doAssert o.ending.kind == ekFailed, "a failure fed before the stop was not reported" & where
  elif r.confirmed == r.windows:
    doAssert o.ending.kind == ekEnded, "a stop that cut nothing short changed the ending" & where
  else:
    doAssert o.ending.kind == ekStopped, "ending " & $o.ending.kind & " after a stop" & where
  if r.abandonedWrites > 0:
    doAssert halt == skClose and o.ending.kind != ekEnded, "an abandoned write and a whole copy" & where
  var k = 0
  for t in transfers(p):
    if k >= r.confirmed: break
    let want = expectedWindow(p, t, src, r.base)
    doAssert int(t.dstOff) + t.len <= r.uncut.len and
             r.uncut[int(t.dstOff) ..< int(t.dstOff) + t.len] == want,
             "confirmed window " & $k & " is not on the target" & where
    inc k
  doAssert r.uncut.len >= r.base.len, "the target shrank" & where
  for i in 0'i64 ..< int64(r.uncut.len):
    if inWindows(r.issued, i): continue
    # Past the old end, a write further on leaves a zero-filled gap.
    let was = if i < r.base.len: r.base[int(i)] else: 0'u8
    doAssert r.uncut[int(i)] == was, "the target changed at " & $i & ", outside every issued window" & where

var runs, refused, halts, closes, failures, reordered, deep, abandoned, lowered = 0

proc check1(d: Draw) =
  inc runs
  let (srcE, dstE) = endpoints(d.c)
  let planned = plan(request(d.c), srcE.info, dstE.info)
  if planned.isErr:
    inc refused
    return
  let p = planned.get
  let where = "\n  " & lit(d)
  let src = pattern(d.c.srcLen)
  let dst0 = pattern(d.c.oldLen, 7)
  let shape = shapes[d.shape]
  let r = simulate(p, src, dst0, d.c.resize, optsOf(d), chooser(d.order), where)
  checkCommon(p, r, shape, where)
  if r.reordered: inc reordered
  if r.maxSrc > 1 or r.maxDst > 1: inc deep
  if r.outcome.ending.kind == ekFailed: inc failures
  if r.outcome.later.len > 0: inc lowered
  doAssert r.maxSrc <= int(shape.readDepth) and r.maxDst <= int(shape.writeDepth), "depth exceeded" & where
  if r.halted:
    inc halts
    if d.halt == skClose: inc closes
    abandoned += r.abandonedWrites
    checkStop(p, r, src, d.halt, where)
  else:
    checkFailure(p, r, serialModel(p, src, dst0, d.c.resize, script(d.c)), shape, d.c.resize, where)

# --- hand-built plans for the enumerations ---

proc filePlan(srcLen, oldLen, srcOff, dstOff, transfer: int; notrunc = false; unit = 512): CopyPlan =
  let src = newMemEndpoint(pattern(srcLen), unit, unlimited, rSrc, caps = {Cap.cRead})
  let dst = newMemEndpoint(pattern(oldLen, 7), unit, unlimited, rDst)
  let planned = plan(PlanRequest(srcOff: Pos[rSrc](int64(srcOff)), dstOff: Pos[rDst](int64(dstOff)),
                                 count: none(int64), transferSize: TransferSize(transfer),
                                 eof: (if notrunc: eofKeep else: eofTruncate)), src.info, dst.info)
  doAssert planned.isOk
  planned.get

proc enumerate(p: CopyPlan; src, dst0: seq[byte]; o: SimOpts; what: string): int =
  ## Every completion order of one run, each held to the property its ending
  ## calls for. Returns the number of orders.
  let odo = Odometer()
  let model = serialModel(p, src, dst0, true, SerialScript(srcFail: o.srcFail, dstFail: o.dstFail))
  while true:
    let where = "\n  " & what & ", order " & $result
    let r = simulate(p, src, dst0, true, o, proc (n: int): int = odo.pick(n), where)
    checkCommon(p, r, o.shape, where)
    if r.halted: checkStop(p, r, src, o.halt, where)
    else: checkFailure(p, r, model, o.shape, true, where)
    inc result
    doAssert result < 2_000_000, "the enumeration ran away" & where
    if not odo.advance: break

suite "pipeline: the command sequence":
  test "records: the source's first, then the target's":
    let s = Shape(readDepth: 2, writeDepth: 3, slots: 6)
    check records(s) == (src: 2, dst: 3)
    let x = initPipeline(filePlan(2048, 0, 0, 0, 512), s)
    check side(x, Rec(0)) == rSrc
    check side(x, Rec(1)) == rSrc
    check side(x, Rec(2)) == rDst
    check side(x, Rec(4)) == rDst
    check x.inFlight == 0

  test "an empty plan is at its end at once":
    var x = initPipeline(filePlan(0, 0, 0, 0, 512), shapes[0])
    var c = default(Cmd)
    check not x.next(c)
    check x.inFlight == 0
    let o = x.outcome
    check o.ending.kind == ekEnded
    check (o.bytesIn, o.bytesOut, o.beyond, o.later.len) == (0'i64, 0'i64, 0, 0)

  test "one aligned window: read, compose, filled, write, confirmed":
    var x = initPipeline(filePlan(512, 0, 0, 0, 512), shapes[0])
    var c = default(Cmd)
    var kinds: seq[CmdKind]
    check x.next(c)
    check c.kind == cRead
    check x.inFlight == 1
    check not x.next(c)          # nothing until the read completes
    x.done(c.rec, IoResult.ok(512))
    while x.next(c):
      kinds.add c.kind
      if c.kind == cWrite: x.done(c.rec, IoResult.ok(512))
    check kinds == @[cCompose, cFilled, cWrite, cConfirmed]
    let o = x.outcome
    check o.ending.kind == ekEnded
    check (o.bytesIn, o.bytesOut) == (512'i64, 512'i64)

  test "depth 1 keeps one read and one write in flight; one slot is serial":
    for (shape, want) in [(shapes[0], 2), (shapes[1], 1)]:
      var x = initPipeline(filePlan(8 * 512, 0, 0, 0, 512), shape)
      var c = default(Cmd)
      var pendingRead, pendingWrite = none(Rec)
      var most = 0
      while true:
        while x.next(c):
          if c.kind == cRead: pendingRead = some(c.rec)
          elif c.kind == cWrite: pendingWrite = some(c.rec)
        most = max(most, x.inFlight)
        if x.inFlight == 0: break
        # Finish the read first, so a write and the next read overlap where they may.
        if pendingRead.isSome:
          x.done(pendingRead.get, IoResult.ok(512))
          pendingRead = none(Rec)
        elif pendingWrite.isSome:
          x.done(pendingWrite.get, IoResult.ok(512))
          pendingWrite = none(Rec)
      check most == want
      check x.outcome.bytesOut == 8 * 512

  test "a read that aborts with no stop is an ordinary error":
    var x = initPipeline(filePlan(2048, 0, 0, 0, 512), shapes[0])
    var c = default(Cmd)
    check x.next(c)
    x.done(c.rec, IoResult.err(WinddError(op: opRead, role: rSrc, at: 0,
                                          cause: win32Cause(errOperationAborted))))
    check not x.next(c)
    let o = x.outcome
    check o.ending.kind == ekFailed
    check o.ending.error.cause.isWin32(errOperationAborted)
    check (o.bytesIn, o.bytesOut) == (0'i64, 0'i64)

  test "a cancelled read that aborts is abandoned and the ending is stopped":
    var x = initPipeline(filePlan(2048, 0, 0, 0, 512), shapes[0])
    var c = default(Cmd)
    check x.next(c)
    let rec = c.rec
    x.halt(skInterrupt)
    check x.next(c)
    check c.kind == cCancel
    check c.rec == rec
    check not x.next(c)
    check x.inFlight == 1        # the cancelled read still completes
    x.done(rec, IoResult.err(WinddError(op: opRead, role: rSrc, at: 0,
                                        cause: win32Cause(errOperationAborted))))
    check not x.next(c)
    let o = x.outcome
    check o.ending.kind == ekStopped
    check o.later.len == 0

  test "an interrupt lets a pending write finish; a close cancels it, and it ends stopped":
    for why in [skInterrupt, skClose]:
      var x = initPipeline(filePlan(512, 0, 0, 0, 512), shapes[0])
      var c = default(Cmd)
      check x.next(c)
      x.done(c.rec, IoResult.ok(512))
      while x.next(c):
        if c.kind == cWrite: break
      check c.kind == cWrite
      let rec = c.rec
      if why == skClose: x.halt(skClose) else: x.halt(skInterrupt)
      if why == skClose:
        check x.next(c)
        check c.kind == cCancel
        check c.rec == rec
        check not x.next(c)
        x.done(rec, IoResult.err(WinddError(op: opWrite, role: rDst, at: 0,
                                            cause: win32Cause(errOperationAborted))))
        check not x.next(c)
        let o = x.outcome
        check o.ending.kind == ekStopped
        check (o.bytesIn, o.bytesOut, o.beyond, o.later.len) == (512'i64, 0'i64, 1, 0)
      else:
        check not x.next(c)
        x.done(rec, IoResult.ok(512))
        check x.next(c)
        check c.kind == cConfirmed
        check not x.next(c)
        let o = x.outcome
        check o.ending.kind == ekEnded     # the stop cut nothing short
        check (o.bytesOut, o.beyond) == (512'i64, 0)

  test "halt only escalates":
    var x = initPipeline(filePlan(512, 0, 0, 0, 512), shapes[0])
    var c = default(Cmd)
    check x.next(c)
    x.done(c.rec, IoResult.ok(512))
    while x.next(c):
      if c.kind == cWrite: break
    x.halt(skClose)
    x.halt(skInterrupt)          # a later interrupt does not take the close back
    check x.next(c)
    check c.kind == cCancel
    x.halt(skClose)              # idempotent: no second cancel
    check not x.next(c)

  test "a failure fed after the stop is kept in later, not reported":
    var x = initPipeline(filePlan(512, 0, 0, 0, 512), shapes[0])
    var c = default(Cmd)
    check x.next(c)
    x.done(c.rec, IoResult.ok(512))
    while x.next(c):
      if c.kind == cWrite: break
    x.halt(skInterrupt)
    x.done(c.rec, IoResult.err(WinddError(op: opWrite, role: rDst, at: 0,
                                          cause: win32Cause(errLockViolation))))
    check not x.next(c)
    let o = x.outcome
    check o.ending.kind == ekStopped
    check o.later.len == 1
    check o.beyond == 1

  test "an ABORTED read fed after a halt is abandoned, not kept in later":
    for why in [skInterrupt, skClose]:
      var x = initPipeline(filePlan(512, 0, 0, 0, 512), shapes[0])
      var c = default(Cmd)
      check x.next(c)
      check c.kind == cRead
      x.halt(why)                  # the completion lands before the cancel is handed out
      x.done(c.rec, IoResult.err(WinddError(op: opRead, role: rSrc, at: 0,
                                            cause: win32Cause(errOperationAborted))))
      check not x.next(c)
      let o = x.outcome
      check o.ending.kind == ekStopped
      check o.later.len == 0

  test "an ABORTED write is abandoned after a close, and a real error after an interrupt":
    for (why, kept) in [(skClose, 0), (skInterrupt, 1)]:
      var x = initPipeline(filePlan(512, 0, 0, 0, 512), shapes[0])
      var c = default(Cmd)
      check x.next(c)
      x.done(c.rec, IoResult.ok(512))
      while x.next(c):
        if c.kind == cWrite: break
      x.halt(why)
      x.done(c.rec, IoResult.err(WinddError(op: opWrite, role: rDst, at: 0,
                                            cause: win32Cause(errOperationAborted))))
      check not x.next(c)
      let o = x.outcome
      check o.ending.kind == ekStopped
      check o.later.len == kept

  test "a short write is a failure at its window":
    var x = initPipeline(filePlan(1024, 0, 0, 0, 512), shapes[1])
    var c = default(Cmd)
    check x.next(c)
    x.done(c.rec, IoResult.ok(512))
    while x.next(c):
      if c.kind == cWrite: break
    x.done(c.rec, IoResult.ok(100))
    check not x.next(c)
    let o = x.outcome
    check o.ending.kind == ekFailed
    check (o.ending.error.op, o.ending.error.role, o.ending.error.at) == (opWrite, rDst, 0'i64)
    check o.ending.error.cause.text == "short write"
    check (o.bytesIn, o.bytesOut) == (512'i64, 0'i64)

  test "a staged plan has one stage per source record, past the windows":
    let p = filePlan(4096, 0, 100, 0, 512)     # skew 100: every window is staged
    check p.needsStage
    let s = shapes[2]
    check arenaBytes(p, s) == int64(s.slots) * 512 + int64(s.readDepth) * (512 + 512)
    var x = initPipeline(p, s)
    var c = default(Cmd)
    var stages: seq[int]
    while x.next(c):
      check c.kind == cRead
      check c.buf.at >= int(s.slots) * 512
      check int64(c.buf.at + c.buf.len) <= arenaBytes(p, s)
      stages.add c.buf.at
    check stages.len == 2 and stages[0] != stages[1]
    check arenaBytes(filePlan(4096, 0, 0, 0, 512), s) == int64(s.slots) * 512

suite "pipeline: every completion order of small copies":
  # Four one-unit windows; the faults sit in windows 1 and 2.
  let src = pattern(2048)
  let dst0 = pattern(0, 7)
  let p = filePlan(2048, 0, 0, 0, 512)

  test "no fault, a source failure, a write failure, both, at three shapes":
    var orders = 0
    for si in [0, 1, 2]:
      for (sf, df) in [(none(int64), none(int64)), (some(600'i64), none(int64)),
                       (none(int64), some(600'i64)), (some(1100'i64), some(600'i64)),
                       (some(600'i64), some(1100'i64))]:
        orders += enumerate(p, src, dst0, SimOpts(shape: shapes[si], mode: mDeferred, srcFail: sf, dstFail: df),
                            "shape " & $si & " srcFail " & $sf & " dstFail " & $df)
    echo "    enumerated failure orders: ", orders
    check orders > 100

  test "a write failure below a source failure supersedes it in every order":
    # Window 2's read fails; window 0's write fails. Serially the write is the error.
    discard enumerate(p, src, dst0, SimOpts(shape: shapes[2], mode: mDeferred,
                                           srcFail: some(1100'i64), dstFail: some(10'i64)), "supersede")
    let m = serialModel(p, src, dst0, true, SerialScript(srcFail: some(1100'i64), dstFail: some(10'i64)))
    check (m.op, m.at, m.bytesIn, m.bytesOut) == (opWrite, 0'i64, 512'i64, 0'i64)

  test "inline, every transfer completing at issue":
    for si in 0 .. shapes.high:
      check enumerate(p, src, dst0, SimOpts(shape: shapes[si], mode: mInline), "inline shape " & $si) == 1

  test "a stop or a close at every step, every order after it":
    var orders = 0
    let p3 = filePlan(1536, 0, 0, 0, 512)
    let src3 = pattern(1536)
    for si in [0, 1, 2]:
      for why in [skInterrupt, skClose]:
        for at in 0 .. 30:
          orders += enumerate(p3, src3, dst0, SimOpts(shape: shapes[si], mode: mDeferred, halt: why, haltAt: at),
                              "shape " & $si & " " & $why & " at step " & $at)
    echo "    enumerated stop orders: ", orders
    check orders > 1000

  test "merge reads: a window that keeps target bytes, every order":
    # seek=100 with notrunc over a longer target: head and tail merges.
    let pm = filePlan(1200, 3000, 0, 100, 512, notrunc = true)
    check pm.needsTargetRead
    var orders = 0
    for si in [0, 1, 2]:
      for (sf, df) in [(none(int64), none(int64)), (some(10'i64), some(10'i64)), (none(int64), some(1400'i64))]:
        orders += enumerate(pm, pattern(1200), pattern(3000, 7),
                            SimOpts(shape: shapes[si], mode: mDeferred, srcFail: sf, dstFail: df),
                            "merge shape " & $si & " srcFail " & $sf & " dstFail " & $df)
    echo "    enumerated merge orders: ", orders

suite "pipeline: randomised runs against the serial model (D-error-key)":
  test "failures, stops and closes over the engine fuzz's cases":
    let r = forAll(draws(), check1, Settings(maxExamples: gateExamples, seed: seed, printEvents: false))
    if r.outcome != otPassed:
      if r.counterexample.isSome: echo "seed case: ", lit(r.counterexample.get)
      doAssert false, repro(r)
    echo "    pipeline gate: ", runs, " runs, ", refused, " refused by the planner, ", failures,
         " failed endings, ", halts, " stopped (", closes, " closes, ", abandoned, " writes abandoned), ",
         reordered, " reordered, ", deep, " with more than one in flight on a side, ", lowered,
         " with drained errors"
    # Not vacuous: each kind of run happened.
    check runs - refused > gateExamples div 4
    check failures > 500
    check halts > 500
    check closes > 200
    check abandoned > 0
    check reordered > 300
    check deep > 200
    check lowered > 20

suite "pipeline: long plans, where the order has room to differ":
  test "forty windows, random faults, stops and orders at every shape":
    var sims, failed, stopped, reorderedRuns, deepRuns, drained, beyondRuns = 0
    for n in 0 ..< 6000:
      let pickN = chooser(n + 1)
      let geo = pickN(4)
      let srcOff = [0, 512, 100, 1300][geo]
      let dstOff = [0, 1024, 0, 700][pickN(4)]
      let notrunc = pickN(2) == 0
      let oldLen = [0, 3000, 30000][pickN(3)]
      let srcLen = 40 * 512 + srcOff + [0, 0, 77][pickN(3)]
      let p = filePlan(srcLen, oldLen, srcOff, dstOff, [512, 1024][pickN(2)], notrunc = notrunc)
      let reach = max(srcLen, oldLen) + 1024
      var o = SimOpts(shape: shapes[pickN(shapes.len)], mode: Mode(pickN(3)), earlyData: pickN(2) == 0,
                      cancelMayComplete: pickN(3) == 0)
      if pickN(2) == 0: o.srcFail = some(int64(pickN(reach)))
      if pickN(2) == 0: o.dstFail = some(int64(pickN(reach)))
      if pickN(3) == 0:
        o.halt = if pickN(2) == 0: skInterrupt else: skClose
        o.haltAt = pickN(300)
      let where = "\n  long plan " & $n
      let src = pattern(srcLen)
      let dst0 = pattern(oldLen, 7)
      let r = simulate(p, src, dst0, true, o, chooser(n * 31 + 7), where)
      checkCommon(p, r, o.shape, where)
      if r.halted:
        checkStop(p, r, src, o.halt, where)
        inc stopped
      else:
        checkFailure(p, r, serialModel(p, src, dst0, true, SerialScript(srcFail: o.srcFail, dstFail: o.dstFail)),
                     o.shape, true, where)
      inc sims
      if r.outcome.ending.kind == ekFailed: inc failed
      if r.reordered: inc reorderedRuns
      if r.maxSrc > 1 and r.maxDst > 1: inc deepRuns
      if r.outcome.later.len > 0: inc drained
      if r.outcome.beyond > 1: inc beyondRuns
    echo "    long plans: ", sims, " runs, ", failed, " failed, ", stopped, " stopped, ", reorderedRuns,
         " reordered, ", deepRuns, " deep on both sides, ", drained, " with drained errors, ", beyondRuns,
         " with windows beyond a failed write"
    check failed > 1000
    check stopped > 500
    check reorderedRuns > 1000
    check deepRuns > 1000
    check drained > 100
    check beyondRuns > 20

suite "pipeline: a same-file copy with the target behind the source":
  proc memOracle(p: CopyPlan; file0: seq[byte]): seq[byte] =
    ## The serial copy on one buffer: each window read, merged, composed and
    ## written before the next is read.
    result = file0
    for t in transfers(p):
      var window = newSeq[byte](t.len)
      var stage = newSeq[byte](t.srcLen)
      for i in 0 ..< t.srcLen:
        if int(t.srcOff) + i < result.len: stage[i] = result[int(t.srcOff) + i]
      case t.how.staging
      of sDirect:
        for i in 0 ..< t.srcLen: window[i] = stage[i]
        compose(t.how, window, newSeq[byte](0))
      of sStaged:
        for r in t.how.targetReads:
          for i in 0 ..< r.len:
            if int(t.dstOff) + r.at + i < result.len: window[r.at + i] = result[int(t.dstOff) + r.at + i]
        compose(t.how, window, stage)
      if int(t.dstOff) + t.len > result.len: result.setLen(int(t.dstOff) + t.len)
      for i in 0 ..< t.len: result[int(t.dstOff) + i] = window[i]

  test "notrunc onto itself matches the Mem oracle at every shape, any order":
    const fileLen = 16 * 512
    let file0 = pattern(fileLen)
    var sims, moved = 0
    for (srcOff, dstOff) in [(2048, 0), (1536, 512), (700, 0), (5000, 300), (513, 512), (4096, 100), (512, 0)]:
      for transfer in [512, 1024, 2048]:
        let p = filePlan(fileLen, fileLen, srcOff, dstOff, transfer, notrunc = true)
        doAssert not overlapsAhead(p.srcOff, p.dstOff, p.len)
        let want = memOracle(p, file0)
        if want != file0: inc moved
        for si in 0 .. shapes.high:
          for order in 0 ..< 40:
            let where = "\n  same file: skip " & $srcOff & " seek " & $dstOff & " transfer " & $transfer &
                        " shape " & $si & " order " & $order
            let o = SimOpts(shape: shapes[si], mode: Mode(order mod 3), earlyData: order mod 2 == 0,
                            sameFile: true)
            let r = simulate(p, @[], file0, true, o, chooser(order * 7919 + si), where)
            doAssert r.outcome.ending.kind == ekEnded, "ending " & $r.outcome.ending.kind & where
            doAssert r.outcome.bytesOut == p.len, "bytesOut " & $r.outcome.bytesOut & where
            doAssert r.target == want, "the file differs from the serial copy" & where
            inc sims
    echo "    same-file runs: ", sims
    check moved > 0
