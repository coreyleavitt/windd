## The one interface every endpoint implements.
##
## Transfers are split-phase so an executor can keep several in flight on one
## handle. An endpoint makes a transfer record of a queue once (`newIo(e, q)`),
## and the executor re-arms it for every transfer: `start` issues (and never
## blocks on an overlapped handle), the queue's `reap` releases it when it
## completes, `finish` settles it (never waiting), `cancel` asks the kernel to
## abandon it. A cancelled record still needs its reap and its `finish`, which
## is the point at which the kernel has let go of the buffer.
##
## Rules of the interface:
##  - A transfer that settled inside `start` (Mem, Null, an error at issue, end
##    of file) returns stDone; one that pended returns what `pend` returns, and
##    its queue releases it.
##  - `finish` is idempotent once the record is settled: it returns the same
##    result until the record is started again.
##  - A decorator never subclasses Io. It returns `inner.newIo(q)` and keeps any
##    per-record state of its own beside it (faults.nim), so the record's
##    kernel-visible fields stay in one place.
##  - Every base method is `raises: []` and `gcsafe`: no override raises, so
##    an executor's single exit path cannot be skipped by an exception.

include "warnings.inc"

import std/options
import vendor/results
import errors, identity, ioresult, openinfo, shape, stopkind, win32types

{.push raises: [].}
export results, errors, identity, ioresult, openinfo

type
  IoKind* = enum ioRead, ioWrite

  Started* {.requiresInit.} = object
    ## What `start` returns, for the one record it was called on: settled inside
    ## start (`stDone(io)`: finish returns at once) or issued and pending (the
    ## record's queue releases it when it completes). Neither has a bare name:
    ## `pend(io)` and `stDone(io)` are the only ways to make one, and each
    ## checks its record's state and count as it makes the answer. It holds no
    ## record (no reference count on the hot path): the issuers below check the
    ## answer against the record they started, so "pending" without the count
    ## stops at the call that misused it, not in a global tally.
    pending: bool

  IoState* = enum
    ioIdle      ## made by newIo, never started
    ioPending   ## started; finish has not yet consumed the completion
    ioCompleted ## a queue's reap released it: the kernel let go; finish settles it
    ioSettled   ## finish (or start, on an immediate outcome) holds the result

  Xfer* {.requiresInit.} = object
    ## One transfer, as an endpoint's `start` receives it. `start` is shared by
    ## both roles, so the position's tag is erased in it. The fields are private
    ## and there is no exported constructor: only the issuers below and
    ## `probeXfer` make one, so code outside this module has no way to name an
    ## offset and a kind for an endpoint (`var x: Xfer` and `Xfer(...)` do not
    ## compile there). Read through the accessors; `arm` copies it into the record.
    kind: IoKind
    off: int64
    len: int
    buf: ptr UncheckedArray[byte]

  Completions* = ref object of RootObj
    ## The port (Windows) or a fake (tests): where pended records complete.
    ## `outstanding` is private state that only `pend` (up) and `reap` (down, for
    ## every record an implementation's `collect` returns) move. A record made
    ## by `newIo(e, q)` belongs to it, and no `finish` waits (RFC-0003 D-io-states).
    ## `signal` is the stop that wakes a blocked `reap`: a queue whose reap can
    ## block (the port) is bound to it at creation (`bindSignal`) and `copy` polls
    ## only that signal or a quieter view of it (`isViewOf`), so no louder stop can
    ## be up while `reap` sleeps. A queue never bound completes without waiting
    ## (the fakes), so any stop is safe on it.
    outstanding: int
    signal: SignalId
    bound: bool

  Io* = ref object of RootObj
    ## One transfer record, re-armed by every start. The caller owns `buf` and
    ## must keep the record, its buffer and its endpoint alive until finish.
    ## The fields are read through the accessors below; only `arm` and `settle`
    ## write them, so no endpoint can leave a record half-armed.
    off: int64
    len: int
    buf: ptr UncheckedArray[byte]   # into an AlignedBuf the caller owns; valid until finish
    kind: IoKind
    state: IoState
    q: Completions                  # the queue it belongs to, fixed at construction; never nil
    counted: bool                   # the queue holds its count: `pend` took it, no reap has returned it.
                                    # Not `state`: a hang's never-issued record is counted while
                                    # ioPending and, once cancelled, while ioSettled (posted,
                                    # awaiting its reap). `pend` and `reap` assert the states a
                                    # count may be taken and released in.
    tag: int32                    # the shell's id, opaque here
    res: Result[int, WinddError]    # valid once state == ioSettled

  Endpoint* = ref object of RootObj
    facts: OpenInfo          # set once, at the end of the adapter's open (`init`); a decorator holds none
    inner: Endpoint          # the endpoint a decorator wraps (`decorate`); nil for an adapter

