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

  ExtentKind* = enum exKnown, exUnbounded

  Extent* = object
    ## How much an endpoint holds: a file or device has a length; nul, which
    ## keeps nothing, has none to give.
    case kind*: ExtentKind
    of exKnown: bytes*: int64
    of exUnbounded: discard

  LimitKind* = enum tlBytes, tlUnlimited

  TransferLimit* = object
    ## The most one transfer may move: a byte count, or no limit at all (nul).
    case kind*: LimitKind
    of tlBytes: bytes*: int
    of tlUnlimited: discard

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

func knownExtent*(n: int64): Extent = Extent(kind: exKnown, bytes: n)
const unboundedExtent* = Extent(kind: exUnbounded)

func heldBytes*(e: Extent): int64 =
  ## What the endpoint holds now; a sink holds nothing.
  case e.kind
  of exKnown: e.bytes
  of exUnbounded: 0

func pastEnd*[S: static Space](e: Extent; off: Pos[S]): bool =
  ## `off` lies beyond a known end. An unbounded endpoint has none to pass.
  case e.kind
  of exKnown: off > Pos[S](e.bytes)
  of exUnbounded: false

func roundedUp*(e: Extent; u: Unit): Extent =
  ## The extent rounded up to a whole number of units.
  case e.kind
  of exKnown: knownExtent((e.bytes + int64(u) - 1) div u * int64(u))
  of exUnbounded: e

func clampedTo*[S: static Space](e: Extent; p: Pos[S]): Pos[S] =
  ## `p`, or the extent's end when that is nearer.
  case e.kind
  of exKnown: min(p, Pos[S](e.bytes))
  of exUnbounded: p

func boundedBytes*(n: int): TransferLimit = TransferLimit(kind: tlBytes, bytes: n)
const unlimited* = TransferLimit(kind: tlUnlimited)

func `$`*(t: TransferLimit): string =
  ## The open trace line's `maxxfer`. An unlimited limit has always printed as
  ## the largest int, and the trace is held byte-identical.
  case t.kind
  of tlBytes: $t.bytes
  of tlUnlimited: $high(int)

func smaller*(a, b: TransferLimit): TransferLimit =
  case a.kind
  of tlUnlimited: b
  of tlBytes:
    case b.kind
    of tlUnlimited: a
    of tlBytes: boundedBytes(min(a.bytes, b.bytes))

func admits*(t: TransferLimit; u: Unit): bool =
  ## The limit leaves room for at least one unit.
  case t.kind
  of tlBytes: not (t.bytes < u)
  of tlUnlimited: true

func clampedTo*(t: TransferLimit; n: int; u: Unit): int =
  ## `n` bytes, held to the limit's largest whole number of units.
  case t.kind
  of tlBytes: min(n, roundedDown(int64(t.bytes), u))
  of tlUnlimited: n

func lessUnit*(t: TransferLimit; u: Unit): TransferLimit =
  ## Room left for one unit of source misalignment.
  case t.kind
  of tlBytes: boundedBytes(t.bytes - int(u))
  of tlUnlimited: t
