## A pure shell for the pipeline (RFC-0003 s5): it executes `pipeline.nim`'s
## commands against byte sequences, holds the issued transfers in a pending set
## and completes them in whatever order its caller's `choose` picks, inline or
## deferred. No endpoint, no engine. Every command is checked against the
## pipeline's invariants as it is executed (a broken one is a Defect naming the
## run), and the result carries what the properties in t_pipeline compare with
## the serial model.
##
## The faults are the serial model's: any I/O touching `srcFail` or `dstFail`
## fails with ERROR_LOCK_VIOLATION, and a source or target holding fewer bytes
## than the plan expects answers short. A cancelled transfer completes aborted
## (ERROR_OPERATION_ABORTED) or, when `cancelMayComplete`, as if it had not been
## cancelled. A transfer's bytes move when it completes or, when `earlyData`,
## as early as its issue: a kernel may move them anywhere in between.

import std/options
import vendor/results
import windd/pipeline
import serialmodel

type
  Mode* = enum
    mDeferred  ## every transfer pends
    mInline    ## every transfer completes at issue
    mMixed     ## `choose` decides per transfer

  SimOpts* = object
    shape*: Shape
    mode*: Mode
    earlyData*: bool
    cancelMayComplete*: bool
    halt*: StopKind           ## skNone: never
    haltAt*: int              ## the stop arrives once this many steps have run
    sameFile*: bool           ## the source is the target's own bytes
    srcFail*, dstFail*: Option[int64]

  SimResult* = object
    outcome*: Outcome
    uncut*: seq[byte]         ## the target as the copy left it
    target*: seq[byte]        ## and after the shell's final set-end
    base*: seq[byte]          ## the target after the shell's pre-copy truncate
    issued*: seq[IssuedWindow]  ## every write issued, in issue order
    windows*: int             ## the plan's windows
    confirmed*: int           ## confirmed taps seen
    halted*: bool             ## the stop arrived before the end
    counted*: int             ## failures fed that were not the pipeline's own cancels
    errorsBeforeHalt*: int
    abandonedWrites*: int     ## cancelled writes that came back aborted
    steps*: int
    maxSrc*, maxDst*: int     ## the most in flight per side
    reordered*: bool          ## a completion overtook an earlier issue

  Pend = object
    rec: Rec
    kind: CmdKind
    off: int64
    buf: Span
    win, merge, order: int
    cancelAsked: bool
    moved: Option[IoResult]   # set when the bytes moved at issue

func hits(f: Option[int64]; off: int64; len: int): bool =
  f.isSome and f.get >= off and f.get < off + int64(len)

func byteAt(s: openArray[byte]; i: int64): byte =
  if i >= 0 and i < int64(s.len): s[int(i)] else: 0

func mergeReads(t: Transfer): seq[TargetRead] =
  case t.how.staging
  of sDirect: @[]
  of sStaged: t.how.targetReads

proc expectedWindow*(p: CopyPlan; t: Transfer; src, base: openArray[byte]): seq[byte] =
  ## What the window's write must carry: the target's kept bytes, the payload,
  ## zeros elsewhere.
  result = newSeq[byte](t.len)
  for i in 0 ..< t.how.headMergeOf: result[i] = byteAt(base, int64(t.dstOff) + int64(i))
  let tailAt = t.how.dstSkipOf + t.how.payload
  for i in 0 ..< t.how.tailMergeOf: result[tailAt + i] = byteAt(base, int64(t.dstOff) + int64(tailAt + i))
  let from0 = int64(rebase(p.srcOff, p.dstOff, t.dstOff + int64(t.how.dstSkipOf)))
  for i in 0 ..< t.how.payload: result[t.how.dstSkipOf + i] = byteAt(src, from0 + int64(i))

