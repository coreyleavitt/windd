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

  ObjectKind* = enum
    ## What the probe found an operand to be (probe.nim); admit.nim's input.
    okFile, okDirectory
    okStorageDevice   ## disk, volume, partition, CD or DVD
    okNull, okPipe, okCharDevice
    okAbsent          ## OPEN_EXISTING failed with file or path not found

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

# The interface is total. Nim cannot make a method's override mandatory at
# compile time, so no base method crashes: each default is an ordinary value
# (a plain Io, a no-op start, a typed "not implemented" error), and an
# endpoint that forgets an override fails that operation as a reported error
# in words. Capabilities stay the first gate: the engine refuses a missing cap
# before any I/O and calls setEof only for cResize.

const notImplemented = "this endpoint does not implement it"

method newIo*(e: Endpoint; kind: IoKind; off: int64; len: int;
              buf: ptr UncheckedArray[byte]): Io {.base.} =
  Io(off: off, len: len, buf: buf, kind: kind)

method start*(e: Endpoint; io: Io) {.base.} =
  discard

method finish*(e: Endpoint; io: Io): Result[int, WinddError] {.base.} =
  IoResult.err(WinddError(op: (if io.kind == ioRead: opRead else: opWrite),
                          role: e.role, offset: io.off,
                          msg: "transfers: " & notImplemented))

method setEof*(e: Endpoint; n: int64): Result[void, WinddError] {.base.} =
  VoidResult.err(WinddError(op: opSetEof, role: e.role, offset: n,
                            msg: "setting the end: " & notImplemented))

method flush*(e: Endpoint): Result[void, WinddError] {.base.} =
  VoidResult.err(WinddError(op: opFlush, role: e.role,
                            msg: "flushing: " & notImplemented))
