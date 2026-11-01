## The pure planner: operands and endpoint geometry in, a schedule out.

include "warnings.inc"
include "strict.inc"

import std/options
import vendor/results
import openinfo

{.push raises: [], tags: [].}

const defaultTransfer = 1024 * 1024

type
  PlanRequest* = object
    srcOff*, dstOff*: int64
    count*: Option[int64]     # bytes; none = to the source's end
    transferSize*: int        # requested; 0 means the default (1 MiB)
    notrunc*: bool            # conv=notrunc: never shorten the target

  TargetRead* = object
    ## One read of existing target sectors that a window keeps part of.
    at*: int                  # window offset of the read, a multiple of unit
    len*: int                 # bytes to read: one unit
    need*: int                # the least that must come back; fewer means the
                              # target shrank under the copy

  Transfer* = object
    ## One target-aligned window and everything needed to execute it.
    dstOff*: int64            # window start in the target, a multiple of unit
    len*: int                 # window length, a multiple of unit
    srcOff*: int64            # aligned source window start
    srcLen*: int              # source read length: covers srcSkip + payload, a
                              # multiple of the source unit, never past the
                              # source's own unit-rounded end
    srcSkip*: int             # payload starts at source window byte srcSkip
    dstSkip*: int             # payload starts at window byte dstSkip
    headMerge*, tailMerge*: int  # bytes kept from the target's existing sectors
    payload*: int             # bytes copied; the rest of the window is zero
    targetReads*: seq[TargetRead]  # none, one, or two (one when head and tail
                                   # share a unit), issued before compose

  CopyPlan* = object
    srcOff*, dstOff*, len*: int64
    oldLen*: int64            # the target's length at plan time
    unit*: int                # max(src.unit, dst.unit)
    srcEnd*: int64            # the source's length rounded up to its own unit;
                              # int64.high when it has no length
    needsTargetRead*: bool    # some transfer keeps existing target bytes
    needsStage*: bool         # some source read goes through the stage buffer
    transfer*: int            # multiple of unit, <= both maxTransfers
    notrunc*: bool
    truncateTo*: Option[int64]  # applied before the first write

func roundUp(n, unit: int): int = (n + unit - 1) div unit * unit
func floorTo(n: int64; unit: int): int64 = n - n mod unit
func ceilTo(n: int64; unit: int): int64 = floorTo(n + unit - 1, unit)

proc at*(b: ptr UncheckedArray[byte]; i: int): ptr UncheckedArray[byte] =
  cast[ptr UncheckedArray[byte]](cast[int](b) + i)

func finalEof*(p: CopyPlan; confirmed: int64): int64 =
  ## The target's length once `confirmed` payload bytes are on disk.
  ## Under notrunc, nothing written means nothing touched.
  if not p.notrunc: p.dstOff + confirmed
  elif confirmed == 0: p.oldLen
  else: max(p.oldLen, p.dstOff + confirmed)

func windowBytes*(p: CopyPlan): int =
  ## The largest window the plan will issue: what the engine must allocate.
  if p.len <= 0: return 0
  let span = ceilTo(p.dstOff + p.len, p.unit) - floorTo(p.dstOff, p.unit)
  int(min(int64(p.transfer), span))

func windowAt(p: CopyPlan; wd: int64): Transfer =
  ## The transfer whose target window starts at `wd`: `floorTo(dstOff, unit)`
  ## plus a multiple of `transfer`, below the plan's end.
  let endAt = p.dstOff + p.len
  let b = ceilTo(endAt, p.unit)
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
  # The head and tail sectors that keep bytes. A one-unit window whose
  # head and tail share the sector is read once.
  let tailAt = dstSkip + payload      # window offset of the payload end
  var reads: seq[TargetRead] = @[]
  if head > 0 and tail > 0 and wl == p.unit:
    reads.add TargetRead(at: 0, len: p.unit, need: tailAt + tail)
  else:
    if head > 0: reads.add TargetRead(at: 0, len: p.unit, need: head)
    if tail > 0:
      let at = wl - p.unit
      reads.add TargetRead(at: at, len: p.unit, need: tailAt - at + tail)
  # Rounded to the larger unit, but never past the source's own end.
  let srcLen = int(min(int64(roundUp(srcSkip + payload, p.unit)), p.srcEnd - so))
  Transfer(dstOff: wd, len: wl, srcOff: so, srcLen: srcLen,
           srcSkip: srcSkip, dstSkip: dstSkip, headMerge: head,
           tailMerge: tail, payload: payload, targetReads: reads)

iterator transfers*(p: CopyPlan): Transfer {.noSideEffect.} =
  if p.len > 0:
    let b = ceilTo(p.dstOff + p.len, p.unit)
    var wd = floorTo(p.dstOff, p.unit)
    while wd < b:
      let t = windowAt(p, wd)
      yield t
      wd += t.len

func staged*(t: Transfer): bool =
  ## Whether the source read goes through the stage buffer. Otherwise it
  ## lands in the window itself: no skew, no kept bytes.
  t.srcSkip != 0 or t.dstSkip != 0 or t.headMerge > 0 or t.tailMerge > 0

