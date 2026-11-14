## The copy engine under injected faults (RFC-0002 s0b): a nelli target over the
## in-memory endpoints. Each case chooses the geometry (units, lengths, odd
## offsets and window sizes, a target that can or cannot grow), the operands
## the engine accepts (skip, seek, count and the window, in bytes), and the
## faults: a read or write error at a chosen offset, a source or target that
## holds fewer bytes than it claims (a short read), and a stop before the copy,
## after a chosen write or inside a chosen read. After each run two things are
## asserted: the target holds exactly the confirmed prefix (RFC-0001 "Length of
## the target": bytes below seek kept, the confirmed payload from skip, the
## length `finalEof`; a device target keeps its other bytes), and the exit class
## is the fault's (`copyClass`: none is 0, a read or write error is 3, a stop is
## 4). The ending is predicted exactly, by walking the plan in the engine's
## order: which transfer fails, on which operation, at which offset.
##
## Only in-memory endpoints, by construction: `Case` holds integers and no
## string, the endpoint factory takes bytes and integers, and this module
## imports no module that opens a path (no win32file, win32device or openplan),
## so no run can reach a device or a file.
##
## Coverage: src never imports nelli, so the product is not instrumented. The
## edges nelli steers by are behaviour signatures the harness records after each
## run (`recordEdge`): the ending, the fault that fired, the merges, the staging,
## the transfer count and the geometry, alone and in combination. A new
## signature is a new edge, and nelli's targeted phase explores around it.
##
## Two modes. The gate (no environment) replays the committed corpus under
## tests/fuzz/engine_corpus (nelli's directory database, read-only here) and a
## fixed-seed random budget: seconds. WINDD_FUZZ_SEC=<seconds> is the long run:
## coverage-guided chunks until the time is up, each chunk's Pareto front saved
## to the corpus; it writes tests/fuzz/engine_corpus and removes its own working
## state (the .bin) when done. Any failure it finds is printed as a Case literal
## for the "seeds" suite below, which holds every failure ever found.

import std/[atomics, hashes, monotimes, options, os, strutils, times, unittest]
import vendor/results
import ../../vendor/nelli/nelli/[strategy, engine, datasource, db]
# int128 is imported for its `<`: nelli's targeting phase compares Int128 inside a
# generic, and Nim resolves that open symbol at the instantiating module.
import ../../vendor/nelli/nelli/int128
import windd/[endpoint, errors, plan, stop]
# nelli's engine and windd's share a module name; the alias keeps them apart.
import windd/engine as copyengine
import ../support/memendpoint

const
  fuzzId = "engine-fuzz"          # nelli's test id: the corpus file is named from it
  seed = 0x57494e444442'u64        # "WINDDB": fixed, so the gate is reproducible
  gateExamples = 300
  chunkExamples = 1000             # one forAllUsing call of the long run
  corpusDir = currentSourcePath().parentDir.parentDir / "fuzz" / "engine_corpus"
  workingState = corpusDir / (fuzzId & ".bin")   # the long run's primary and secondary sections
  targetShorterMsg = "target shorter than planned (changed during the copy?)"

# ---- the case -------------------------------------------------------------

type
  StopKind = enum
    skNone        ## no stop
    skBefore      ## the flag is already up when the copy starts
    skAfterWrite  ## the flag goes up as write number `stopAt` completes
    skInSrcRead   ## the flag goes up inside source read number `stopAt`
    skInDstRead   ## the flag goes up inside target read number `stopAt`

  Case = object
    su, du: int              # units
    srcLen: int              # bytes the source holds
    srcExtra: int            # bytes the source claims beyond what it holds: a short read
    oldLen: int              # bytes the target holds
    dstExtra: int            # bytes the target claims beyond what it holds: it shrank
    resize: bool             # cResize: a file; false: a device, which cannot grow
    dstReads: bool           # cRead on the target: without it, a merge is refused
    srcOff, dstOff: int      # skip and seek, in bytes
    count: Option[int]       # bytes; none = to the source's end
    transferSize: int
    maxXfer: Option[int]     # both endpoints' cap when some
    notrunc: bool
    srcFail, dstFail: Option[int]  # any I/O touching this offset fails with code 33
    stop: StopKind
    stopAt: int              # the write or read number that raises the flag

