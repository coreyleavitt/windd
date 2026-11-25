## The serial reference model: what RFC-0001's step loop (deleted in RFC-0003 s13; it was engine.nim's `step`)
## produces for a plan and a fault script, computed as a pure function over
## byte sequences. It calls no engine and no endpoint. Later slices compare a
## pipeline run, in any completion order, against `serialModel`: the error key,
## bytesIn and bytesOut, the target on the confirmed prefix and outside every
## issued window (`issued`), and the whole target where the shape is serial.
##
## The model is the engine's order, one transfer at a time: the stop flag is
## read at the top of each transfer; a staged transfer's source read goes out
## first (a read refused at issue fires no read hook), then each target merge
## read is finished, failing on an error or on fewer bytes than it needs; then
## the source read fails on an error or on fewer bytes than the payload; the
## window is composed (kept target bytes, payload, zeros) and written whole.
## bytesIn counts a window once its whole join succeeded, so a write failure at
## j counts j's read; bytesOut counts a confirmed write. The pre-copy truncate
## and the final set-end are modelled for a resizable target; a stop before the
## first transfer touches nothing.
##
## The script covers the faults an in-memory endpoint can inject: an error on
## any I/O touching an offset, a source or target that holds fewer bytes than
## the plan expects (a short read: that is the bytes given, not a script
## entry), and a stop raised before the copy, as write number n completes, or
## inside source or target read number n (the transfer in flight completes and
## the next sees the flag). Not modelled: a short write (no endpoint here
## produces one), a failed set-end, and strict-read refusals (the planner keeps
## every read inside a strict endpoint).

import std/options
import windd/[errors, plan]
import composeview

type
  ScriptStop* = enum
    ssNone        ## no stop
    ssBefore      ## the flag is already up when the copy starts
    ssAfterWrite  ## raised as write number `stopAt` completes
    ssInSrcRead   ## raised inside source read number `stopAt`
    ssInDstRead   ## raised inside target read number `stopAt`

  SerialScript* = object
    srcFail*, dstFail*: Option[int64]  ## any I/O touching this offset fails
    stop*: ScriptStop
    stopAt*: int                       ## 1-based read or write number

  ModelWhy* = enum
    mwFault      ## the injected error
    mwSrcShort   ## the source returned fewer bytes than the plan needs
    mwDstShort   ## a target merge read returned fewer bytes than it needs

  IssuedWindow* = tuple[off: int64, len: int]

  ModelOutcome* = object
    kind*: EndingKind
    op*: IoOp        ## for ekFailed: the failing operation, role and offset
    role*: Role
    at*: int64
    why*: ModelWhy
    bytesIn*, bytesOut*: int64   ## bytesOut is the confirmed payload prefix
    target*: seq[byte]           ## the target once the copy has ended
    issued*: seq[IssuedWindow]   ## every write issued, the failing one included

func confirmedEnd*(p: CopyPlan; m: ModelOutcome): int64 =
  ## The target offset the confirmed prefix ends at: dstOff + bytesOut.
  int64(p.dstOff) + m.bytesOut

func hits(f: Option[int64]; off: int64; len: int): bool =
  f.isSome and f.get >= off and f.get < off + int64(len)

func fail(r: var ModelOutcome; op: IoOp; role: Role; at: int64; why: ModelWhy) =
  r.kind = ekFailed
  r.op = op
  r.role = role
  r.at = at
  r.why = why

func serialModel*(p: CopyPlan; src: openArray[byte]; dst: seq[byte];
                  resizable: bool; s: SerialScript): ModelOutcome =
  ## `src` is the bytes the source holds, `dst` the target's initial bytes,
  ## `resizable` whether the target can be cut and extended (cResize).
  result.target = dst
  if s.stop == ssBefore:
    result.kind = ekStopped
    return
  if resizable and p.eof == eofTruncate:
    result.target.setLen(int(p.dstOff))
  result.kind = ekEnded
  var stopUp = false
  var srcReads, dstReads, writes = 0

  var cur = first(p)
  while cur.isSome:
    let t = cur.get
    cur = after(p, t)
    if stopUp:
      result.kind = ekStopped
      break
    let srcErr = hits(s.srcFail, int64(t.srcOff), t.srcLen)
    if not srcErr:
      inc srcReads
      if s.stop == ssInSrcRead and srcReads == s.stopAt: stopUp = true
    var failed = false
    if t.how.staging == sStaged:
      for r in t.targetReads:
        let off = int64(t.dstOff) + int64(r.at)
        if hits(s.dstFail, off, r.len):
          result.fail(opRead, rDst, off, mwFault)
          failed = true
          break
        inc dstReads
        if s.stop == ssInDstRead and dstReads == s.stopAt: stopUp = true
        let got = clamp(int64(result.target.len) - off, 0'i64, int64(r.len))
        if got < int64(r.need):
          result.fail(opRead, rDst, off, mwDstShort)
          failed = true
          break
    if failed: break
    if srcErr:
      result.fail(opRead, rSrc, int64(t.srcOff), mwFault)
      break
    let held = clamp(int64(src.len) - int64(t.srcOff), 0'i64, int64(t.srcLen))
    if held < int64(t.how.srcSkipOf + t.how.payload):
      result.fail(opRead, rSrc, int64(t.srcOff), mwSrcShort)
      break
    result.bytesIn += t.how.payload

    # The window: kept target bytes, the payload, zeros elsewhere.
    var window = newSeq[byte](t.len)
    for i in 0 ..< t.how.headMergeOf:
      window[i] = result.target[int(t.dstOff) + i]
    let tailAt = t.how.dstSkipOf + t.how.payload
    for i in 0 ..< t.how.tailMergeOf:
      window[tailAt + i] = result.target[int(t.dstOff) + tailAt + i]
    let from0 = int(rebase(p.srcOff, p.dstOff, t.dstOff + t.how.dstSkipOf))
    for i in 0 ..< t.how.payload:
      window[t.how.dstSkipOf + i] = src[from0 + i]

    result.issued.add (off: int64(t.dstOff), len: t.len)
    if hits(s.dstFail, int64(t.dstOff), t.len):
      result.fail(opWrite, rDst, int64(t.dstOff), mwFault)
      break
    let endAt = int(t.dstOff) + t.len
    if endAt > result.target.len: result.target.setLen(endAt)
    for i in 0 ..< t.len: result.target[int(t.dstOff) + i] = window[i]
    inc writes
    result.bytesOut += t.how.payload
    if s.stop == ssAfterWrite and writes == s.stopAt: stopUp = true

  if resizable:
    result.target.setLen(int(finalEof(p, result.bytesOut)))
