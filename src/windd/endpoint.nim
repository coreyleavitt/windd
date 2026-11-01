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

import std/options
import vendor/results
import errors, identity
export results, errors, identity

type
  IoResult* = Result[int, WinddError]
  VoidResult* = Result[void, WinddError]

  Cap* = enum cRead, cWrite, cResize

  Geometry* = object
    length*: Option[int64]   # none for nul
    unit*: int               # power of two
    maxTransfer*: int        # int.high when unbounded

  EndpointInfo* = object
    ## Everything the planner may know of one side: what it can do, how it is
    ## laid out, and which data it is. Every refusal is made from these, so the
    ## engine runs a plan without second-guessing it.
    geo*: Geometry
    caps*: set[Cap]
    identity*: Identity

  IoKind* = enum ioRead, ioWrite

  Waitable* = distinct pointer
    ## What an executor waits on for one pending transfer: a Win32 event handle
    ## (win32io.waitAny), nil when the record settles inside start.

  Started* = enum
    stDone      ## settled inside start: poll is true, finish returns at once
    stPending   ## issued; `wake` signals when it completes

  IoState* = enum
    ioIdle      ## made by newIo, never started
    ioPending   ## started; finish has not yet consumed the completion
    ioSettled   ## finish (or start, on an immediate outcome) holds the result

  Io* = ref object of RootObj
    ## One transfer record, re-armed by every start. The caller owns `buf` and
    ## must keep the record, its buffer and its endpoint alive until finish.
    off*: int64
    len*: int
    buf*: ptr UncheckedArray[byte]   # into an AlignedBuf the caller owns; valid until finish
    kind*: IoKind
    state*: IoState
    wake*: Waitable                  # set by newIo; consulted only after stPending
    res*: Result[int, WinddError]    # valid once state == ioSettled

  EndpointKind* = enum
    ## What an endpoint is, for the `kind=` word of the `open` trace line.
    ekFile = "file", ekDisk = "disk", ekVolume = "volume", ekCdrom = "cdrom",
    ekNull = "null"

  Evidence* = enum
    ## The signal that decided a device's kind; the `evidence=` word on the
    ## device open line (RFC-0001 Trace).
    evHint = "hint"        ## the spelling said (disk:N, vol:X)
    evCdrom = "cdrom"      ## the probe's device type
    evExtents = "extents"  ## the volume stack answered the extents ioctl
    evLayout = "layout"    ## partition-zero info spans the whole device
    evNone = "none"        ## neither signal: a volume by default

  OpenInfo* = object
    ## Everything an endpoint is, as one value decided when it opened and held
    ## nowhere else: the planner's view (geo, caps, identity), the `open` trace
    ## line (all of it) and the buffered notice. An adapter makes it once, at
    ## the end of its open; the reporter formats it; a decorator shares it.
    ## Adapter fields hold only operational state (a handle).
    role*: Role
    spelling*: string        # the operand as the user gave it
    kind*: EndpointKind
    geo*: Geometry
    caps*: set[Cap]
    identity*: Identity      # a file's; not applicable for a device or nul; its source names the `id=` word
    mode*, attrs*: uint32    # raw FileModeInformation and FileAttributes; 0 where none
    buffered*: bool          # opened without FILE_FLAG_NO_BUFFERING (s19)
    bufferedWhy*: string     # the refusal that caused it; empty unless buffered
    evidence*: Option[Evidence]   # devices only
    created*: bool           # a file target this open made (CREATE_NEW succeeded, in either of its two opens)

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

const notImplemented = "this endpoint does not implement it"

proc arm*(io: Io; kind: IoKind; off: int64; len: int;
          buf: ptr UncheckedArray[byte]) {.raises: [], gcsafe.} =
  ## What every start does first: the record describes the new transfer and is
  ## pending until something settles it.
  io.kind = kind
  io.off = off
  io.len = len
  io.buf = buf
  io.state = ioPending

proc settle*(io: Io; r: IoResult): IoResult {.raises: [], gcsafe, discardable.} =
  ## Record the outcome; later finishes return it unchanged.
  io.res = r
  io.state = ioSettled
  r

method newIo*(e: Endpoint): Result[Io, WinddError] {.base, raises: [], gcsafe.} =
  ## One reusable transfer record. Failing to make one (an event could not be
  ## created) is an allocation failure, reported before any I/O.
  if e.inner != nil: return e.inner.newIo()
  Result[Io, WinddError].ok(Io())

method start*(e: Endpoint; io: Io; kind: IoKind; off: int64; len: int;
              buf: ptr UncheckedArray[byte]): Started {.base, raises: [], gcsafe.} =
  if e.inner != nil: return e.inner.start(io, kind, off, len, buf)
  io.arm(kind, off, len, buf)
  io.settle(IoResult.err(WinddError(op: (if kind == ioRead: opRead else: opWrite),
                                    role: e.role, offset: off,
                                    msg: "transfers: " & notImplemented)))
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
  VoidResult.err(WinddError(op: opSetEof, role: e.role, offset: n,
                            msg: "setting the end: " & notImplemented))

method flush*(e: Endpoint): Result[void, WinddError] {.base, raises: [], gcsafe.} =
  if e.inner != nil: return e.inner.flush()
  VoidResult.err(WinddError(op: opFlush, role: e.role,
                            msg: "flushing: " & notImplemented))
