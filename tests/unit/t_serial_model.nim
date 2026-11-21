## The serial reference model against the engine it models (RFC-0003 s4): over
## t_engine_fuzz's cases (the committed corpus and a fixed-seed budget), the
## step loop `engine.copy` over in-memory endpoints and `serialModel` must
## agree on the ending (kind, and for a failure the operation, role, offset and
## cause), bytesIn, bytesOut and every byte of the target. The plan cursor
## (`first`, `after`) must walk exactly the sequence `transfers` yields.
## The oracle every later slice trusts is anchored here, to the code it replaces.

import std/[atomics, options, os, unittest]
import vendor/results
import ../../vendor/nelli/nelli/[strategy, engine, datasource, db]
import ../../vendor/nelli/nelli/int128
import windd/[endpoint, errors, plan, stop]
import windd/engine as copyengine
import ../support/[memendpoint, enginecase, serialmodel]

const
  fuzzId = "engine-fuzz"          # the engine fuzz's corpus: same strategy, same cases
  seed = 0x57494e444442'u64
  gateExamples = 300
  corpusDir = currentSourcePath().parentDir.parentDir / "fuzz" / "engine_corpus"
  targetShorterMsg = "target shorter than planned (changed during the copy?)"

proc script(c: Case): SerialScript =
  result.srcFail = if c.srcFail.isSome: some(int64(c.srcFail.get)) else: none(int64)
  result.dstFail = if c.dstFail.isSome: some(int64(c.dstFail.get)) else: none(int64)
  result.stop = case c.stop
    of skNone: ssNone
    of skBefore: ssBefore
    of skAfterWrite: ssAfterWrite
    of skInSrcRead: ssInSrcRead
    of skInDstRead: ssInDstRead
  result.stopAt = c.stopAt

type Key = tuple[dstOff: int64, len, srcLen, srcSkip, dstSkip, headMerge, tailMerge, payload: int, srcOff: int64, staged: bool, reads: seq[TargetRead]]

func key(t: Transfer): Key =
  let reads = if t.staging == sStaged: t.targetReads else: @[]
  (int64(t.dstOff), t.len, t.srcLen, t.srcSkip, t.dstSkip, t.headMerge, t.tailMerge, t.payload,
   int64(t.srcOff), t.staging == sStaged, reads)

proc cursorWalk(p: CopyPlan): seq[Key] =
  var cur = first(p)
  while cur.isSome:
    result.add key(cur.get)
    cur = after(p, cur.get)

var executions, refusals = 0

proc check1(c: Case) =
  inc executions
  let (src, dst) = endpoints(c)
  let planned = plan(request(c), src.info, dst.info)
  if planned.isErr:
    inc refusals
    return
  let p = planned.get
  let where = "\n  case: " & lit(c)
  var walked: seq[Key]
  for t in transfers(p): walked.add key(t)
  doAssert cursorWalk(p) == walked, "cursor differs from transfers" & where

  let model = serialModel(p, pattern(c.srcLen), pattern(c.oldLen, 7), c.resize, script(c))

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
    of mwDstShort: doAssert e.cause.text == targetShorterMsg, "cause " & e.cause.text & where
  let got = dst.contents
  doAssert got.len == model.target.len, "target length " & $got.len & ", model " & $model.target.len & where
  doAssert got == model.target, "target bytes differ" & where
  # The model's issued windows are the engine's write attempts: each completed
  # write is one, and the failing write, if any, is the last.
  doAssert dst.writeLog.len <= model.issued.len, "engine wrote more windows than the model issued" & where
  for i, w in dst.writeLog:
    doAssert (w.off, w.data.len) == model.issued[i], "write " & $i & " differs from the model" & where

suite "plan cursor":
  test "an empty plan has no first transfer":
    let p = CopyPlan(len: 0, unit: Unit(512), transfer: 512)
    check first(p).isNone

suite "serial model (RFC-0003 s4)":
  test "the model equals the step loop over the engine fuzz cases":
    let dbase = readOnlyDatabase(directoryBasedDatabase(corpusDir))
    doAssert dbase.loadCorpus(fuzzId).len > 0, "the committed corpus holds no case: " & corpusDir
    let r = forAllUsing(dbase, cases(), check1,
                        Settings(maxExamples: gateExamples, seed: seed, testId: fuzzId,
                                 printEvents: false))
    if r.outcome != otPassed:
      if r.counterexample.isSome: echo "seed case: ", lit(r.counterexample.get)
      doAssert false, repro(r)
    echo "    serial model gate: ", executions, " runs, ", refusals, " refused by the planner"
