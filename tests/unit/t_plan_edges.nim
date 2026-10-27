## s4 gate: unaligned edges in the pure planner and engine, over memory
## endpoints that see whole sectors. The oracle is a plain byte-array model.

import std/[atomics, options, unittest]
import vendor/results
import windd/[endpoint, errors, nullendpoint, plan, engine, stop]
import ../support/memendpoint

proc pattern(n: int; seed = 0): seq[byte] =
  ## Non-repeating bytes, never zero, so zeros in a result are always padding.
  result = newSeq[byte](n)
  for i in 0 ..< n:
    result[i] = byte(((uint64(i + seed) + 1) * 2654435761'u64 shr 7) mod 255 + 1)

proc oracle(old, src: seq[byte]; s, d, l: int; notrunc: bool): seq[byte] =
  ## The target GNU dd leaves: bytes below d kept (zero-extended up to d),
  ## the payload spliced in, and the length cut to d + l unless notrunc.
  result = old
  if result.len < d: result.setLen(d)
  if not notrunc: result.setLen(d)
  if result.len < d + l: result.setLen(d + l)
  for i in 0 ..< l: result[d + i] = src[s + i]

const combos = [(512, 512), (4096, 4096), (512, 4096), (4096, 512)]

type Run = object
  outcome: Outcome
  src, dst: MemEndpoint
  p: CopyPlan

proc runCase(su, du: int; srcData, old: seq[byte]; s, d, l: int; t: int;
             notrunc = false; stop: ptr Atomic[bool] = nil;
             srcFail = none(int64); dstFail = none(int64); cap = int.high;
             stopAfter = 0): Run =
  let src = newMemEndpoint(srcData, su, cap, rSrc)
  let dst = newMemEndpoint(old, du, cap, rDst)
  src.failAt = srcFail
  dst.failAt = dstFail
  let req = PlanRequest(srcOff: int64(s), dstOff: int64(d), count: some(int64(l)),
                        transferSize: t, notrunc: notrunc)
  let p = plan(req, src.info, dst.info).get
  if stopAfter > 0:
    dst.onWrite = proc (e: MemEndpoint; writes: int) =
      if writes == stopAfter: stop[].store(true)
  Run(outcome: copy(p, src, dst, nil, (if stop != nil: initStop(stop) else: noStop())),
      src: src, dst: dst, p: p)

proc caseOk(su, du: int; srcData, old: seq[byte]; s, d, l: int; t: int;
            notrunc = false): bool =
  ## A bool, not `check`: unittest's check only counts inside a test body.
  let r = runCase(su, du, srcData, old, s, d, l, t, notrunc)
  let want = oracle(old, srcData, s, d, l, notrunc)
  result = r.outcome.error.isNone and r.dst.contents == want and
           r.outcome.bytesIn == l and r.outcome.bytesOut == l
  if not result:
    echo "    case failed: units ", su, "/", du, " s=", s, " d=", d, " l=", l,
         " notrunc=", notrunc, " got len ", r.dst.contents.len, " want len ", want.len

suite "unaligned source":
  test "srcOff misaligned by 17 bytes, dstOff aligned":
    for (su, du) in combos:
      let u = max(su, du)
      let src = pattern(20 * u)
      for nt in [false, true]:
        check caseOk(su, du, src, @[], 17, 0, 5 * u, 2 * u, nt)
        check caseOk(su, du, src, pattern(9 * u, 3), 17, u, 5 * u, 2 * u, nt)

suite "unaligned target":
  test "dstOff misaligned, srcOff aligned":
    for (su, du) in combos:
      let u = max(su, du)
      let src = pattern(20 * u)
      let old = pattern(9 * u, 5)
      for nt in [false, true]:
        check caseOk(su, du, src, old, 0, 2 * u + 17, 5 * u, 2 * u, nt)
        check caseOk(su, du, src, @[], 0, 17, 3 * u, 2 * u, nt)

  test "both misaligned, with different shifts, across several windows":
    for (su, du) in combos:
      let u = max(su, du)
      let src = pattern(30 * u)
      let old = pattern(14 * u + 99, 7)
      for nt in [false, true]:
        check caseOk(su, du, src, old, 3 * u + 100, u + 17, 9 * u + 33, 2 * u, nt)
        check caseOk(su, du, src, old, 5, 3 * u - 1, 6 * u + 1, 2 * u, nt)
        check caseOk(su, du, src, old, u - 1, 1, 4 * u, 2 * u, nt)

  test "len below one unit, crossing a sector boundary":
    for (su, du) in combos:
      let u = max(su, du)
      let src = pattern(8 * u)
      let old = pattern(4 * u, 9)
      for nt in [false, true]:
        check caseOk(su, du, src, old, 5, u - 10, 20, 2 * u, nt)
        check caseOk(su, du, src, old, u - 3, 2 * u - 1, 2, 2 * u, nt)

  test "head and tail inside one sector":
    for (su, du) in combos:
      let u = max(su, du)
      let src = pattern(8 * u)
      let old = pattern(4 * u, 11)
      for nt in [false, true]:
        check caseOk(su, du, src, old, 0, 100, 50, 2 * u, nt)
        check caseOk(su, du, src, old, 7, u + 100, 50, 2 * u, nt)

  test "a target shorter than dstOff: the gap reads back as zeros":
    for (su, du) in combos:
      let u = max(su, du)
      let src = pattern(8 * u)
      for nt in [false, true]:
        check caseOk(su, du, src, pattern(300, 2), 3, 2 * u + 17, 100, 2 * u, nt)
        check caseOk(su, du, src, pattern(u + 5, 2), 3, 4 * u, 3 * u, 2 * u, nt)
        check caseOk(su, du, src, pattern(100, 2), 0, 3 * u + 9, u, 2 * u, nt)

  test "truncate onto a longer target keeps the bytes below dstOff and ends at dstOff + len":
    for (su, du) in combos:
      let u = max(su, du)
      let src = pattern(8 * u)
      let old = pattern(12 * u + 77, 13)
      let r = runCase(su, du, src, old, 17, 2 * u + 123, 3 * u + 1, 2 * u)
      check r.outcome.error.isNone
      check r.dst.contents.len == 2 * u + 123 + 3 * u + 1
      check r.dst.contents[0 ..< 2 * u + 123] == old[0 ..< 2 * u + 123]
      check r.dst.contents[2 * u + 123 .. ^1] == src[17 ..< 17 + 3 * u + 1]

suite "count beyond the source":
  test "a count past the source's end is clamped to what is there":
    let src = newMemEndpoint(pattern(3000), 512, role = rSrc)
    let dst = newMemEndpoint(@[], 512, role = rDst)
    check plan(PlanRequest(srcOff: 1024, count: some(100000'i64)), src.info, dst.info).get.len ==
          1976
    check plan(PlanRequest(srcOff: 1024, count: some(100'i64)), src.info, dst.info).get.len ==
          100
    check plan(PlanRequest(srcOff: 5000, count: some(100'i64)), src.info, dst.info).get.len == 0
    var lengthless = newNullEndpoint().info   # no length; readable here, as a stream would be
    lengthless.caps = {cRead}
    check plan(PlanRequest(count: some(100'i64)), lengthless, dst.info).get.len == 100

  test "a copy with a count past the end of the source succeeds with the short length":
    for (su, du) in combos:
      let u = max(su, du)
      let src = pattern(3 * u + 17)
      let old = pattern(9 * u, 4)
      for nt in [false, true]:
        let r = runCase(su, du, src, old, u + 3, u + 5, 100 * u, 2 * u, nt)
        check r.outcome.error.isNone
        check r.dst.contents == oracle(old, src, u + 3, u + 5, 2 * u + 14, nt)

suite "the zero pad":
  test "the last window has zeros after the payload, whatever the buffer held":
    for (su, du) in combos:
      let u = max(su, du)
      let src = pattern(40 * u)          # source bytes continue past the payload
      for (s, d) in [(0, 0), (100, 17), (0, 17), (100, 0)]:
        let l = 2 * u + 10
        let r = runCase(su, du, src, pattern(10 * u, 4), s, d, l, 2 * u)
        check r.outcome.error.isNone
        check r.dst.writeLog.len >= 2
        let last = r.dst.writeLog[^1]
        check last.data.len mod u == 0
        let payloadEnd = d + l - int(last.off)
        check payloadEnd < last.data.len     # there is a pad to look at
        for i in payloadEnd ..< last.data.len:
          check last.data[i] == 0

proc all(p: CopyPlan): seq[Transfer] =
  for t in transfers(p): result.add t

proc prefix(ts: seq[Transfer]; k: int): int =
  for i in 0 ..< k: result += ts[i].payload

suite "notrunc and truncate":
  test "notrunc onto a longer target with an unaligned end keeps the old length exactly":
    for (su, du) in combos:
      let u = max(su, du)
      let src = pattern(20 * u)
      let old = pattern(10 * u + 123, 21)
      let r = runCase(su, du, src, old, 9, u + 5, 3 * u + 7, 2 * u, notrunc = true)
      check r.outcome.error.isNone
      let got = r.dst.contents
      check got.len == old.len
      check got[0 ..< u + 5] == old[0 ..< u + 5]
      check got[u + 5 ..< 4 * u + 12] == src[9 ..< 9 + 3 * u + 7]
      check got[4 * u + 12 .. ^1] == old[4 * u + 12 .. ^1]

  test "notrunc past the old end grows the target to dstOff + len":
    for (su, du) in combos:
      let u = max(su, du)
      check caseOk(su, du, pattern(8 * u), pattern(2 * u + 9, 3), 3, 2 * u + 4, 3 * u + 1,
                2 * u, notrunc = true)

  test "notrunc with nothing to write leaves a shorter target untouched":
    for (su, du) in combos:
      let u = max(su, du)
      let old = pattern(100, 8)
      let r = runCase(su, du, pattern(4 * u), old, 0, 3 * u + 9, 0, 2 * u, notrunc = true)
      check r.outcome.error.isNone
      check r.dst.writeLog.len == 0
      check r.dst.contents == old

  test "notrunc with a first-transfer failure onto a shorter target leaves it untouched":
    for (su, du) in combos:
      let u = max(su, du)
      let old = pattern(100, 8)
      let src = pattern(8 * u)
      let w = runCase(su, du, src, old, 0, 3 * u + 9, 2 * u, 2 * u, notrunc = true,
                      dstFail = some(int64(3 * u + 9)))
      check w.outcome.error.isSome
      check w.outcome.bytesOut == 0
      check w.dst.contents == old
      let r = runCase(su, du, src, old, 0, 3 * u + 9, 2 * u, 2 * u, notrunc = true,
                      srcFail = some(0'i64))
      check r.outcome.error.isSome
      check r.dst.contents == old

  test "len 0 in truncate mode truncates to dstOff and writes nothing":
    for (su, du) in combos:
      let u = max(su, du)
      let old = pattern(6 * u + 3, 8)
      let r = runCase(su, du, pattern(4 * u), old, 0, u + 17, 0, 2 * u)
      check r.outcome.error.isNone
      check r.dst.writeLog.len == 0
      check r.dst.contents == old[0 ..< u + 17]
      let g = runCase(su, du, pattern(4 * u), pattern(100, 8), 0, 3 * u + 9, 0, 2 * u)
      check g.dst.writeLog.len == 0
      check g.dst.contents == oracle(pattern(100, 8), @[], 0, 3 * u + 9, 0, false)

suite "plan fields":
  test "windows, skips and merge counts for a known case":
    let src = newMemEndpoint(pattern(8192), 512, role = rSrc)
    let dst = newMemEndpoint(pattern(4096), 512, role = rDst)
    let req = PlanRequest(srcOff: 17, dstOff: 700, count: some(1000'i64),
                          transferSize: 1024, notrunc: true)
    let ts = all(plan(req, src.info, dst.info).get)
    check ts.len == 2
    check (ts[0].dstOff, ts[0].len, ts[0].srcOff, ts[0].srcLen, ts[0].srcSkip) ==
          (512'i64, 1024, 0'i64, 1024, 17)
    check (ts[0].dstSkip, ts[0].headMerge, ts[0].tailMerge, ts[0].payload) ==
          (188, 188, 0, 836)
    check (ts[1].dstOff, ts[1].len, ts[1].srcOff, ts[1].srcLen, ts[1].srcSkip) ==
          (1536'i64, 512, 512'i64, 512, 341)
    check (ts[1].dstSkip, ts[1].headMerge, ts[1].tailMerge, ts[1].payload) ==
          (0, 0, 348, 164)

  test "truncate mode plans no tail merge and truncateTo = dstOff":
    let src = newMemEndpoint(pattern(8192), 512, role = rSrc)
    let dst = newMemEndpoint(pattern(4096), 512, role = rDst)
    let p = plan(PlanRequest(srcOff: 17, dstOff: 700, count: some(1000'i64),
                             transferSize: 1024), src.info, dst.info).get
    check p.truncateTo == some(700'i64)
    check p.oldLen == 4096
    for t in transfers(p): check t.tailMerge == 0
    let n = plan(PlanRequest(dstOff: 700, notrunc: true, count: some(1'i64)),
                 src.info, dst.info).get
    check n.truncateTo.isNone

  test "finalEof: dstOff + confirmed when truncating, at least oldLen under notrunc":
    let src = newMemEndpoint(pattern(8192), 512, role = rSrc)
    let dst = newMemEndpoint(pattern(4096), 512, role = rDst)
    let t = plan(PlanRequest(dstOff: 700, count: some(1000'i64)), src.info, dst.info).get
    check finalEof(t, 0) == 700
    check finalEof(t, 1000) == 1700
    let n = plan(PlanRequest(dstOff: 700, count: some(1000'i64), notrunc: true),
                 src.info, dst.info).get
    check finalEof(n, 0) == 4096
    check finalEof(n, 1000) == 4096
    check finalEof(n, 3500) == 4200
    let short = newMemEndpoint(pattern(100), 512, role = rDst)
    let z = plan(PlanRequest(dstOff: 700, count: some(1000'i64), notrunc: true),
                 src.info, short.info).get
    check finalEof(z, 0) == 100
    check finalEof(z, 1) == 701

  test "the largest window is clamped to the span of a small copy":
    let src = newMemEndpoint(pattern(8192), 512, role = rSrc)
    let dst = newMemEndpoint(@[], 512, role = rDst)
    let p = plan(PlanRequest(dstOff: 100, count: some(3000'i64),
                             transferSize: 8 shl 30), src.info, dst.info).get
    check p.transfer == 8 shl 30
    check windowBytes(p) == 3584
    check windowBytes(plan(PlanRequest(count: some(0'i64)), src.info, dst.info).get) == 0

suite "failure and stop":
  test "a source failure after k transfers: offset, confirmed prefix and EOF":
    for (su, du) in combos:
      let u = max(su, du)
      let src = pattern(30 * u)
      let old = pattern(14 * u + 99, 7)
      let (s, d, l) = (17, u + 5, 9 * u + 33)
      for nt in [false, true]:
        let probe = runCase(su, du, src, old, s, d, l, 2 * u, nt)
        let ts = all(probe.p)
        check ts.len >= 4
        let bad = ts[2]
        let r = runCase(su, du, src, old, s, d, l, 2 * u, nt,
                        srcFail = some(bad.srcOff + bad.srcLen - 1))
        let done = prefix(ts, 2)
        check r.outcome.error.isSome
        let e = r.outcome.error.get
        check (e.op, e.role, e.offset, e.code) == (opRead, rSrc, bad.srcOff, 33'u32)
        check r.outcome.bytesOut == done
        check r.outcome.bytesIn == done
        check int64(r.dst.contents.len) == finalEof(r.p, done)
        check r.dst.contents == oracle(old, src, s, d, done, nt)

  test "a target failure after k transfers is not confirmed":
    for (su, du) in combos:
      let u = max(su, du)
      let src = pattern(30 * u)
      let old = pattern(14 * u + 99, 7)
      let (s, d, l) = (17, u + 5, 9 * u + 33)
      for nt in [false, true]:
        let probe = runCase(su, du, src, old, s, d, l, 2 * u, nt)
        let ts = all(probe.p)
        let bad = ts[2]
        let r = runCase(su, du, src, old, s, d, l, 2 * u, nt,
                        dstFail = some(bad.dstOff + 5))
        let done = prefix(ts, 2)
        check r.outcome.error.isSome
        let e = r.outcome.error.get
        check (e.op, e.role, e.offset, e.code) == (opWrite, rDst, bad.dstOff, 33'u32)
        check r.outcome.bytesOut == done
        check int64(r.dst.contents.len) == finalEof(r.p, done)
        check r.dst.contents == oracle(old, src, s, d, done, nt)

  test "stop after k transfers: stopped, exactly the confirmed prefix, nothing later starts":
    for (su, du) in combos:
      let u = max(su, du)
      let src = pattern(30 * u)
      let old = pattern(14 * u + 99, 7)
      let (s, d, l) = (17, u + 5, 9 * u + 33)
      for nt in [false, true]:
        let ts = all(runCase(su, du, src, old, s, d, l, 2 * u, nt).p)
        var flag: Atomic[bool]
        flag.store(false)
        let r = runCase(su, du, src, old, s, d, l, 2 * u, nt, stop = addr flag,
                        stopAfter = 2)
        let done = prefix(ts, 2)
        check r.outcome.stopped
        check r.outcome.error.isNone
        check r.dst.writeLog.len == 2
        check r.outcome.bytesOut == done
        check int64(r.dst.contents.len) == finalEof(r.p, done)
        check r.dst.contents == oracle(old, src, s, d, done, nt)

  test "a stop flag already set starts nothing and leaves the target as it was (F75)":
    var flag: Atomic[bool]
    flag.store(true)
    let old = pattern(6 * 512, 3)
    let r = runCase(512, 512, pattern(8192), old, 0, 1000, 2048, 1024, stop = addr flag)
    check r.outcome.stopped
    check r.dst.writeLog.len == 0
    check r.dst.contents == old

suite "interrupt at an unaligned edge (F26)":
  ## The stop flag goes up while a transfer that keeps existing target bytes is
  ## under way, between its first read and its write, which is where a Ctrl+C
  ## lands in practice. The engine starts nothing more, but the transfer in
  ## flight, merge included, is written and confirmed. Deterministic because
  ## MemEndpoint raises the flag from inside the chosen read; the e2e interrupt
  ## test cannot choose an edge (ConPTY delivery is nondeterministic).
  proc edgeRun(su, du: int; nt: bool; raiseOn: Role; readNo: int): tuple[r: Run, ts: seq[Transfer], old, src: seq[byte]] =
    let u = max(su, du)
    result.src = pattern(30 * u)
    result.old = pattern(14 * u + 99, 7)
    let (s, d, l) = (17, u + 5, 9 * u + 33)
    var flag: Atomic[bool]
    flag.store(false)
    let srcEp = newMemEndpoint(result.src, su, role = rSrc)
    let dstEp = newMemEndpoint(result.old, du, role = rDst)
    let p = plan(PlanRequest(srcOff: int64(s), dstOff: int64(d), count: some(int64(l)),
                             transferSize: 2 * u, notrunc: nt), srcEp.info, dstEp.info).get
    let trip = proc (e: MemEndpoint; reads: int) =
      if reads == readNo: flag.store(true)
    (if raiseOn == rSrc: srcEp else: dstEp).onRead = trip
    result.ts = all(p)
    result.r = Run(outcome: copy(p, srcEp, dstEp, nil, initStop(addr flag)), src: srcEp, dst: dstEp, p: p)

  test "a stop during the head merge read: the head transfer is written whole, then the copy stops":
    for (su, du) in combos:
      for nt in [false, true]:
        let (r, ts, old, src) = edgeRun(su, du, nt, rDst, 1)
        let u = max(su, du)
        check ts.len >= 4
        check ts[0].headMerge > 0                 # the first dst read is the head merge
        let done = prefix(ts, 1)
        check r.outcome.stopped
        check r.outcome.error.isNone
        check r.dst.writeLog.len == 1
        check r.outcome.bytesOut == done
        check int64(r.dst.contents.len) == finalEof(r.p, done)
        check r.dst.contents == oracle(old, src, 17, u + 5, done, nt)

  test "a stop during a middle transfer's source read: that transfer completes, none later starts":
    for (su, du) in combos:
      for nt in [false, true]:
        let (r, ts, old, src) = edgeRun(su, du, nt, rSrc, 2)
        let u = max(su, du)
        let done = prefix(ts, 2)
        check r.outcome.stopped
        check r.dst.writeLog.len == 2
        check r.outcome.bytesOut == done
        check r.dst.contents == oracle(old, src, 17, u + 5, done, nt)

  test "a stop during the tail merge read: the tail transfer completes and keeps the target bytes past the end":
    for (su, du) in combos:
      let u = max(su, du)
      let probe = edgeRun(su, du, true, rDst, 0)      # no read is number 0: the plan alone
      let ts = probe.ts
      check ts[^1].tailMerge > 0
      var targetReads = 0
      for t in ts: targetReads += t.targetReads.len
      let (r, _, old, src) = edgeRun(su, du, true, rDst, targetReads)   # the last dst read
      check r.outcome.error.isNone
      check r.outcome.bytesOut == prefix(ts, ts.len)
      check r.dst.writeLog.len == ts.len
      check r.dst.contents == oracle(old, src, 17, u + 5, 9 * u + 33, true)

suite "short reads at the edges":
  test "a source shorter than planned at an unaligned tail is the source-shorter error":
    for (su, du) in combos:
      let u = max(su, du)
      let src = pattern(5 * u + 50)
      let (s, d, l) = (17, 3, 5 * u + 200)
      # Planned against a long source, executed against one that shrank.
      let probe = runCase(su, du, pattern(20 * u), @[], s, d, l, 2 * u)
      let ts = all(probe.p)
      var k = 0
      while int(ts[k].srcOff) + ts[k].srcSkip + ts[k].payload <= src.len: inc k
      let short = newMemEndpoint(src, su, role = rSrc)
      let dst = newMemEndpoint(@[], du, role = rDst)
      let o = copy(probe.p, short, dst, nil, noStop())
      check o.error.isSome
      let e = o.error.get
      check (e.op, e.role, e.code, e.msg) == (opRead, rSrc, 0'u32, sourceShorterMsg)
      check e.offset == ts[k].srcOff
      check o.bytesOut == prefix(ts, k)

  test "a target that shrank under a head merge is an error naming the target":
    for (su, du) in combos:
      let u = max(su, du)
      let src = newMemEndpoint(pattern(8 * u), su, role = rSrc)
      let dst = newMemEndpoint(pattern(10 * u, 2), du, role = rDst)
      let p = plan(PlanRequest(dstOff: int64(2 * u + 5), count: some(100'i64),
                               notrunc: true), src.info, dst.info).get
      check dst.setEof(int64(u + 3)).isOk
      let o = copy(p, src, dst, nil, noStop())
      check o.error.isSome
      let e = o.error.get
      check (e.op, e.role, e.offset) == (opRead, rDst, int64(2 * u))
      check e.msg == "target shorter than planned (changed during the copy?)"
      check o.bytesOut == 0

  test "a target that shrank under a tail merge is an error naming the target":
    for (su, du) in combos:
      let u = max(su, du)
      let src = newMemEndpoint(pattern(8 * u), su, role = rSrc)
      let dst = newMemEndpoint(pattern(10 * u, 2), du, role = rDst)
      let p = plan(PlanRequest(dstOff: 5, count: some(100'i64), notrunc: true),
                   src.info, dst.info).get
      check dst.setEof(50).isOk
      let o = copy(p, src, dst, nil, noStop())
      check o.error.isSome
      check (o.error.get.op, o.error.get.role) == (opRead, rDst)
      check o.error.get.msg == "target shorter than planned (changed during the copy?)"

suite "maxTransfer with a shifted source":
  test "every transfer's source and window length fit the endpoint caps":
    let cap = 64 * 1024 + 100
    let src = pattern(400 * 1024)
    for (su, du) in combos:
      for (s, d) in [(17, 33), (0, 17), (17, 0), (100, 100), (3, 5000)]:
        let r = runCase(su, du, src, @[], s, d, 300 * 1024 + 7, 1 shl 20, cap = cap)
        for t in transfers(r.p):
          check t.srcLen <= cap
          check t.len <= cap

  test "the engine never exceeds the cap: a copy over capped memory endpoints succeeds":
    let cap = 64 * 1024 + 100
    let src = pattern(400 * 1024)
    let old = pattern(100 * 1024, 5)
    for (su, du) in combos:
      for (s, d) in [(17, 33), (0, 17), (17, 0), (100, 100), (3, 5000)]:
        let r = runCase(su, du, src, old, s, d, 300 * 1024 + 7, 1 shl 20, cap = cap)
        check r.outcome.error.isNone      # a read over the cap would be error 87
        check r.dst.contents == oracle(old, src, s, d, 300 * 1024 + 7, false)

  test "a source cap that leaves no room for a shifted window is refused":
    let dst = newMemEndpoint(@[], 512, role = rDst)
    let src = newMemEndpoint(pattern(8192), 512, maxTransfer = 512, role = rSrc)
    check plan(PlanRequest(srcOff: 17), src.info, dst.info).isErr
    check plan(PlanRequest(srcOff: 17, dstOff: 17), src.info, dst.info).isOk
    check plan(PlanRequest(srcOff: 512), src.info, dst.info).isOk
    let wide = newMemEndpoint(pattern(8192), 512, maxTransfer = 1024, role = rSrc)
    let p = plan(PlanRequest(srcOff: 17, transferSize: 1 shl 20), wide.info, dst.info).get
    check p.transfer == 512

suite "skip past the end warning (s25)":
  test "warns only when the skip lands past the end, and not under status=none":
    let len = some(40960'i64)
    let w = skipWarning("skip=1000", "in.bin", 1024000, len, false)
    check w.isSome
    check w.get == "windd: skip=1000 (1024000 bytes) is past the end of the source " &
                   "in.bin (40960 bytes); nothing was copied"
    check skipWarning("skip=40", "in.bin", 40960, len, false).isNone      # exactly at the end
    check skipWarning("skip=5", "in.bin", 5120, len, false).isNone
    check skipWarning("skip=1000", "in.bin", 1024000, len, true).isNone   # status=none
    check skipWarning("skip=1000", "in.bin", 1024000, none(int64), false).isNone

suite "the source read stays inside the source":
  test "a 512-unit source of 4096k + 512 bytes copied to a 4096-unit target":
    let n = 3 * 4096 + 512
    let srcData = pattern(n)
    let src = newMemEndpoint(srcData, 512, role = rSrc)
    let dst = newMemEndpoint(@[], 4096, role = rDst)
    let p = plan(PlanRequest(count: none(int64)), src.info, dst.info).get
    let ts = all(p)
    check ts.len >= 1
    for t in ts:
      check t.srcOff + t.srcLen <= int64(n)           # n is already a multiple of 512
      check t.srcLen mod 512 == 0
      check t.srcLen >= t.srcSkip + t.payload

  test "an engine over a source that refuses reads past its end copies it whole":
    let n = 3 * 4096 + 512
    let srcData = pattern(n)
    let src = newMemEndpoint(srcData, 512, role = rSrc)
    src.strictReads = true
    let dst = newMemEndpoint(@[], 4096, role = rDst)
    let p = plan(PlanRequest(count: none(int64)), src.info, dst.info).get
    let o = copy(p, src, dst, nil, noStop())
    check o.error.isNone
    check o.bytesOut == int64(n)
    check dst.contents == srcData

  test "an unaligned source end is rounded to the source unit, not the target's":
    let n = 4096 + 100
    let src = newMemEndpoint(pattern(n + 412), 512, role = rSrc)   # 4608 bytes
    src.strictReads = true
    let dst = newMemEndpoint(@[], 4096, role = rDst)
    let p = plan(PlanRequest(count: some(int64(n))), src.info, dst.info).get
    let o = copy(p, src, dst, nil, noStop())
    check o.error.isNone
    check dst.contents.len == n
