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

import std/options
import alignedbuf, endpoint, outcome, plan, stop, wide, win32, win32io
export outcome

type
  Observer* = proc (dstOff: int64; payload: openArray[byte]) {.closure, raises: [], gcsafe.}
    ## blockDone: called once per transfer, in plan order, after the write is
    ## confirmed and before the slot is reused. `dstOff` is the window's offset
    ## in the target; `payload` is a view of the bytes the transfer copied, as
    ## written (`window[dstSkip ..< dstSkip + payload]`), valid only during the
    ## call. The single hook the engine offers; progress is its first consumer.

const
  targetShorterMsg = "target shorter than planned (changed during the copy?)"

proc allocFailure(size: int; code: uint32): WinddError =
  ## The window or stage could not be allocated: before any I/O, so an
  ## open-class failure (exit 2), with the way out in the hint.
  let text = messageFor(code)
  WinddError(op: opAlloc, code: code,
             msg: $size & " bytes requested" & (if text.len > 0: ": " & text else: ""),
             hint: "use a smaller bs= or --transfer-size=")

proc drain(e: Endpoint; io: Io) {.raises: [], gcsafe.} =
  ## The exit rule for one record: leave nothing pending. Reads are cancelled,
  ## writes run to completion; either way finish is what releases the kernel's
  ## hold on the record and its buffer. Total: cancel and finish are `raises: []`
  ## and a refused cancel only means finish waits for the transfer.
  if io.state != ioPending: return
  if io.kind == ioRead: e.cancel(io)
  discard e.finish(io)

type Awaited = tuple[res: IoResult, interrupted: bool]

proc awaitRead(e: Endpoint; io: Io; st: Started; stop: StopSignal): Awaited =
  ## Wait for a started read, or for the stop event, whichever comes first.
  ## A stop cancels the read and finishes it, so the record is settled either
  ## way; `interrupted` says the stop won and the read settled as the cancel
  ## intends (cancelled, or completed despite it). A read the cancel found
  ## already failed on its own (a code other than ERROR_OPERATION_ABORTED) is
  ## not interrupted: its error is the outcome, a genuine I/O error is never
  ## hidden by a stop.
  ## A read that already polls complete is finished without waiting. A failed
  ## wait (waitFailed) falls through to `finish`, which waits on the record
  ## itself.
  if st == stPending and stop.hasWake and not e.poll(io):
    let wakes = [io.wake, stop.waitable]
    if waitAny(wakes, INFINITE) == 1:
      e.cancel(io)
      let res = e.finish(io)
      let ownFailure = res.isErr and not stop.cancelledByStop(res.error.code)
      return (res, not ownFailure)
  (e.finish(io), false)

proc copy*(p: CopyPlan; src, dst: Endpoint; obs: Observer; stop: StopSignal;
           alloc: BufAlloc = newAlignedBuf): Outcome =
  ## `alloc` makes the window and the stage buffer; a test passes one that
  ## fails where a real machine would have to be out of commit. `stop` is the
  ## interrupt: its flag is polled before every transfer and the read wait
  ## also wakes on its event.
  # The plan is trusted: plan() has already refused every capability the
  # copy needs, so none is checked here.
  let unit = p.unit
  let wmax = windowBytes(p)
  let winSize = max(wmax, unit)
  let winBuf = alloc(winSize)
  if winBuf.isErr:
    result.error = some(allocFailure(winSize, winBuf.error))
    return
  # The stage exists only for a plan with a staged transfer: an aligned copy
  # with nothing kept reads straight into the window.
  var stage: AlignedBuf
  if p.needsStage:
    let stageSize = wmax + unit
    let stageBuf = alloc(stageSize)
    if stageBuf.isErr:
      result.error = some(allocFailure(stageSize, stageBuf.error))
      return
    stage = stageBuf.get
  let win = winBuf.get
  let stageData = if stage == nil: nil else: stage.data
  let srcSlot = src.newIo()
  if srcSlot.isErr:
    result.error = some(srcSlot.error)
    return
  let dstSlot = dst.newIo()
  if dstSlot.isErr:
    result.error = some(dstSlot.error)
    return
  let srcIo = srcSlot.get
  let dstIo = dstSlot.get
  let resizable = cResize in dst.caps

  # A stop seen before the first byte moves leaves the target as it is: this
  # is checked before the truncate (the caller also checks when the pre-copy
  # region closes; this is the engine's own guarantee).
  if stop.stopped:
    result.stopped = true
    return

  if resizable and p.truncateTo.isSome:
    let r = dst.setEof(p.truncateTo.get)
    if r.isErr:
      result.error = some(r.error)
      return

  # The one exit (see the header): everything between here and the finally.
  try:
    for t in transfers(p):
      if stop.stopped:
        result.stopped = true
        break

      let w = win.data
      let staged = t.staged
      let into = if staged: stageData else: w

      # 1. A staged source read goes out first: it lands in the stage, which
      # the target reads below never touch, so the two overlap.
      var srcStarted = stDone
      if staged:
        srcStarted = src.start(srcIo, ioRead, t.srcOff, t.srcLen, into)

      # 2. The target sectors that keep existing bytes.
      var leave = false
      for r in t.targetReads:
        let st = dst.start(dstIo, ioRead, t.dstOff + r.at, r.len, w.at(r.at))
        let got = awaitRead(dst, dstIo, st, stop)
        if got.interrupted:
          result.stopped = true      # the stop won the wait and the engine cancelled the read
          leave = true
        elif got.res.isErr:
          result.error = some(got.res.error)
          leave = true
        elif got.res.get < r.need:
          result.error = some(WinddError(op: opRead, role: rDst, offset: t.dstOff + r.at,
                                         msg: targetShorterMsg))
          leave = true
        if leave: break
      if leave: break

      # 3. The source window.
      if not staged:
        srcStarted = src.start(srcIo, ioRead, t.srcOff, t.srcLen, into)
      let read = awaitRead(src, srcIo, srcStarted, stop)
      if read.interrupted:
        result.stopped = true        # the engine cancelled this read: whatever it settled as
        break
      if read.res.isErr:
        result.error = some(read.res.error)
        break
      if read.res.get < t.srcSkip + t.payload:
        result.error = some(WinddError(op: opRead, role: rSrc, offset: t.srcOff,
                                       msg: sourceShorterMsg))
        break
      result.bytesIn += t.payload

      # 4. Compose the window.
      compose(t, w, stageData)

      # 5. Write it whole. A write is never cancelled: finish waits for it.
      discard dst.start(dstIo, ioWrite, t.dstOff, t.len, w)
      let put = dst.finish(dstIo)
      if put.isErr:
        result.error = some(put.error)
        break
      if put.get != t.len:
        result.error = some(WinddError(op: opWrite, role: rDst, offset: t.dstOff,
                                       msg: "short write"))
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
    let r = dst.setEof(finalEof(p, result.bytesOut))
    if r.isErr and result.error.isNone:
      result.error = some(r.error)
