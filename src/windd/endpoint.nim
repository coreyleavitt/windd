## The one interface every endpoint implements.
##
## Transfers are split-phase so an executor can keep several in flight on one
## handle. An endpoint makes a transfer record once (`newIo`), and the executor
## re-arms it for every transfer: `start` issues (and never blocks on an
## overlapped handle), `poll` asks without blocking, `finish` waits and settles,
## `cancel` asks the kernel to abandon it. A cancelled record still needs its
## `finish`, which is the point at which the kernel has let go of the buffer.
##
## Rules of the interface:
##  - `wake` is consulted only when `start` returned stPending. A transfer that
##    settled inside `start` (Mem, Null, an error at issue, end of file) returns
##    stDone, and its `wake` is not meaningful.
##  - `finish` is idempotent once the record is settled: it returns the same
##    result until the record is started again.
##  - A decorator never subclasses Io. It returns `inner.newIo()` and keeps any
##    per-record state of its own beside it (faults.nim), so the record's
##    kernel-visible fields stay in one place.
##  - Every base method is `raises: []` and `gcsafe`: no override raises, so
##    an executor's single exit path cannot be skipped by an exception.

include "warnings.inc"

import vendor/results
import errors, identity, ioresult, openinfo, win32types

{.push raises: [].}
export results, errors, identity, ioresult, openinfo, win32types.Waitable

type
  IoKind* = enum ioRead, ioWrite

  Started* = enum
    stDone      ## settled inside start: poll is true, finish returns at once
    stPending   ## issued; `wake` signals when it completes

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
    ## `outstanding` is base state that only `pend` and `reap` move. A record made
    ## by `newIo(e, q)` never waits in `finish`; one made by `newIo(e)` keeps the
    ## waiting finish until s14 (RFC-0003 D-io-states).
    outstanding: int

  Io* = ref object of RootObj
    ## One transfer record, re-armed by every start. The caller owns `buf` and
    ## must keep the record, its buffer and its endpoint alive until finish.
    ## The fields are read through the accessors below; only `arm`, `settle`
    ## and `setWake` write them, so no endpoint can leave a record half-armed.
    off: int64
    len: int
    buf: ptr UncheckedArray[byte]   # into an AlignedBuf the caller owns; valid until finish
    kind: IoKind
    state: IoState
    q: Completions                  # nil for a legacy newIo(e) record
    tag: int32                      # the shell's id, opaque here
    wake: Waitable                 # set by newIo; consulted only after stPending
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
proc wake*(io: Io): Waitable = io.wake
proc res*(io: Io): Result[int, WinddError] = io.res

proc queue*(io: Io): Completions = io.q
func tag*(io: Io): int32 = io.tag

proc tagged*(io: Io; tag: int32): Io {.discardable.} =
  ## The shell's id for the record (Rec's value); endpoint.nim never names it.
  io.tag = tag
  io

func outstanding*(q: Completions): int = q.outstanding

proc setWake*(io: Io; wake: Waitable) =
  ## What a `newIo` calls once for the event its transfers signal.
  io.wake = wake

proc arm*(io: Io; rq: Xfer) {.raises: [], gcsafe.} =
  ## What every start does first: the record describes the new transfer and is
  ## pending until something settles it.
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

method reap*(q: Completions; into: var openArray[Io]): int {.base, raises: [], gcsafe.} =
  ## Blocks until a record completes or a wake; marks the batch completed
  ## (`markCompleted`) and returns its size, 0 on a wake with nothing.
  doAssert false, "this queue does not implement reap"
  0

method post*(q: Completions; io: Io) {.base, raises: [], gcsafe.} =
  ## A pended record whose result is already set, released to the queue.
  doAssert false, "this queue does not implement post"

method retire*(q: Completions; io: Io) {.base, raises: [], gcsafe.} =
  ## The copy's end: the record leaves the table.
  discard

method wakesOnStop*(q: Completions): bool {.base, raises: [], gcsafe.} =
  ## True for a queue a stop must wake through a waker on the signal's region
  ## (a real port, D-waker); the fakes are reaped by the test itself.
  false

method close*(q: Completions) {.base, raises: [], gcsafe.} =
  ## Once, at the composition root, with nothing outstanding.
  doAssert q.outstanding == 0, "closing a queue with records outstanding"

proc attach*(io: Io; q: Completions): Io {.raises: [], gcsafe.} =
  ## What every `newIo(e, q)` does with its record: it belongs to `q`.
  io.q = q
  q.enroll(io)
  io

proc pend*(io: Io): Started {.raises: [], gcsafe.} =
  ## The one way any layer says stPending: the record is counted outstanding in
  ## its queue until a `reap` releases it.
  doAssert io.q != nil, "pend on a record made without a queue"
  inc io.q.outstanding
  stPending

proc markCompleted*(q: Completions; io: Io) {.raises: [], gcsafe.} =
  ## What a `reap` does to each record of its batch: the kernel let go of the
  ## buffer, so the queue stops counting it. Only `finish` writes the result.
  doAssert io.q == q, "a completion on a queue that does not own the record"
  doAssert q.outstanding > 0, "a completion with nothing outstanding"
  dec q.outstanding
  io.state = ioCompleted

proc drain*(q: Completions) {.raises: [], gcsafe.} =
  ## Reap until nothing is outstanding; never reaps with none outstanding.
  var batch: array[16, Io]
  while q.outstanding > 0:
    discard q.reap(batch)

method newIo*(e: Endpoint): Result[Io, WinddError] {.base, raises: [], gcsafe.} =
  ## One reusable transfer record. Failing to make one (an event could not be
  ## created) is an allocation failure, reported before any I/O.
  if e.inner != nil: return e.inner.newIo()
  Result[Io, WinddError].ok(Io())

method newIo*(e: Endpoint; q: Completions): Result[Io, WinddError] {.base, raises: [], gcsafe.} =
  ## A record of `q`: its `finish` never waits. A decorator returns its inner's
  ## (RFC-0001's rule), so Mem and Null, which never pend, need no override.
  if e.inner != nil: return e.inner.newIo(q)
  Result[Io, WinddError].ok(Io().attach(q))

method start*(e: Endpoint; io: Io; rq: Xfer): Started {.base, raises: [], gcsafe.} =
  if e.inner != nil: return e.inner.start(io, rq)
  io.arm(rq)
  io.settle(IoResult.err(WinddError(op: (if rq.kind == ioRead: opRead else: opWrite),
                                    role: e.role, at: rq.off,
                                    cause: ownCause("transfers: " & notImplemented))))
  stDone

method poll*(e: Endpoint; io: Io): bool {.base, raises: [], gcsafe.} =
  ## Has the transfer completed? Never blocks; true for a record that is
  ## settled or was never started.
  if e.inner != nil: return e.inner.poll(io)
  true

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
  src.endpoint.start(io, xfer(ioRead, int64(off), len, buf))

proc issueMergeRead*(dst: Ended[rDst]; io: Io; off: Pos[rDst]; len: int;
                     buf: ptr UncheckedArray[byte]): Started {.inline.} =
  dst.endpoint.start(io, xfer(ioRead, int64(off), len, buf))

proc issueWrite*(dst: Ended[rDst]; io: Io; off: Pos[rDst]; len: int;
                 buf: ptr UncheckedArray[byte]): Started {.inline.} =
  dst.endpoint.start(io, xfer(ioWrite, int64(off), len, buf))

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
