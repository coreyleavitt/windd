## The plan cursor (RFC-0003 s4, s13): over t_engine_fuzz's cases (the committed
## corpus and a fixed-seed budget) `first` and `after` must walk exactly the
## sequence `transfers` yields. The serial model's own anchor was a differential
## against the step loop; with the step loop gone (s13) the model is held to the
## executor shell by t_engine_shell, byte for byte over the same cases.

import std/[options, os, unittest]
import vendor/results
import ../../vendor/nelli/nelli/[strategy, engine, datasource, db]
import ../../vendor/nelli/nelli/int128
import windd/[endpoint, plan]
import ../support/[memendpoint, enginecase]

const
  fuzzId = "engine-fuzz"          # the engine fuzz's corpus: same strategy, same cases
  seed = 0x57494e444442'u64
  gateExamples = 300
  corpusDir = currentSourcePath().parentDir.parentDir / "fuzz" / "engine_corpus"

type Key = tuple[dstOff: int64, len, srcLen, srcSkip, dstSkip, headMerge, tailMerge, payload: int, srcOff: int64, staged: bool, reads: seq[TargetRead]]

func key(t: Transfer): Key =
  let reads = if t.how.staging == sStaged: t.how.targetReads else: @[]
  (int64(t.dstOff), t.len, t.srcLen, t.how.srcSkipOf, t.how.dstSkipOf, t.how.headMergeOf, t.how.tailMergeOf, t.how.payload,
   int64(t.srcOff), t.how.staging == sStaged, reads)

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

suite "plan cursor":
  test "an empty plan has no first transfer":
    let p = CopyPlan(len: 0, unit: Unit(512), transfer: 512)
    check first(p).isNone

  test "the cursor walks what transfers yields over the engine fuzz cases":
    let dbase = readOnlyDatabase(directoryBasedDatabase(corpusDir))
    doAssert dbase.loadCorpus(fuzzId).len > 0, "the committed corpus holds no case: " & corpusDir
    let r = forAllUsing(dbase, cases(), check1,
                        Settings(maxExamples: gateExamples, seed: seed, testId: fuzzId,
                                 printEvents: false))
    if r.outcome != otPassed:
      if r.counterexample.isSome: echo "seed case: ", lit(r.counterexample.get)
      doAssert false, repro(r)
    echo "    plan cursor gate: ", executions, " runs, ", refusals, " refused by the planner"