proc lit(c: Case): string =
  ## The case as a Nim literal, for the seeds suite.
  proc o(x: Option[int]): string = (if x.isSome: "some(" & $x.get & ")" else: "none(int)")
  "Case(su: " & $c.su & ", du: " & $c.du & ", srcLen: " & $c.srcLen & ", srcExtra: " & $c.srcExtra &
    ", oldLen: " & $c.oldLen & ", dstExtra: " & $c.dstExtra & ", resize: " & $c.resize &
    ", dstReads: " & $c.dstReads & ", srcOff: " & $c.srcOff & ", dstOff: " & $c.dstOff &
    ", count: " & o(c.count) & ", transferSize: " & $c.transferSize & ", maxXfer: " & o(c.maxXfer) &
    ", notrunc: " & $c.notrunc & ", srcFail: " & o(c.srcFail) & ", dstFail: " & o(c.dstFail) &
    ", stop: " & $c.stop & ", stopAt: " & $c.stopAt & ")"

proc drawI(src: var DataSource; lo, hi: int): int = generate(integers(lo, hi), src)

proc drawOffset(src: var DataSource; u: int): int =
  ## An offset in the operand shapes: zero, aligned, aligned plus an odd byte,
  ## or blocks of an odd block size (skip=N with ibs=513).
  case drawI(src, 0, 3)
  of 0: 0
  of 1: drawI(src, 0, 8) * u
  of 2: drawI(src, 0, 8) * u + drawI(src, 1, u - 1)
  else: drawI(src, 0, 8) * [1, 3, 7, 511, 513, 1023, 4097][drawI(src, 0, 6)]

proc drawLength(src: var DataSource; u: int): int =
  ## Zero, whole units, or units plus an odd byte.
  case drawI(src, 0, 2)
  of 0: 0
  of 1: drawI(src, 1, 12) * u
  else: drawI(src, 0, 12) * u + drawI(src, 1, u - 1)

proc cases(): Strategy[Case] =
  newStrategy(proc (src: var DataSource): Case =
    const units = [512, 1024, 4096]
    result.su = units[drawI(src, 0, 2)]
    result.du = units[drawI(src, 0, 2)]
    let u = max(result.su, result.du)
    result.srcLen = drawLength(src, u)
    if drawI(src, 0, 3) == 0: result.srcExtra = drawI(src, 1, 2 * u)
    result.oldLen = drawLength(src, u)
    if drawI(src, 0, 3) == 0: result.dstExtra = drawI(src, 1, 2 * u)
    result.resize = drawI(src, 0, 1) == 1
    result.dstReads = drawI(src, 0, 4) != 0
    result.srcOff = drawOffset(src, u)
    result.dstOff = drawOffset(src, u)
    if drawI(src, 0, 1) == 1: result.count = some(drawLength(src, u))
    result.transferSize = case drawI(src, 0, 2)
      of 0: drawI(src, 1, 4) * u
      of 1: drawI(src, 1, 4) * u + drawI(src, 1, u - 1)
      else: drawI(src, 1, u)
    if drawI(src, 0, 2) == 0: result.maxXfer = some(drawI(src, 1, 8) * 512)
    result.notrunc = drawI(src, 0, 1) == 1
    let reach = max(result.srcLen + result.srcExtra, result.oldLen + result.dstExtra) + 2 * u
    if drawI(src, 0, 1) == 1: result.srcFail = some(drawI(src, 0, reach))
    if drawI(src, 0, 1) == 1: result.dstFail = some(drawI(src, 0, reach))
    result.stop = StopKind(drawI(src, 0, ord(high(StopKind))))
    result.stopAt = drawI(src, 1, 12))

