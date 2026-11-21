## The in-memory endpoint: a test fixture, never linked into the exe (cli.nim
## does not import it). It completes inside start, enforces the alignment rules
## of a raw device, and carries the fault and observation fields the engine and
## planner tests drive. The discarding endpoint is src/windd/nullendpoint.nim.

import std/options
import windd/endpoint

type
  WriteRecord* = tuple[off: int64, data: seq[byte]]

  MemEndpoint* = ref object of Endpoint
    data: seq[byte]
    failAt*: Option[int64]            # any I/O touching this offset fails with code 33
    strictReads*: bool                # a read ending past the length rounded up to the unit fails (code 87), as a raw disk may
    writeLog*: seq[WriteRecord]       # every write, whole windows included
    onWrite*: proc (e: MemEndpoint; writes: int) {.closure, raises: [], gcsafe.}  # after each completed write
    onRead*: proc (e: MemEndpoint; reads: int) {.closure, raises: [], gcsafe.}    # as each read is issued, before it returns data
    pends*: bool                      # with a queue, each start pends and is posted to it (the fakes release it); cancel aborts a pending read
    reads: int

proc newMemEndpoint*(data: seq[byte]; unit: int; maxTransfer = unlimited;
                     role: Role; length = none(int64);
                     caps = {cRead, cWrite, cResize}): MemEndpoint =
  ## `length` is what the endpoint reports where that differs from `data`.
  result = MemEndpoint(data: data)
  result.init(OpenInfo(
    geo: Geometry(length: knownExtent(length.get(int64(data.len))),
                  unit: Unit(unit), maxTransfer: maxTransfer),
    caps: caps, role: role))

proc contents*(e: MemEndpoint): seq[byte] = e.data

proc ioOp(io: Io): IoOp = (if io.kind == ioRead: opRead else: opWrite)

proc badParam(e: Endpoint; io: Io; what: string): Result[int, WinddError] =
  err(WinddError(op: ioOp(io), role: e.role, at: io.off,
                 cause: win32Cause(errInvalidParameter, what)))

proc checkRules(e: Endpoint; io: Io): Result[int, WinddError] =
  let unit = e.geo.unit
  if io.off mod unit != 0:
    return badParam(e, io, "offset not a multiple of the sector size")
  if io.len mod unit != 0:
    return badParam(e, io, "length not a multiple of the sector size")
  if cast[int](io.buf) mod unit != 0:
    return badParam(e, io, "buffer address not a multiple of the sector size")
  case e.geo.maxTransfer.kind
  of bkBytes:
    if io.len > e.geo.maxTransfer.bytes:
      return badParam(e, io, "length exceeds the maximum transfer")
  of bkOpen: discard
  ok(io.len)

proc transfer(e: MemEndpoint; io: Io): IoResult =
  ## The whole transfer, done at once.
  let rules = checkRules(e, io)
  if rules.isErr:
    return rules
  if e.failAt.isSome and e.failAt.get >= io.off and e.failAt.get < io.off + io.len:
    return IoResult.err(WinddError(op: ioOp(io), role: e.role, at: io.off,
                                   cause: win32Cause(errLockViolation, "lock violation")))
  let size = int64(e.data.len)
  if e.strictReads and io.kind == ioRead and
     io.off + io.len > (size + int64(e.geo.unit) - 1) div e.geo.unit * int64(e.geo.unit):
    return badParam(e, io, "read past the end of the device")
  case io.kind
  of ioRead:
    inc e.reads
    if e.onRead != nil:
      e.onRead(e, e.reads)
    let n = if io.off >= size: 0 else: int(min(int64(io.len), size - io.off))
    if n > 0:
      copyMem(io.buf, addr e.data[int(io.off)], n)
    result = IoResult.ok(n)
  of ioWrite:
    let endAt = io.off + io.len
    if endAt > size:
      e.data.setLen(int(endAt))
    if io.len > 0:
      copyMem(addr e.data[int(io.off)], io.buf, io.len)
    result = IoResult.ok(io.len)
    e.writeLog.add (off: io.off, data: @(toOpenArray(io.buf, 0, io.len - 1)))
    if e.onWrite != nil:
      e.onWrite(e, e.writeLog.len)

method start*(e: MemEndpoint; io: Io; rq: Xfer): Started =
  ## Settles inside start (stDone) unless `pends` is set and the record has a queue:
  ## then the work is done now and the completion is posted, for the queue to release.
  io.arm(rq)
  let r = transfer(e, io)
  if e.pends and io.queue != nil:
    io.settle(r)
    io.arm(rq)                      # the settled result stays; the record is pending until a reap releases it
    result = io.pend()
    io.queue.post(io)
  else:
    io.settle(r)
    result = stDone

method cancel*(e: MemEndpoint; io: Io) =
  ## Only a pended read can be cancelled: it settles aborted, and the queue still releases it.
  if io.state == ioPending and io.kind == ioRead:
    io.settle(IoResult.err(WinddError(op: opRead, role: e.role, at: io.off,
                                      cause: win32Cause(errOperationAborted, "aborted"))))

method setEof*(e: MemEndpoint; n: int64): Result[void, WinddError] =
  e.data.setLen(int(n))
  ok()

method flush*(e: MemEndpoint): Result[void, WinddError] =
  ok()
