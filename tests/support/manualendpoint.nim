## An endpoint whose transfers stay pending until the test says otherwise: a
## test fixture, never linked into the exe. `start` returns stPending with a
## real manual-reset event as the record's wake; `complete(io, n)` settles the
## record and signals the event, so a test chooses the completion order and
## drives the executor's waitAny / poll / finish against it. `cancel` completes
## a pending record the way CancelIoEx does, with ERROR_OPERATION_ABORTED.

import windd/[endpoint, win32, win32io]

type
  ManualIo* = ref object of Io
    ev: OsHandle
    completed: bool
    outcome: Result[int, WinddError]

  ManualEndpoint* = ref object of Endpoint

proc newManualEndpoint*(unit = 512; role = rSrc): ManualEndpoint =
  ManualEndpoint(geo: Geometry(unit: unit, maxTransfer: int.high),
                 caps: {cRead, cWrite}, role: role)

proc ioOp(io: Io): IoOp = (if io.kind == ioRead: opRead else: opWrite)

proc complete*(io: Io; n: int) =
  ## Settle a started record with `n` bytes and signal its event.
  let m = ManualIo(io)
  doAssert io.state == ioPending and not m.completed, "complete: not pending"
  m.completed = true
  m.outcome = IoResult.ok(n)
  discard setEvent(m.ev.h)

method newIo*(e: ManualEndpoint): Result[Io, WinddError] =
  let ev = createEventW(nil, 1, 0, nil)
  if ev == nil:
    return Result[Io, WinddError].err(WinddError(op: opAlloc, role: e.role,
                                                 code: getLastError()))
  let m = ManualIo(ev: OsHandle(h: ev))
  m.wake = Waitable(ev)
  Result[Io, WinddError].ok(Io(m))

method start*(e: ManualEndpoint; io: Io; kind: IoKind; off: int64; len: int;
              buf: ptr UncheckedArray[byte]): Started =
  let m = ManualIo(io)
  io.arm(kind, off, len, buf)
  m.completed = false
  discard resetEvent(m.ev.h)
  stPending

method poll*(e: ManualEndpoint; io: Io): bool =
  io.state == ioSettled or ManualIo(io).completed

method finish*(e: ManualEndpoint; io: Io): Result[int, WinddError] =
  if io.state == ioSettled: return io.res
  let m = ManualIo(io)
  doAssert m.completed, "finish on a record the test has not completed"
  io.settle(m.outcome)

method cancel*(e: ManualEndpoint; io: Io) =
  let m = ManualIo(io)
  if io.state != ioPending or m.completed: return
  m.completed = true
  m.outcome = IoResult.err(WinddError(op: ioOp(io), role: e.role, offset: io.off,
                                      code: ERROR_OPERATION_ABORTED))
  discard setEvent(m.ev.h)
