## The pipeline (RFC-0003 "The pipeline"): the copy as a pure state machine. It
## owns no I/O and no memory. A shell asks `next` for commands (issue this read,
## compose this window, issue this write, cancel this record, run this tap),
## executes them, and feeds every completion to `done`; the decisions (what may
## be in flight, in what order writes go out, which error is reported, what a
## stop cancels) are all here, so they are testable without an endpoint.
##
## The ring. `shape.slots` window buffers, named as offsets into one arena the
## shell allocates (`arenaBytes`); window k of the plan lives in slot k mod
## slots from the issue of its source read until its confirmed tap. A slot moves
## free -> reading -> filled -> writing -> written -> free. *reading* is a join:
## the source read and, on a window that keeps target bytes, its merge reads;
## when all have succeeded the window is composed. With one slot the copy is
## serial: one window at a time.
##
## Records. `records(shape)` transfer records per side, named by `Rec`: the
## source's first, then the target's. A source record is bound to its window
## until the compose is handed out, because a staged plan gives each source
## record one stage buffer and the compose reads it (D-ring-floor: one stage per
## in-flight source read). A target record serves merge reads and writes alike,
## so merge reads count against the target's depth.
##
## Order. Source reads issue in plan order. Write k issues only after writes
## 0..k-1 were issued and the joins 0..k completed, so an admitted same-file
## copy with the target behind the source is safe at any depth: write k lands
## below every source byte not yet read. The filled tap fires in plan order
## once a window is composed; the confirmed tap fires in plan order once its
## write succeeded, and frees the slot.
##
## The error key (D-error-key). Every operation has a key (window, phase), the
## phases in the order the serial engine checks them: the first merge read, the
## second, the source read, the source read's length, the write. A merge read
## that came back short ("target shorter") keys as that merge read, since the
## serial engine checks each one's length before it looks at the source. The
## pipeline latches the least key that failed. An operation whose key is above
## the latch is not issued, and a pending read above it is cancelled; one below
## it runs as if nothing had failed, so every window below the failure is
## still written, and a failure found later with a lower key takes the latch.
## Errors that lose the latch are kept in `Outcome.later`.
##
## Stops (D-stop-kind). After `halt` nothing new is issued. Every pending read
## is cancelled; a pending write is cancelled only on a close. A record whose
## cancel was handed out and that comes back aborted is abandoned: no error.
## An error fed after the halt never takes the latch (it is kept in `later`),
## so the ending is failed only for a failure fed before the stop.

include "warnings.inc"
include "strict.inc"

import std/options
import vendor/results
import errors, ioresult, outcome, plan, shape, stopkind
export errors, ioresult, outcome, plan, shape, stopkind

{.push raises: [], tags: [], noSideEffect.}

type
  Rec* = distinct int32
    ## A transfer record: the source's `records(s).src` first, then the target's.

  Span* = object
    ## A view of the arena, by offset.
    at*, len*: int

  CmdKind* = enum
    cRead       ## issue a source read of `buf` at `srcOff` on `rec`
    cMergeRead  ## issue a read of the target's kept sectors into `buf` at `dstOff` on `rec`
    cCompose    ## `compose(how, buf, stage)`: no I/O, no completion; the window is `buf`
    cWrite      ## issue a write of `buf` at `dstOff` on `rec`
    cCancel     ## cancel the transfer pending on `rec`; its completion still comes
    cFilled     ## tap: the payload `buf`, bound for `dstOff`, is read and composed
    cConfirmed  ## tap: the payload `buf` at `dstOff` is written; the buffer is free after

  Cmd* = object
    rec*: Rec        ## `noRec` for a tap
    buf*: Span       ## the bytes issued, the window composed, or the tap's payload
    case kind*: CmdKind
    of cRead: srcOff*: Pos[rSrc]
    of cMergeRead, cWrite, cFilled, cConfirmed: dstOff*: Pos[rDst]
    of cCompose:
      how*: Composition  ## the window's composition, by value
      stage*: Span       ## the source read's bytes; empty for a direct transfer
    of cCancel: discard

  KeyPhase = enum
    ## The order the serial engine checks one window's operations in.
    kpMerge0, kpMerge1, kpSource, kpShort, kpWrite

  OpKind = enum okSource, okMerge, okWrite

  RecState = object
    busy: bool        # issued, its completion not yet fed
    held: bool        # a source record whose window is not composed yet
    cancelled: bool   # the cancel command was handed out
    op: OpKind
    slot: int
    merge: int        # which target read, for okMerge

  SlotState = object
    win: int          # the plan's window number
    before: int64     # the payload of every window before this one
    t: Transfer
    srcRec: int
    srcOk: bool
    mergesIssued, mergesOk: int
    joined, composed, writeOk: bool

  Pipeline* = object
    p: CopyPlan
    shape: Shape
    winLen, stageLen: int
    recs: seq[RecState]
    slots: seq[SlotState]
    cur: Option[Transfer]   # the next window to start; none past the plan's end
    allocated: int64        # the payload of every window started
    nextWin: int            # windows started
    joinedTo: int           # windows 0 ..< joinedTo have a whole join
    filled: int             # filled taps handed out
    written: int            # writes issued
    confirmed: int          # confirmed taps handed out; the slots below are free
    flying: int
    srcHeld, dstBusy: int
    toCompose, mergesWanted: int
    sweep: bool             # a latch or halt change may have left a record to cancel
    halted: StopKind
    hasKey: bool
    keyWin: int
    keyPhase: KeyPhase
    keyErr: WinddError
    later: seq[WinddError]

