## The executor: runs a plan, owns no policy.
##
## Slots. The engine owns a fixed set of slots, made once before any I/O: a
## window buffer, a stage buffer when the plan stages (`needsStage`), and one
## transfer record per endpoint. Every transfer re-arms them (`start`); nothing
## is allocated per transfer. RFC-0001 runs depth 1: one slot plus the stage. A record that cannot be made (its
## event) is an allocation failure, reported before any I/O.
##
## The safety rule. Once a transfer is issued the kernel holds pointers into
## its record and its buffer until the completion is consumed, and neither the
## type system nor a sink can see that pointer. So the engine has ONE exit: the
## transfer loop runs inside a try/finally, and whatever the reason for leaving
## it (the plan ran out, an error, a stop, a Defect unwinding) every pending
## record is drained before the buffers and records are released. A pending
## read is cancelled and then finished; a pending write is only finished,
## because a write is never cancelled. No `break` or `return` may leave the
## loop's try block by another path, and nothing is freed before the finally
## has run.
##
## Stopping. After a stop (the flag, or the stop event waking a wait) the
## engine starts nothing more: an issued write completes, an in-flight read is
## cancelled and finished; settling as cancelled (or completing despite the
## cancel) is a stop, not an error: the engine cancelled it, so the engine
## knows. A read that settles with any other error is that error, never hidden
## by the stop; a read that fails on its own with ERROR_OPERATION_ABORTED, with
## no stop, is an ordinary error.

include "warnings.inc"

import alignedbuf, endpoint, errors, outcome, plan, stop, stopwait
export outcome

{.push raises: [].}

type
  Observer* = proc (dstOff: Pos[spDst]; payload: openArray[byte]) {.closure, raises: [], gcsafe.}
    ## blockDone: called once per transfer, in plan order, after the write is
    ## confirmed and before the slot is reused. `dstOff` is the window's offset
    ## in the target; `payload` is a view of the bytes the transfer copied, as
    ## written (`window[dstSkip ..< dstSkip + payload]`), valid only during the
    ## call. The single hook the engine offers; progress is its first consumer.

const
  targetShorterMsg = "target shorter than planned (changed during the copy?)"

proc allocFailure(size: int; why: Cause): WinddError =
  ## The window or stage could not be allocated: before any I/O, so an
  ## open-class failure (exit 2), with the way out in the hint. The code stays
  ## beside windd's words; the system's text is already in `why`.
  let words = $size & " bytes requested" &
              (if why.text.len > 0: ": " & why.text else: "")
  let cause =
    case why.origin
    of oWin32: win32Cause(why.code, words)
    of oOwn: ownCause(words)
    of oNt: Cause(origin: oNt, status: why.status, text: words)
  WinddError(op: opAlloc, cause: cause,
             hint: allocRemedy)

proc drain(e: Endpoint; io: Io) {.raises: [], gcsafe.} =
  ## The exit rule for one record: leave nothing pending. Reads are cancelled,
  ## writes run to completion; either way finish is what releases the kernel's
  ## hold on the record and its buffer. Total: cancel and finish are `raises: []`
  ## and a refused cancel only means finish waits for the transfer.
  if io.state != ioPending: return
  if io.kind == ioRead: e.cancel(io)
  discard e.finish(io)

