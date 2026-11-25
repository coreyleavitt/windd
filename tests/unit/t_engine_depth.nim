## RFC-0003 s17: the shell at depth N. Mem runs deferred (`pends` and `late`): a
## transfer is performed when its record is reaped, so the order a Deferred queue
## releases records in (`pick`) is the order the data lands in, and the fuzz can
## reorder. Held here: two or more reads in flight before the first completes, a
## reverse order that is byte-exact, a failure at window f that writes every
## window below f, a close that cancels writes and an interrupt that does not, a
## notrunc file that grew and is cut by finalEof after the drain, a Defect that
## leaves every record completed, the arena carved from one aligned allocation,
## and D-error-key's three properties against the serial model at (1,1), (2,2)
## and (8,8) over random completion orders.

import std/[atomics, options, unittest]
import vendor/results
import ../../vendor/nelli/nelli/[strategy, engine, datasource]
import ../../vendor/nelli/nelli/int128
import windd/[alignedbuf, endpoint, errors, plan, shape, stop]
import windd/engine as copyengine
import ../support/[completions, enginecase, memendpoint, serialmodel, teststop]

const
  seed = 0x44455054484eu64
  examples = 2000                 # per shape
  targetShorterMsg = "target shorter than planned (changed during the copy?)"
  unit = 512

type
  Pick = proc (n: int): int {.closure, raises: [], gcsafe.}

  Seen = ref object
    filled, confirmed: seq[tuple[off: int64, n: int]]

proc ring(depth: int): Shape = ringOf(Depth(depth), Depth(depth))

proc reverse(): Pick =
  result = proc (n: int): int = n - 1

proc shuffled(seed: uint64): Pick =
  var s = seed
  result = proc (n: int): int =
    s = s * 6364136223846793005'u64 + 1442695040888963407'u64
    int((s shr 33) mod uint64(n))

proc seenTaps(s: Seen): Taps =
  result.filled = proc (off: Pos[rDst]; payload: openArray[byte]) =
    s.filled.add (off: int64(off), n: payload.len)
  result.confirmed = proc (off: Pos[rDst]; payload: openArray[byte]) =
    s.confirmed.add (off: int64(off), n: payload.len)

proc newDeferred(pick: Pick; batchMax = 0): DeferredCompletions =
  result = newDeferredCompletions()
  result.pick = pick
  result.batchMax = batchMax

proc makeLate(e: MemEndpoint) =
  e.pends = true
  e.late = true

type Rig = object
  src, dst: MemEndpoint
  p: CopyPlan
  data: seq[byte]

proc rig(windows: int; oldLen = 0; dstOff = 0; notrunc = false): Rig =
  let data = pattern(windows * unit)
  let src = newMemEndpoint(data, unit, role = rSrc, caps = {cRead})
  let dst = newMemEndpoint(pattern(oldLen, 7), unit, role = rDst)
  src.makeLate
  dst.makeLate
  let p = plan(PlanRequest(dstOff: Pos[rDst](int64(dstOff)), transferSize: TransferSize(unit),
                           eof: (if notrunc: eofKeep else: eofTruncate)),
               src.info, dst.info).get
  Rig(src: src, dst: dst, p: p, data: data)

proc run(r: Rig; shape: Shape; q: DeferredCompletions; stop = noStop(); taps = Taps()): copyengine.Outcome =
  copy(r.p, r.src.asEnd(rSrc), r.dst.asEnd(rDst), shape, Completions(q), taps, stop)

proc finished(q: DeferredCompletions) =
  doAssert Completions(q).outstanding == 0, "records left outstanding"
  doAssert FakeCompletions(q).tableSize == 0, "records left in the queue's table"
  Completions(q).close()

# ---- the carve ----------------------------------------------------------------

