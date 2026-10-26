## The one interface every endpoint implements.

import std/options
import vendor/results
import errors
export results, errors

type
  IoResult* = Result[int, WinddError]
  VoidResult* = Result[void, WinddError]

  Cap* = enum cRead, cWrite, cResize

  IdSource* = enum
    idNone    ## no identity could be established
    idFileId  ## FileIdInfo: volume serial and 128-bit id
    idIndex   ## GetFileInformationByHandle: FAT, exFAT and the like

  FileIdentity* = object
    ## Which data an endpoint is, independent of how it was spelled: the
    ## volume serial and 128-bit file id, plus the stream, so `f` and `f:s`
    ## differ although they share a file id.
    volume*: uint64
    fileId*: array[16, uint8]
    stream*: string          # lowercase; empty for the default data stream
    source*: IdSource

  Geometry* = object
    length*: Option[int64]   # none for nul
    unit*: int               # power of two
    maxTransfer*: int        # int.high when unbounded
    identity*: Option[FileIdentity]  # none for a device, nul, or a filesystem without ids

  IoKind* = enum ioRead, ioWrite

  Io* = ref object of RootObj
    off*: int64
    len*: int
    buf*: ptr UncheckedArray[byte]   # into an AlignedBuf the caller owns; valid until finish
    kind*: IoKind

  Endpoint* = ref object of RootObj
    geo*: Geometry
    caps*: set[Cap]
    role*: Role

method newIo*(e: Endpoint; kind: IoKind; off: int64; len: int;
              buf: ptr UncheckedArray[byte]): Io {.base.} =
  raiseAssert "Endpoint.newIo is abstract"

method start*(e: Endpoint; io: Io) {.base.} =
  raiseAssert "Endpoint.start is abstract"

method finish*(e: Endpoint; io: Io): Result[int, WinddError] {.base.} =
  raiseAssert "Endpoint.finish is abstract"

method setEof*(e: Endpoint; n: int64): Result[void, WinddError] {.base.} =
  raiseAssert "Endpoint.setEof is abstract"

method flush*(e: Endpoint): Result[void, WinddError] {.base.} =
  raiseAssert "Endpoint.flush is abstract"