const noRec* = Rec(-1)
  ## The `rec` of a tap command, which names no record.

func `==`*(a, b: Rec): bool {.borrow.}
func `$`*(r: Rec): string = $int32(r)

func records*(s: Shape): tuple[src, dst: int] =
  ## The transfer records each side needs at this shape.
  (src: int(s.readDepth), dst: int(s.writeDepth))

func windowLen(p: CopyPlan): int = max(windowBytes(p), int(p.unit))

func stageLenOf(p: CopyPlan): int =
  if p.needsStage: windowBytes(p) + int(p.unit) else: 0

func arenaBytes*(p: CopyPlan; s: Shape): int64 =
  ## The one allocation the shell makes: `slots` windows, then for a staged
  ## plan one stage (a window and a unit) per source record.
  int64(s.slots) * int64(windowLen(p)) + int64(s.readDepth) * int64(stageLenOf(p))

func initPipeline*(p: CopyPlan; s: Shape): Pipeline =
  let r = records(s)
  Pipeline(p: p, shape: s, winLen: windowLen(p), stageLen: stageLenOf(p),
           recs: newSeq[RecState](r.src + r.dst),
           slots: newSeq[SlotState](int(s.slots)),
           cur: first(p))

func side*(x: Pipeline; r: Rec): Role =
  ## Which endpoint the record belongs to.
  doAssert int(r) >= 0 and int(r) < x.recs.len
  if int(r) < int(x.shape.readDepth): rSrc else: rDst

func inFlight*(x: Pipeline): int =
  ## Transfers issued whose completion has not been fed.
  x.flying

func halt*(x: var Pipeline; why: range[skInterrupt .. skClose]) =
  ## A stop arrived. Idempotent; a close escalates an interrupt, never the reverse.
  if ord(why) > ord(x.halted):
    x.halted = why
    x.sweep = true

func mergeCount(t: Transfer): int =
  ## A direct window has no target reads: only the staged branch holds them.
  case t.how.staging
  of sDirect: 0
  of sStaged: t.how.targetReads.len

func targetRead(t: Transfer; k: int): TargetRead =
  ## The `k`th target read of a staged window; asking a direct one is a Defect.
  case t.how.staging
  of sDirect: raiseAssert "a direct window has no target reads"
  of sStaged: t.how.targetReads[k]

func mayRun(x: Pipeline; win: int; phase: KeyPhase): bool =
  ## Whether an operation with this key is still wanted: no stop, and no
  ## failure at or below it.
  x.halted == skNone and
    (not x.hasKey or win < x.keyWin or (win == x.keyWin and phase < x.keyPhase))

func phaseOf(r: RecState): KeyPhase =
  case r.op
  of okSource: kpSource
  of okMerge: KeyPhase(r.merge)
  of okWrite: kpWrite

func wantsCancel(x: Pipeline; r: RecState): bool =
  ## A pending read is cancelled once it can no longer matter; a pending write
  ## only on a close.
  case r.op
  of okSource, okMerge: not x.mayRun(x.slots[r.slot].win, phaseOf(r))
  of okWrite: x.halted == skClose

func fail(x: var Pipeline; win: int; phase: KeyPhase; e: WinddError) =
  ## The one home of the first-error-in-plan-order rule.
  if x.halted != skNone:
    x.later.add e
  elif not x.hasKey or win < x.keyWin or (win == x.keyWin and phase < x.keyPhase):
    if x.hasKey: x.later.add x.keyErr
    x.hasKey = true
    x.keyWin = win
    x.keyPhase = phase
    x.keyErr = e
    x.sweep = true
  else:
    x.later.add e

func joinIfWhole(x: var Pipeline; si: int) =
  if not x.slots[si].srcOk or x.slots[si].mergesOk != mergeCount(x.slots[si].t): return
  x.slots[si].joined = true
  inc x.toCompose
  while x.joinedTo < x.nextWin and x.slots[x.joinedTo mod x.slots.len].joined:
    inc x.joinedTo

