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

import alignedbuf, endpoint, errors, outcome, pipeline, plan, stop, stopwait, win32io
export outcome

{.push raises: [].}

type
  Observer* = proc (dstOff: Pos[rDst]; payload: openArray[byte]) {.closure, raises: [], gcsafe.}
    ## blockDone: called once per transfer, in plan order, after the write is
    ## confirmed and before the slot is reused. `dstOff` is the window's offset
    ## in the target; `payload` is a view of the bytes the transfer copied, as
    ## written (`window[dstSkip ..< dstSkip + payload]`), valid only during the
    ## call. The single hook the engine offers; progress is its first consumer.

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
                                cause: ownCause(shortWriteMsg)))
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

# ---- The executor shell (RFC-0003 s11) ---------------------------------------
#
# `copyPipelined` runs pipeline.nim over a Completions: the same plan and the
# same Ended endpoints as `copy`, which still serves every caller until the
# switch. It owns the arena, one transfer record per pipeline record, the stop
# check, one arm per command, the single feed line, the backstop and the
# set-ends; every decision (what is in flight, in what order, which error is
# reported, what a stop cancels) is the pipeline's.

type
  Taps* = object
    ## D-taps. `filled` fires in plan order once a window is read and composed,
    ## before its write; `confirmed` once its write succeeded (where progress and
    ## today's Observer bind). Either may be nil.
    filled*, confirmed*: Observer

proc onConfirmed*(o: Observer): Taps =
  ## An Observer as it is today: called after the write is confirmed.
  Taps(confirmed: o)

proc feed(x: var Pipeline; e: Endpoint; io: Io) {.raises: [], gcsafe.} =
  ## The one feed line: a completion, learned at issue or reaped, reaches the
  ## pipeline here and nowhere else.
  x.done(Rec(io.tag), e.finish(io))

proc view(arena: AlignedBuf; s: Span): ptr UncheckedArray[byte] =
  arena.data.at(s.at)

template tapView(arena: AlignedBuf; s: Span): untyped =
  toOpenArray(arena.data, s.at, s.at + s.len - 1)

proc copyPipelined*(p: CopyPlan; source: Ended[rSrc]; target: Ended[rDst]; shape: Shape;
                    q: Completions; taps: Taps; stop: StopSignal;
                    alloc: BufAlloc = newAlignedBuf): Outcome =
  ## `shape` is the depths and the ring, `q` the queue the records belong to
  ## (the caller closes it). `stop` is polled before every command; with a real
  ## port the signal must carry a region, because the cli arms the queue's waker
  ## on it (s12).
  doAssert not (q of Win32Completions) or stop.hasRegion,
           "a real queue needs a stop signal with a region for its waker"
  let sEnd = source.endpoint
  let dEnd = target.endpoint
  let size = int(arenaBytes(p, shape))
  let made = alloc(size)
  if made.isErr:
    result.ending = failedEnd(allocFailure(size, made.error))
    return
  let arena = made.get
  let counts = records(shape)
  var ios: seq[Io]
  proc retireAll() =
    for io in ios: q.retire(io)
  for i in 0 ..< counts.src + counts.dst:
    let e = if i < counts.src: sEnd else: dEnd
    let r = e.newIo(q)
    if r.isErr:
      retireAll()
      result.ending = failedEnd(r.error)
      return
    ios.add r.get.tagged(int32(i))
  let resizable = cResize in dEnd.caps

  # As the step loop: a stop before the first byte leaves the target as it is.
  if stop.stopped:
    retireAll()
    result.ending = stoppedEnd()
    return

  if resizable and p.eof == eofTruncate:
    let r = target.issueTruncate(p.dstOff)
    if r.isErr:
      retireAll()
      result.ending = failedEnd(r.error)
      return

  var pipe = initPipeline(p, shape)
  var clean = false
  try:
    var c: Cmd
    var batch: array[16, Io]
    template stopCheck() =
      let k = stop.kind
      if k != skNone: pipe.halt(k)
    while true:
      # The stop is read before every command: a turn is one command.
      stopCheck()
      while pipe.next(c):
        case c.kind
        of CmdKind.cRead:
          let io = ios[int(c.rec)]
          if source.issueRead(io, c.srcOff, c.buf.len, arena.view(c.buf)) == stDone:
            pipe.feed(sEnd, io)
        of CmdKind.cMergeRead:
          let io = ios[int(c.rec)]
          if target.issueMergeRead(io, c.dstOff, c.buf.len, arena.view(c.buf)) == stDone:
            pipe.feed(dEnd, io)
        of CmdKind.cCompose:
          let t = pipe.transfer(c.rec)
          let w = arena.view(c.buf)
          if t.staging == sStaged:
            compose(t, w.toOpenArray(0, t.len - 1),
                    arena.view(c.stage).toOpenArray(0, t.srcLen - 1))
          else:
            compose(t, w.toOpenArray(0, t.len - 1), w.toOpenArray(0, -1))
        of CmdKind.cWrite:
          let io = ios[int(c.rec)]
          if target.issueWrite(io, c.dstOff, c.buf.len, arena.view(c.buf)) == stDone:
            pipe.feed(dEnd, io)
        of CmdKind.cCancel:
          (if pipe.side(c.rec) == rSrc: sEnd else: dEnd).cancel(ios[int(c.rec)])
        of CmdKind.cFilled:
          if taps.filled != nil: taps.filled(c.dstOff, tapView(arena, c.buf))
        of CmdKind.cConfirmed:
          if taps.confirmed != nil: taps.confirmed(c.dstOff, tapView(arena, c.buf))
        stopCheck()
      doAssert q.outstanding == pipe.inFlight, "the queue and the pipeline disagree on what is pending"
      if pipe.inFlight == 0: break
      let n = q.reap(batch)
      # Before the batch is fed (the s11 trap): a read the handler aborted in
      # this batch is the stop's doing, not a failure.
      stopCheck()
      for i in 0 ..< n:
        pipe.feed(if pipe.side(Rec(batch[i].tag)) == rSrc: sEnd else: dEnd, batch[i])
    clean = true
  finally:
    # A Defect is unwinding: the kernel still holds the pended records' buffers.
    # Cancel the reads and reap until nothing is outstanding (D-drain). A normal
    # ending never gets here with anything pending.
    if not clean:
      for io in ios:
        if io.state == ioPending and io.kind == ioRead:
          (if int(io.tag) < counts.src: sEnd else: dEnd).cancel(io)
      drain(q)
    retireAll()

  result = pipe.outcome
  if resizable:
    let eof = target.issueEof(finalEof(p, result.bytesOut))
    if eof.isErr and result.ending.kind != ekFailed:
      result.ending = failedEnd(eof.error)