func scheduleNeeds*(p: CopyPlan): tuple[targetRead, stage: bool] =
  ## Whether any transfer reads existing target sectors, and whether any
  ## source read goes through the stage buffer, decided from three windows
  ## instead of a walk of the schedule. Kept bytes (a head or tail merge) sit
  ## only in the first and last windows, and a window after the first starts
  ## unit-aligned in the target, so every window between the first and the
  ## last has the second's skew: the first, the second and the last decide
  ## both answers. (Exported for the test that checks it against the walk.)
  result = (targetRead: false, stage: false)
  if p.len <= 0: return
  let a = floorTo(p.dstOff, p.unit)
  let b = ceilTo(p.dstOff + p.len, p.unit)
  let step = int64(p.transfer)
  let last = a + (b - a - 1) div step * step
  for wd in [a, a + step, last]:
    if wd >= b: continue
    let t = windowAt(p, wd)
    if t.targetReads.len > 0: result.targetRead = true
    if t.staged: result.stage = true

proc compose*(t: Transfer; window, stage: ptr UncheckedArray[byte]) =
  ## Builds the write window once the reads are in. `window` holds the
  ## target merge reads at their offsets (or, for an unstaged transfer, the
  ## source read itself); `stage` holds the source read. Kept bytes stay,
  ## the payload lands at dstSkip, every other byte is zero, so nothing in
  ## the window is stale and bytes the source read did not return are zero.
  if not t.staged:
    zeroMem(window.at(t.payload), t.len - t.payload)
  else:
    zeroMem(window.at(t.headMerge), t.dstSkip - t.headMerge)
    copyMem(window.at(t.dstSkip), stage.at(t.srcSkip), t.payload)
    let after = t.dstSkip + t.payload
    zeroMem(window.at(after + t.tailMerge), t.len - after - t.tailMerge)

proc refuse(role: Role; msg: string): Refusal =
  Refusal(msg: msg, role: some(role))

func plan*(r: PlanRequest; src, dst: EndpointInfo): Result[CopyPlan, Refusal] =
  ## The single decision point for every refusal (exit 1, nothing written):
  ## an identity that cannot be checked, a capability the copy needs, a
  ## geometry that cannot carry it, the same file and overlap. The engine
  ## runs what this returns and checks none of it again.
  # An unverifiable same-file check must not silently pass.
  if src.identity.kind == idUnverifiable:
    return err(refuse(rSrc, "the source's identity could not be established, " &
                            "so the same-file check cannot run"))
  if dst.identity.kind == idUnverifiable:
    return err(refuse(rDst, "the target's identity could not be established, " &
                            "so the same-file check cannot run"))
  # RFC "Endpoints": the source must read and the target must write.
  if cRead notin src.caps:
    return err(refuse(rSrc, "the source does not support reading"))
  if cWrite notin dst.caps:
    return err(refuse(rDst, "the target does not support writing"))

  let unit = max(src.geo.unit, dst.geo.unit)
  let requested = if r.transferSize == 0: defaultTransfer else: r.transferSize
  # A source window is one read: with differing shifts it is up to one unit
  # longer than the target window, so the window shrinks to leave that room.
  let shifted = (r.srcOff - r.dstOff) mod unit != 0
  let srcCap = if shifted and src.geo.maxTransfer < int.high: src.geo.maxTransfer - unit
               else: src.geo.maxTransfer
  let cap = min(srcCap, dst.geo.maxTransfer)
  if cap < unit:
    return err(Refusal(msg: "the endpoints' maximum transfer is too small for the sector size"))
  let transfer = min(roundUp(requested, unit), cap div unit * unit)

  # GNU: a count past the source's end copies what is there.
  var len: int64
  if src.geo.length.isSome:
    len = max(0'i64, src.geo.length.get - r.srcOff)
    if r.count.isSome: len = min(len, r.count.get)
  elif r.count.isSome:
    len = r.count.get
  else:
    return err(Refusal(msg: "the source has no length, so a count is required"))

  # Same file and overlap (RFC-0001 "Same file and overlap"): identity, not
  # spelling, decides; a device or nul is never the same file.
  if sameIdentity(src.identity, dst.identity):
    if not r.notrunc:
      return err(Refusal(msg: "source and target are the same file " &
                              "(copying a file onto itself needs conv=notrunc)"))
    if r.dstOff > r.srcOff and r.dstOff < r.srcOff + len:
      return err(Refusal(msg: "source and target are the same file and their ranges " &
                              "overlap with the target ahead of the source: a forward " &
                              "copy would overwrite bytes it has not read yet"))

  var p = CopyPlan(srcOff: r.srcOff, dstOff: r.dstOff, len: len,
                   oldLen: dst.geo.length.get(0), unit: unit, transfer: transfer,
                   notrunc: r.notrunc,
                   srcEnd: if src.geo.length.isSome:
                             ceilTo(src.geo.length.get, src.geo.unit)
                           else: int64.high,
                   truncateTo: if r.notrunc: none(int64) else: some(r.dstOff))
  let needs = scheduleNeeds(p)
  p.needsTargetRead = needs.targetRead
  p.needsStage = needs.stage
  if cRead notin dst.caps and p.needsTargetRead:
    return err(refuse(rDst, "the target does not support reading, which keeping " &
                            "its existing bytes needs"))
  ok(p)

func skipWarning*(skipOperand, srcSpelling: string; srcOff: int64;
                  srcLen: Option[int64]; quiet: bool): Option[string] =
  ## The warning for a skip that lands past the end of a source of known
  ## length. Condition after GNU coreutils 9.5 src/dd.c: warn when the skip
  ## lands past the end of a seekable input, not when it lands exactly at the
  ## end, and not under status=none (`quiet`). The wording is windd's own.
  if quiet or srcLen.isNone or srcOff <= srcLen.get: return none(string)
  some("windd: " & skipOperand & " (" & $srcOff & " bytes) is past the end of the source " &
       srcSpelling & " (" & $srcLen.get & " bytes); nothing was copied")
