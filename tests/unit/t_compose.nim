## compose and the target reads, checked on hand-built transfers: no
## endpoints, no engine. 512-byte units keep the vectors small.

import std/unittest
import windd/[plan, openinfo]

const u = 512

proc filled(n: int; v: byte): seq[byte] =
  result = newSeq[byte](n)
  for i in 0 ..< n: result[i] = v

proc run(t: Transfer; window, stage: var seq[byte]): seq[byte] =
  compose(t, window, stage)
  window

proc uniform(s: seq[byte]; a, b: int; v: byte): bool =
  for i in a ..< b:
    if s[i] != v: return false
  true

suite "compose":
  test "a transfer that does not fit its buffers stops instead of writing past them":
    let big = Transfer(staging: sStaged, len: u, srcLen: u, payload: u + 1)
    var w = filled(u, 0)
    var s = filled(u, 0x55)
    expect AssertionDefect: discard run(big, w, s)

  test "head only: kept bytes, payload, zeros":
    # window of two units; 100 kept, payload 600 at 100, then zeros
    let t = Transfer(staging: sStaged, len: 2 * u, srcLen: 2 * u, srcSkip: 0, dstSkip: 100,
                     headMerge: 100, payload: 600)
    var w = filled(2 * u, 0xAA)          # head merge read landed at 0
    var s = filled(2 * u + u, 0x55)
    let r = run(t, w, s)
    check uniform(r, 0, 100, 0xAA)
    check uniform(r, 100, 700, 0x55)
    check uniform(r, 700, 2 * u, 0)

  test "tail only: payload from 0, kept bytes after, zeros between":
    # payload 600 from 0; tail keeps 200 bytes after it, read into the last unit
    let t = Transfer(staging: sStaged, len: 2 * u, srcLen: 2 * u, dstSkip: 0, tailMerge: 200, payload: 600)
    var w = filled(2 * u, 0)
    for i in u ..< 2 * u: w[i] = 0xBB    # the tail unit as read
    var s = filled(2 * u, 0x55)
    let r = run(t, w, s)
    check uniform(r, 0, 600, 0x55)
    check uniform(r, 600, 800, 0xBB)     # kept bytes sit right after the payload
    check uniform(r, 800, 2 * u, 0)

  test "tail kept bytes sit at the payload end":
    let t = Transfer(staging: sStaged, len: u, srcLen: u, tailMerge: 100, payload: 300)
    var w = filled(u, 0xBB)
    var s = filled(u, 0x55)
    let r = run(t, w, s)
    check uniform(r, 0, 300, 0x55)
    check uniform(r, 300, 400, 0xBB)
    check uniform(r, 400, u, 0)

  test "one sector, head and tail: kept, payload, kept, zeros":
    let t = Transfer(staging: sStaged, len: u, srcLen: u, dstSkip: 50, headMerge: 50, tailMerge: 70,
                     payload: 200)
    var w = filled(u, 0xCC)
    var s = filled(u, 0x55)
    let r = run(t, w, s)
    check uniform(r, 0, 50, 0xCC)
    check uniform(r, 50, 250, 0x55)
    check uniform(r, 250, 320, 0xCC)
    check uniform(r, 320, u, 0)

  test "source skew: the payload is taken from srcSkip":
    let t = Transfer(staging: sStaged, len: u, srcLen: 2 * u, srcSkip: 17, dstSkip: 0, payload: 300)
    var w = filled(u, 0xEE)
    var s = newSeq[byte](2 * u)
    for i in 0 ..< s.len: s[i] = byte(i mod 251 + 1)
    let r = run(t, w, s)
    for i in 0 ..< 300: check r[i] == s[17 + i]
    check uniform(r, 300, u, 0)

  test "bytes past what the source returned are zero, not stale stage bytes":
    # payload 100 of a 512 window; the stage beyond 100 holds junk
    let t = Transfer(staging: sStaged, len: u, srcLen: u, srcSkip: 3, dstSkip: 0, payload: 100)
    var w = filled(u, 0xEE)
    var s = filled(u, 0x77)
    let r = run(t, w, s)
    check uniform(r, 0, 100, 0x77)
    check uniform(r, 100, u, 0)

  test "unstaged: the source read is already in the window, only the pad is cleared":
    let t = Transfer(staging: sDirect, len: 2 * u, srcLen: 2 * u, payload: 900)
    check t.staging == sDirect
    var w = filled(2 * u, 0x66)
    var s = filled(1, 0)
    let r = run(t, w, s)
    check uniform(r, 0, 900, 0x66)
    check uniform(r, 900, 2 * u, 0)

suite "target reads":
  proc all(p: CopyPlan): seq[Transfer] =
    for t in transfers(p): result.add t

  proc cp(srcOff, dstOff, len, oldLen: int64; transfer: int; notrunc: bool): CopyPlan =
    CopyPlan(srcOff: Pos[rSrc](srcOff), dstOff: Pos[rDst](dstOff), len: len, oldLen: Pos[rDst](oldLen), unit: Unit(u),
             transfer: transfer, eof: (if notrunc: eofKeep else: eofTruncate), srcEnd: unboundedExtent)

  test "head only: one read of the first unit needing headMerge bytes":
    let ts = all(cp(0, 700, 2000, 4096, 1024, false))
    check ts[0].targetReads.len == 1
    check (ts[0].targetReads[0].at, ts[0].targetReads[0].len,
           ts[0].targetReads[0].need) == (0, u, 188)
    check ts[1].targetReads.len == 0

  test "tail only: one read of the last unit needing tail bytes past its start":
    # dst 0..1000 under notrunc over 4096 old: window 1024, tail in the second unit
    let ts = all(cp(0, 0, 1000, 4096, 1024, true))
    check ts.len == 1
    check ts[0].targetReads.len == 1
    let r = ts[0].targetReads[0]
    check (r.at, r.len, r.need) == (u, u, 1000 - u + ts[0].tailMerge)

  test "head and tail in separate units: two reads":
    let ts = all(cp(0, 100, 1000, 4096, 4096, true))
    check ts.len == 1
    check ts[0].targetReads.len == 2
    check ts[0].targetReads[0].at == 0
    check ts[0].targetReads[1].at == ts[0].len - u

  test "head and tail in one sector: a single read needing both":
    let ts = all(cp(0, 50, 200, 4096, 4096, true))
    check ts.len == 1
    check ts[0].len == u
    check ts[0].targetReads.len == 1
    check ts[0].targetReads[0].need == 50 + 200 + ts[0].tailMerge

  test "nothing kept: no reads":
    let ts = all(cp(0, 0, 2048, 4096, 1024, false))
    for t in ts: check t.staging == sDirect
