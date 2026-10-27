## The pure planner: operands and endpoint geometry in, a schedule out.

import std/options
import vendor/results
import endpoint

const defaultTransfer = 1024 * 1024

type
  PlanRequest* = object
    srcOff*, dstOff*: int64
    count*: Option[int64]     # bytes; none = to the source's end
    transferSize*: int        # requested; 0 means the default (1 MiB)
    notrunc*: bool            # conv=notrunc: never shorten the target

  Transfer* = object
    ## One target-aligned window and everything needed to execute it.
    dstOff*: int64            # window start in the target, a multiple of unit
    len*: int                 # window length, a multiple of unit
    srcOff*: int64            # aligned source window start
    srcLen*: int              # source window length, <= len + unit
    srcSkip*: int             # payload starts at source window byte srcSkip
    dstSkip*: int             # payload starts at window byte dstSkip
    headMerge*, tailMerge*: int  # bytes kept from the target's existing sectors
    payload*: int             # bytes copied; the rest of the window is zero

  CopyPlan* = object
    srcOff*, dstOff*, len*: int64
    oldLen*: int64            # the target's length at plan time
    unit*: int                # max(src.unit, dst.unit)
    transfer*: int            # multiple of unit, <= both maxTransfers
    notrunc*: bool
    truncateTo*: Option[int64]  # applied before the first write

proc roundUp(n, unit: int): int = (n + unit - 1) div unit * unit
proc floorTo(n: int64; unit: int): int64 = n - n mod unit
proc ceilTo(n: int64; unit: int): int64 = floorTo(n + unit - 1, unit)

proc plan*(r: PlanRequest; src, dst: Geometry): Result[CopyPlan, Refusal] =
  let unit = max(src.unit, dst.unit)
  let requested = if r.transferSize == 0: defaultTransfer else: r.transferSize
  # A source window is one read: with differing shifts it is up to one unit
  # longer than the target window, so the window shrinks to leave that room.
  let shifted = (r.srcOff - r.dstOff) mod unit != 0
  let srcCap = if shifted and src.maxTransfer < int.high: src.maxTransfer - unit
               else: src.maxTransfer
  let cap = min(srcCap, dst.maxTransfer)
  if cap < unit:
    return err(Refusal(msg: "the endpoints' maximum transfer is too small for the sector size"))
  let transfer = min(roundUp(requested, unit), cap div unit * unit)

  # GNU: a count past the source's end copies what is there.
  var len: int64
  if src.length.isSome:
    len = max(0'i64, src.length.get - r.srcOff)
    if r.count.isSome: len = min(len, r.count.get)
  elif r.count.isSome:
    len = r.count.get
  else:
    return err(Refusal(msg: "the source has no length, so a count is required"))

  # Same file and overlap (RFC-0001 "Same file and overlap"): identity, not
  # spelling, decides; a side without identity is never the same file.
  if src.identity.isSome and dst.identity.isSome and src.identity.get == dst.identity.get:
    if not r.notrunc:
      return err(Refusal(msg: "source and target are the same file " &
                              "(copying a file onto itself needs conv=notrunc)"))
    if r.dstOff > r.srcOff and r.dstOff < r.srcOff + len:
      return err(Refusal(msg: "source and target are the same file and their ranges " &
                              "overlap with the target ahead of the source: a forward " &
                              "copy would overwrite bytes it has not read yet"))

  ok(CopyPlan(srcOff: r.srcOff, dstOff: r.dstOff, len: len,
              oldLen: dst.length.get(0), unit: unit, transfer: transfer,
              notrunc: r.notrunc,
              truncateTo: if r.notrunc: none(int64) else: some(r.dstOff)))

proc finalEof*(p: CopyPlan; confirmed: int64): int64 =
  ## The target's length once `confirmed` payload bytes are on disk.
  ## Under notrunc, nothing written means nothing touched.
  if not p.notrunc: p.dstOff + confirmed
  elif confirmed == 0: p.oldLen
  else: max(p.oldLen, p.dstOff + confirmed)

proc windowBytes*(p: CopyPlan): int =
  ## The largest window the plan will issue: what the engine must allocate.
  if p.len <= 0: return 0
  let span = ceilTo(p.dstOff + p.len, p.unit) - floorTo(p.dstOff, p.unit)
  int(min(int64(p.transfer), span))

iterator transfers*(p: CopyPlan): Transfer =
  if p.len > 0:
    let endAt = p.dstOff + p.len
    let a = floorTo(p.dstOff, p.unit)
    let b = ceilTo(endAt, p.unit)
    var wd = a
    while wd < b:
      let wl = int(min(int64(p.transfer), b - wd))
      let pd = max(wd, p.dstOff)
      let pe = min(wd + wl, endAt)
      let payload = int(pe - pd)
      let dstSkip = int(pd - wd)
      let s = p.srcOff + (pd - p.dstOff)
      let so = floorTo(s, p.unit)
      let srcSkip = int(s - so)
      let head = int(clamp(min(p.oldLen, p.dstOff) - wd, 0'i64, int64(dstSkip)))
      let tail =
        if p.notrunc and wd + wl > endAt:
          int(clamp(p.oldLen - pe, 0'i64, wd + wl - pe))
        else: 0
      yield Transfer(dstOff: wd, len: wl, srcOff: so,
                     srcLen: roundUp(srcSkip + payload, p.unit), srcSkip: srcSkip,
                     dstSkip: dstSkip, headMerge: head, tailMerge: tail,
                     payload: payload)
      wd += wl

proc skipWarning*(skipOperand, srcSpelling: string; srcOff: int64;
                  srcLen: Option[int64]; quiet: bool): Option[string] =
  ## The warning for a skip that lands past the end of a source of known
  ## length. Condition after GNU coreutils 9.5 src/dd.c: warn when the skip
  ## lands past the end of a seekable input, not when it lands exactly at the
  ## end, and not under status=none (`quiet`). The wording is windd's own.
  if quiet or srcLen.isNone or srcOff <= srcLen.get: return none(string)
  some("windd: " & skipOperand & " (" & $srcOff & " bytes) is past the end of the source " &
       srcSpelling & " (" & $srcLen.get & " bytes); nothing was copied")