proc init*(e: Endpoint; oi: OpenInfo) =
  ## An adapter's one write of what it is, at the end of its open.
  e.facts = oi

proc decorate*(e, wrapped: Endpoint) =
  ## Makes `e` a decorator of `wrapped`: every base method it does not override
  ## forwards there, and its facts are `wrapped`'s.
  e.inner = wrapped

proc inner*(e: Endpoint): Endpoint = e.inner

proc facts*(e: Endpoint): lent OpenInfo =
  if e.inner != nil: result = facts(e.inner)
  else: result = e.facts

proc role*(e: Endpoint): Role = facts(e).role
proc spelling*(e: Endpoint): string = facts(e).spelling
proc geo*(e: Endpoint): Geometry = facts(e).geo
proc caps*(e: Endpoint): set[Cap] = facts(e).caps
proc identity*(e: Endpoint): Identity = facts(e).identity

proc info*(e: Endpoint): EndpointInfo =
  EndpointInfo(geo: geo(e), caps: caps(e), identity: identity(e))

# The interface is total. Nim cannot make a method's override mandatory at
# compile time, so no base method crashes: each default either forwards to the
# endpoint a decorator wraps (so a decorator forwards what it does not
# intercept, with nothing to remember) or is an ordinary value (a plain Io, a
# start that settles with a typed "not implemented" error), and an endpoint
# that forgets an override fails that operation as a reported error in words.
# A new base method carries its forward on the line beside it. Capabilities are
# checked by the planner before any I/O; the engine calls setEof only for
# cResize.

const
  notImplemented = "this endpoint does not implement it"

func kind*(x: Xfer): IoKind {.inline.} = x.kind
func off*(x: Xfer): int64 {.inline.} = x.off
func len*(x: Xfer): int {.inline.} = x.len
func buf*(x: Xfer): ptr UncheckedArray[byte] {.inline.} = x.buf

proc off*(io: Io): int64 = io.off
proc len*(io: Io): int = io.len
proc buf*(io: Io): ptr UncheckedArray[byte] = io.buf
proc kind*(io: Io): IoKind = io.kind
proc state*(io: Io): IoState = io.state
proc res*(io: Io): Result[int, WinddError] = io.res

proc queue*(io: Io): Completions = io.q
func tag*(io: Io): int32 = io.tag

proc tagged*(io: Io; tag: int32): Io {.discardable.} =
  ## The shell's id for the record (Rec's value); endpoint.nim never names it.
  io.tag = tag
  io

func outstanding*(q: Completions): int = q.outstanding

proc bindSignal*(q: Completions; s: SignalId) =
  ## The queue's reap is woken by `s`: once, at creation.
  doAssert not q.bound, "a queue is bound to its stop once"
  q.signal = s
  q.bound = true

func signal*(q: Completions): SignalId = q.signal
func bound*(q: Completions): bool = q.bound

