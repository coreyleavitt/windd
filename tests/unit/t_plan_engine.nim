## Engine vectors for unaligned edges: the copy engine over memory endpoints that
## see whole sectors. The oracle is a plain byte-array model. The pure plan
## vectors are in t_plan_edges.

import std/[atomics, options, unittest]
import vendor/results
import windd/[endpoint, errors, nullendpoint, plan, engine, stop]
import ../support/composeview
import ../support/[window, memendpoint, runcopy]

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
             srcFail = none(int64); dstFail = none(int64); cap = unlimited;
             stopAfter = 0): Run =
  let src = newMemEndpoint(srcData, su, cap, rSrc)
  let dst = newMemEndpoint(old, du, cap, rDst)
  src.failAt = srcFail
  dst.failAt = dstFail
  let req = PlanRequest(srcOff: Pos[rSrc](int64(s)), dstOff: Pos[rDst](int64(d)), count: some(int64(l)),
                        transferSize: t,
                        eof: (if notrunc: eofKeep else: eofTruncate))
  let p = plan(req, src.info, dst.info).get
  if stopAfter > 0:
    dst.onWrite = proc (e: MemEndpoint; writes: int) =
      if writes == stopAfter: stop[].store(true)
  Run(outcome: copyInline(p, src.asEnd(rSrc), dst.asEnd(rDst), nil, (if stop != nil: initStop(stop) else: noStop())),
      src: src, dst: dst, p: p)

proc caseOk(su, du: int; srcData, old: seq[byte]; s, d, l: int; t: int;
            notrunc = false): bool =
  ## A bool, not `check`: unittest's check only counts inside a test body.
  let r = runCase(su, du, srcData, old, s, d, l, t, notrunc)
  let want = oracle(old, srcData, s, d, l, notrunc)
  result = r.outcome.ending.kind != ekFailed and r.dst.contents == want and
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
      check r.outcome.ending.kind != ekFailed
      check r.dst.contents.len == 2 * u + 123 + 3 * u + 1
      check r.dst.contents[0 ..< 2 * u + 123] == old[0 ..< 2 * u + 123]
      check r.dst.contents[2 * u + 123 .. ^1] == src[17 ..< 17 + 3 * u + 1]

