## The value types an endpoint is described by: its geometry, what it can do,
## and everything it was when it opened. Pure data, split from endpoint.nim so
## the planner-side modules (plan, admit, openplan, nobuf, trace) name them
## without the method machinery or the Io transfer record.

include "warnings.inc"
include "strict.inc"

import std/options
import errors, identity, units
export errors, identity, units

{.push raises: [], tags: [], noSideEffect.}

type
  Cap* = enum cRead, cWrite, cResize

  BoundTag* = enum
    btLength     ## how much an endpoint holds
    btTransfer   ## the most one transfer may move

  BoundKind* = enum bkBytes, bkOpen

  Bound*[T: static BoundTag] = object
    ## A byte count or no bound at all. The tag says what the count measures,
    ## so a length cannot stand where a transfer cap is wanted; the algebra
    ## below is written once over every tag. Open is explicit, never a large
    ## sentinel that arithmetic would overflow.
    case kind*: BoundKind
    of bkBytes: bytes*: int64
    of bkOpen: discard

  Extent* = Bound[btLength]
    ## How much an endpoint holds: a file or device has a length; nul, which
    ## keeps nothing, has none to give.

  TransferLimit* = Bound[btTransfer]
    ## The most one transfer may move: a byte count, or no limit at all (nul).

  Geometry* = object
    length*: Extent
    unit*: Unit
    maxTransfer*: TransferLimit

  EndpointInfo* = object
    ## Everything the planner may know of one side: what it can do, how it is
    ## laid out, and which data it is. Every refusal is made from these, so the
    ## engine runs a plan without second-guessing it.
    geo*: Geometry
    caps*: set[Cap]
    identity*: Identity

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
    ## Everything an endpoint is, as one value decided when it opened and held
    ## nowhere else: the planner's view (geo, caps, identity), the `open` trace
    ## line (all of it) and the buffered notice. An adapter makes it once, at
    ## the end of its open; the reporter formats it; a decorator shares it.
    ## Adapter fields hold only operational state (a handle).
    role*: Role
    spelling*: string        # the operand as the user gave it
    kind*: EndpointKind
    geo*: Geometry
    caps*: set[Cap]
    identity*: Identity      # a file's; not applicable for a device or nul; its source names the `id=` word
    mode*, attrs*: uint32    # raw FileModeInformation and FileAttributes; 0 where none
    buffered*: bool          # opened without FILE_FLAG_NO_BUFFERING (s19)
    bufferedWhy*: string     # the refusal that caused it; empty unless buffered
    evidence*: Option[Evidence]   # devices only
    created*: bool           # a file target this open made (CREATE_NEW succeeded, in either of its two opens)

func knownExtent*(n: int64): Extent = Extent(kind: bkBytes, bytes: n)
const unboundedExtent* = Extent(kind: bkOpen)

func boundedBytes*(n: int): TransferLimit = TransferLimit(kind: bkBytes, bytes: int64(n))
const unlimited* = TransferLimit(kind: bkOpen)

# One algebra for every bound, whatever it measures: defined once over Bound.

func heldBytes*[T: static BoundTag](b: Bound[T]): int64 =
  ## What the bound counts now; an open bound holds nothing.
  case b.kind
  of bkBytes: b.bytes
  of bkOpen: 0

func pastEnd*[T: static BoundTag; R: static Role](b: Bound[T]; off: Pos[R]): bool =
  ## `off` lies beyond a counted end. An open bound has none to pass.
  case b.kind
  of bkBytes: off > Pos[R](b.bytes)
  of bkOpen: false

func roundedUp*[T: static BoundTag](b: Bound[T]; u: Unit): Bound[T] =
  ## The bound rounded up to a whole number of units.
  case b.kind
  of bkBytes: Bound[T](kind: bkBytes, bytes: ceilTo(b.bytes, u))
  of bkOpen: b

func clampedTo*[T: static BoundTag; R: static Role](b: Bound[T]; p: Pos[R]): Pos[R] =
  ## `p`, or the bound's end when that is nearer.
  case b.kind
  of bkBytes: min(p, Pos[R](b.bytes))
  of bkOpen: p

func smaller*[T: static BoundTag](a, b: Bound[T]): Bound[T] =
  ## The tighter of two bounds; an open one yields to any count.
  case a.kind
  of bkOpen: b
  of bkBytes:
    case b.kind
    of bkOpen: a
    of bkBytes: Bound[T](kind: bkBytes, bytes: min(a.bytes, b.bytes))

func admits*[T: static BoundTag](b: Bound[T]; u: Unit): bool =
  ## The bound leaves room for at least one unit.
  case b.kind
  of bkBytes: b.bytes >= int64(u)
  of bkOpen: true

func clampedTo*[T: static BoundTag](b: Bound[T]; n: int; u: Unit): int =
  ## `n` bytes, held to the bound's largest whole number of units.
  case b.kind
  of bkBytes: min(n, roundedDown(b.bytes, u))
  of bkOpen: n

func lessUnit*[T: static BoundTag](b: Bound[T]; u: Unit): Bound[T] =
  ## Room left for one unit of source misalignment.
  case b.kind
  of bkBytes: Bound[T](kind: bkBytes, bytes: b.bytes - int64(u))
  of bkOpen: b

func `$`*(t: TransferLimit): string =
  ## The open trace line's `maxxfer`. An unlimited limit has always printed as
  ## the largest int, and the trace is held byte-identical.
  case t.kind
  of bkBytes: $t.bytes
  of bkOpen: $high(int)