func done*(x: var Pipeline; r: Rec; res: IoResult) =
  ## A transfer on `r` completed with `res`: at issue or reaped, the shell
  ## feeds both here. The short-read, target-shorter and short-write checks
  ## live here.
  let i = int(r)
  doAssert i >= 0 and i < x.recs.len and x.recs[i].busy, "done on a record with nothing pending"
  let rec = x.recs[i]
  x.recs[i].busy = false
  x.recs[i].cancelled = false
  dec x.flying
  if rec.op != okSource: dec x.dstBusy
  let si = rec.slot
  let win = x.slots[si].win
  if res.isErr:
    let e = res.error
    # The pipeline asked for this cancel, so the abort is its own doing. After a
    # halt, so is an abort of a call the halt cancels, whose cancel the sweep may
    # not have handed out yet (D-error-ending: a cancel-requested ABORTED is a stop).
    if aborted(e.cause) and (rec.cancelled or
        (x.halted != skNone and (rec.op != okWrite or x.halted == skClose))): return
    x.fail(win, phaseOf(rec), e)
    return
  # A transfer that completed despite its cancel: a read's bytes are no longer
  # wanted, and a write that landed whole is on the target like any other.
  if rec.cancelled and rec.op != okWrite: return
  let got = res.get
  case rec.op
  of okSource:
    if got < x.slots[si].t.how.srcSkipOf + x.slots[si].t.how.payload:
      x.fail(win, kpShort, WinddError(op: opRead, role: rSrc, at: int64(x.slots[si].t.srcOff),
                                      cause: ownCause(sourceShorterMsg)))
    else:
      x.slots[si].srcOk = true
      x.joinIfWhole(si)
  of okMerge:
    let tr = targetRead(x.slots[si].t, rec.merge)
    if got < tr.need:
      x.fail(win, phaseOf(rec), WinddError(op: opRead, role: rDst,
                                           at: int64(x.slots[si].t.dstOff + int64(tr.at)),
                                           cause: ownCause(targetShorterMsg)))
    else:
      inc x.slots[si].mergesOk
      x.joinIfWhole(si)
  of okWrite:
    if got == x.slots[si].t.len:
      x.slots[si].writeOk = true
    elif not rec.cancelled:
      x.fail(win, kpWrite, WinddError(op: opWrite, role: rDst, at: int64(x.slots[si].t.dstOff),
                                      cause: ownCause(shortWriteMsg)))

func windowSpan(x: Pipeline; si, at, len: int): Span =
  doAssert at >= 0 and len >= 0 and at <= x.winLen - len
  Span(at: si * x.winLen + at, len: len)

func stageSpan(x: Pipeline; srcRec, len: int): Span =
  doAssert len <= x.stageLen
  Span(at: x.slots.len * x.winLen + srcRec * x.stageLen, len: len)

func payloadSpan(x: Pipeline; si: int): Span =
  x.windowSpan(si, x.slots[si].t.how.dstSkipOf, x.slots[si].t.how.payload)

func freeDst(x: Pipeline): int =
  ## A target record with nothing pending, or -1.
  if x.dstBusy >= int(x.shape.writeDepth): return -1
  for i in int(x.shape.readDepth) ..< x.recs.len:
    if not x.recs[i].busy: return i
  -1

func freeSrc(x: Pipeline): int =
  ## A source record with nothing pending and no window waiting on its stage, or -1.
  if x.srcHeld >= int(x.shape.readDepth): return -1
  for i in 0 ..< int(x.shape.readDepth):
    if not x.recs[i].busy and not x.recs[i].held: return i
  -1

func issue(x: var Pipeline; i: int; op: OpKind; si: int; merge = 0) =
  x.recs[i] = RecState(busy: true, held: op == okSource, op: op, slot: si, merge: merge)
  inc x.flying
  if op == okSource: inc x.srcHeld
  else: inc x.dstBusy

