## Properties of the pure planner and of operand parsing (RFC-0002 s0a), run by
## nelli (vendored under vendor/nelli, a test-only dependency: nothing under src
## puts it on a path). Reaches no Win32 and compiles under -d:winddPure.
##
## Each property is deterministic: a fixed seed, and the failures it ever found
## are kept below as plain seeds in the "seeds" suite.

import std/[options, strutils, unittest]
import vendor/results
import ../../vendor/nelli/nelli/[strategy, engine, datasource]
# int128 is imported for its `<`: nelli's targeting phase compares Int128 inside a
# generic, and Nim resolves that open symbol at the instantiating module.
import ../../vendor/nelli/nelli/int128
import windd/[endpoint, plan, operands]
import ../support/composeview

const
  seed = 0x57494e444400'u64     # "WINDD": fixed, so a run is reproducible
  examples = 400

proc holds[T](name: string; s: Strategy[T]; prop: proc (x: T)) =
  ## Fail the test with nelli's shrunk reproduction when `prop` is falsified.
  let r = forAll(s, prop, Settings(maxExamples: examples, seed: seed, testId: name,
                                   printEvents: false))
  if r.outcome != otPassed:
    doAssert false, repro(r)     # unittest does not fail on fail() in a helper

# ---- plan -------------------------------------------------------------------

type PlanCase = object
  srcLen: int64
  srcUnit, dstUnit: int
  dstLen: int64
  srcOff, dstOff: int64
  count: Option[int64]
  transferSize: int
  maxXfer: Option[int]      # none = unlimited, else both endpoints cap at it
  keep: bool

proc drawI(src: var DataSource; lo, hi: int): int = generate(integers(lo, hi), src)

