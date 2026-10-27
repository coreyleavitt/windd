## The discarding endpoint (`of=nul`): accepts every aligned write, keeps none.
## It completes inside start. MemEndpoint, its in-memory sibling, is a test
## fixture and lives in tests/support.

import std/options
import endpoint

type
  NullIo = ref object of Io
    res: Result[int, WinddError]

  NullEndpoint* = ref object of Endpoint

const errInvalidParameter = 87'u32

proc newNullEndpoint*(unit = 512; spelling = "nul"): NullEndpoint =
  NullEndpoint(geo: Geometry(length: none(int64), unit: unit, maxTransfer: int.high),
               caps: {cWrite}, role: rDst, spelling: spelling)

proc badParam(e: Endpoint; io: Io; what: string): Result[int, WinddError] =
  err(WinddError(op: (if io.kind == ioRead: opRead else: opWrite), role: e.role,
                 offset: io.off, code: errInvalidParameter, msg: what))

proc checkRules(e: Endpoint; io: Io): Result[int, WinddError] =
  ## The alignment rules a raw device enforces, so a misaligned write is caught
  ## here as it would be there.
  let unit = e.geo.unit
  if io.off mod unit != 0:
    return badParam(e, io, "offset not a multiple of the sector size")
  if io.len mod unit != 0:
    return badParam(e, io, "length not a multiple of the sector size")
  if cast[int](io.buf) mod unit != 0:
    return badParam(e, io, "buffer address not a multiple of the sector size")
  ok(io.len)

method newIo*(e: NullEndpoint; kind: IoKind; off: int64; len: int;
              buf: ptr UncheckedArray[byte]): Io =
  NullIo(off: off, len: len, buf: buf, kind: kind)

method start*(e: NullEndpoint; io: Io) =
  NullIo(io).res = checkRules(e, io)

method finish*(e: NullEndpoint; io: Io): Result[int, WinddError] =
  NullIo(io).res

method flush*(e: NullEndpoint): Result[void, WinddError] =
  ok()

method describe*(e: NullEndpoint): OpenInfo =
  baseInfo(e, ekNull)