suite "count beyond the source":
  test "a count past the source's end is clamped to what is there":
    let src = newMemEndpoint(pattern(3000), 512, role = rSrc)
    let dst = newMemEndpoint(@[], 512, role = rDst)
    check plan(PlanRequest(srcOff: Pos[rSrc](1024), count: some(100000'i64), transferSize: anyTransfer), src.info, dst.info).get.len ==
          1976
    check plan(PlanRequest(srcOff: Pos[rSrc](1024), count: some(100'i64), transferSize: anyTransfer), src.info, dst.info).get.len ==
          100
    check plan(PlanRequest(srcOff: Pos[rSrc](5000), count: some(100'i64), transferSize: anyTransfer), src.info, dst.info).get.len == 0
    var lengthless = newNullEndpoint().info   # no length; readable here, as a stream would be
    lengthless.caps = {cRead}
    check plan(PlanRequest(count: some(100'i64), transferSize: anyTransfer), lengthless, dst.info).get.len == 100

  test "a copy with a count past the end of the source succeeds with the short length":
    for (su, du) in combos:
      let u = max(su, du)
      let src = pattern(3 * u + 17)
      let old = pattern(9 * u, 4)
      for nt in [false, true]:
        let r = runCase(su, du, src, old, u + 3, u + 5, 100 * u, 2 * u, nt)
        check r.outcome.ending.kind != ekFailed
        check r.dst.contents == oracle(old, src, u + 3, u + 5, 2 * u + 14, nt)

suite "the zero pad":
  test "the last window has zeros after the payload, whatever the buffer held":
    for (su, du) in combos:
      let u = max(su, du)
      let src = pattern(40 * u)          # source bytes continue past the payload
      for (s, d) in [(0, 0), (100, 17), (0, 17), (100, 0)]:
        let l = 2 * u + 10
        let r = runCase(su, du, src, pattern(10 * u, 4), s, d, l, 2 * u)
        check r.outcome.ending.kind != ekFailed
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
  for i in 0 ..< k: result += ts[i].how.payload

suite "notrunc and truncate":
  test "notrunc onto a longer target with an unaligned end keeps the old length exactly":
    for (su, du) in combos:
      let u = max(su, du)
      let src = pattern(20 * u)
      let old = pattern(10 * u + 123, 21)
      let r = runCase(su, du, src, old, 9, u + 5, 3 * u + 7, 2 * u, notrunc = true)
      check r.outcome.ending.kind != ekFailed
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
      check r.outcome.ending.kind != ekFailed
      check r.dst.writeLog.len == 0
      check r.dst.contents == old

  test "notrunc with a first-transfer failure onto a shorter target leaves it untouched":
    for (su, du) in combos:
      let u = max(su, du)
      let old = pattern(100, 8)
      let src = pattern(8 * u)
      let w = runCase(su, du, src, old, 0, 3 * u + 9, 2 * u, 2 * u, notrunc = true,
                      dstFail = some(int64(3 * u + 9)))
      check w.outcome.ending.kind == ekFailed
      check w.outcome.bytesOut == 0
      check w.dst.contents == old
      let r = runCase(su, du, src, old, 0, 3 * u + 9, 2 * u, 2 * u, notrunc = true,
                      srcFail = some(0'i64))
      check r.outcome.ending.kind == ekFailed
      check r.dst.contents == old

  test "len 0 in truncate mode truncates to dstOff and writes nothing":
    for (su, du) in combos:
      let u = max(su, du)
      let old = pattern(6 * u + 3, 8)
      let r = runCase(su, du, pattern(4 * u), old, 0, u + 17, 0, 2 * u)
      check r.outcome.ending.kind != ekFailed
      check r.dst.writeLog.len == 0
      check r.dst.contents == old[0 ..< u + 17]
      let g = runCase(su, du, pattern(4 * u), pattern(100, 8), 0, 3 * u + 9, 0, 2 * u)
      check g.dst.writeLog.len == 0
      check g.dst.contents == oracle(pattern(100, 8), @[], 0, 3 * u + 9, 0, false)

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
                        srcFail = some(int64(bad.srcOff) + bad.srcLen - 1))
        let done = prefix(ts, 2)
        check r.outcome.ending.kind == ekFailed
        let e = r.outcome.ending.error
        check (e.op, e.role, e.at, e.cause.code) == (opRead, rSrc, int64(bad.srcOff), Win32Code(33))
        check r.outcome.bytesOut == done
        check r.outcome.bytesIn == done
        check int64(r.dst.contents.len) == int64(finalEof(r.p, done))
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
                        dstFail = some(int64(bad.dstOff) + 5))
        let done = prefix(ts, 2)
        check r.outcome.ending.kind == ekFailed
        let e = r.outcome.ending.error
        check (e.op, e.role, e.at, e.cause.code) == (opWrite, rDst, int64(bad.dstOff), Win32Code(33))
        check r.outcome.bytesOut == done
        check int64(r.dst.contents.len) == int64(finalEof(r.p, done))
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
        check r.outcome.ending.kind == ekStopped
        check r.outcome.ending.kind != ekFailed
        check r.dst.writeLog.len == 2
        check r.outcome.bytesOut == done
        check int64(r.dst.contents.len) == int64(finalEof(r.p, done))
        check r.dst.contents == oracle(old, src, s, d, done, nt)

  test "a stop flag already set starts nothing and leaves the target as it was (F75)":
    var flag: Atomic[bool]
    flag.store(true)
    let old = pattern(6 * 512, 3)
    let r = runCase(512, 512, pattern(8192), old, 0, 1000, 2048, 1024, stop = addr flag)
    check r.outcome.ending.kind == ekStopped
    check r.dst.writeLog.len == 0
    check r.dst.contents == old

suite "interrupt at an unaligned edge (D-error-key's stop property)":
  ## The stop flag goes up while a transfer that keeps existing target bytes is
  ## under way, between its first read and its write, which is where a Ctrl+C
  ## lands in practice. The serial loop wrote and confirmed the transfer in hand
  ## (F26: a stop mid-transfer still writes it). The pipeline starts nothing more
  ## and drops a window that is read and not yet written when the stop lands, so
  ## the property is D-error-key's: the copy is a stop, the target holds exactly
  ## the confirmed prefix (a whole number of windows), and bytesOut is at most
  ## what the serial loop confirmed. Deterministic because MemEndpoint raises the
  ## flag from inside the chosen read; the e2e interrupt test cannot choose an
  ## edge (ConPTY delivery is nondeterministic).
  proc edgeRun(su, du: int; nt: bool; raiseOn: Role; readNo: int): tuple[r: Run, ts: seq[Transfer], old, src: seq[byte]] =
    let u = max(su, du)
    result.src = pattern(30 * u)
    result.old = pattern(14 * u + 99, 7)
    let (s, d, l) = (17, u + 5, 9 * u + 33)
    var flag: Atomic[bool]
    flag.store(false)
    let srcEp = newMemEndpoint(result.src, su, role = rSrc)
    let dstEp = newMemEndpoint(result.old, du, role = rDst)
    let p = plan(PlanRequest(srcOff: Pos[rSrc](int64(s)), dstOff: Pos[rDst](int64(d)), count: some(int64(l)),
                             transferSize: 2 * u, eof: (if nt: eofKeep else: eofTruncate)), srcEp.info, dstEp.info).get
    let trip = proc (e: MemEndpoint; reads: int) =
      if reads == readNo: flag.store(true)
    (if raiseOn == rSrc: srcEp else: dstEp).onRead = trip
    result.ts = all(p)
    result.r = Run(outcome: copyInline(p, srcEp.asEnd(rSrc), dstEp.asEnd(rDst), nil, initStop(addr flag)),
                   src: srcEp, dst: dstEp, p: p)

  proc prefixHolds(r: Run; ts: seq[Transfer]; old, src: seq[byte]; u: int; nt: bool;
                   serialWindows: int): bool =
    ## A stop, over a whole-window confirmed prefix no longer than the serial
    ## loop's, with the target exactly that prefix. A bool, as `caseOk`.
    let done = r.outcome.bytesOut
    var windows = -1
    for k in 0 .. ts.len:
      if prefix(ts, k) == done:
        windows = k
        break
    result = r.outcome.ending.kind == ekStopped and windows >= 0 and windows <= serialWindows and
             r.dst.writeLog.len == windows and
             int64(r.dst.contents.len) == int64(finalEof(r.p, done)) and
             r.dst.contents == oracle(old, src, 17, u + 5, done, nt)
    if not result:
      echo "    prefix failed: ending ", r.outcome.ending.kind, " bytesOut ", done, " windows ", windows,
           " (serial ", serialWindows, ") writes ", r.dst.writeLog.len

  test "a stop during the head merge read: the head window is dropped or confirmed whole, then the copy stops":
    for (su, du) in combos:
      for nt in [false, true]:
        let (r, ts, old, src) = edgeRun(su, du, nt, rDst, 1)
        check ts.len >= 4
        check ts[0].how.headMergeOf > 0                 # the first dst read is the head merge
        check prefixHolds(r, ts, old, src, max(su, du), nt, 1)

  test "a stop during a middle transfer's source read: at most the serial prefix is confirmed, none later starts":
    for (su, du) in combos:
      for nt in [false, true]:
        let (r, ts, old, src) = edgeRun(su, du, nt, rSrc, 2)
        check prefixHolds(r, ts, old, src, max(su, du), nt, 2)

  test "a stop during the tail merge read: the tail window is dropped, the target keeps the bytes past the confirmed prefix":
    for (su, du) in combos:
      let probe = edgeRun(su, du, true, rDst, 0)      # no read is number 0: the plan alone
      let ts = probe.ts
      check ts[^1].how.tailMergeOf > 0
      var targetReads = 0
      for t in ts:
        if t.how.staging == sStaged: targetReads += t.targetReads.len
      let (r, _, old, src) = edgeRun(su, du, true, rDst, targetReads)   # the last dst read
      check r.outcome.ending.kind == ekStopped
      check r.outcome.bytesOut < prefix(ts, ts.len)
      check prefixHolds(r, ts, old, src, max(su, du), true, ts.len - 1)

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
      while int(ts[k].srcOff) + ts[k].how.srcSkipOf + ts[k].how.payload <= src.len: inc k
      let short = newMemEndpoint(src, su, role = rSrc)
      let dst = newMemEndpoint(@[], du, role = rDst)
      let o = copyInline(probe.p, short.asEnd(rSrc), dst.asEnd(rDst), nil, noStop())
      check o.ending.kind == ekFailed
      let e = o.ending.error
      check (e.op, e.role, e.cause.origin, e.cause.text) == (opRead, rSrc, oOwn, sourceShorterMsg)
      check e.at == int64(ts[k].srcOff)
      check o.bytesOut == prefix(ts, k)

  test "a target that shrank under a head merge is an error naming the target":
    for (su, du) in combos:
      let u = max(su, du)
      let src = newMemEndpoint(pattern(8 * u), su, role = rSrc)
      let dst = newMemEndpoint(pattern(10 * u, 2), du, role = rDst)
      let p = plan(PlanRequest(dstOff: Pos[rDst](int64(2 * u + 5)), count: some(100'i64),
                               eof: eofKeep, transferSize: anyTransfer), src.info, dst.info).get
      check dst.setEof(int64(u + 3)).isOk
      let o = copyInline(p, src.asEnd(rSrc), dst.asEnd(rDst), nil, noStop())
      check o.ending.kind == ekFailed
      let e = o.ending.error
      check (e.op, e.role, e.at) == (opRead, rDst, int64(2 * u))
      check e.cause.text == "target shorter than planned (changed during the copy?)"
      check o.bytesOut == 0

  test "a target that shrank under a tail merge is an error naming the target":
    for (su, du) in combos:
      let u = max(su, du)
      let src = newMemEndpoint(pattern(8 * u), su, role = rSrc)
      let dst = newMemEndpoint(pattern(10 * u, 2), du, role = rDst)
      let p = plan(PlanRequest(dstOff: Pos[rDst](5), count: some(100'i64), eof: eofKeep, transferSize: anyTransfer),
                   src.info, dst.info).get
      check dst.setEof(50).isOk
      let o = copyInline(p, src.asEnd(rSrc), dst.asEnd(rDst), nil, noStop())
      check o.ending.kind == ekFailed
      check (o.ending.error.op, o.ending.error.role) == (opRead, rDst)
      check o.ending.error.cause.text == "target shorter than planned (changed during the copy?)"

suite "maxTransfer with a shifted source":
  test "every transfer's source and window length fit the endpoint caps":
    let cap = 64 * 1024 + 100
    let src = pattern(400 * 1024)
    for (su, du) in combos:
      for (s, d) in [(17, 33), (0, 17), (17, 0), (100, 100), (3, 5000)]:
        let r = runCase(su, du, src, @[], s, d, 300 * 1024 + 7, 1 shl 20, cap = boundedBytes(cap))
        for t in transfers(r.p):
          check t.srcLen <= cap
          check t.len <= cap

  test "the engine never exceeds the cap: a copy over capped memory endpoints succeeds":
    let cap = 64 * 1024 + 100
    let src = pattern(400 * 1024)
    let old = pattern(100 * 1024, 5)
    for (su, du) in combos:
      for (s, d) in [(17, 33), (0, 17), (17, 0), (100, 100), (3, 5000)]:
        let r = runCase(su, du, src, old, s, d, 300 * 1024 + 7, 1 shl 20, cap = boundedBytes(cap))
        check r.outcome.ending.kind != ekFailed      # a read over the cap would be error 87
        check r.dst.contents == oracle(old, src, s, d, 300 * 1024 + 7, false)

suite "the source read stays inside the source":
  test "a 512-unit source of 4096k + 512 bytes copied to a 4096-unit target":
    let n = 3 * 4096 + 512
    let srcData = pattern(n)
    let src = newMemEndpoint(srcData, 512, role = rSrc)
    let dst = newMemEndpoint(@[], 4096, role = rDst)
    let p = plan(PlanRequest(count: none(int64), transferSize: anyTransfer), src.info, dst.info).get
    let ts = all(p)
    check ts.len >= 1
    for t in ts:
      check int64(t.srcOff) + t.srcLen <= int64(n)           # n is already a multiple of 512
      check t.srcLen mod 512 == 0
      check t.srcLen >= t.how.srcSkipOf + t.how.payload

  test "an engine over a source that refuses reads past its end copies it whole":
    let n = 3 * 4096 + 512
    let srcData = pattern(n)
    let src = newMemEndpoint(srcData, 512, role = rSrc)
    src.strictReads = true
    let dst = newMemEndpoint(@[], 4096, role = rDst)
    let p = plan(PlanRequest(count: none(int64), transferSize: anyTransfer), src.info, dst.info).get
    let o = copyInline(p, src.asEnd(rSrc), dst.asEnd(rDst), nil, noStop())
    check o.ending.kind != ekFailed
    check o.bytesOut == int64(n)
    check dst.contents == srcData

  test "an unaligned source end is rounded to the source unit, not the target's":
    let n = 4096 + 100
    let src = newMemEndpoint(pattern(n + 412), 512, role = rSrc)   # 4608 bytes
    src.strictReads = true
    let dst = newMemEndpoint(@[], 4096, role = rDst)
    let p = plan(PlanRequest(count: some(int64(n)), transferSize: anyTransfer), src.info, dst.info).get
    let o = copyInline(p, src.asEnd(rSrc), dst.asEnd(rDst), nil, noStop())
    check o.ending.kind != ekFailed
    check dst.contents.len == n

suite "a target that cannot grow keeps its tail (RFC-0002 s4)":
  test "an image 4095 bytes short of a unit leaves the disk's old tail":
    # A device-like target: 4 KiB sectors, readable and writable, no cResize. The
    # request is the default truncating copy; plan makes it eofKeep.
    let image = pattern(4097)
    let old = pattern(3 * 4096, 7)
    let src = newMemEndpoint(image, 512, role = rSrc)
    let dst = newMemEndpoint(old, 4096, role = rDst, caps = {cRead, cWrite})
    let p = plan(PlanRequest(transferSize: anyTransfer), src.info, dst.info).get
    check p.eof == eofKeep
    let o = copyInline(p, src.asEnd(rSrc), dst.asEnd(rDst), nil, noStop())
    check o.ending.kind != ekFailed
    check o.bytesOut == 4097
    var want = old
    for i in 0 ..< image.len: want[i] = image[i]
    check dst.contents == want              # [4097, 8192) is the old bytes, not zeros
    check dst.contents[4097 ..< 8192] == old[4097 ..< 8192]
    check dst.contents.len == old.len       # never resized

  test "with seek, the head and the tail both keep the disk's bytes":
    let image = pattern(1000)
    let old = pattern(2 * 4096, 3)
    let src = newMemEndpoint(image, 512, role = rSrc)
    let dst = newMemEndpoint(old, 4096, role = rDst, caps = {cRead, cWrite})
    let p = plan(PlanRequest(dstOff: Pos[rDst](100), transferSize: anyTransfer), src.info, dst.info).get
    let o = copyInline(p, src.asEnd(rSrc), dst.asEnd(rDst), nil, noStop())
    check o.ending.kind != ekFailed
    var want = old
    for i in 0 ..< image.len: want[100 + i] = image[i]
    check dst.contents == want

  test "a target too small is refused before any byte or read, as a usage refusal (exit 1)":
    # cli runs `plan` once, after openOperands and before anything is copied; a
    # refusal there returns usageFail (exit 1, "nothing was written"). The device
    # branch (s9c) must lock only after this call. No device target is reachable
    # from the container, so the ordering is held here at the planner: the
    # refusal is a value, and the endpoint it was made for is never touched.
    let src = newMemEndpoint(pattern(8193), 512, role = rSrc)
    let dst = newMemEndpoint(pattern(4096, 5), 4096, role = rDst, caps = {cRead, cWrite})
    var touched = 0
    dst.onRead = proc (e: MemEndpoint; reads: int) = inc touched
    dst.onWrite = proc (e: MemEndpoint; writes: int) = inc touched
    let before = dst.contents
    let p = plan(PlanRequest(transferSize: anyTransfer), src.info, dst.info)
    check p.isErr
    check touched == 0
    check dst.writeLog.len == 0
    check dst.contents == before
    check exitCode(ecUsage) == 1
