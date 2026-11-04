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
## because a write is never cancelled. The loop body is `step`, which returns
## the ending that stops the loop and never leaves the try block itself; the
## loop has the one `break`, and nothing is freed before the finally has run.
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
  Observer* = proc (dstOff: Pos[rDst]; payload: openArray[byte]) {.closure, raises: [], gcsafe.}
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
  WinddError(op: opAlloc, cause: why.withText(words),
             hint: allocRemedy)

proc drain(e: Endpoint; io: Io) {.raises: [], gcsafe.} =
  ## The exit rule for one record: leave nothing pending. Reads are cancelled,
  ## writes run to completion; either way finish is what releases the kernel's
  ## hold on the record and its buffer. Total: cancel and finish are `raises: []`
  ## and a refused cancel only means finish waits for the transfer.
  if io.state != ioPending: return
  if io.kind == ioRead: e.cancel(io)
  discard e.finish(io)

func at(b: ptr UncheckedArray[byte]; i: int): ptr UncheckedArray[byte] =
  ## The buffer `i` bytes in, for a kernel-facing read that lands there.
  cast[ptr UncheckedArray[byte]](cast[int](b) + i)

proc step(t: Transfer; srcEnd: Ended[rSrc]; dstEnd: Ended[rDst]; srcIo, dstIo: Io;
          w, stageData: ptr UncheckedArray[byte]; obs: Observer; stop: StopSignal;
          moved: var Outcome): Ending {.raises: [], gcsafe.} =
  ## One transfer of the plan: the stop check, the target reads, the source
  ## window, compose, the write, the observer. It returns why the loop must stop
  ## (a stop or a failure), or ekEnded to go on. It owns no cleanup: the slots
  ## are drained by `copy`'s finally whichever way it returns.
  let src = srcEnd.endpoint
  let dst = dstEnd.endpoint
  if stop.stopped: return stoppedEnd()

  let staged = t.staging == sStaged
  let into = if staged: stageData else: w

  # 1. A staged source read goes out first: it lands in the stage, which
  # the target reads below never touch, so the two overlap.
  if staged:
    discard srcEnd.issueRead(srcIo, t.srcOff, t.srcLen, into)

  # 2. The target sectors that keep existing bytes (a direct transfer keeps none).
  if staged:
    for r in t.targetReads:
      discard dstEnd.issueMergeRead(dstIo, t.dstOff + r.at, r.len, w.at(r.at))
      if awaitOrStop((dst, dstIo), stop).isErr:
        return stoppedEnd()      # the stop won the wait and the engine cancelled the read
      let got = dst.finish(dstIo)
      if got.isErr: return failedEnd(got.error)
      if got.get < r.need:
        return failedEnd(WinddError(op: opRead, role: rDst, at: int64(t.dstOff + r.at),
                                    cause: ownCause(targetShorterMsg)))

  # 3. The source window.
  if not staged:
    discard srcEnd.issueRead(srcIo, t.srcOff, t.srcLen, into)
  if awaitOrStop((src, srcIo), stop).isErr:
    return stoppedEnd()        # the engine cancelled this read: whatever it settled as
  let read = src.finish(srcIo)
  if read.isErr: return failedEnd(read.error)
  if read.get < t.srcSkip + t.payload:
    return failedEnd(WinddError(op: opRead, role: rSrc, at: int64(t.srcOff),
                                cause: ownCause(sourceShorterMsg)))
  moved.bytesIn += t.payload

  # 4. Compose the window.
  # A direct transfer has no stage (stageData may be nil): it passes an empty view.
  if staged:
    compose(t, w.toOpenArray(0, t.len - 1), stageData.toOpenArray(0, t.srcLen - 1))
  else:
    compose(t, w.toOpenArray(0, t.len - 1), w.toOpenArray(0, -1))

  # 5. Write it whole. A write is never cancelled: finish waits for it.
  discard dstEnd.issueWrite(dstIo, t.dstOff, t.len, w)
  let put = dst.finish(dstIo)
  if put.isErr: return failedEnd(put.error)
  if put.get != t.len:
    return failedEnd(WinddError(op: opWrite, role: rDst, at: int64(t.dstOff),
                                cause: ownCause("short write")))
  moved.bytesOut += t.payload
  if obs != nil:
    obs(t.dstOff, toOpenArray(w, t.dstSkip, t.dstSkip + t.payload - 1))

proc copy*(p: CopyPlan; srcEnd: Ended[rSrc]; dstEnd: Ended[rDst]; obs: Observer; stop: StopSignal;
           alloc: BufAlloc = newAlignedBuf): Outcome =
  ## `alloc` makes the window and the stage buffer; a test passes one that
  ## fails where a real machine would have to be out of commit. `stop` is the
  ## interrupt: its flag is polled before every transfer and the read wait
  ## also wakes on its event.
  let src = srcEnd.endpoint
  let dst = dstEnd.endpoint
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
    let r = dstEnd.issueTruncate(p.dstOff)
    if r.isErr:
      # No byte has moved and a failed set-end leaves the length as it was.
      result.ending = failedEnd(r.error)
      return

  # The one exit (see the header): everything between here and the finally.
  try:
    for t in transfers(p):
      let ended = step(t, srcEnd, dstEnd, srcIo, dstIo, win.data, stageData, obs, stop, result)
      if ended.kind != ekEnded:
        result.ending = ended
        break
  finally:
    # Each slot is drained on its own: drain is total, and the loop has no
    # exit but its end, so one slot can never skip the other.
    for (e, io) in [(src, srcIo), (dst, dstIo)]:
      drain(e, io)

  if resizable:
    let r = dstEnd.issueEof(finalEof(p, result.bytesOut))
    if r.isErr and result.ending.kind != ekFailed:
      result.ending = failedEnd(r.error)
