## Unaligned edges in the pure planner: windows, skips, merges and the skip
## warning, over memory endpoints that only describe their geometry. The engine
## half is t_plan_engine; this file reaches no Win32 and compiles under
## -d:winddPure.

import std/[options, unittest]
import windd/[endpoint, plan]
import ../support/memendpoint

proc pattern(n: int; seed = 0): seq[byte] =
  ## Non-repeating bytes, never zero, so zeros in a result are always padding.
  result = newSeq[byte](n)
  for i in 0 ..< n:
    result[i] = byte(((uint64(i + seed) + 1) * 2654435761'u64 shr 7) mod 255 + 1)

proc all(p: CopyPlan): seq[Transfer] =
  for t in transfers(p): result.add t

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

suite "maxTransfer with a shifted source":
  test "a source cap that leaves no room for a shifted window is refused":
    let dst = newMemEndpoint(@[], 512, role = rDst)
    let src = newMemEndpoint(pattern(8192), 512, maxTransfer = boundedBytes(512), role = rSrc)
    check plan(PlanRequest(srcOff: 17), src.info, dst.info).isErr
    check plan(PlanRequest(srcOff: 17, dstOff: 17), src.info, dst.info).isOk
    check plan(PlanRequest(srcOff: 512), src.info, dst.info).isOk
    let wide = newMemEndpoint(pattern(8192), 512, maxTransfer = boundedBytes(1024), role = rSrc)
    let p = plan(PlanRequest(srcOff: 17, transferSize: 1 shl 20), wide.info, dst.info).get
    check p.transfer == 512

suite "skip past the end warning (s25)":
  test "warns only when the skip lands past the end, and not under status=none":
    let len = knownExtent(40960)
    let w = skipWarning("skip=1000", "in.bin", 1024000, len, false)
    check w.isSome
    check w.get == "windd: skip=1000 (1024000 bytes) is past the end of the source " &
                   "in.bin (40960 bytes); nothing was copied"
    check skipWarning("skip=40", "in.bin", 40960, len, false).isNone      # exactly at the end
    check skipWarning("skip=5", "in.bin", 5120, len, false).isNone
    check skipWarning("skip=1000", "in.bin", 1024000, len, true).isNone   # status=none
    check skipWarning("skip=1000", "in.bin", 1024000, unboundedExtent, false).isNone
