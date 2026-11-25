## An endpoint whose transfers stay pending until the test says otherwise: a
## test fixture, never linked into the exe. `start` returns what `pend` returns, counted in
## the record's queue; `complete(io, n)` posts the record to its queue, so a test
## chooses the completion order (a Scripted queue) and drives reap / finish against
## it. `cancel` completes a pending record the way CancelIoEx does, with
## errOperationAborted.
##
## Two observation seams for executor tests: `onStart` runs at the end of every
## start (a test completes, fails or abandons the record there, or raises a
## Defect), and `log` records each start, cancel and finish with the first byte
## of the record's buffer, which is read at that moment so a buffer freed too
## early faults instead of passing silently.

import std/options
import windd/[endpoint, wincodes]

type
  ManualIo* = ref object of Io
    completed: bool
    outcome: Result[int, WinddError]

  ManualEndpoint* = ref object of Endpoint
    onStart*: proc (e: ManualEndpoint; io: Io) {.closure, raises: [], gcsafe.}
    cancelFails*: bool      # cancel is refused: the record completes with its data
    cancelCode*: uint32     # the error a cancel settles the record with; 0 is errOperationAborted
    log*: seq[string]       # "start", "cancel", "finish", in call order

proc newManualEndpoint*(unit = 512; role = rSrc;
                        length = none(int64);
                        caps = {cRead, cWrite}): ManualEndpoint =
  result = ManualEndpoint()
  result.init(OpenInfo(geo: Geometry(length: (if length.isSome: knownExtent(length.get) else: unboundedExtent),
                                      unit: Unit(unit), maxTransfer: unlimited),
                       caps: caps, role: role))

proc ioOp(io: Io): IoOp = (if io.kind == ioRead: opRead else: opWrite)

proc note(e: ManualEndpoint; what: string; io: Io) =
  ## Log the call and touch the record's buffer: freed pages would fault here.
  if io.buf != nil: discard io.buf[0]
  e.log.add what

proc signal(io: Io) =
  ## The record's transfer is over: it is posted to its queue (the kernel's packet).
  io.queue.post(io)

proc complete*(io: Io; n: int) =
  ## Settle a started record with `n` bytes and post it to its queue.
  let m = ManualIo(io)
  doAssert io.state == ioPending and not m.completed, "complete: not pending"
  m.completed = true
  m.outcome = IoResult.ok(n)
  signal(io)

proc completeErr*(e: ManualEndpoint; io: Io; code: uint32) =
  ## Settle a started record with a Win32 error and post it to its queue.
  let m = ManualIo(io)
  doAssert io.state == ioPending and not m.completed, "completeErr: not pending"
  m.completed = true
  m.outcome = IoResult.err(WinddError(op: ioOp(io), role: e.role, at: io.off,
                                      cause: win32Cause(Win32Code(code))))
  signal(io)

method newIo*(e: ManualEndpoint; q: Completions): Result[Io, WinddError] =
  ## A record needs no event: its completion is a post.
  Result[Io, WinddError].ok(Io(ManualIo().attach(q)))

method start*(e: ManualEndpoint; io: Io; rq: Xfer): Started =
  let m = ManualIo(io)
  io.arm(rq)
  m.completed = false
  e.note("start", io)
  result = io.pend()
  if e.onStart != nil: e.onStart(e, io)

method finish*(e: ManualEndpoint; io: Io): Result[int, WinddError] =
  if io.state == ioSettled: return io.res
  let m = ManualIo(io)
  doAssert io.state == ioCompleted, "finish on a record the queue has not reaped"
  doAssert m.completed, "finish on a record the test has not completed"
  e.note("finish", io)
  io.settle(m.outcome)

method cancel*(e: ManualEndpoint; io: Io) =
  let m = ManualIo(io)
  if io.state != ioPending or m.completed: return
  e.note("cancel", io)
  m.completed = true
  if e.cancelFails:                 # CancelIoEx failed: the transfer completes anyway
    m.outcome = IoResult.ok(io.len)
    signal(io)
    return
  let code = if e.cancelCode != 0: Win32Code(e.cancelCode) else: errOperationAborted
  m.outcome = IoResult.err(WinddError(op: ioOp(io), role: e.role, at: io.off,
                                      cause: win32Cause(code)))
  signal(io)
