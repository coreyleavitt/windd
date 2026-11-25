## Unaligned edges in the pure planner: windows, skips, merges and the skip
## warning, over memory endpoints that only describe their geometry. The engine
## half is t_plan_engine; this file reaches no Win32 and compiles under
## -d:winddPure.

import std/[options, strutils, unittest]
import windd/[endpoint, plan, refusal]
import ../support/[window, memendpoint]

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
    let req = PlanRequest(srcOff: Pos[rSrc](17), dstOff: Pos[rDst](700), count: some(1000'i64),
                          transferSize: 1024, eof: eofKeep)
    let ts = all(plan(req, src.info, dst.info).get)
    check ts.len == 2
    check (ts[0].dstOff, ts[0].len, ts[0].srcOff, ts[0].srcLen, ts[0].how.srcSkipOf) ==
          (Pos[rDst](512), 1024, Pos[rSrc](0), 1024, 17)
    check (ts[0].how.dstSkipOf, ts[0].how.headMergeOf, ts[0].how.tailMergeOf, ts[0].how.payload) ==
          (188, 188, 0, 836)
    check (ts[1].dstOff, ts[1].len, ts[1].srcOff, ts[1].srcLen, ts[1].how.srcSkipOf) ==
          (Pos[rDst](1536), 512, Pos[rSrc](512), 512, 341)
    check (ts[1].how.dstSkipOf, ts[1].how.headMergeOf, ts[1].how.tailMergeOf, ts[1].how.payload) ==
          (0, 0, 348, 164)

  test "a source longer than any real one is clamped, so offset arithmetic at the largest offset cannot overflow":
    let top = Pos[rDst](1'i64 shl 62)       # operands' largest offset
    let src = EndpointInfo(geo: Geometry(length: knownExtent(high(int64)), unit: Unit(512),
                                         maxTransfer: unlimited), caps: {cRead})
    let dst = newMemEndpoint(pattern(512), 512, role = rDst)
    let p = plan(PlanRequest(dstOff: top, transferSize: 65536), src, dst.info).get
    check p.len == maxCopyBytes
    check windowBytes(p) == 65536
    check p.finalEof(p.len) == top + p.len
    var n = 0
    for t in transfers(p):
      inc n
      if n == 3: break
    check n == 3
    let open = plan(PlanRequest(dstOff: top, count: some(1'i64 shl 62), transferSize: 65536),
                    EndpointInfo(geo: Geometry(length: unboundedExtent, unit: Unit(512),
                                               maxTransfer: unlimited), caps: {cRead}),
                    dst.info).get
    check open.len == maxCopyBytes

  test "truncate mode plans no tail merge and the eofTruncate policy":
    let src = newMemEndpoint(pattern(8192), 512, role = rSrc)
    let dst = newMemEndpoint(pattern(4096), 512, role = rDst)
    let p = plan(PlanRequest(srcOff: Pos[rSrc](17), dstOff: Pos[rDst](700), count: some(1000'i64),
                             transferSize: 1024), src.info, dst.info).get
    check p.eof == eofTruncate
    check p.oldLen == Pos[rDst](4096)
    for t in transfers(p): check t.how.tailMergeOf == 0
    let n = plan(PlanRequest(dstOff: Pos[rDst](700), eof: eofKeep, count: some(1'i64), transferSize: anyTransfer),
                 src.info, dst.info).get
    check n.eof == eofKeep

  test "finalEof: dstOff + confirmed when truncating, at least oldLen under notrunc":
    let src = newMemEndpoint(pattern(8192), 512, role = rSrc)
    let dst = newMemEndpoint(pattern(4096), 512, role = rDst)
    let t = plan(PlanRequest(dstOff: Pos[rDst](700), count: some(1000'i64), transferSize: anyTransfer), src.info, dst.info).get
    check finalEof(t, 0) == Pos[rDst](700)
    check finalEof(t, 1000) == Pos[rDst](1700)
    let n = plan(PlanRequest(dstOff: Pos[rDst](700), count: some(1000'i64), eof: eofKeep, transferSize: anyTransfer),
                 src.info, dst.info).get
    check finalEof(n, 0) == Pos[rDst](4096)
    check finalEof(n, 1000) == Pos[rDst](4096)
    check finalEof(n, 3500) == Pos[rDst](4200)
    let short = newMemEndpoint(pattern(100), 512, role = rDst)
    let z = plan(PlanRequest(dstOff: Pos[rDst](700), count: some(1000'i64), eof: eofKeep, transferSize: anyTransfer),
                 src.info, short.info).get
    check finalEof(z, 0) == Pos[rDst](100)
    check finalEof(z, 1) == Pos[rDst](701)

  test "the largest window is clamped to the span of a small copy":
    let src = newMemEndpoint(pattern(8192), 512, role = rSrc)
    let dst = newMemEndpoint(@[], 512, role = rDst)
    let p = plan(PlanRequest(dstOff: Pos[rDst](100), count: some(3000'i64),
                             transferSize: 8 shl 30), src.info, dst.info).get
    check p.transfer == 8 shl 30
    check windowBytes(p) == 3584
    check windowBytes(plan(PlanRequest(count: some(0'i64), transferSize: anyTransfer), src.info, dst.info).get) == 0

suite "the requested window is stated, never defaulted":
  test "a request must carry a window size, and a literal outside 1 .. maxTransferSize is refused":
    check compiles(PlanRequest(transferSize: anyTransfer))
    check compiles(PlanRequest(transferSize: 1))
    check compiles(PlanRequest(transferSize: maxTransferSize))
    check not compiles(PlanRequest())
    check not compiles(PlanRequest(count: some(1'i64)))
    check not compiles(PlanRequest(transferSize: 0))
    check not compiles(PlanRequest(transferSize: -1))

  test "the window planned is the one asked for, rounded up to the unit":
    let src = newMemEndpoint(pattern(8192), 512, role = rSrc)
    let dst = newMemEndpoint(@[], 512, role = rDst)
    check plan(PlanRequest(transferSize: 1), src.info, dst.info).get.transfer == 512
    check plan(PlanRequest(transferSize: 513), src.info, dst.info).get.transfer == 1024
    check plan(PlanRequest(transferSize: anyTransfer), src.info, dst.info).get.transfer ==
          int(anyTransfer)

suite "maxTransfer with a shifted source":
  test "a source cap that leaves no room for a shifted window is refused":
    let dst = newMemEndpoint(@[], 512, role = rDst)
    let src = newMemEndpoint(pattern(8192), 512, maxTransfer = boundedBytes(512), role = rSrc)
    check plan(PlanRequest(srcOff: Pos[rSrc](17), transferSize: anyTransfer), src.info, dst.info).isErr
    check plan(PlanRequest(srcOff: Pos[rSrc](17), dstOff: Pos[rDst](17), transferSize: anyTransfer), src.info, dst.info).isOk
    check plan(PlanRequest(srcOff: Pos[rSrc](512), transferSize: anyTransfer), src.info, dst.info).isOk
    let wide = newMemEndpoint(pattern(8192), 512, maxTransfer = boundedBytes(1024), role = rSrc)
    let p = plan(PlanRequest(srcOff: Pos[rSrc](17), transferSize: 1 shl 20), wide.info, dst.info).get
    check p.transfer == 512

suite "skip past the end warning (s25)":
  test "warns only when the skip lands past the end, and not under status=none":
    let len = knownExtent(40960)
    let w = skipWarning("skip=1000", "in.bin", Pos[rSrc](1024000), len, false)
    check w.isSome
    check w.get == "windd: skip=1000 (1024000 bytes) is past the end of the source " &
                   "in.bin (40960 bytes); nothing was copied"
    check skipWarning("skip=40", "in.bin", Pos[rSrc](40960), len, false).isNone      # exactly at the end
    check skipWarning("skip=5", "in.bin", Pos[rSrc](5120), len, false).isNone
    check skipWarning("skip=1000", "in.bin", Pos[rSrc](1024000), len, true).isNone   # status=none
    check skipWarning("skip=1000", "in.bin", Pos[rSrc](1024000), unboundedExtent, false).isNone

suite "the bridges between the spaces":
  let s = Pos[rSrc](4096)
  let d = Pos[rDst](1000)
  test "skew is the source position less the target position, source first":
    check skew(s, d) == 3096'i64
    check skew(Pos[rSrc](0), d) == -1000'i64
    check not compiles(skew(d, s))
  test "rebase carries a target position across to the source at the same distance":
    check rebase(s, d, d) == s
    check rebase(s, d, d + 700) == s + 700
    check not compiles(rebase(d, s, s))
  test "overlapsAhead: the target starts after the source and inside the bytes to read":
    check overlapsAhead(Pos[rSrc](0), Pos[rDst](512), 513)
    check not overlapsAhead(Pos[rSrc](0), Pos[rDst](512), 512)     # exactly behind the end
    check not overlapsAhead(Pos[rSrc](512), Pos[rDst](512), 4096)  # at the source: no shift
    check not overlapsAhead(Pos[rSrc](512), Pos[rDst](0), 4096)    # behind it: reads first
    check not compiles(overlapsAhead(d, s, 1'i64))
  test "a plan field holds only its own space":
    check not compiles(PlanRequest(srcOff: d, transferSize: anyTransfer))
    check not compiles(PlanRequest(dstOff: s, transferSize: anyTransfer))
    check not compiles(Transfer(srcOff: d))
    check not compiles(CopyPlan(dstOff: s))

suite "staging is the old four-field predicate, and target reads imply it":
  test "every window on a grid: sStaged exactly when it skews or keeps bytes":
    var staged, direct, withReads = 0
    for unit in [512, 4096]:
      for mult in [1, 3]:
        for srcOff in [0'i64, 100, 512, 700, 5000]:
          for dstOff in [0'i64, 100, 512, 700, 4096]:
            for len in [0'i64, 1, 512, 4097, 20000]:
              for oldLen in [0'i64, 300, 9000, 40000]:
                for eof in [eofTruncate, eofKeep]:
                  let p = CopyPlan(srcOff: Pos[rSrc](srcOff), dstOff: Pos[rDst](dstOff), len: len,
                                   oldLen: Pos[rDst](oldLen), unit: Unit(unit),
                                   transfer: unit * mult, eof: eof, srcEnd: unboundedExtent)
                  for t in transfers(p):
                    let skewed = t.how.srcSkipOf != 0 or t.how.dstSkipOf != 0 or
                                 t.how.headMergeOf > 0 or t.how.tailMergeOf > 0
                    check (t.how.staging == sStaged) == skewed
                    case t.how.staging
                    of sDirect: inc direct
                    of sStaged:
                      inc staged
                      if t.how.targetReads.len > 0:
                        inc withReads
                        check t.how.headMergeOf > 0 or t.how.tailMergeOf > 0
                      else:
                        check t.how.headMergeOf == 0 and t.how.tailMergeOf == 0
    check staged > 0 and direct > 0 and withReads > 0

  test "the eof policy alone decides the cut: eofTruncate at dstOff, even for nothing to copy":
    let src = newMemEndpoint(pattern(8192), 512, role = rSrc)
    let dst = newMemEndpoint(pattern(4096), 512, role = rDst)
    for (d, c) in [(0'i64, 0'i64), (700, 0), (9000, 10), (700, 1000)]:
      let p = plan(PlanRequest(dstOff: Pos[rDst](d), count: some(c), transferSize: anyTransfer), src.info, dst.info).get
      check p.eof == eofTruncate
      check finalEof(p, 0) == Pos[rDst](d)

suite "a target that cannot grow (RFC-0002 s4)":
  ## A device has no cResize: the write must fit the length it already has, and
  ## the last sector's tail keeps the disk's old bytes.
  proc device(len: int; unit = 4096): EndpointInfo =
    newMemEndpoint(pattern(len), unit, role = rDst, caps = {cRead, cWrite}).info
  proc tooSmall(r: PlanRequest; src, dst: EndpointInfo): string =
    let p = plan(r, src, dst)
    if p.isOk: return ""
    render(p.error, spelled("in.bin", "disk:1"))
  let src = newMemEndpoint(pattern(65536), 512, role = rSrc).info

  test "too small is refused with both sizes, and no side is named":
    check tooSmall(PlanRequest(count: some(8193'i64), transferSize: anyTransfer), src, device(8192)) ==
      "the write needs 12288 bytes of the target but it holds 8192"

  test "a write that exactly fits is accepted, and the rounded-up unit counts":
    check plan(PlanRequest(count: some(8192'i64), transferSize: anyTransfer), src, device(8192)).isOk
    # 4097 bytes round up to two 4 KiB units: a 4096-byte target is too small.
    check tooSmall(PlanRequest(count: some(4097'i64), transferSize: anyTransfer), src, device(4096)) ==
      "the write needs 8192 bytes of the target but it holds 4096"
    check plan(PlanRequest(count: some(4097'i64), transferSize: anyTransfer), src, device(8192)).isOk

  test "seek counts, and rounds up with the length":
    let r = PlanRequest(dstOff: Pos[rDst](4000), count: some(100'i64), transferSize: anyTransfer)
    check plan(r, src, device(4096)).isErr          # 4100 bytes reach the second unit
    check plan(r, src, device(8192)).isOk
    check plan(PlanRequest(dstOff: Pos[rDst](4000), count: some(96'i64), transferSize: anyTransfer),
               src, device(4096)).isOk              # ends exactly on the unit
    check plan(PlanRequest(dstOff: Pos[rDst](8192), count: some(1'i64), transferSize: anyTransfer),
               src, device(8192)).isErr

  test "a target that can resize is never refused for its size":
    let file = newMemEndpoint(pattern(512), 512, role = rDst).info
    check plan(PlanRequest(dstOff: Pos[rDst](1 shl 20), count: some(65536'i64), transferSize: anyTransfer),
               src, file).isOk

  test "a target with no length, or a copy of no bytes, is not refused":
    var open = newMemEndpoint(@[], 512, role = rDst, caps = {cWrite}).info
    open.geo.length = unboundedExtent
    check plan(PlanRequest(transferSize: anyTransfer), src, open).isOk
    check plan(PlanRequest(dstOff: Pos[rDst](1 shl 20), count: some(0'i64), transferSize: anyTransfer),
               src, device(4096)).isOk

  test "a target without cResize plans as eofKeep, and one with it keeps the request":
    let dev = plan(PlanRequest(count: some(4097'i64), transferSize: anyTransfer), src, device(8192)).get
    check dev.eof == eofKeep
    let file = newMemEndpoint(pattern(8192), 4096, role = rDst).info
    check plan(PlanRequest(count: some(4097'i64), transferSize: anyTransfer), src, file).get.eof == eofTruncate

suite "the order of the plan's refusals":
  test "a source with no length and no count is refused for it before the transfer size is considered":
    # The target's maximum transfer (256) is below one sector (512), which alone
    # would refuse as wTransferTooSmall; the open length is found first.
    let open = EndpointInfo(geo: Geometry(length: unboundedExtent, unit: Unit(512),
                                          maxTransfer: unlimited), caps: {cRead})
    let dst = EndpointInfo(geo: Geometry(length: knownExtent(4096), unit: Unit(512),
                                         maxTransfer: boundedBytes(256)), caps: {cRead, cWrite})
    let p = plan(PlanRequest(transferSize: anyTransfer), open, dst)
    check p.isErr
    check "a count is required" in render(p.error, spelled("in.bin", "out.bin"))
    check not ("too small" in render(p.error, spelled("in.bin", "out.bin")))
    # the same target with a count shows the transfer-size refusal is real
    let counted = plan(PlanRequest(count: some(512'i64), transferSize: anyTransfer), open, dst)
    check counted.isErr
    check "too small" in render(counted.error, spelled("in.bin", "out.bin"))