suite "the arena is carved, not allocated":
  test "carve names a sub-buffer of the one allocation, at an aligned offset inside it":
    let b = newAlignedBuf(16384).get
    check cast[int](b.carve(4096, 4096, 4096)) == cast[int](b.data) + 4096
    check cast[int](b.carve(0, 0, 4096)) == cast[int](b.data)
    expect AssertionDefect: discard b.carve(512, 512, 4096)      # not on a unit
    expect AssertionDefect: discard b.carve(12288, 8192, 4096)   # past the end
    expect AssertionDefect: discard b.carve(-4096, 4096, 4096)

  test "at (8, 8) every slot and stage a staged plan uses is a unit-aligned part of one allocation":
    # Mem refuses a buffer address that is not a multiple of the sector size, so a
    # carve at a bad offset fails the copy; the allocator records every call.
    var sizes: seq[int]
    let src = newMemEndpoint(pattern(64 * 1024), 4096, role = rSrc, caps = {cRead})
    let dst = newMemEndpoint(pattern(128 * 1024), 4096, role = rDst)
    src.makeLate
    dst.makeLate
    let p = plan(PlanRequest(srcOff: Pos[rSrc](512), transferSize: 8192), src.info, dst.info).get
    let q = newDeferred(shuffled(7))
    let alloc = proc (n: int): AllocResult {.closure, raises: [], gcsafe.} =
      {.cast(gcsafe).}: sizes.add n
      newAlignedBuf(n)
    let o = copy(p, src.asEnd(rSrc), dst.asEnd(rDst), ring(8), Completions(q), Taps(), noStop(), alloc)
    q.finished
    check o.ending.kind == ekEnded
    check sizes.len == 1
    check src.peak > 1

# ---- depth in the shell -------------------------------------------------------

suite "the shell at depth":
  test "two or more reads are in flight before the first completes":
    let r = rig(16)
    var atFirstReap = -1
    let q = newDeferred(proc (n: int): int =
      {.cast(gcsafe).}:
        if atFirstReap < 0: atFirstReap = r.src.inFlight
      0)
    let o = r.run(ring(8), q)
    q.finished
    check o.ending.kind == ekEnded
    check atFirstReap == 8              # every read of the ring was issued first
    check r.src.peak == 8

  test "at (2, 2) a write is in flight beside the reads":
    let r = rig(16)
    let q = newDeferred(shuffled(3), batchMax = 1)
    discard r.run(ring(2), q)
    q.finished
    check r.src.peak == 2
    check r.dst.peak == 2

  test "completing in reverse order is byte-exact, and the taps stay in plan order":
    for batch in [0, 1]:
      let r = rig(16)
      let q = newDeferred(reverse(), batch)
      let seen = Seen()
      let o = r.run(ring(8), q, taps = seenTaps(seen))
      q.finished
      check o.ending.kind == ekEnded
      check (o.bytesIn, o.bytesOut) == (int64(16 * unit), int64(16 * unit))
      check o.beyond == 0
      check r.dst.contents == r.data
      for i, f in seen.filled: check f.off == int64(i * unit)
      for i, f in seen.confirmed: check f.off == int64(i * unit)
      check seen.confirmed.len == 16

  test "a write that fails at window f leaves every window below f written":
    for f in [1, 5, 11]:
      let r = rig(16)
      r.dst.failAt = some(int64(f * unit + 7))
      let q = newDeferred(reverse(), 1)
      let o = r.run(ring(8), q)
      q.finished
      check o.ending.kind == ekFailed
      check o.ending.error.op == opWrite
      check o.ending.error.at == int64(f * unit)
      check o.bytesOut == int64(f * unit)
      check o.bytesIn == int64((f + 1) * unit)
      check r.dst.contents == r.data[0 ..< f * unit]     # truncated to the confirmed prefix

  test "a read that fails at window f leaves every window below f written":
    let r = rig(16)
    r.src.failAt = some(int64(9 * unit))
    let q = newDeferred(shuffled(11))
    let o = r.run(ring(8), q)
    q.finished
    check o.ending.kind == ekFailed
    check o.ending.error.op == opRead
    check o.ending.error.at == int64(9 * unit)
    check o.bytesOut == int64(9 * unit)
    check r.dst.contents == r.data[0 ..< 9 * unit]

