## The one interface every endpoint implements.

import std/options
import vendor/results
import errors, identity
export results, errors, identity

type
  IoResult* = Result[int, WinddError]
  VoidResult* = Result[void, WinddError]

  Cap* = enum cRead, cWrite, cResize

  ObjectKind* = enum
    ## What the probe found an operand to be (probe.nim); admit.nim's input.
    okFile, okDirectory
    okStorageDevice   ## disk, volume, partition, CD or DVD
    okNull, okPipe, okCharDevice
    okAbsent          ## OPEN_EXISTING failed with file or path not found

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

  Io* = ref object of RootObj
    off*: int64
    len*: int
    buf*: ptr UncheckedArray[byte]   # into an AlignedBuf the caller owns; valid until finish
    kind*: IoKind

  Endpoint* = ref object of RootObj
    geo*: Geometry
    caps*: set[Cap]
    identity*: Identity      # a file's; not applicable for a device or nul
    role*: Role
    spelling*: string        # the operand as the user gave it; what `open` traces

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
    ## An endpoint's description of itself at open: everything the `open`
    ## trace line says, as values. The reporter formats it; no adapter does.
    role*: Role
    endpoint*: string
    kind*: EndpointKind
    unit*, maxTransfer*: int
    mode*, attrs*: uint32    # raw FileModeInformation and FileAttributes; 0 where none
    buffered*: bool          # opened without FILE_FLAG_NO_BUFFERING (s19)
    identity*: Identity      # its source names the `id=` word
    evidence*: Option[Evidence]   # devices only

proc info*(e: Endpoint): EndpointInfo =
  EndpointInfo(geo: e.geo, caps: e.caps, identity: e.identity)

# The interface is total. Nim cannot make a method's override mandatory at
# compile time, so no base method crashes: each default is an ordinary value
# (a plain Io, a no-op start, a typed "not implemented" error), and an
# endpoint that forgets an override fails that operation as a reported error
# in words. Capabilities are checked by the planner before any I/O; the engine
# calls setEof only for cResize.

proc baseInfo*(e: Endpoint; kind: EndpointKind): OpenInfo =
  ## The facts every endpoint shares; an adapter adds its own.
  OpenInfo(role: e.role, endpoint: e.spelling, kind: kind, unit: e.geo.unit,
           maxTransfer: e.geo.maxTransfer, identity: e.identity)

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

method describe*(e: Endpoint): OpenInfo {.base.} =
  ## How this endpoint reports itself in the `open` trace line.
  baseInfo(e, ekFile)