proc simulate*(p: CopyPlan; srcData, dst0: seq[byte]; resizable: bool; o: SimOpts;
               choose: proc (n: int): int; ctx: string): SimResult =
  template req(cond: bool; msg: string) =
    doAssert cond, msg & ctx

  var ws: seq[Transfer]
  for t in transfers(p): ws.add t
  var x = initPipeline(p, o.shape)
  var arena = newSeq[byte](int(arenaBytes(p, o.shape)))
  var dst = dst0
  let recs = records(o.shape)
  # The shell's pre-copy truncate.
  if resizable and p.eof == eofTruncate: dst.setLen(int(p.dstOff))
  let base = dst

  var pending: seq[Pend]
  var srcDone = newSeq[bool](ws.len)
  var mergesDone = newSeq[int](ws.len)
  var mergeIssued = newSeq[array[2, bool]](ws.len)
  var winOfRec = newSeq[int](recs.src)   # the window each source record last read
  var composed = newSeq[bool](ws.len)
  var writeOk = newSeq[bool](ws.len)
  var readsIssued, writesIssued, filled, confirmed, composedTo, order = 0
  var halted = false
  var failedAt = high(int)    # the lowest window a failure was fed for, before any stop
  var steps = 0
  var res = SimResult(windows: ws.len)

  proc source(i: int64): byte =
    if o.sameFile: byteAt(dst, i) else: byteAt(srcData, i)
  proc sourceLen(): int64 =
    if o.sameFile: int64(dst.len) else: int64(srcData.len)

  proc perform(pd: Pend): IoResult =
    ## Moves the transfer's bytes and says what it settled as.
    case pd.kind
    of cRead:
      if hits(o.srcFail, pd.off, pd.buf.len):
        return IoResult.err(WinddError(op: opRead, role: rSrc, at: pd.off,
                                       cause: win32Cause(errLockViolation)))
      let got = int(clamp(sourceLen() - pd.off, 0'i64, int64(pd.buf.len)))
      for i in 0 ..< got: arena[pd.buf.at + i] = source(pd.off + int64(i))
      IoResult.ok(got)
    of cMergeRead:
      if hits(o.dstFail, pd.off, pd.buf.len):
        return IoResult.err(WinddError(op: opRead, role: rDst, at: pd.off,
                                       cause: win32Cause(errLockViolation)))
      let got = int(clamp(int64(dst.len) - pd.off, 0'i64, int64(pd.buf.len)))
      for i in 0 ..< got: arena[pd.buf.at + i] = dst[int(pd.off) + i]
      IoResult.ok(got)
    of cWrite:
      if hits(o.dstFail, pd.off, pd.buf.len):
        return IoResult.err(WinddError(op: opWrite, role: rDst, at: pd.off,
                                       cause: win32Cause(errLockViolation)))
      let endAt = int(pd.off) + pd.buf.len
      if endAt > dst.len: dst.setLen(endAt)
      for i in 0 ..< pd.buf.len: dst[int(pd.off) + i] = arena[pd.buf.at + i]
      IoResult.ok(pd.buf.len)
    of cCompose, cCancel, cFilled, cConfirmed:
      raiseAssert "not a transfer"

  proc settle(pd: Pend; r: IoResult) =
    ## The sim's own books, then the feed.
    let abandoned = pd.cancelAsked and r.isErr and aborted(r.error.cause)
    if abandoned:
      if pd.kind == cWrite: inc res.abandonedWrites
    else:
      var bad = r.isErr
      if not bad:
        case pd.kind
        of cRead:
          if r.get < ws[pd.win].how.srcSkipOf + ws[pd.win].how.payload: bad = not pd.cancelAsked
          elif not pd.cancelAsked: srcDone[pd.win] = true
        of cMergeRead:
          if r.get < mergeReads(ws[pd.win])[pd.merge].need: bad = not pd.cancelAsked
          elif not pd.cancelAsked: inc mergesDone[pd.win]
        of cWrite:
          req r.get == pd.buf.len, "the sim wrote short"
          writeOk[pd.win] = true
        of cCompose, cCancel, cFilled, cConfirmed: discard
      if bad:
        inc res.counted
        if not halted:
          inc res.errorsBeforeHalt
          failedAt = min(failedAt, pd.win)
    x.done(pd.rec, r)

  proc inFlightOn(role: Role): int =
    for q in pending:
      if (q.kind == cRead) == (role == rSrc): inc result

  proc windowOf(off: int64): int =
    req ws.len > 0, "a command on an empty plan"
    let k = int((off - int64(ws[0].dstOff)) div int64(p.transfer))
    req k >= 0 and k < ws.len, "a target offset outside the plan"
    k

  proc issue(c: Cmd; off: int64; win, merge: int) =
    req not halted, "a transfer issued after the stop"
    req int32(c.rec) >= 0 and int(c.rec) < recs.src + recs.dst, "a record outside the shape"
    let role = if c.kind == cRead: rSrc else: rDst
    req side(x, c.rec) == role, "a record on the wrong side"
    req (int(c.rec) < recs.src) == (role == rSrc), "records: the source's come first"
    req c.buf.at >= 0 and c.buf.len >= 0 and c.buf.at + c.buf.len <= arena.len, "a buffer outside the arena"
    for q in pending:
      req not (q.rec == c.rec), "a record issued while it is pending"
      req c.buf.at + c.buf.len <= q.buf.at or q.buf.at + q.buf.len <= c.buf.at,
          "two pending transfers share buffer bytes"
    req inFlightOn(role) < (if role == rSrc: int(o.shape.readDepth) else: int(o.shape.writeDepth)),
        "in flight beyond the shape's depth on " & $role
    var pd = Pend(rec: c.rec, kind: c.kind, off: off, buf: c.buf, win: win, merge: merge, order: order)
    inc order
    let inline = o.mode == mInline or (o.mode == mMixed and choose(2) == 0)
    if inline:
      # In flight for the length of the call: the depth check above counted it.
      if role == rSrc: res.maxSrc = max(res.maxSrc, inFlightOn(rSrc) + 1)
      else: res.maxDst = max(res.maxDst, inFlightOn(rDst) + 1)
      req x.inFlight == pending.len + 1, "inFlight differs from the transfers outstanding"
      settle(pd, perform(pd))
    else:
      if o.earlyData and choose(2) == 0: pd.moved = some(perform(pd))
      pending.add pd
      res.maxSrc = max(res.maxSrc, inFlightOn(rSrc))
      res.maxDst = max(res.maxDst, inFlightOn(rDst))

  proc exec(c: Cmd) =
    case c.kind
    of cRead:
      let k = readsIssued
      req k < ws.len, "a read past the plan's end"
      req c.srcOff == ws[k].srcOff and c.buf.len == ws[k].srcLen, "source reads out of plan order"
      req readsIssued - confirmed < int(o.shape.slots), "more windows open than the ring has slots"
      inc readsIssued
      winOfRec[int(c.rec)] = k
      issue(c, int64(c.srcOff), k, 0)
    of cMergeRead:
      let k = windowOf(int64(c.dstOff))
      req k < readsIssued, "a merge read before its window's source read"
      let reads = mergeReads(ws[k])
      var m = -1
      for i, r in reads:
        if int64(ws[k].dstOff) + int64(r.at) == int64(c.dstOff) and r.len == c.buf.len: m = i
      req m >= 0, "a merge read the plan does not hold"
      req not mergeIssued[k][m], "a merge read issued twice"
      mergeIssued[k][m] = true
      issue(c, int64(c.dstOff), k, m)
    of cCompose:
      req not halted, "a compose after the stop"
      let t = c.how
      req (c.stage.len == 0) == (t.staging == sDirect), "the stage span disagrees with the composition"
      req side(x, c.rec) == rSrc, "a compose names its source record"
      let k = winOfRec[int(c.rec)]
      req srcDone[k] and mergesDone[k] == mergeReads(ws[k]).len, "a compose before its join is whole"
      req not composed[k], "a window composed twice"
      req c.buf.len == ws[k].len, "a compose over less than the window"
      for q in pending:
        req c.buf.at + c.buf.len <= q.buf.at or q.buf.at + q.buf.len <= c.buf.at,
            "a compose over a buffer a pending transfer holds"
      var window = arena[c.buf.at ..< c.buf.at + c.buf.len]
      let stage = if c.stage.len > 0: arena[c.stage.at ..< c.stage.at + c.stage.len] else: @[]
      compose(c.how, window, stage)
      for i in 0 ..< window.len: arena[c.buf.at + i] = window[i]
      if not o.sameFile:
        req window == expectedWindow(p, ws[k], srcData, base), "a composed window differs from the serial one"
      composed[k] = true
      while composedTo < ws.len and composed[composedTo]: inc composedTo
    of cWrite:
      let k = writesIssued
      req k < ws.len, "a write past the plan's end"
      req c.dstOff == ws[k].dstOff and c.buf.len == ws[k].len, "writes out of plan order"
      req composedTo > k, "write k before the joins 0..k"
      if not o.sameFile:
        req arena[c.buf.at ..< c.buf.at + c.buf.len] == expectedWindow(p, ws[k], srcData, base),
            "a write carries bytes the serial copy would not"
      inc writesIssued
      res.issued.add (off: int64(c.dstOff), len: c.buf.len)
      issue(c, int64(c.dstOff), k, 0)
    of cCancel:
      var at = -1
      for i, q in pending:
        if q.rec == c.rec: at = i
      req at >= 0, "a cancel for a record with nothing pending"
      req not pending[at].cancelAsked, "a record cancelled twice"
      if pending[at].kind == cWrite:
        req halted and o.halt == skClose, "a write cancelled without a close"
      else:
        req halted or res.counted > 0, "a read cancelled with no stop and no failure"
      pending[at].cancelAsked = true
    of cFilled:
      req not halted, "a filled tap after the stop"
      let k = filled
      req k < ws.len and composed[k], "the filled tap before its window is composed"
      req c.dstOff == ws[k].dstOff and c.buf.len == ws[k].how.payload, "filled taps out of plan order"
      if not o.sameFile:
        let want = expectedWindow(p, ws[k], srcData, base)
        req arena[c.buf.at ..< c.buf.at + c.buf.len] == want[ws[k].how.dstSkipOf ..< ws[k].how.dstSkipOf + ws[k].how.payload],
            "the filled tap's payload is not the source's"
      inc filled
    of cConfirmed:
      let k = confirmed
      req k < ws.len and writeOk[k], "the confirmed tap before its write succeeded"
      req filled > k, "the confirmed tap before the filled tap"
      req c.dstOff == ws[k].dstOff and c.buf.len == ws[k].how.payload, "confirmed taps out of plan order"
      if not o.sameFile:
        let want = expectedWindow(p, ws[k], srcData, base)
        req arena[c.buf.at ..< c.buf.at + c.buf.len] == want[ws[k].how.dstSkipOf ..< ws[k].how.dstSkipOf + ws[k].how.payload],
            "the confirmed tap's buffer was reused before the tap"
      inc confirmed

  template stopCheck() =
    if o.halt != skNone and not halted and steps >= o.haltAt:
      x.halt(o.halt)
      halted = true

  var c = default(Cmd)
  while true:
    stopCheck()
    while x.next(c):
      inc steps
      exec(c)
      req x.inFlight == pending.len, "inFlight differs from the transfers outstanding"
      stopCheck()
    if halted:
      # Nothing more comes until a completion: every cancel is out by now.
      for q in pending:
        if q.kind != cWrite: req q.cancelAsked, "a read left pending after the stop"
        elif o.halt == skClose: req q.cancelAsked, "a write left pending after the close"
        else: req not q.cancelAsked, "an interrupt cancelled a write"
    else:
      # A failure cancels the reads of every window above it.
      for q in pending:
        if q.kind != cWrite and q.win > failedAt:
          req q.cancelAsked, "a read above the failure left pending"
        if q.kind == cWrite: req not q.cancelAsked, "a failure cancelled a write"
    if pending.len == 0: break   # liveness: nothing to do and nothing in flight is the end
    let at = if pending.len > 1: choose(pending.len) else: 0
    let pd = pending[at]
    pending.delete(at)
    for q in pending:
      if q.order < pd.order: res.reordered = true
    inc steps
    let r =
      if pd.cancelAsked and not (o.cancelMayComplete and choose(2) == 0):
        IoResult.err(WinddError(op: (if pd.kind == cWrite: opWrite else: opRead),
                                role: (if pd.kind == cRead: rSrc else: rDst), at: pd.off,
                                cause: win32Cause(errOperationAborted)))
      elif pd.moved.isSome: pd.moved.get
      else: perform(pd)
    settle(pd, r)

  req x.inFlight == 0, "transfers in flight at the end"
  res.outcome = x.outcome
  res.halted = halted
  res.steps = steps
  res.confirmed = confirmed
  res.base = base
  res.uncut = dst
  # The shell's final set-end.
  if resizable: dst.setLen(int(finalEof(p, res.outcome.bytesOut)))
  res.target = dst
  res

type Odometer* = ref object
  ## Enumerates every sequence of choices a run asks for: rerun from the start
  ## with the same digits, then `advance` to the next sequence.
  digits, radix: seq[int]
  pos: int

proc pick*(o: Odometer; n: int): int =
  if n <= 1: return 0
  if o.pos == o.digits.len:
    o.digits.add 0
    o.radix.add n
  else:
    o.radix[o.pos] = n
  result = o.digits[o.pos]
  inc o.pos

proc advance*(o: Odometer): bool =
  ## Moves to the next sequence; false when every one has been run.
  o.digits.setLen(o.pos)
  o.radix.setLen(o.pos)
  o.pos = 0
  while o.digits.len > 0:
    if o.digits[^1] + 1 < o.radix[^1]:
      inc o.digits[^1]
      return true
    discard o.digits.pop
    discard o.radix.pop
  false