# ---- stops --------------------------------------------------------------------

proc stopOnFirstWrite(r: Rig; ts: TestStop; kind: StopKind): DeferredCompletions =
  ## Hands records out oldest first, one a reap, and raises the stop at the first
  ## reap that finds a write in flight.
  var fired = false
  newDeferred(proc (n: int): int =
    {.cast(gcsafe).}:
      if not fired and r.dst.inFlight > 0:
        fired = true
        r.dst.markStop()
        ts.trigger(kind)
    0, 1)

suite "a stop at depth":
  test "a close cancels the writes in flight and the copy ends stopped":
    let r = rig(16)
    let ts = newTestStop()
    let q = stopOnFirstWrite(r, ts, skClose)
    let o = r.run(ring(8), q, ts.sig)
    q.finished
    check o.ending.kind == ekStopped
    check r.dst.cancels > 0
    check r.dst.writesAfterStop == 0          # no write issued after the stop
    check r.src.cancels > 0 or r.src.peak > 0
    check o.bytesOut < int64(16 * unit)
    check r.dst.contents.len == int(o.bytesOut)
    check r.dst.contents == r.data[0 ..< int(o.bytesOut)]

  test "Ctrl+C cancels the reads and lets the issued writes finish":
    let r = rig(16)
    let ts = newTestStop()
    let q = stopOnFirstWrite(r, ts, skInterrupt)
    let o = r.run(ring(8), q, ts.sig)
    q.finished
    check o.ending.kind == ekStopped
    check r.dst.cancels == 0
    check r.dst.writesAfterStop == 0
    check r.src.cancels > 0
    check o.bytesOut > 0
    check o.bytesOut < int64(16 * unit)
    check r.dst.contents == r.data[0 ..< int(o.bytesOut)]

# ---- finalEof -----------------------------------------------------------------

suite "the end of a grown notrunc file":
  test "windows landed beyond bytesOut do not leave the file longer than max(old length, dstOff + bytesOut)":
    # Old length 2 units, seek 1 unit, a write failing at window 3: writes 4..7
    # land first (reverse order), the file grew to 9 units, and the cut after the
    # drain brings it to max(2, 1 + 3) units.
    let r = rig(8, oldLen = 2 * unit, dstOff = unit, notrunc = true)
    r.dst.failAt = some(int64(unit + 3 * unit + 1))
    let q = newDeferred(reverse(), 1)
    let o = r.run(ring(8), q)
    q.finished
    check o.ending.kind == ekFailed
    check o.bytesOut == int64(3 * unit)
    check o.beyond > 0
    var grew = 0
    for w in r.dst.writeLog: grew = max(grew, int(w.off) + w.data.len)
    check grew > 4 * unit                    # windows past the cut really landed
    check r.dst.contents.len == max(2 * unit, unit + 3 * unit)
    check r.dst.contents[unit ..< 4 * unit] == r.data[0 ..< 3 * unit]

# ---- a Defect -----------------------------------------------------------------

suite "a Defect at depth leaves every record completed":
  # A drain that stops one short leaves a record only when its reaps end on it, so
  # the case runs at every reap batch size: at 1 the last record is always left.
  for confirmed in [false, true]:
   for batch in [1, 2, 3]:
    test "from the " & (if confirmed: "confirmed" else: "filled") & " tap, reaping " & $batch & " a time":
      let r = rig(16)
      let q = newDeferred(nil, batch)         # oldest first
      var n = 0
      var pending = -1
      let tap = proc (off: Pos[rDst]; payload: openArray[byte]) =
        {.cast(gcsafe).}:
          inc n
          if n == 4:
            pending = Completions(q).outstanding
            raise newException(AssertionDefect, "test defect")
      var taps: Taps
      if confirmed: taps.confirmed = tap else: taps.filled = tap
      expect AssertionDefect:
        discard r.run(ring(8), q, taps = taps)
      check pending > 1                      # several records were really pending
      check Completions(q).outstanding == 0
      check FakeCompletions(q).tableSize == 0
      Completions(q).close()

