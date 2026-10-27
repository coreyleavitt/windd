## In-memory and discarding endpoints. Both complete inside start.

import std/options
import endpoint

type
  MemIo = ref object of Io
    res: Result[int, WinddError]

  WriteRecord* = tuple[off: int64, data: seq[byte]]

  MemEndpoint* = ref object of Endpoint
    data: seq[byte]
    # Test seams: behaviour of a test endpoint, never of a real one.
    failAt*: Option[int64]            # any I/O touching this offset fails with code 33
    strictReads*: bool                # a read ending past the length rounded up to the unit fails (code 87), as a raw disk may
    writeLog*: seq[WriteRecord]       # every write, whole windows included
    onWrite*: proc (e: MemEndpoint; writes: int) {.closure.}  # after each completed write

  NullEndpoint* = ref object of Endpoint

const
  errInvalidParameter = 87'u32
  errLockViolation = 33'u32

proc newMemEndpoint*(data: seq[byte]; unit: int; maxTransfer = int.high;
                     role: Role): MemEndpoint =
  MemEndpoint(
    geo: Geometry(length: some(int64(data.len)), unit: unit, maxTransfer: maxTransfer),
    caps: {cRead, cWrite, cResize}, role: role, data: data)

proc newNullEndpoint*(unit = 512; spelling = "nul"): NullEndpoint =
  NullEndpoint(geo: Geometry(length: none(int64), unit: unit, maxTransfer: int.high),
               caps: {cWrite}, role: rDst, spelling: spelling)

proc contents*(e: MemEndpoint): seq[byte] = e.data

proc ioOp(io: Io): IoOp = (if io.kind == ioRead: opRead else: opWrite)

proc badParam(e: Endpoint; io: Io; what: string): Result[int, WinddError] =
  err(WinddError(op: ioOp(io), role: e.role, offset: io.off,
                 code: errInvalidParameter, msg: what))

proc checkRules(e: Endpoint; io: Io): Result[int, WinddError] =
  let unit = e.geo.unit
  if io.off mod unit != 0:
    return badParam(e, io, "offset not a multiple of the sector size")
  if io.len mod unit != 0:
    return badParam(e, io, "length not a multiple of the sector size")
  if cast[int](io.buf) mod unit != 0:
    return badParam(e, io, "buffer address not a multiple of the sector size")
  if io.len > e.geo.maxTransfer:
    return badParam(e, io, "length exceeds the maximum transfer")
  ok(io.len)

method newIo*(e: MemEndpoint; kind: IoKind; off: int64; len: int;
              buf: ptr UncheckedArray[byte]): Io =
  MemIo(off: off, len: len, buf: buf, kind: kind)

method newIo*(e: NullEndpoint; kind: IoKind; off: int64; len: int;
              buf: ptr UncheckedArray[byte]): Io =
  MemIo(off: off, len: len, buf: buf, kind: kind)

method start*(e: MemEndpoint; io: Io) =
  let m = MemIo(io)
  m.res = checkRules(e, io)
  if m.res.isErr:
    return
  if e.failAt.isSome and e.failAt.get >= io.off and e.failAt.get < io.off + io.len:
    m.res = IoResult.err(WinddError(op: ioOp(io), role: e.role, offset: io.off,
                           code: errLockViolation, msg: "lock violation"))
    return
  let size = int64(e.data.len)
  if e.strictReads and io.kind == ioRead and
     io.off + io.len > (size + e.geo.unit - 1) div e.geo.unit * e.geo.unit:
    m.res = badParam(e, io, "read past the end of the device")
    return
  case io.kind
  of ioRead:
    let n = if io.off >= size: 0 else: int(min(int64(io.len), size - io.off))
    if n > 0:
      copyMem(io.buf, addr e.data[int(io.off)], n)
    m.res = IoResult.ok(n)
  of ioWrite:
    let endAt = io.off + io.len
    if endAt > size:
      e.data.setLen(int(endAt))
    if io.len > 0:
      copyMem(addr e.data[int(io.off)], io.buf, io.len)
    m.res = IoResult.ok(io.len)
    e.writeLog.add (off: io.off, data: @(toOpenArray(io.buf, 0, io.len - 1)))
    if e.onWrite != nil:
      e.onWrite(e, e.writeLog.len)

method finish*(e: MemEndpoint; io: Io): Result[int, WinddError] =
  MemIo(io).res

method setEof*(e: MemEndpoint; n: int64): Result[void, WinddError] =
  e.data.setLen(int(n))
  ok()

method flush*(e: MemEndpoint): Result[void, WinddError] =
  ok()

method start*(e: NullEndpoint; io: Io) =
  MemIo(io).res = checkRules(e, io)

method finish*(e: NullEndpoint; io: Io): Result[int, WinddError] =
  MemIo(io).res

method flush*(e: NullEndpoint): Result[void, WinddError] =
  ok()

method describe*(e: NullEndpoint): OpenInfo =
  baseInfo(e, ekNull)