proc planCases(): Strategy[PlanCase] =
  newStrategy(proc (src: var DataSource): PlanCase =
    const units = [512, 4096]
    result.srcUnit = units[drawI(src, 0, 1)]
    result.dstUnit = units[drawI(src, 0, 1)]
    # Small values most of the time, so every window can be walked; the top of
    # operands' range (2^62) and int64's own limit now and then.
    proc offset(src: var DataSource): int64 =
      case drawI(src, 0, 5)
      of 0: 0'i64
      of 1: int64(drawI(src, 0, 5000))
      of 2: int64(drawI(src, 0, 1 shl 20))
      of 3: (1'i64 shl 62) - int64(drawI(src, 0, 100000))
      of 4: high(int64) - int64(drawI(src, 0, 100000))
      else: int64(drawI(src, 0, 40000))
    result.srcLen = offset(src)
    result.dstLen = offset(src)
    result.srcOff = min(offset(src), 1'i64 shl 62)     # operands' ceiling
    result.dstOff = min(offset(src), 1'i64 shl 62)
    if drawI(src, 0, 1) == 1:
      result.count = some(min(offset(src), 1'i64 shl 62))
    result.transferSize = case drawI(src, 0, 3)
      of 0: drawI(src, 1, 1024)
      of 1: drawI(src, 1, 1 shl 16)
      of 2: 1 shl 20
      else: int(maxTransferSize)
    if drawI(src, 0, 2) == 0:
      result.maxXfer = some(drawI(src, 1, 64) * 512)
    result.keep = drawI(src, 0, 1) == 1)

proc info(length: int64; unit: int; maxXfer: Option[int]; caps: set[Cap]): EndpointInfo =
  EndpointInfo(geo: Geometry(length: knownExtent(length), unit: Unit(unit),
                             maxTransfer: if maxXfer.isSome: boundedBytes(maxXfer.get)
                                          else: unlimited),
               caps: caps)

# How many windows a case may walk in full; beyond it only the head is checked.
const walkLimit = 5000

suite "plan properties":
  test "windows stay aligned and cover exactly the bytes asked for":
    holds("plan-windows", planCases(), proc (c: PlanCase) =
      let s = info(c.srcLen, c.srcUnit, c.maxXfer, {cRead})
      let d = info(c.dstLen, c.dstUnit, c.maxXfer, {cRead, cWrite, cResize})
      let req = PlanRequest(srcOff: Pos[rSrc](c.srcOff), dstOff: Pos[rDst](c.dstOff),
                            count: c.count, transferSize: TransferSize(c.transferSize),
                            eof: if c.keep: eofKeep else: eofTruncate)
      let r = plan(req, s, d)
      if r.isErr: return            # a refusal is the other legal answer
      let p = r.get
      let u = int64(p.unit)
      # plan.nim, plan: `unit = max(src.unit, dst.unit)`.
      doAssert u == int64(max(c.srcUnit, c.dstUnit))
      # plan.nim, plan: "GNU: a count past the source's end copies what is there",
      # clamped to maxCopyBytes; the length of the copy is what the source holds
      # past srcOff, cut at count.
      var want = max(0'i64, min(c.srcLen, maxCopyBytes) - c.srcOff)
      if c.count.isSome: want = min(want, c.count.get)
      want = min(want, maxCopyBytes)
      doAssert p.len == want, "len " & $p.len & " want " & $want
      # plan.nim, CopyPlan.transfer: "multiple of unit", and at most the endpoint caps.
      doAssert p.transfer mod int(u) == 0 and p.transfer > 0
      if c.maxXfer.isSome: doAssert p.transfer <= c.maxXfer.get
      # plan.nim, windowAt/transfers: windows are `floorTo(dstOff, unit)` plus a
      # multiple of `transfer`, below `ceilTo(dstOff + len, unit)`.
      let first = floorTo(c.dstOff, p.unit)
      let last = ceilTo(c.dstOff + p.len, p.unit)
      var at = first                # next window start expected: no gap, no overlap
      var paid = 0'i64              # payload bytes seen
      var payloadAt = c.dstOff      # next payload byte expected: no gap, no overlap
      var n = 0
      for t in transfers(p):
        inc n
        # plan.nim, Transfer: "dstOff: window start, a multiple of unit; len: window
        # length, a multiple of unit".
        doAssert int64(t.dstOff) mod u == 0 and t.len > 0 and int64(t.len) mod u == 0
        doAssert t.len <= p.transfer
        doAssert int64(t.dstOff) == at, "windows are contiguous"
        # plan.nim, Transfer.srcOff: "aligned source window start"; srcLen: "a
        # multiple of the source unit, never past the source's own unit-rounded end".
        doAssert int64(t.srcOff) mod u == 0
        doAssert t.srcLen >= 0 and int64(t.srcLen) mod int64(c.srcUnit) == 0
        doAssert int64(t.srcOff) + t.srcLen <= p.srcEnd.heldBytes
        # plan.nim, Transfer: "payload starts at window byte dstSkip"; the rest of
        # the window is padding or kept target bytes, never outside the window.
        doAssert t.how.dstSkipOf >= 0 and t.how.payload >= 0
        doAssert t.how.dstSkipOf + t.how.payload <= t.len
        doAssert t.how.headMergeOf >= 0 and t.how.headMergeOf <= t.how.dstSkipOf
        doAssert t.how.tailMergeOf >= 0 and t.how.dstSkipOf + t.how.payload + t.how.tailMergeOf <= t.len
        if p.eof == eofTruncate: doAssert t.how.tailMergeOf == 0   # plan.nim, EofPolicy
        if t.how.payload > 0:
          # The payload tiles [dstOff, dstOff + len) with no gap and no overlap.
          doAssert int64(t.dstOff) + t.how.dstSkipOf == payloadAt, "payload is contiguous"
          # plan.nim, rebase: the source byte at the same distance from the start.
          doAssert int64(t.srcOff) + t.how.srcSkipOf ==
                   int64(rebase(p.srcOff, p.dstOff, Pos[rDst](payloadAt)))
          # The payload lies inside the source read.
          doAssert t.how.srcSkipOf + t.how.payload <= t.srcLen
          payloadAt += t.how.payload
          paid += t.how.payload
        at += t.len
        if n >= walkLimit: break
      if p.len == 0:
        doAssert n == 0, "nothing to copy plans no window"
      elif n < walkLimit:
        # Every window walked: the grid is covered exactly and all bytes asked for
        # are payload (plan.nim, CopyPlan.len).
        doAssert at == last, "windows end at ceilTo(dstOff + len, unit)"
        doAssert paid == p.len, "payload total " & $paid & " len " & $p.len
        doAssert payloadAt == c.dstOff + p.len
        # plan.nim, windowBytes: the largest window issued.
        doAssert windowBytes(p) >= 0)

suite "plan properties: a target that cannot grow (RFC-0002 s4)":
  test "a plan is eofKeep, never windows past the target's last unit, and tails are kept":
    holds("plan-no-resize", planCases(), proc (c: PlanCase) =
      let s = info(c.srcLen, c.srcUnit, c.maxXfer, {cRead})
      let d = info(c.dstLen, c.dstUnit, c.maxXfer, {cRead, cWrite})
      let req = PlanRequest(srcOff: Pos[rSrc](c.srcOff), dstOff: Pos[rDst](c.dstOff),
                            count: c.count, transferSize: TransferSize(c.transferSize),
                            eof: eofTruncate)
      let r = plan(req, s, d)
      if r.isErr: return
      let p = r.get
      doAssert p.eof == eofKeep
      if p.len > 0:
        # Accepted only when the write fits the target to its last unit.
        doAssert int64(ceilTo(Pos[rDst](c.dstOff) + p.len, p.unit)) <= c.dstLen
      var n = 0
      for t in transfers(p):
        inc n
        # No window reaches past the target's own length rounded up to the unit:
        # its last unit starts below the length.
        doAssert int64(t.dstOff) + t.len - int64(p.unit) < c.dstLen
        if n >= walkLimit: break)

# ---- operands ---------------------------------------------------------------

type Suffix = object
  text: string
  base: uint64      # 0: not a power suffix
  power: int
  factor: uint64    # for b, c, w and the bare number

const suffixes = [
  Suffix(text: "", factor: 1), Suffix(text: "c", factor: 1),
  Suffix(text: "w", factor: 2), Suffix(text: "b", factor: 512),
  Suffix(text: "B", factor: 1), Suffix(text: "bB", factor: 512),
  Suffix(text: "k", base: 1024, power: 1), Suffix(text: "K", base: 1024, power: 1),
  Suffix(text: "KiB", base: 1024, power: 1), Suffix(text: "kB", base: 1000, power: 1),
  Suffix(text: "KB", base: 1000, power: 1), Suffix(text: "M", base: 1024, power: 2),
  Suffix(text: "MiB", base: 1024, power: 2), Suffix(text: "MB", base: 1000, power: 2),
  Suffix(text: "G", base: 1024, power: 3), Suffix(text: "GiB", base: 1024, power: 3),
  Suffix(text: "GB", base: 1000, power: 3), Suffix(text: "T", base: 1024, power: 4),
  Suffix(text: "TB", base: 1000, power: 4), Suffix(text: "P", base: 1024, power: 5),
  Suffix(text: "PiB", base: 1024, power: 5), Suffix(text: "E", base: 1024, power: 6),
  Suffix(text: "EB", base: 1000, power: 6), Suffix(text: "Z", base: 1024, power: 7),
  Suffix(text: "ZB", base: 1000, power: 7), Suffix(text: "Y", base: 1024, power: 8),
  Suffix(text: "YiB", base: 1024, power: 8), Suffix(text: "R", base: 1024, power: 9),
  Suffix(text: "RB", base: 1000, power: 9), Suffix(text: "Q", base: 1024, power: 10),
  Suffix(text: "QB", base: 1000, power: 10)]

type Term = object
  digits: string
  n: uint64            # the number the digits spell, when they fit uint64
  huge: bool           # the digits spell more than uint64 holds, and are not zero
  suffix: Suffix
  lead: string         # leading white space and '+', which GNU accepts

proc drawU64(src: var DataSource): uint64 =
  case drawI(src, 0, 6)
  of 0: 0'u64
  of 1: uint64(drawI(src, 1, 1000))
  of 2: uint64(high(int64)) - uint64(drawI(src, 0, 3))
  of 3: uint64(high(int64)) + uint64(drawI(src, 1, 3))
  of 4: high(uint64) - uint64(drawI(src, 0, 3))
  of 5: uint64(1) shl drawI(src, 0, 63)
  else: uint64(drawI(src, 0, 1 shl 40))

proc drawTerm(src: var DataSource): Term =
  result.suffix = suffixes[drawI(src, 0, suffixes.high)]
  result.lead = ["", "", "+", " ", "\t+"][drawI(src, 0, 4)]
  if drawI(src, 0, 9) == 0:
    # More digits than uint64 holds: 21 to 30, the first non-zero.
    result.huge = true
    result.digits = $(drawI(src, 1, 9))
    for _ in 0 ..< drawI(src, 20, 29): result.digits.add char(ord('0') + drawI(src, 0, 9))
  else:
    result.n = drawU64(src)
    result.digits = $result.n
    for _ in 0 ..< drawI(src, 0, 1) * drawI(src, 0, 3): result.digits = "0" & result.digits

proc spell(t: Term): string = t.lead & t.digits & t.suffix.text

type Val = object
  zero, over: bool
  v: uint64            # the term's value when neither

proc value(t: Term): Val =
  ## The term in exact arithmetic, by the suffix table above (GNU xstrtoumax):
  ## number times factor, saturating the moment it passes uint64.
  if t.huge: return Val(over: true)
  if t.n == 0: return Val(zero: true)
  var factor = t.suffix.factor
  var over = false
  if t.suffix.base != 0:
    factor = 1
    for _ in 1 .. t.suffix.power:
      if factor > high(uint64) div t.suffix.base:
        over = true
        break
      factor *= t.suffix.base
  if over or t.n > high(uint64) div factor: return Val(over: true)
  Val(v: t.n * factor)

proc expected(terms: seq[Term]): Result[int64, SizeError] =
  ## The product of the terms: zero if any term is zero, an overflow if any term
  ## or the product passes int64 (operands.nim, parseGnuSize).
  var vals: seq[Val]
  for t in terms: vals.add t.value
  for v in vals:
    if v.zero: return ok(0'i64)
  var product = 1'i64
  for v in vals:
    if v.over or v.v > uint64(high(int64)): return err(seOverflow)
    if product > high(int64) div int64(v.v): return err(seOverflow)
    product *= int64(v.v)
  ok(product)

proc termsStrategy(): Strategy[seq[Term]] =
  newStrategy(proc (src: var DataSource): seq[Term] =
    for _ in 0 ..< drawI(src, 1, 3): result.add drawTerm(src))

proc joined(ts: seq[Term]): string =
  for i, t in ts:
    if i > 0: result.add 'x'
    result.add spell(t)

proc rawString(src: var DataSource): string =
  ## Anything: digits, suffix letters, signs, separators, white space, high bytes.
  const alphabet = "0123456789 \t+-xXkKMGTPEZYRQbBcwiDa.,e=\xff\0"
  for _ in 0 ..< drawI(src, 0, 14): result.add alphabet[drawI(src, 0, alphabet.high)]

suite "operand properties":
  test "a size string parses to what the suffix arithmetic says":
    holds("size-oracle", termsStrategy(), proc (ts: seq[Term]) =
      let s = joined(ts)
      let got = parseGnuSize(s)
      let want = expected(ts)
      # operands.nim, parseGnuSize: terms joined by `x`, each a number with an
      # optional suffix; a zero term makes the product zero; a product past int64
      # is seOverflow.
      doAssert got.isOk == want.isOk, "string '" & s & "': parsed " & $got.isOk & ", want " & $want.isOk
      if want.isOk: doAssert got.get == want.get, "string '" & s & "': " & $got.get & " want " & $want.get
      else: doAssert got.error == want.error, "string '" & s & "': " & $got.error & " want " & $want.error)

  test "any string parses or is refused, never a defect":
    holds("size-any", newStrategy(rawString), proc (s: string) =
      let r = parseGnuSize(s)       # a Defect (overflow, range, index) falsifies
      if r.isOk: doAssert r.get >= 0, "a negative size: " & $r.get
      else: doAssert r.error in {seInvalid, seOverflow})

  test "a leading minus is invalid, whatever follows":
    holds("size-minus", termsStrategy(), proc (ts: seq[Term]) =
      let r = parseGnuSize("-" & ts[0].digits & ts[0].suffix.text)
      doAssert r.isErr and r.error == seInvalid)

  test "an unknown suffix letter is invalid":
    holds("size-badsuffix", newStrategy(proc (src: var DataSource): string =
            $drawI(src, 0, 100000) & "ajlnsuzeFH"[drawI(src, 0, 9)] & ["", "k", "3"][drawI(src, 0, 2)]),
          proc (s: string) =
            let r = parseGnuSize(s)
            doAssert r.isErr and r.error == seInvalid, "'" & s & "' was accepted or overflowed")

const operandNames = ["bs", "ibs", "obs", "skip", "seek", "count", "--transfer-size"]

suite "operand line properties":
  test "a line either parses or is refused, with its byte offsets held to 2^62":
    let lines = newStrategy(proc (src: var DataSource): seq[string] =
      result = @["if=a", "of=b"]
      for _ in 0 ..< drawI(src, 1, 5):
        let name = operandNames[drawI(src, 0, operandNames.high)]
        let v = if drawI(src, 0, 4) == 0: rawString(src) else: joined(generate(termsStrategy(), src))
        result.add name & "=" & v)
    holds("operand-lines", lines, proc (args: seq[string]) =
      let r = parse(args)           # a Defect falsifies
      if r.isErr: return
      let c = r.get.copy
      # operands.nim, CopyOperands/maxByteOffset: offsets and a count stay in
      # [0, 2^62], block sizes are at least one byte, and the window is a legal one.
      doAssert c.ibs >= 1 and c.obs >= 1
      doAssert int64(c.srcOff) >= 0 and int64(c.srcOff) <= 1'i64 shl 62
      doAssert int64(c.dstOff) >= 0 and int64(c.dstOff) <= 1'i64 shl 62
      if c.count.isSome: doAssert c.count.get >= 0 and c.count.get <= 1'i64 shl 62
      doAssert int64(c.transferSize) >= 1 and int64(c.transferSize) <= int64(maxTransferSize))

  test "skip, seek and count are the number times the unit, or a refusal past 2^62":
    let lines = newStrategy(proc (src: var DataSource): seq[string] =
      @["if=a", "of=b", "bs=" & joined(generate(termsStrategy(), src)),
        "skip=" & joined(generate(termsStrategy(), src)),
        "seek=" & joined(generate(termsStrategy(), src)),
        "count=" & joined(generate(termsStrategy(), src))])
    holds("operand-units", lines, proc (args: seq[string]) =
      proc num(a: string): Result[int64, SizeError] = parseGnuSize(a[a.find('=') + 1 .. ^1])
      let r = parse(args)
      let bs = num(args[2])
      let sk = num(args[3])
      let se = num(args[4])
      let cn = num(args[5])
      if bs.isErr or bs.get < 1 or sk.isErr or se.isErr or cn.isErr:
        doAssert r.isErr, "accepted a bad number: " & $args
        return
      const top = 1'u64 shl 62
      # GNU dd: a 'B' in the value makes that operand count bytes, else blocks.
      proc scaled(n: int64; a: string): Option[int64] =
        let unit = if 'B' in a: 1'i64 else: bs.get
        if n != 0 and uint64(n) > top div uint64(unit): none(int64) else: some(n * unit)
      let so = scaled(sk.get, args[3])
      let dof = scaled(se.get, args[4])
      if so.isNone or dof.isNone:
        doAssert r.isErr, "accepted an offset past 2^62: " & $args
        return
      doAssert r.isOk, "refused a good line: " & $args
      let c = r.get.copy
      doAssert int64(c.srcOff) == so.get
      doAssert int64(c.dstOff) == dof.get
      # operands.nim: a count past the largest byte offset is clamped there, so it
      # reads to the end of any source.
      let cb = scaled(cn.get, args[5])
      doAssert c.count == some(if cb.isSome: cb.get else: 1'i64 shl 62))

  test "the 2^62 boundary: exactly at it is accepted, one block past it is refused":
    # bs = 2^a and skip = 2^(62-a) + d, d in -1 .. 1: the offset is 2^62 + d * bs.
    let cases = newStrategy(proc (src: var DataSource): (int, int) =
      (drawI(src, 0, 40), drawI(src, -1, 1)))
    holds("operand-boundary", cases, proc (c: (int, int)) =
      let (a, d) = c
      let skip = (1'i64 shl (62 - a)) + d
      let r = parse(["if=a", "of=b", "bs=" & $(1'i64 shl a), "skip=" & $skip])
      # operands.nim, maxByteOffset: a byte offset is at most 2^62.
      if d > 0: doAssert r.isErr, "accepted an offset past 2^62"
      else:
        doAssert r.isOk, "refused an offset at or under 2^62"
        doAssert int64(r.get.copy.srcOff) == skip * (1'i64 shl a))

# ---- boundaries (RFC-0002 s0d) ----------------------------------------------
# The Z3 spike's complement, enumerated rather than drawn: every corner of the
# accepted operand space (offsets and count at 0, 2^62 - 1 and 2^62; the
# smallest and largest unit and window) against endpoint lengths at 0, the
# 2^62 ceiling, and int64's own top, through the plan and the window arithmetic
# of its first three windows. On this build's checks an overflow is a Defect
# (exit 6), so the test's own completion is the claim.

suite "plan boundaries (RFC-0002 s0d)":
  test "every corner of the operand space plans or refuses, never a defect":
    const offs = [0'i64, (1'i64 shl 62) - 1, 1'i64 shl 62]
    const lens = [0'i64, (1'i64 shl 62) - 1, 1'i64 shl 62, high(int64) - 1, high(int64)]
    const counts = [none(int64), some(0'i64), some(1'i64), some(1'i64 shl 62)]
    const units = [512, 65536]
    const windows = [1, int(maxTransferSize)]
    var cases = 0
    var planned = 0
    for so in offs:
      for dof in offs:
        for sl in lens:
          for dl in lens:
            for c in counts:
              for su in units:
                for du in units:
                  for ts in windows:
                    for keep in [false, true]:
                      for resize in [false, true]:
                        inc cases
                        let s = info(sl, su, none(int), {cRead})
                        let d = info(dl, du, none(int),
                                     if resize: {cRead, cWrite, cResize} else: {cRead, cWrite})
                        let req = PlanRequest(srcOff: Pos[rSrc](so), dstOff: Pos[rDst](dof),
                                              count: c, transferSize: TransferSize(ts),
                                              eof: if keep: eofKeep else: eofTruncate)
                        let r = plan(req, s, d)
                        if r.isErr: continue
                        inc planned
                        let p = r.get
                        doAssert p.len >= 0 and p.len <= maxCopyBytes
                        doAssert windowBytes(p) <= p.transfer
                        # plan.nim, finalEof: the end after the whole copy; under notrunc
                        # with nothing to write the target is untouched, whatever dstOff.
                        let e = int64(finalEof(p, p.len))
                        if p.eof == eofTruncate or p.len > 0:
                          doAssert e >= int64(p.dstOff) + p.len
                        else:
                          doAssert e == int64(p.oldLen)
                        discard scheduleNeeds(p)       # the first, second and last windows
                        var k = 0
                        for t in transfers(p):
                          doAssert t.how.dstSkipOf + t.how.payload + t.how.tailMergeOf <= t.len
                          doAssert t.how.srcSkipOf + t.how.payload <= t.srcLen
                          inc k
                          if k == 3: break
    doAssert cases == 3 * 3 * 5 * 5 * 4 * 2 * 2 * 2 * 2 * 2
    doAssert planned > 0

  test "bs at int64's top and 2^62: the offset product is held, never wrapped":
    const top = $high(int64)
    # bs = high(int64): skip=0 is 0 bytes; skip=1 would be high(int64), past 2^62.
    doAssert parse(["if=a", "of=b", "bs=" & top, "skip=0"]).isOk
    doAssert parse(["if=a", "of=b", "bs=" & top, "skip=1"]).isErr
    doAssert parse(["if=a", "of=b", "bs=" & top, "seek=1"]).isErr
    # bs = 2^62: one block is the ceiling itself, two are past it.
    let two62 = $(1'i64 shl 62)
    let one = parse(["if=a", "of=b", "bs=" & two62, "skip=1", "seek=1"])
    doAssert one.isOk and int64(one.get.copy.srcOff) == 1'i64 shl 62 and
             int64(one.get.copy.dstOff) == 1'i64 shl 62
    doAssert parse(["if=a", "of=b", "bs=" & two62, "skip=2"]).isErr
    # A count whose product passes 2^62 is clamped there, not refused, and a
    # count of high(int64) blocks of one byte is the same clamp.
    doAssert parse(["if=a", "of=b", "bs=" & two62, "count=2"]).get.copy.count ==
             some(1'i64 shl 62)
    doAssert parse(["if=a", "of=b", "bs=1", "count=" & top]).get.copy.count ==
             some(1'i64 shl 62)
    # Every operand at its ceiling at once plans against a source at int64's top.
    let all = parse(["if=a", "of=b", "bs=1", "skip=" & two62, "seek=" & two62,
                     "count=" & two62, "conv=notrunc"]).get.copy
    let p = plan(toPlanRequest(all), info(high(int64), 512, none(int), {cRead}),
                 info(high(int64), 65536, none(int), {cRead, cWrite, cResize}))
    doAssert p.isOk and p.get.len == 0      # the source's 2^61 cap lies below skip