# ---- against the serial model -------------------------------------------------

type Window = tuple[off: int64, len: int]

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
  ## The target when `done` payload bytes are confirmed and nothing else landed.
  result = pattern(c.oldLen, 7)
  if c.stop == CaseStop.skBefore: return
  if c.resize and p.eof == eofTruncate: result.setLen(c.dstOff)
  if done > 0:
    let src = pattern(c.srcLen)
    let endAt = c.dstOff + int(done)
    if result.len < endAt: result.setLen(endAt)
    for i in 0 ..< int(done): result[c.dstOff + i] = src[c.srcOff + i]
  if c.resize: result.setLen(int(int64(finalEof(p, done))))

var executions, refusals, deep, failures, stops, serial, reached, peakWant = 0

proc check1(c: Case; shape: Shape; order: int) =
  inc executions
  let (src, dst) = endpoints(c)
  let planned = plan(request(c), src.info, dst.info)
  if planned.isErr:
    inc refusals
    return
  let p = planned.get
  let where = "\n  shape: " & $shape & ", order: " & $order & "\n  case: " & lit(c)
  let model = serialModel(p, pattern(c.srcLen), pattern(c.oldLen, 7), c.resize, script(c))
  let unstopped = block:
    var s = script(c)
    s.stop = ssNone
    serialModel(p, pattern(c.srcLen), pattern(c.oldLen, 7), c.resize, s)
  src.makeLate
  dst.makeLate

  var flag: Atomic[bool]
  flag.store(c.stop == CaseStop.skBefore)
  let at = c.stopAt
  let flagPtr = addr flag
  # D-error-key: no write is issued after the stop is raised; each raise marks the
  # count of writes started so far on the target.
  case c.stop
  of CaseStop.skNone: discard
  of CaseStop.skBefore: dst.markStop()
  of CaseStop.skAfterWrite:
    dst.onWrite = proc (e: MemEndpoint; writes: int) =
      if writes == at:
        dst.markStop()
        flagPtr[].store(true)
  of CaseStop.skInSrcRead:
    src.onRead = proc (e: MemEndpoint; reads: int) =
      if reads == at:
        dst.markStop()
        flagPtr[].store(true)
  of CaseStop.skInDstRead:
    dst.onRead = proc (e: MemEndpoint; reads: int) =
      if reads == at:
        dst.markStop()
        flagPtr[].store(true)

  let q = newDeferred(shuffled(seed + uint64(order)), order mod 3)
  let seen = Seen()
  let o = copy(p, src.asEnd(rSrc), dst.asEnd(rDst), shape, Completions(q), seenTaps(seen),
               initStop(addr flag))
  doAssert Completions(q).outstanding == 0, "records left outstanding" & where
  doAssert FakeCompletions(q).tableSize == 0, "records left in the queue's table" & where
  Completions(q).close()
  if src.peak > 1 or dst.peak > 1: inc deep
  if src.peak >= peakWant: inc reached
  doAssert dst.writesAfterStop == 0, "a write was issued after the stop: " & $dst.writesAfterStop & where
  if o.ending.kind == ekFailed: inc failures
  if o.ending.kind == ekStopped: inc stops

  # The confirmed prefix is whole windows.
  var windows: seq[Window]
  var sum = 0'i64
  var k = -1
  if o.bytesOut == 0: k = 0
  for t in transfers(p):
    windows.add (off: int64(t.dstOff), len: t.len)
    sum += int64(t.how.payload)
    if sum == o.bytesOut and k < 0: k = windows.len
  doAssert k >= 0, "bytesOut " & $o.bytesOut & " is not a whole number of windows" & where
  doAssert o.bytesIn >= o.bytesOut, "bytesOut past bytesIn" & where
  doAssert o.beyond <= int(shape.slots), "more windows beyond than the ring holds" & where

  # D-error-key: a failure or a plain end is the serial model's; a stop is held to
  # the prefix properties (a failure under a stop is one the plan really has).
  let exact = c.stop in {CaseStop.skNone, CaseStop.skBefore}
  if exact:
    doAssert o.ending.kind == model.kind, "ending " & $o.ending.kind & ", model " & $model.kind & where
    doAssert o.bytesIn == model.bytesIn, "bytesIn " & $o.bytesIn & ", model " & $model.bytesIn & where
    doAssert o.bytesOut == model.bytesOut, "bytesOut " & $o.bytesOut & ", model " & $model.bytesOut & where
    if o.ending.kind == ekFailed:
      let e = o.ending.error
      doAssert (e.op, e.role, e.at) == (model.op, model.role, model.at),
               "error at " & $e.op & "/" & $e.role & "/" & $e.at & ", model " &
               $model.op & "/" & $model.role & "/" & $model.at & where
      case model.why
      of mwFault: doAssert e.cause.isWin32(errLockViolation), "cause " & e.cause.text & where
      of mwSrcShort: doAssert e.cause.text == sourceShorterMsg, "cause " & e.cause.text & where
      of mwDstShort: doAssert e.cause.text == targetShorterMsg, "cause " & e.cause.text & where
  elif o.ending.kind == ekFailed:
    doAssert unstopped.kind == ekFailed, "a failure the plan does not have" & where

  # The target. Whole where nothing unconfirmed can survive: one write in flight,
  # or a truncating copy (the cut removes the windows beyond). Else the same
  # outside the windows from the first unconfirmed one on.
  let want = if exact: model.target else: prefixTarget(c, p, o.bytesOut)
  let got = dst.contents
  doAssert got.len == want.len, "target length " & $got.len & ", want " & $want.len & where
  let whole = shape.writeDepth == 1 or (c.resize and p.eof == eofTruncate)
  let from0 = if whole or k >= windows.len: int64.high else: windows[k].off
  if whole: inc serial
  for i in 0 ..< got.len:
    if int64(i) >= from0: break
    doAssert got[i] == want[i], "target differs at " & $i & where

  # The taps.
  doAssert seen.filled.len <= windows.len, "more filled taps than windows" & where
  for i, f in seen.filled:
    doAssert f.off == windows[i].off, "filled tap " & $i & " out of plan order" & where
  doAssert seen.confirmed.len <= seen.filled.len, "a confirmed tap before its filled one" & where
  var confirmedSum = 0'i64
  for i, f in seen.confirmed:
    doAssert f.off == seen.filled[i].off, "confirmed tap " & $i & " out of order" & where
    confirmedSum += int64(f.n)
  doAssert confirmedSum == o.bytesOut, "confirmed payload " & $confirmedSum & ", bytesOut " & $o.bytesOut & where

