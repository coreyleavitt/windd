## The tests' way to start a transfer from a bare number. windd itself has none:
## the engine's only way is an issuer, from a position, and `Xfer` has no
## constructor outside endpoint.nim. A test that calls `start` directly is the
## one caller with no position to give, so this reaches past the private fields,
## here and nowhere in src/windd (which cannot: privateAccess is the one door,
## and it is review's, as for any type).

import std/importutils
import windd/endpoint

privateAccess(Xfer)

func rawXfer*(kind: IoKind; off: int64; len: int; buf: ptr UncheckedArray[byte]): Xfer {.inline.} =
  Xfer(kind: kind, off: off, len: len, buf: buf)

proc rawStart*(e: Endpoint; io: Io; kind: IoKind; off: int64; len: int;
               buf: ptr UncheckedArray[byte]): Started {.inline.} =
  e.start(io, rawXfer(kind, off, len, buf))
