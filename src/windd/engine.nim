## The executor: runs a plan, owns no policy (RFC-0003 D-one-executor).
##
## `copy` runs pipeline.nim over a Completions: the plan and the Ended
## endpoints, a Shape (the depths and the ring) and the queue the transfer
## records belong to. It owns the arena (one allocation of `arenaBytes` before
## the first transfer, so an allocation failure is reported before any I/O), one
## transfer record per pipeline record, the stop check, one arm per command, the
## single feed line, the backstop and the set-ends; every decision (what is in
## flight, in what order, which error is reported, what a stop cancels) is the
## pipeline's.
##
## The safety rule. Once a transfer is issued the kernel holds pointers into its
## record and its buffer until the completion is reaped, and neither the type
## system nor a sink can see that pointer. So the shell has ONE exit: the loop
## runs inside a try/finally, and a normal ending leaves nothing pending (the
## pipeline cancels what a stop or an error made moot and the loop reaps it),
## while a Defect unwinding cancels every pending read and reaps until nothing
## is outstanding (D-drain) before the arena is released.
##
## Stopping. After a stop the pipeline starts nothing more: an issued write
## completes, an in-flight read is cancelled and reaped; settling as cancelled
## (or completing despite the cancel) is a stop, not an error. A read that
## settles with any other error is that error, never hidden by the stop; a read
## that fails on its own with ERROR_OPERATION_ABORTED, with no stop, is an
## ordinary error. After a stop the target holds exactly the confirmed prefix
## (D-error-key).

include "warnings.inc"

import alignedbuf, endpoint, errors, outcome, pipeline, plan, stop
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

func at(b: ptr UncheckedArray[byte]; i: int): ptr UncheckedArray[byte] =
  ## The buffer `i` bytes in, for a kernel-facing read that lands there.
  cast[ptr UncheckedArray[byte]](cast[int](b) + i)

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

proc copy*(p: CopyPlan; source: Ended[rSrc]; target: Ended[rDst]; shape: Shape;
           q: Completions; taps: Taps; stop: StopSignal;
           alloc: BufAlloc = newAlignedBuf): Outcome =
  ## `shape` is the depths and the ring, `q` the queue the records belong to
  ## (the caller closes it). `stop` is polled before every command; with a real
  ## port the signal must carry a region, because the cli arms the queue's waker
  ## on it (s12).
  doAssert not q.wakesOnStop or stop.hasRegion,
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

  # A stop before the first byte leaves the target as it is.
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
    let r = target.issueEof(finalEof(p, result.bytesOut))
    if r.isErr and result.ending.kind != ekFailed:
      result.ending = failedEnd(r.error)