proc arm*(io: Io; rq: Xfer) {.raises: [], gcsafe.} =
  ## What every start does first: the record describes the new transfer and is
  ## pending until something settles it.
  doAssert io.q != nil, "a transfer record with no queue"
  doAssert not io.counted, "start on a record its queue still holds"
  io.kind = rq.kind
  io.off = rq.off
  io.len = rq.len
  io.buf = rq.buf
  io.state = ioPending

proc settle*(io: Io; r: IoResult): IoResult {.raises: [], gcsafe, discardable.} =
  ## Record the outcome; later finishes return it unchanged.
  io.res = r
  io.state = ioSettled
  r

method enroll*(q: Completions; io: Io) {.base, raises: [], gcsafe.} =
  ## A record joined the queue (`attach`). The Win32 queue's table and the
  ## fakes' track it; the default keeps nothing.
  discard

method collect*(q: Completions; into: var openArray[Io]): int {.base, raises: [], gcsafe.} =
  ## An implementation's part of a reap: blocks until a record completes or a wake
  ## and returns the records it released in `into`, 0 on a wake with nothing (or
  ## a batch that held nothing for the caller). It neither counts nor audits:
  ## `reap` does both, for whatever this returns.
  doAssert false, "this queue does not implement collect"
  0

method post*(q: Completions; io: Io) {.base, raises: [], gcsafe.} =
  ## A pended record whose result is already set, released to the queue.
  doAssert false, "this queue does not implement post"

method retire*(q: Completions; io: Io) {.base, raises: [], gcsafe.} =
  ## The copy's end: the record leaves the table.
  discard

method close*(q: Completions) {.base, raises: [], gcsafe.} =
  ## Once, at the composition root, with nothing outstanding.
  doAssert q.outstanding == 0, "closing a queue with records outstanding"

proc attach*[T: Io](io: T; q: Completions): T {.raises: [], gcsafe.} =
  ## The last step of a record's constructor: it belongs to `q`, fixed for its
  ## life, so a record already attached is a Defect. A constructor is one
  ## expression ending here (`newRecord`, `newWin32Io`). Nim cannot forbid `Io()`
  ## outside this module, so a record that skipped it is caught at its first
  ## `arm` or `pend`, which refuse a record with no queue.
  doAssert io.q == nil, "attach on a record that already belongs to a queue"
  io.q = q
  q.enroll(io)
  io

method audit*(q: Completions) {.base, raises: [], gcsafe.} =
  ## An implementation's check of its own state. Its one caller is `reap`, after
  ## the batch is released, so a Defect it raises leaves every record it returned
  ## released; `collect` returns on a batch that held nothing for the caller
  ## rather than auditing itself and waiting again.
  discard

proc newRecord*(q: Completions): Io {.raises: [], gcsafe.} =
  ## A plain record of `q`: the kernel-visible state of a decorator's or a fake's.
  Io().attach(q)

proc stDone*(io: Io): Started {.raises: [], gcsafe.} =
  ## The transfer settled inside `start` (or completed at issue, `finish` reading
  ## the count): the record is not in its queue's count.
  doAssert not io.counted, "stDone on a record its queue holds pended"
  Started(pending: false)

func isPending*(s: Started): bool = s.pending
func isDone*(s: Started): bool = not s.pending

proc pend*(io: Io): Started {.raises: [], gcsafe.} =
  ## The one way any layer says "pending": the record is counted outstanding in
  ## its queue until a `reap` returns it.
  doAssert io.q != nil, "pend on a record with no queue"
  doAssert not io.counted, "pend on a record already pended"
  doAssert io.state in {ioPending, ioSettled}, "pend on a record this start did not arm"
  io.counted = true
  inc io.q.outstanding
  Started(pending: true)

proc started(s: Started; io: Io): Started {.inline, raises: [], gcsafe.} =
  ## What an issuer hands back: the answer must agree with `io`'s count
  ## (pending is counted, done is not) and a pending one with its state,
  ## checked where `start` returned.
  doAssert s.pending == io.counted, "start's answer and the record's count disagree"
  doAssert not s.pending or io.state in {ioPending, ioSettled},
    "start answered pending for a record in no pended state"
  s

