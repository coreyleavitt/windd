## The engine fuzz's cases: the geometry, operands and faults one run is built
## from, the nelli strategy that draws them, and the in-memory endpoints and
## plan request each case becomes. Shared by t_engine_fuzz (the engine against
## its predictions) and t_serial_model (the serial model against the engine).
## plan request each case becomes. Shared by t_engine_fuzz (the executor against
## its predictions), t_engine_shell (against the serial model) and t_serial_model (the plan cursor).
## string, the endpoint factory takes bytes and integers, and this module
## imports no module that opens a path, so no run can reach a device or a file.

import std/options
import ../../vendor/nelli/nelli/[strategy, datasource]
import windd/[endpoint, plan]
import memendpoint

type
  CaseStop* = enum
    skNone        ## no stop
    skBefore      ## the flag is already up when the copy starts
    skAfterWrite  ## the flag goes up as write number `stopAt` completes
    skInSrcRead   ## the flag goes up inside source read number `stopAt`
    skInDstRead   ## the flag goes up inside target read number `stopAt`

  Case* = object
    su*, du*: int              # units
    srcLen*: int              # bytes the source holds
    srcExtra*: int            # bytes the source claims beyond what it holds: a short read
    oldLen*: int              # bytes the target holds
    dstExtra*: int            # bytes the target claims beyond what it holds: it shrank
    resize*: bool             # cResize: a file; false: a device, which cannot grow
    dstReads*: bool           # cRead on the target: without it, a merge is refused
    srcOff*, dstOff*: int      # skip and seek, in bytes
    count*: Option[int]       # bytes; none = to the source's end
    transferSize*: int
    maxXfer*: Option[int]     # both endpoints' cap when some
    notrunc*: bool
    srcFail*, dstFail*: Option[int]  # any I/O touching this offset fails with code 33
    stop*: CaseStop
    stopAt*: int              # the write or read number that raises the flag

proc lit*(c: Case): string =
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

proc cases*(multiWindow = false): Strategy[Case] =
  ## `multiWindow` is the depth fuzz's bias (RFC-0003 s17: without it a depth run is
  ## vacuous, most cases having one window): seven cases in eight are reshaped,
  ## after every ordinary draw, so the window is small against the length and a
  ## plan has between 5 and 14 windows (a failure is rarer, so a run is not cut
  ## short at the first window); the eighth stays as drawn, edge cases included.
  ## Without it the draws are exactly the committed corpus's.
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
    result.stop = CaseStop(drawI(src, 0, ord(high(CaseStop))))
    result.stopAt = drawI(src, 1, 12)
    if multiWindow and drawI(src, 0, 7) != 0:
      let ts = case drawI(src, 0, 2)
        of 0: u
        of 1: drawI(src, 1, 2) * u + drawI(src, 1, u - 1)
        else: drawI(src, 1, u)
      result.transferSize = ts
      let span = ts * drawI(src, 5, 14)
      result.srcLen = result.srcOff + span + (if drawI(src, 0, 1) == 1: drawI(src, 1, u - 1) else: 0)
      result.count = if drawI(src, 0, 3) == 0: some(span) else: none(int)
      # The planner refuses a cap below two units and a merge with no target read:
      # keep most cases clear of both, so a depth run plans.
      if result.maxXfer.isSome: result.maxXfer = some(max(result.maxXfer.get, 2 * u))
      if drawI(src, 0, 3) != 0: result.dstReads = true
      # A stop before the copy starts issues nothing; keep one such case in four.
      if result.stop == skBefore and drawI(src, 0, 3) != 0: result.stop = skNone
      # A device target cannot grow: most such cases get one that holds the copy.
      if not result.resize and drawI(src, 0, 3) != 0:
        result.oldLen = max(result.oldLen, result.dstOff + span + u)
      let reach2 = max(result.srcLen + result.srcExtra, result.oldLen + result.dstExtra) + 2 * u
      result.srcFail = if drawI(src, 0, 3) == 0: some(drawI(src, 0, reach2)) else: none(int)
      result.dstFail = if drawI(src, 0, 3) == 0: some(drawI(src, 0, reach2)) else: none(int))

proc pattern*(n: int; salt = 0): seq[byte] =
  ## Non-repeating bytes, never zero, so zeros in a result are always padding.
  result = newSeq[byte](n)
  for i in 0 ..< n:
    result[i] = byte(((uint64(i + salt) + 1) * 2654435761'u64 shr 7) mod 255 + 1)

proc endpoints*(c: Case): tuple[src, dst: MemEndpoint] =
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

proc request*(c: Case): PlanRequest =
  PlanRequest(srcOff: Pos[rSrc](int64(c.srcOff)), dstOff: Pos[rDst](int64(c.dstOff)),
              count: (if c.count.isSome: some(int64(c.count.get)) else: none(int64)),
              transferSize: TransferSize(c.transferSize),
              eof: (if c.notrunc: eofKeep else: eofTruncate))