func next*(x: var Pipeline; c: var Cmd): bool =
  ## The next command, or false when there is none until a completion is fed
  ## (or, with nothing in flight, ever: the copy is at its end).
  let n = x.slots.len

  # 1. Cancels: after a failure or a stop, the pending transfers it made moot.
  if x.sweep:
    for i in 0 ..< x.recs.len:
      if x.recs[i].busy and not x.recs[i].cancelled and x.wantsCancel(x.recs[i]):
        x.recs[i].cancelled = true
        c = Cmd(kind: cCancel, rec: Rec(int32(i)))
        return true
    x.sweep = false

  # 2. The confirmed tap, in plan order; it frees the slot.
  if x.confirmed < x.nextWin:
    let si = x.confirmed mod n
    if x.slots[si].writeOk:
      c = Cmd(kind: cConfirmed, rec: noRec, buf: x.payloadSpan(si), dstOff: x.slots[si].t.dstOff)
      inc x.confirmed
      return true

  # 3. Compose a window whose join is whole; its source record is free after.
  if x.toCompose > 0:
    for w in x.filled ..< x.nextWin:
      let si = w mod n
      if x.slots[si].joined and not x.slots[si].composed and x.mayRun(w, kpWrite):
        x.slots[si].composed = true
        dec x.toCompose
        let sr = x.slots[si].srcRec
        x.recs[sr].held = false
        dec x.srcHeld
        let stage = case x.slots[si].t.how.staging
                    of sStaged: x.stageSpan(sr, x.slots[si].t.srcLen)
                    of sDirect: Span(at: 0, len: 0)
        c = Cmd(kind: cCompose, rec: Rec(int32(sr)), buf: x.windowSpan(si, 0, x.slots[si].t.len),
                how: x.slots[si].t.how, stage: stage)
        return true

  # 4. The filled tap, in plan order.
  if x.filled < x.nextWin:
    let si = x.filled mod n
    if x.slots[si].composed and x.mayRun(x.filled, kpWrite):
      c = Cmd(kind: cFilled, rec: noRec, buf: x.payloadSpan(si), dstOff: x.slots[si].t.dstOff)
      inc x.filled
      return true

  # 5. The next write, in plan order: its window and every earlier one is filled.
  if x.written < x.filled and x.mayRun(x.written, kpWrite):
    let i = x.freeDst
    if i >= 0:
      let si = x.written mod n
      x.issue(i, okWrite, si)
      inc x.written
      c = Cmd(kind: cWrite, rec: Rec(int32(i)), buf: x.windowSpan(si, 0, x.slots[si].t.len),
              dstOff: x.slots[si].t.dstOff)
      return true

  # 6. A merge read of a started window.
  if x.mergesWanted > 0:
    for w in x.confirmed ..< x.nextWin:
      let si = w mod n
      let k = x.slots[si].mergesIssued
      if k < mergeCount(x.slots[si].t):
        doAssert k <= ord(kpMerge1)
        if x.mayRun(w, KeyPhase(k)):
          let i = x.freeDst
          if i < 0: break
          let r = targetRead(x.slots[si].t, k)
          x.issue(i, okMerge, si, k)
          inc x.slots[si].mergesIssued
          dec x.mergesWanted
          c = Cmd(kind: cMergeRead, rec: Rec(int32(i)), buf: x.windowSpan(si, r.at, r.len),
                  dstOff: x.slots[si].t.dstOff + int64(r.at))
          return true

  # 7. Start the next window: its source read. Nothing starts past a failure.
  if x.halted == skNone and not x.hasKey and x.cur.isSome and x.nextWin - x.confirmed < n:
    let i = x.freeSrc
    if i >= 0:
      let t = x.cur.get
      let si = x.nextWin mod n
      doAssert t.len <= x.winLen
      x.slots[si] = SlotState(win: x.nextWin, before: x.allocated, t: t, srcRec: i)
      x.allocated += int64(t.how.payload)
      x.mergesWanted += mergeCount(t)
      inc x.nextWin
      x.cur = after(x.p, t)
      x.issue(i, okSource, si)
      let buf = if t.how.staging == sStaged: x.stageSpan(i, t.srcLen)
                else: x.windowSpan(si, 0, t.srcLen)
      c = Cmd(kind: cRead, rec: Rec(int32(i)), buf: buf, srcOff: t.srcOff)
      return true
  false

func payloadBelow(x: Pipeline; w: int): int64 =
  ## The payload of the windows 0 ..< w, for confirmed <= w <= nextWin.
  doAssert w >= x.confirmed and w <= x.nextWin
  if w == x.nextWin: x.allocated else: x.slots[w mod x.slots.len].before

func outcome*(x: Pipeline): Outcome =
  ## What the copy did. Only at the end: `next` returned false with nothing in flight.
  doAssert x.flying == 0, "outcome with transfers in flight"
  let whole = x.cur.isNone and x.confirmed == x.nextWin
  var joined = x.joinedTo
  var ending = Ending(kind: ekEnded)
  if x.hasKey:
    # A write failure at j counts j's read; a read failure at f does not count f.
    joined = min(joined, x.keyWin + (if x.keyPhase == kpWrite: 1 else: 0))
    ending = failedEnd(x.keyErr)
  elif whole:
    discard   # a stop that cut nothing short ended nothing early
  else:
    doAssert x.halted != skNone, "the pipeline stalled before the plan's end"
    ending = stoppedEnd()
  Outcome(bytesIn: x.payloadBelow(max(joined, x.confirmed)),
          bytesOut: x.payloadBelow(x.confirmed),
          ending: ending, beyond: x.written - x.confirmed, later: x.later)