proc reap*(q: Completions; into: var openArray[Io]): int {.raises: [], gcsafe.} =
  ## Blocks until a record completes or a wake; returns the batch size, 0 on a wake
  ## with nothing. The count is released here, for every record `collect` returned,
  ## so no queue implementation can forget it. Only `finish` writes the result.
  result = q.collect(into)
  for i in 0 ..< result:
    let io = into[i]
    doAssert io.q == q, "a completion on a queue that does not own the record"
    doAssert io.counted, "a completion for a record that was never pended"
    doAssert io.state in {ioPending, ioSettled}, "a completion for a record in no pended state"
    io.counted = false
    dec q.outstanding
    io.state = ioCompleted
  q.audit()

proc settleAndPost*(io: Io; r: IoResult) {.raises: [], gcsafe.} =
  ## A pended record whose transfer never existed (a hang's, cancelled): settle it
  ## with `r` and release it to its queue, whose next reap returns it.
  doAssert io.counted, "releasing a record that is not pended"
  io.settle(r)
  io.q.post(io)

proc drain*(q: Completions) {.raises: [], gcsafe.} =
  ## Reap until nothing is outstanding; never reaps with none outstanding.
  var batch: array[16, Io]
  while q.outstanding > 0:
    discard q.reap(batch)

method newIo*(e: Endpoint; q: Completions): Result[Io, WinddError] {.base, raises: [], gcsafe.} =
  ## One reusable transfer record of `q`: its `finish` never waits. Failing to
  ## make one (attaching to the port) is an open-class failure, reported before
  ## any I/O. A decorator returns its inner's
  ## (RFC-0001's rule), so Mem and Null, which never pend, need no override.
  if e.inner != nil: return e.inner.newIo(q)
  Result[Io, WinddError].ok(newRecord(q))

method start*(e: Endpoint; io: Io; rq: Xfer): Started {.base, raises: [], gcsafe.} =
  if e.inner != nil: return e.inner.start(io, rq)
  io.arm(rq)
  io.settle(IoResult.err(WinddError(op: (if rq.kind == ioRead: opRead else: opWrite),
                                    role: e.role, at: rq.off,
                                    cause: ownCause("transfers: " & notImplemented))))
  stDone(io)

method finish*(e: Endpoint; io: Io): Result[int, WinddError] {.base, raises: [], gcsafe.} =
  if e.inner != nil: return e.inner.finish(io)
  io.res

method cancel*(e: Endpoint; io: Io) {.base, raises: [], gcsafe.} =
  if e.inner != nil: e.inner.cancel(io)

method setEof*(e: Endpoint; n: int64): Result[void, WinddError] {.base, raises: [], gcsafe.} =
  if e.inner != nil: return e.inner.setEof(n)
  VoidResult.err(WinddError(op: opSetEof, role: e.role, at: n,
                            cause: ownCause("setting the end: " & notImplemented)))

method flush*(e: Endpoint): Result[void, WinddError] {.base, raises: [], gcsafe.} =
  if e.inner != nil: return e.inner.flush()
  VoidResult.err(WinddError(op: opFlush, role: e.role,
                            cause: ownCause("flushing: " & notImplemented)))

method mode*(e: Endpoint): CompletionMode {.base, raises: [], gcsafe.} =
  ## The completion mode the endpoint's handle took on a session port, for the
  ## trace's done line: a decorator forwards, an endpoint with no port handle is none.
  if e.inner != nil: return e.inner.mode()
  cmNone

method maxDepth*(e: Endpoint): Option[Depth] {.base, raises: [], gcsafe.} =
  ## The most operations the endpoint takes in flight (RFC-0003 D-tune): a
  ## decorator forwards, and an adapter answers from the facts its open made.
  if e.inner != nil: return e.inner.maxDepth()
  e.facts.maxDepth