proc copy*(p: CopyPlan; src, dst: Endpoint; obs: Observer; stop: StopSignal;
           alloc: BufAlloc = newAlignedBuf): Outcome =
  ## `alloc` makes the window and the stage buffer; a test passes one that
  ## fails where a real machine would have to be out of commit. `stop` is the
  ## interrupt: its flag is polled before every transfer and the read wait
  ## also wakes on its event.
  # The plan is trusted: plan() has already refused every capability the
  # copy needs, so none is checked here.
  let unit = int(p.unit)
  let wmax = windowBytes(p)
  let winSize = max(wmax, unit)
  let winBuf = alloc(winSize)
  if winBuf.isErr:
    result.ending = failedEnd(allocFailure(winSize, winBuf.error))
    return
  # The stage exists only for a plan with a staged transfer: an aligned copy
  # with nothing kept reads straight into the window.
  var stage: AlignedBuf
  if p.needsStage:
    let stageSize = wmax + unit
    let stageBuf = alloc(stageSize)
    if stageBuf.isErr:
      result.ending = failedEnd(allocFailure(stageSize, stageBuf.error))
      return
    stage = stageBuf.get
  let win = winBuf.get
  let stageData = if stage == nil: nil else: stage.data
  let srcSlot = src.newIo()
  if srcSlot.isErr:
    result.ending = failedEnd(srcSlot.error)
    return
  let dstSlot = dst.newIo()
  if dstSlot.isErr:
    result.ending = failedEnd(dstSlot.error)
    return
  let srcIo = srcSlot.get
  let dstIo = dstSlot.get
  let resizable = cResize in dst.caps

  # A stop seen before the first byte moves leaves the target as it is: this
  # is checked before the truncate (the caller also checks when the pre-copy
  # region closes; this is the engine's own guarantee).
  if stop.stopped:
    result.ending = stoppedEnd()
    return

  if resizable and p.eof == eofTruncate:
    let r = dst.issueEof(p.dstOff)
    if r.isErr:
      # No byte has moved and a failed set-end leaves the length as it was.
      var e = r.error
      e.beforeCopy = true
      result.ending = failedEnd(e)
      return

  # The one exit (see the header): everything between here and the finally.
  try:
    for t in transfers(p):
      if stop.stopped:
        result.ending = stoppedEnd()
        break

      let w = win.data
      let staged = t.staging == sStaged
      let into = if staged: stageData else: w

      # 1. A staged source read goes out first: it lands in the stage, which
      # the target reads below never touch, so the two overlap.
      if staged:
        discard src.issueRead(srcIo, t.srcOff, t.srcLen, into)

      # 2. The target sectors that keep existing bytes.
      var leave = false
      case t.staging
      of sDirect: discard            # nothing is kept, so nothing is read
      of sStaged:
        for r in t.targetReads:
          discard dst.issueMergeRead(dstIo, t.dstOff + r.at, r.len, w.at(r.at))
          if awaitOrStop((dst, dstIo), stop).isErr:
            result.ending = stoppedEnd()      # the stop won the wait and the engine cancelled the read
            leave = true
          else:
            let got = dst.finish(dstIo)
            if got.isErr:
              result.ending = failedEnd(got.error)
              leave = true
            elif got.get < r.need:
              result.ending = failedEnd(WinddError(op: opRead, role: rDst, at: int64(t.dstOff + r.at),
                                                   cause: ownCause(targetShorterMsg)))
              leave = true
          if leave: break
      if leave: break

      # 3. The source window.
      if not staged:
        discard src.issueRead(srcIo, t.srcOff, t.srcLen, into)
      if awaitOrStop((src, srcIo), stop).isErr:
        result.ending = stoppedEnd()        # the engine cancelled this read: whatever it settled as
        break
      let read = src.finish(srcIo)
      if read.isErr:
        result.ending = failedEnd(read.error)
        break
      if read.get < t.srcSkip + t.payload:
        result.ending = failedEnd(WinddError(op: opRead, role: rSrc, at: int64(t.srcOff),
                                             cause: ownCause(sourceShorterMsg)))
        break
      result.bytesIn += t.payload

      # 4. Compose the window.
      compose(t, w, stageData)

      # 5. Write it whole. A write is never cancelled: finish waits for it.
      discard dst.issueWrite(dstIo, t.dstOff, t.len, w)
      let put = dst.finish(dstIo)
      if put.isErr:
        result.ending = failedEnd(put.error)
        break
      if put.get != t.len:
        result.ending = failedEnd(WinddError(op: opWrite, role: rDst, at: int64(t.dstOff),
                                             cause: ownCause("short write")))
        break
      result.bytesOut += t.payload
      if obs != nil:
        obs(t.dstOff, toOpenArray(w, t.dstSkip, t.dstSkip + t.payload - 1))
  finally:
    # Each slot is drained on its own: drain is total, and the loop has no
    # exit but its end, so one slot can never skip the other.
    for (e, io) in [(src, srcIo), (dst, dstIo)]:
      drain(e, io)

  if resizable:
    let r = dst.issueEof(finalEof(p, result.bytesOut))
    if r.isErr and result.ending.kind != ekFailed:
      result.ending = failedEnd(r.error)
