## The pure planner: operands and endpoint geometry in, a schedule out.

include "warnings.inc"
include "strict.inc"

import std/options
import vendor/results
import openinfo, refusal, units
export units

{.push raises: [], tags: [], noSideEffect.}

const maxTransferSize* = 1 shl 40   ## the largest window a caller may ask for
const maxCopyBytes* = 1'i64 shl 61  ## the most a plan copies: the bound its offset arithmetic rests on (see `plan`)

type
  TransferSize* = range[1 .. maxTransferSize]
    ## A requested window in bytes. No zero in it: the default is operands' to
    ## choose, so a request built without one does not compile.

  EofPolicy* = enum
    eofTruncate  ## the target ends where the copy does: cut at dstOff, the default
    eofKeep      ## conv=notrunc: never shorten the target

  Staging* = enum
    sDirect  ## the source read lands in the window itself: no skew, no kept bytes
    sStaged  ## the source read goes through the stage buffer

  PlanRequest* = object
    srcOff*: Pos[rSrc]
    dstOff*: Pos[rDst]
    count*: Option[int64]     # bytes; none = to the source's end
    transferSize*: TransferSize  # requested; operands owns the default
    eof*: EofPolicy

  TargetRead* = object
    ## One read of existing target sectors that a window keeps part of.
    at*: int                  # window offset of the read, a multiple of unit
    len*: int                 # bytes to read: one unit
    need*: int                # the least that must come back; fewer means the
                              # target shrank under the copy

  Composition* = object
    ## What `compose` needs of a window: the staging and, for a staged window,
    ## the skews and kept bytes and the target reads that fetch them, by value.
    ## A direct window has none of them: the source read lands in the window as
    ## it is, so there is no skew, no kept byte and no target read to hold.
    ## `payload` precedes the case because both branches carry it. The window's
    ## length is the window `compose` is handed.
    payload*: int             # bytes copied; the rest of the window is zero
    case staging*: Staging
    of sDirect: discard
    of sStaged:
      srcSkip*: int           # payload starts at source window byte srcSkip
      dstSkip*: int           # payload starts at window byte dstSkip
      headMerge*, tailMerge*: int  # bytes kept from the target's existing sectors
      targetReads*: seq[TargetRead]  # one or two (one when head and tail share a
                                     # unit), issued before compose

  Transfer* = object
    ## One target-aligned window and everything needed to execute it: where it
    ## lies and what to read (the I/O), and how it is composed.
    dstOff*: Pos[rDst]       # window start in the target, a multiple of unit
    len*: int                 # window length, a multiple of unit
    srcOff*: Pos[rSrc]       # aligned source window start
    srcLen*: int              # source read length: covers srcSkip + payload, a
                              # multiple of the source unit, never past the
                              # source's own unit-rounded end
    how*: Composition

  CopyPlan* = object
    srcOff*: Pos[rSrc]
    dstOff*: Pos[rDst]
    len*: int64
    oldLen*: Pos[rDst]       # the target's end at plan time
    unit*: Unit               # max(src.unit, dst.unit)
    srcEnd*: Extent           # the source's length rounded up to its own unit
    needsTargetRead*: bool    # some transfer keeps existing target bytes
    needsStage*: bool         # some source read goes through the stage buffer
    transfer*: int            # multiple of unit, <= both maxTransfers
    eof*: EofPolicy           # eofTruncate cuts the target at dstOff before the first write

# The only places in the plan where the two sides meet.

func skew*(a: Pos[rSrc]; b: Pos[rDst]): int64 =
  ## How far the source position is ahead of the target position.
  int64(a) - int64(b)

func rebase*(srcStart: Pos[rSrc]; dstStart, at: Pos[rDst]): Pos[rSrc] =
  ## The source position that lands on target position `at`.
  srcStart + (at - dstStart)

func overlapsAhead*(src: Pos[rSrc]; dst: Pos[rDst]; len: int64): bool =
  ## Same-file overlap: the target starts inside the `len` source bytes still to
  ## be read, so the copy would overwrite its own input.
  int64(dst) > int64(src) and int64(dst) < int64(src) + len

