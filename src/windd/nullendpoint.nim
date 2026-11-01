## The discarding endpoint (`of=nul`): accepts every aligned write, keeps none.
## It completes inside start (the base interface's newIo, poll, finish and
## cancel serve a record that never pends). MemEndpoint, its in-memory sibling, is a test
## fixture and lives in tests/support.

include "warnings.inc"

import std/options
import endpoint

{.push raises: [].}

type
  NullEndpoint* = ref object of Endpoint

const errInvalidParameter = 87'u32

proc newNullEndpoint*(unit = 512; spelling = "nul"): NullEndpoint =
  result = NullEndpoint()
  result.init(OpenInfo(
    role: rDst, spelling: spelling, kind: ekNull,
    geo: Geometry(length: none(int64), unit: unit, maxTransfer: int.high),
    caps: {cWrite}))

proc badParam(e: Endpoint; io: Io; what: string): Result[int, WinddError] =
  err(WinddError(op: (if io.kind == ioRead: opRead else: opWrite), role: e.role,
                 at: io.off, cause: win32Cause(errInvalidParameter, what)))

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

method start*(e: NullEndpoint; io: Io; kind: IoKind; off: int64; len: int;
              buf: ptr UncheckedArray[byte]): Started =
  io.arm(kind, off, len, buf)
  io.settle(checkRules(e, io))
  stDone

method flush*(e: NullEndpoint): Result[void, WinddError] =
  ok()