# ---- the run ----------------------------------------------------------------

proc pattern(n: int; salt = 0): seq[byte] =
  ## Non-repeating bytes, never zero, so zeros in a result are always padding.
  result = newSeq[byte](n)
  for i in 0 ..< n:
    result[i] = byte(((uint64(i + salt) + 1) * 2654435761'u64 shr 7) mod 255 + 1)

proc endpoints(c: Case): tuple[src, dst: MemEndpoint] =
  ## The only endpoint factory: bytes and integers in, no path anywhere.
  let cap = if c.maxXfer.isSome: boundedBytes(c.maxXfer.get) else: unlimited
  result.src = newMemEndpoint(pattern(c.srcLen), c.su, cap, rSrc,
                              length = some(int64(c.srcLen + c.srcExtra)), caps = {cRead})
  # A raw disk refuses a read past its end; a source that claims more than it
  # holds is modelling a device that shrank, whose end the plan does not know.
  result.src.strictReads = c.srcExtra == 0
  result.src.failAt = if c.srcFail.isSome: some(int64(c.srcFail.get)) else: none(int64)
  var caps = {cWrite}
  if c.resize: caps.incl cResize
  if c.dstReads: caps.incl cRead
  result.dst = newMemEndpoint(pattern(c.oldLen, 7), c.du, cap, rDst,
                              length = some(int64(c.oldLen + c.dstExtra)), caps = caps)
  # A raw disk refuses a read past its end, and the planner's size refusal
  # keeps every merge read inside a device target; a file answers such a read
  # short, which the engine's `need` check handles. The first long run found
  # this: a strict file target refused a head-merge read past a one-byte file.
  result.dst.strictReads = not c.resize and c.dstExtra == 0
  result.dst.failAt = if c.dstFail.isSome: some(int64(c.dstFail.get)) else: none(int64)

proc request(c: Case): PlanRequest =
  PlanRequest(srcOff: Pos[rSrc](int64(c.srcOff)), dstOff: Pos[rDst](int64(c.dstOff)),
              count: (if c.count.isSome: some(int64(c.count.get)) else: none(int64)),
              transferSize: TransferSize(c.transferSize),
              eof: (if c.notrunc: eofKeep else: eofTruncate))

# ---- the oracle -------------------------------------------------------------

type
  Why = enum wCode33, wSrcShort, wDstShort
  Expect = object
    kind: EndingKind
    done: int64            # the confirmed prefix: payload of the transfers that completed
    windows: int           # transfers the plan has
    # for ekFailed:
    op: IoOp
    role: Role
    at: int64
    why: Why

func failed(x: var Expect; op: IoOp; role: Role; at: int64; why: Why): Expect =
  x.kind = ekFailed
  x.op = op
  x.role = role
  x.at = at
  x.why = why
  x

proc predict(c: Case; p: CopyPlan): Expect =
  ## The ending the engine must reach, by walking the plan in the engine's
  ## order (engine.nim, `step`): the stop flag is read at the top of each
  ## transfer; a staged transfer issues its source read first (a read the
  ## endpoint refuses at issue fires no read hook), then finishes the target
  ## reads, each failing on an error or on fewer bytes than it needs; then the
  ## source read fails on an error or on fewer bytes than the payload; then the
  ## write fails on an error. The hooks that raise the stop flag run inside
  ## the read or write they are numbered by (memendpoint.nim), so a transfer in
  ## flight completes and the next one sees the flag.
  result.kind = ekEnded
  for t in transfers(p): inc result.windows
  if c.stop == skBefore:
    result.kind = ekStopped
    return
  var stopUp = false
  var srcReads, dstReads, writes = 0
  # The target's bytes as the copy proceeds: the pre-copy truncate sets them to
  # dstOff (zero-extending a shorter target); each write extends them to its
  # window's end.
  var held = if c.resize and p.eof == eofTruncate: int64(c.dstOff) else: int64(c.oldLen)
  proc hits(f: Option[int]; off: int64; len: int): bool =
    f.isSome and int64(f.get) >= off and int64(f.get) < off + int64(len)
  for t in transfers(p):
    if stopUp:
      result.kind = ekStopped
      return
    let staged = t.staging == sStaged
    let srcErr = hits(c.srcFail, int64(t.srcOff), t.srcLen)
    if not srcErr:
      inc srcReads
      if c.stop == skInSrcRead and srcReads == c.stopAt: stopUp = true
    if staged:
      for r in t.targetReads:
        let off = int64(t.dstOff) + int64(r.at)
        if hits(c.dstFail, off, r.len):
          return result.failed(opRead, rDst, off, wCode33)
        inc dstReads
        if c.stop == skInDstRead and dstReads == c.stopAt: stopUp = true
        let got = clamp(held - off, 0'i64, int64(r.len))
        if got < int64(r.need):
          return result.failed(opRead, rDst, off, wDstShort)
    if srcErr:
      return result.failed(opRead, rSrc, int64(t.srcOff), wCode33)
    let got = clamp(int64(c.srcLen) - int64(t.srcOff), 0'i64, int64(t.srcLen))
    if got < int64(t.srcSkip + t.payload):
      return result.failed(opRead, rSrc, int64(t.srcOff), wSrcShort)
    if hits(c.dstFail, int64(t.dstOff), t.len):
      return result.failed(opWrite, rDst, int64(t.dstOff), wCode33)
    inc writes
    held = max(held, int64(t.dstOff) + int64(t.len))
    result.done += int64(t.payload)
    if c.stop == skAfterWrite and writes == c.stopAt: stopUp = true

proc expectedTarget(c: Case; p: CopyPlan; x: Expect): seq[byte] =
  ## What the target must hold once `x.done` payload bytes are confirmed
  ## (RFC-0001 "Length of the target"): the bytes below seek kept, zeros up to
  ## seek where the target was shorter, the confirmed payload from skip, and
  ## the length `finalEof` when the target can grow: seek plus the prefix when
  ## truncating, else the longer of its old length and that. A target that
  ## cannot grow keeps every other byte and its length. A stop before the copy
  ## touches nothing, not even the truncate.
  result = pattern(c.oldLen, 7)
  if c.stop == skBefore: return
  if c.resize and p.eof == eofTruncate: result.setLen(c.dstOff)
  if x.done > 0:
    let src = pattern(c.srcLen)
    let endAt = c.dstOff + int(x.done)
    if result.len < endAt: result.setLen(endAt)
    for i in 0 ..< int(x.done): result[c.dstOff + i] = src[c.srcOff + i]
  if c.resize: result.setLen(int(int64(finalEof(p, x.done))))

# ---- the edges ----------------------------------------------------------------

proc edge(parts: varargs[int]) =
  ## One behaviour edge for nelli: the parts folded into an id.
  var h: Hash = 0
  for p in parts: h = h !& hash(p)
  recordEdge(int(!$h))

proc refusedEdge() = edge(100)

proc signature(c: Case; p: CopyPlan; x: Expect) =
  ## The run's features as edges: each alone, the ending with the fault, and
  ## the whole. A long run grows the frontier whenever a feature or a
  ## combination is new.
  var staged, head, tail, shared = 0
  for t in transfers(p):
    if t.staging == sStaged:
      staged = 1
      if t.targetReads.len == 1 and t.headMerge > 0 and t.tailMerge > 0: shared = 1
    if t.headMerge > 0: head = 1
    if t.tailMerge > 0: tail = 1
  let fault = if x.kind != ekFailed: 0 else: 1 + ord(x.why) * 4 + ord(x.op) * 2 + ord(x.role)
  let bucket = if x.windows <= 2: x.windows elif x.windows <= 4: 3 elif x.windows <= 8: 4 else: 5
  let features = [ord(x.kind), fault, ord(c.stop), staged, head, tail, shared, bucket,
                  ord(c.su == c.du), ord(c.notrunc), ord(c.resize), ord(c.count.isSome),
                  ord(c.srcExtra > 0), ord(c.dstExtra > 0), ord(c.maxXfer.isSome),
                  ord(int64(p.dstOff) mod p.unit != 0), ord(skew(p.srcOff, p.dstOff) mod p.unit != 0)]
  for i, f in features: edge(1, int(i), f)
  edge(2, ord(x.kind), fault, ord(c.stop))
  edge(3, ord(x.kind), fault, staged, head, tail, shared)
  edge(4, bucket, ord(c.notrunc), ord(c.resize), head, tail)
  var all = @[5]
  for f in features: all.add f
  edge(all)

# ---- the property -----------------------------------------------------------

var executions, refusals = 0

proc check1(c: Case) =
  ## One run: plan, copy, then the two promises. A refusal by the planner is
  ## the other legal answer and touches no endpoint.
  inc executions
  let (src, dst) = endpoints(c)
  let before = dst.contents
  let planned = plan(request(c), src.info, dst.info)
  if planned.isErr:
    doAssert dst.contents == before, "a refusal touched the target"
    refusedEdge()
    inc refusals
    return
  let p = planned.get
  var flag: Atomic[bool]
  flag.store(c.stop == skBefore)
  let at = c.stopAt
  let flagPtr = addr flag
  case c.stop
  of skNone, skBefore: discard
  of skAfterWrite:
    dst.onWrite = proc (e: MemEndpoint; writes: int) =
      if writes == at: flagPtr[].store(true)
  of skInSrcRead:
    src.onRead = proc (e: MemEndpoint; reads: int) =
      if reads == at: flagPtr[].store(true)
  of skInDstRead:
    dst.onRead = proc (e: MemEndpoint; reads: int) =
      if reads == at: flagPtr[].store(true)
  let o = copy(p, src.asEnd(rSrc), dst.asEnd(rDst), nil, initStop(addr flag))
  let x = predict(c, p)
  signature(c, p, x)
  let where = "\n  case: " & lit(c)
  let actual = if o.ending.kind != ekFailed: $o.ending.kind else:
    let e = o.ending.error
    "ekFailed " & $e.op & "/" & $e.role & "/" & $e.at & " (" & e.cause.text & ")"
  # The ending, exactly.
  doAssert o.ending.kind == x.kind, "ending " & actual & ", want " & $x.kind & where
  doAssert o.bytesOut == x.done, "confirmed " & $o.bytesOut & ", want " & $x.done & where
  if x.kind == ekFailed:
    let e = o.ending.error
    doAssert (e.op, e.role, e.at) == (x.op, x.role, x.at),
             "error at " & $e.op & "/" & $e.role & "/" & $e.at & ", want " &
             $x.op & "/" & $x.role & "/" & $x.at & where
    case x.why
    of wCode33: doAssert e.cause.isWin32(errLockViolation), "cause " & e.cause.text & where
    of wSrcShort: doAssert e.cause.text == sourceShorterMsg, "cause " & e.cause.text & where
    of wDstShort: doAssert e.cause.text == targetShorterMsg, "cause " & e.cause.text & where
  # The exit class is the fault's (errors.nim, copyClass; the CLI flushes after
  # the copy, and the in-memory flush never fails).
  let want = case x.kind
    of ekEnded: ecOk
    of ekFailed: ecCopy
    of ekStopped: ecStopped
  doAssert copyClass(o.ending, none(WinddError)) == want, "exit class" & where
  if x.kind == ekEnded: doAssert o.bytesOut == p.len, "a finished copy confirmed less than its length" & where
  # The target is exactly the confirmed prefix.
  let expected = expectedTarget(c, p, x)
  let got = dst.contents
  doAssert got.len == expected.len, "target length " & $got.len & ", want " & $expected.len & where
  if got != expected:
    var i = 0
    while got[i] == expected[i]: inc i
    doAssert false, "target differs at byte " & $i & where

# ---- the modes --------------------------------------------------------------

proc gate() =
  ## The committed corpus replayed, then a fixed random budget. The database is
  ## read-only: the gate never writes into the checkout.
  doAssert not fileExists(workingState),
           "the long run's working state is present: remove " & workingState
  # An empty or missing corpus replays nothing and still passes: refuse it, so the
  # gate always replays the committed cases. The cases are counted from the
  # database itself, so a directory holding only the log's 8-byte header is empty.
  let dbase = readOnlyDatabase(directoryBasedDatabase(corpusDir))
  let committed = dbase.loadCorpus(fuzzId).len
  doAssert committed > 0, "the committed corpus holds no case: " & corpusDir
  let r = forAllUsing(dbase, cases(), check1,
                      Settings(maxExamples: gateExamples, seed: seed, testId: fuzzId,
                               printEvents: false))
  if r.outcome != otPassed:
    if r.counterexample.isSome: echo "seed case: ", lit(r.counterexample.get)
    doAssert false, repro(r)
  doAssert r.dbErrors.len == 0, $r.dbErrors
  echo "    engine fuzz gate: ", executions, " runs, ", refusals, " refused by the planner"

proc longRun(seconds: int) =
  ## Coverage-guided chunks until the time is up. Each chunk resumes from the
  ## last (nelli keeps the Pareto front in the secondary section) and saves its
  ## front to the corpus section, which the gate replays.
  let dbase = directoryBasedDatabase(corpusDir)
  let started = getMonoTime()
  var chunk = 0
  var edges = 0
  while (getMonoTime() - started).inSeconds < seconds:
    let r = forAllUsing(dbase, cases(), check1,
                        Settings(maxExamples: chunkExamples, seed: seed + uint64(chunk),
                                 testId: fuzzId, coverageGuided: true, printEvents: false))
    for entry in r.paretoFront: dbase.saveCorpus(fuzzId, entry.choices)
    edges = max(edges, r.coverageHits)
    inc chunk
    if r.outcome != otPassed:
      if r.counterexample.isSome: echo "seed case: ", lit(r.counterexample.get)
      doAssert false, repro(r)
  let corpus = dbase.loadCorpus(fuzzId).len
  if fileExists(workingState): removeFile(workingState)
  echo "    engine fuzz long run: ", chunk, " chunks, ", executions, " runs (", refusals,
       " refused), ", edges,
       " edges in the widest chunk, corpus ", corpus, " entries, ",
       (getMonoTime() - started).inSeconds, " s"

let longSeconds = getEnv("WINDD_FUZZ_SEC")

suite "engine fuzz: seeds (every failure a long run found)":
  test "a head-merge read past a one-byte file target comes back short, then the source error":
    check1(Case(su: 1024, du: 512, srcLen: 1024, srcExtra: 1, oldLen: 1, dstExtra: 0,
                resize: true, dstReads: true, srcOff: 1, dstOff: 1, count: none(int),
                transferSize: 1024, maxXfer: none(int), notrunc: true, srcFail: some(0),
                dstFail: none(int), stop: skNone, stopAt: 1))

if longSeconds.len > 0:
  suite "engine fuzz: long run (WINDD_FUZZ_SEC)":
    test "the target is exactly the confirmed prefix, and the exit class is the fault's":
      longRun(parseInt(longSeconds))
else:
  suite "engine fuzz (RFC-0002 s0b)":
    test "the corpus and a random budget: the target is exactly the confirmed prefix, and the exit class is the fault's":
      gate()