func finalEof*(p: CopyPlan; confirmed: int64): Pos[rDst] =
  ## The target's length once `confirmed` payload bytes are on disk.
  ## Under notrunc, nothing written means nothing touched.
  if p.eof == eofTruncate: p.dstOff + confirmed
  elif confirmed == 0: p.oldLen
  else: max(p.oldLen, p.dstOff + confirmed)

func windowBytes*(p: CopyPlan): int =
  ## The largest window the plan will issue: what the engine must allocate.
  if p.len <= 0: return 0
  let span = ceilTo(p.dstOff + p.len, p.unit) - floorTo(p.dstOff, p.unit)
  int(min(int64(p.transfer), span))

func windowAt(p: CopyPlan; wd: Pos[rDst]): Transfer =
  ## The transfer whose target window starts at `wd`: `floorTo(dstOff, unit)`
  ## plus a multiple of `transfer`, below the plan's end.
  let endAt = p.dstOff + p.len
  let b = ceilTo(endAt, p.unit)
  let wl = int(min(int64(p.transfer), b - wd))
  let pd = max(wd, p.dstOff)
  let pe = min(wd + wl, endAt)
  let payload = int(pe - pd)
  let dstSkip = int(pd - wd)
  let s = rebase(p.srcOff, p.dstOff, pd)
  let so = floorTo(s, p.unit)
  let srcSkip = int(s - so)
  let head = int(clamp(min(p.oldLen, p.dstOff) - wd, 0'i64, int64(dstSkip)))
  let tail =
    if p.eof == eofKeep and wd + wl > endAt:
      int(clamp(p.oldLen - pe, 0'i64, wd + wl - pe))
    else: 0
  # The head and tail sectors that keep bytes. A one-unit window whose
  # head and tail share the sector is read once.
  let tailAt = dstSkip + payload      # window offset of the payload end
  # Rounded to the larger unit, but never past the source's own end.
  let srcLen = int(p.srcEnd.clampedTo(so + roundedUp(srcSkip + payload, p.unit)) - so)
  # Staged exactly when the source read does not land in the window as it is.
  # A target read needs a head or tail merge, so it implies staged.
  let how =
    if srcSkip != 0 or dstSkip != 0 or head > 0 or tail > 0:
      var reads: seq[TargetRead] = @[]
      if head > 0 and tail > 0 and p.unit == wl:
        reads.add TargetRead(at: 0, len: int(p.unit), need: tailAt + tail)
      else:
        if head > 0: reads.add TargetRead(at: 0, len: int(p.unit), need: head)
        if tail > 0:
          let at = wl - int(p.unit)
          reads.add TargetRead(at: at, len: int(p.unit), need: tailAt - at + tail)
      Composition(staging: sStaged, payload: payload, srcSkip: srcSkip,
                  dstSkip: dstSkip, headMerge: head, tailMerge: tail,
                  targetReads: reads)
    else:
      Composition(staging: sDirect, payload: payload)
  Transfer(dstOff: wd, len: wl, srcOff: so, srcLen: srcLen, how: how)

func first*(p: CopyPlan): Option[Transfer] =
  ## The plan's first transfer; none for an empty plan.
  if p.len <= 0: return none(Transfer)
  some(windowAt(p, floorTo(p.dstOff, p.unit)))

func after*(p: CopyPlan; t: Transfer): Option[Transfer] =
  ## The transfer that follows `t` in the schedule; none after the last. The
  ## cursor is stateless: a transfer carries its own position.
  let wd = t.dstOff + t.len
  if wd >= ceilTo(p.dstOff + p.len, p.unit): return none(Transfer)
  some(windowAt(p, wd))

iterator transfers*(p: CopyPlan): Transfer =
  ## The schedule, walked by the cursor: one source of truth.
  var cur = first(p)
  while cur.isSome:
    let t = cur.get
    yield t
    cur = after(p, t)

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
    case t.how.staging
    of sDirect: discard
    of sStaged:
      result.stage = true
      if t.how.targetReads.len > 0: result.targetRead = true

func srcSkipOf*(c: Composition): int =
  ## Where the payload starts in the source window; a direct window has no skew.
  case c.staging
  of sDirect: 0
  of sStaged: c.srcSkip

func dstSkipOf*(c: Composition): int =
  ## Where the payload starts in the window; a direct window has no skew.
  case c.staging
  of sDirect: 0
  of sStaged: c.dstSkip

func headMergeOf*(c: Composition): int =
  ## Bytes kept from the target ahead of the payload; none in a direct window.
  case c.staging
  of sDirect: 0
  of sStaged: c.headMerge

func tailMergeOf*(c: Composition): int =
  ## Bytes kept from the target after the payload; none in a direct window.
  case c.staging
  of sDirect: 0
  of sStaged: c.tailMerge

func readsOf*(c: Composition): seq[TargetRead] =
  ## The target reads before compose; none for a direct window.
  case c.staging
  of sDirect: @[]
  of sStaged: c.targetReads

func zeroed(window: var openArray[byte]; at, n: int) =
  ## `n` zero bytes at `at`. A range outside the window is a Defect (exit 6),
  ## never a write past it.
  doAssert at >= 0 and n >= 0 and at <= window.len - n
  if n > 0: zeroMem(addr window[at], n)

func compose*(c: Composition; window: var openArray[byte]; stage: openArray[byte]) =
  ## Builds the write window once the reads are in. `window` holds the
  ## target merge reads at their offsets (or, for an unstaged transfer, the
  ## source read itself); `stage` holds the source read (empty when unstaged).
  ## Kept bytes stay, the payload lands at dstSkip, every other byte is zero,
  ## so nothing in the window is stale and bytes the source read did not return
  ## are zero. `windowAt` makes every offset below fit the window
  ## and a stage of `srcLen`; the checks hold that at the write, so a
  ## Composition built by hand that broke it stops the process instead of
  ## corrupting memory.
  case c.staging
  of sDirect:
    window.zeroed(c.payload, window.len - c.payload)
  of sStaged:
    window.zeroed(c.headMerge, c.dstSkip - c.headMerge)
    doAssert c.payload >= 0 and c.dstSkip <= window.len - c.payload and
             c.srcSkip <= stage.len - c.payload
    if c.payload > 0:
      copyMem(addr window[c.dstSkip], unsafeAddr stage[c.srcSkip], c.payload)
    let after = c.dstSkip + c.payload
    window.zeroed(after + c.tailMerge, window.len - after - c.tailMerge)

type CopySpan* = object
  ## What a request moves, derived once from the request and the two sides'
  ## units: where it lands in the target, how many bytes, the unit it is
  ## rounded to (the larger of the two) and the source's end (its length, capped
  ## at maxCopyBytes, rounded up to its own unit).
  dstOff*: Pos[rDst]
  len*: int64
  unit*: Unit
  srcEnd*: Extent

func spanOf*(r: PlanRequest; srcLength: Extent; srcUnit, dstUnit: Unit): Option[CopySpan] =
  ## The one derivation of a copy's span, for `plan` and for the confirmation's
  ## size check alike; none when the source has no length and no count bounds it
  ## (plan refuses that as wNoLength).
  # GNU: a count past the source's end copies what is there.
  let capped = srcLength.cappedAt(maxCopyBytes)
  var len: int64
  case capped.kind
  of bkBytes:
    len = max(0'i64, Pos[rSrc](capped.bytes) - r.srcOff)
    if r.count.isSome: len = min(len, r.count.get)
  of bkOpen:
    if r.count.isNone: return none(CopySpan)
    len = r.count.get
  # Overflow safety rests on this bound and on the cap on the source length above.
  # Operands holds both offsets to
  # maxByteOffset (2^62) and a count to the same; no real source holds
  # maxCopyBytes (2^61, 2 EiB) bytes, so the clamp changes no copy of a known-length
  # source (a count past its end already copies what is there, and operands clamps a
  # huge count on purpose, as GNU reads to the end). A count past
  # maxCopyBytes is therefore not refused; the clamp meets it only against an open
  # length, which no endpoint has yet. With it
  # `dstOff + len`, `srcOff + len` and the unit round-ups above them stay far
  # from int64's top whatever the endpoint reports.
  some(CopySpan(dstOff: r.dstOff, len: min(len, maxCopyBytes),
                unit: max(srcUnit, dstUnit), srcEnd: capped.roundedUp(srcUnit)))

func fits*(span: CopySpan; capacity: Extent): Result[void, Refusal] =
  ## The one size rule (RFC-0002 "Write"): a target that cannot grow must hold the
  ## whole write, to the end of its last unit. `plan` applies it to a target that
  ## cannot grow; the confirmation asks it before the prompt with only what the
  ## clearance knows of the target. A target of unknown length is not refused here.
  if span.len <= 0 or capacity.kind != bkBytes: return ok()
  let need = int64(ceilTo(span.dstOff + span.len, span.unit))
  if need > capacity.heldBytes:
    return err(targetTooSmall(capacity.heldBytes, need))
  ok()

func plan*(r: PlanRequest; src, dst: EndpointInfo): Result[CopyPlan, Refusal] =
  ## The single decision point for every refusal (exit 1, nothing written):
  ## an identity that cannot be checked, a capability the copy needs, a
  ## geometry that cannot carry it, the same file and overlap. The engine
  ## runs what this returns and checks none of it again.
  # An unverifiable same-file check must not silently pass.
  if src.identity.kind == idUnverifiable:
    return err(aboutSide(Why(kind: wSourceIdentityUnverifiable), rSrc))
  if dst.identity.kind == idUnverifiable:
    return err(aboutSide(Why(kind: wTargetIdentityUnverifiable), rDst))
  # RFC "Endpoints": the source must read and the target must write.
  if cRead notin src.caps:
    return err(aboutSide(Why(kind: wCannotRead), rSrc))
  if cWrite notin dst.caps:
    return err(aboutSide(Why(kind: wCannotWrite), rDst))

  let spanned = spanOf(r, src.geo.length, src.geo.unit, dst.geo.unit)
  # No endpoint opens with an open source length yet: stdin is RFC-0006's.
  if spanned.isNone: return err(refusal(wNoLength))
  let span = spanned.get
  let unit = span.unit
  let len = span.len

  let requested = int(r.transferSize)
  # A source window is one read: with differing shifts it is up to one unit
  # longer than the target window, so the window shrinks to leave that room.
  let shifted = skew(r.srcOff, r.dstOff) mod unit != 0
  let srcCap = if shifted: src.geo.maxTransfer.lessUnit(unit)
               else: src.geo.maxTransfer
  let cap = smaller(srcCap, dst.geo.maxTransfer)
  if not cap.admits(unit):
    return err(refusal(wTransferTooSmall))
  let transfer = cap.clampedTo(roundedUp(requested, unit), unit)

  # Same file and overlap (RFC-0001 "Same file and overlap"): identity, not
  # spelling, decides; a device or nul is never the same file.
  if sameIdentity(src.identity, dst.identity):
    if r.eof == eofTruncate:
      return err(refusal(wSameFile))
    if overlapsAhead(r.srcOff, r.dstOff, len):
      return err(refusal(wOverlap))

  # RFC-0002 "Write": a target that cannot grow (a device) must already hold the
  # whole write, to the end of its last unit. Nothing is written past it, and the
  # tail of the last unit keeps the target's old bytes, so it plans as eofKeep.
  let growable = cResize in dst.caps
  if not growable:
    let room = fits(span, dst.geo.length)
    if room.isErr: return err(room.error)

  var p = CopyPlan(srcOff: r.srcOff, dstOff: r.dstOff, len: len,
                   oldLen: Pos[rDst](dst.geo.length.heldBytes), unit: span.unit, transfer: transfer,
                   eof: if growable: r.eof else: eofKeep,
                   srcEnd: span.srcEnd)
  let needs = scheduleNeeds(p)
  p.needsTargetRead = needs.targetRead
  p.needsStage = needs.stage
  if cRead notin dst.caps and p.needsTargetRead:
    return err(aboutSide(Why(kind: wNoTargetRead), rDst))
  ok(p)

func skipWarning*(skipOperand, srcSpelling: string; srcOff: Pos[rSrc];
                  srcLen: Extent; quiet: bool): Option[string] =
  ## The warning for a skip that lands past the end of a source of known
  ## length. Condition after GNU coreutils 9.5 src/dd.c: warn when the skip
  ## lands past the end of a seekable input, not when it lands exactly at the
  ## end, and not under status=none (`quiet`). The wording is windd's own.
  if quiet or not srcLen.pastEnd(srcOff): return none(string)
  some("windd: " & skipOperand & " (" & $srcOff & " bytes) is past the end of the source " &
       srcSpelling & " (" & $srcLen.heldBytes & " bytes); nothing was copied")