# The one place a position meets the method calls: the source is read at a source
# position, the target at a target position, and the engine issues through these.
# They live here, beside the type, because `Xfer` has no constructor outside this
# module and a call to `start` needs one: these and `probeXfer` are the only ways
# to start a transfer, the engine's loop included.

func xfer(kind: IoKind; off: int64; len: int; buf: ptr UncheckedArray[byte]): Xfer {.inline.} =
  Xfer(kind: kind, off: off, len: len, buf: buf)

proc probeXfer*(kind: IoKind; len: int; buf: ptr UncheckedArray[byte]): Xfer {.inline.} =
  ## The open's probe: the object's first byte, which transfers before any plan
  ## and so at no position. No other offset has a name.
  xfer(kind, 0, len, buf)

type
  Ended*[R: static Role] {.requiresInit.} = object
    ## An endpoint known to be the `R` end of the copy. Minted once, by `asEnd`,
    ## where the open hands the endpoint over; the issuers below take it with the
    ## position of the same end, so a position of the other end, or an endpoint of
    ## the other end, is a compile error. The field is private and `requiresInit`
    ## refuses a default one, so outside this module there is no way to make one
    ## but `asEnd` (`Ended[rDst](e)`, `Ended[rDst](e: x)` and `var x: Ended[rDst]`
    ## do not compile there); read the endpoint through `endpoint`.
    e: Endpoint

proc asEnd*(e: Endpoint; R: static Role): Ended[R] =
  ## The one place a runtime role meets a static one: the endpoint's own role
  ## must be `R`. A mismatch is a programming error, a Defect (exit 6).
  doAssert e.role == R, "the " & $e.role & " endpoint was made the " & $R & " end"
  Ended[R](e: e)

func endpoint*[R: static Role](e: Ended[R]): Endpoint = e.e
  ## The plain endpoint, for the methods every end shares.

proc issueRead*(src: Ended[rSrc]; io: Io; off: Pos[rSrc]; len: int;
                buf: ptr UncheckedArray[byte]): Started {.inline.} =
  src.endpoint.start(io, xfer(ioRead, int64(off), len, buf)).started(io)

proc issueMergeRead*(dst: Ended[rDst]; io: Io; off: Pos[rDst]; len: int;
                     buf: ptr UncheckedArray[byte]): Started {.inline.} =
  dst.endpoint.start(io, xfer(ioRead, int64(off), len, buf)).started(io)

proc issueWrite*(dst: Ended[rDst]; io: Io; off: Pos[rDst]; len: int;
                 buf: ptr UncheckedArray[byte]): Started {.inline.} =
  dst.endpoint.start(io, xfer(ioWrite, int64(off), len, buf)).started(io)

type
  SetEndOp = range[opSetEof .. opTruncate]
    ## The two operations a set-end can fail as; `IoOp` keeps them adjacent.

proc setEnd(dst: Ended[rDst]; at: Pos[rDst]; op: SetEndOp): VoidResult =
  ## The one set-end: whatever op the endpoint reported, a failure is `op`, the
  ## phase the issuer is in.
  result = dst.endpoint.setEof(int64(at))
  if result.isErr:
    var e = result.error
    e.op = op
    result = VoidResult.err(e)

proc issueEof*(dst: Ended[rDst]; at: Pos[rDst]): VoidResult {.inline.} =
  ## The final set-end, after the loop: the bytes have moved, so a failure is
  ## `opSetEof`, exit 3.
  setEnd(dst, at, opSetEof)

proc issueTruncate*(dst: Ended[rDst]; at: Pos[rDst]): VoidResult {.inline.} =
  ## The cut of the target at `seek=` before the first transfer (dd's truncating
  ## `of=`). Its failure is `opTruncate`, whatever the endpoint reported: no byte has
  ## moved, so it is a set-up failure, exit 2. The only place that op is made.
  setEnd(dst, at, opTruncate)