suite "the shell against the serial model at depth":
  for depth in [1, 2, 8]:
    test "shape (" & $depth & ", " & $depth & ") over random completion orders":
      executions = 0
      refusals = 0
      deep = 0
      failures = 0
      stops = 0
      serial = 0
      reached = 0
      peakWant = (if depth == 8: 4 elif depth == 2: 2 else: 1)
      var order = 0
      let r = forAll(cases(multiWindow = depth > 1), proc (c: Case) =
                       inc order
                       check1(c, ring(depth), order),
                     Settings(maxExamples: examples, seed: seed, printEvents: false))
      if r.outcome != otPassed:
        if r.counterexample.isSome: echo "seed case: ", lit(r.counterexample.get)
        doAssert false, repro(r)
      echo "    depth ", depth, ": ", executions, " runs, ", refusals, " refused, ", deep,
           " with two in flight, ", failures, " failed, ", stops, " stopped, ", serial, " whole-target"
      echo "    depth ", depth, ": ", reached, " of ", executions - refusals,
           " planned runs reach peak >= ", peakWant, " reads in flight"
      # A coverage requirement of RFC-0003 s17's "not vacuous" clause: at least half
      # the planned depth runs must hold peakWant reads in flight (it was about 8%
      # before the multiWindow bias).
      if depth > 1: check reached * 2 >= executions - refusals
