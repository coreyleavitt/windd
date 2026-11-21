## The value types an endpoint is described by: its geometry, what it can do,
## and everything it was when it opened. Pure data, split from endpoint.nim so
## the planner-side modules (plan, admit, openplan, nobuf, trace) name them
## without the method machinery or the Io transfer record.

include "warnings.inc"
include "strict.inc"

import std/options
import errors, identity, shape, units, win32types
export errors, identity, units

{.push raises: [], tags: [], noSideEffect.}

type
  Cap* = enum cRead, cWrite, cResize

  BoundKind* = enum bkBytes, bkOpen

  Extent* = object
    ## How much an endpoint holds: a file or device has a length; nul, which
    ## keeps nothing, has none to give. Open is explicit, never a large
    ## sentinel that arithmetic would overflow.
    case kind*: BoundKind
    of bkBytes: bytes*: int64
    of bkOpen: discard

  TransferLimit* = object
    ## The most one transfer may move: a byte count, or no limit at all (nul).
    ## A different type from Extent, so a length cannot stand where a transfer
    ## cap is wanted. The count is an int, the type of an I/O length, so it
    ## compares with one and converts nowhere.
    case kind*: BoundKind
    of bkBytes: bytes*: int
    of bkOpen: discard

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

  PlaceKind* = enum
    ## Where a handle lives. `spUnread` is the first member, so a place nobody
    ## read is the default and the guard refuses it: a forgotten place fails closed.
    spUnread      ## not read, or unreadable
    spFile        ## a file system object, by its volume's NT device
    spDisk        ## a disk or a basic volume, by the disk's number
    spNone        ## a source with no place on any disk (a pipe, a decoder)

  Place* = object
    case kind*: PlaceKind
    of spFile: device*: string   ## \Device\HarddiskVolumeN
    of spDisk: disk*: int
    of spUnread, spNone: discard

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
    place*: Place            # where the source lives (rSrc only); unread until the adapter reads it

func maxDepth*(i: OpenInfo): Option[Depth] =
  ## The most operations in flight on this endpoint (RFC-0003 D-tune), from the
  ## facts its open decided: one for the buffered fallback and for a compressed
  ## or encrypted (EFS) file, whose filesystem does not run overlapped I/O to
  ## depth. None is no bound: a plain unbuffered file, a device, nul.
  if i.buffered or (i.attrs and (FILE_ATTRIBUTE_COMPRESSED or FILE_ATTRIBUTE_ENCRYPTED)) != 0:
    some(Depth(1))
  else:
    none(Depth)

func knownExtent*(n: int64): Extent = Extent(kind: bkBytes, bytes: n)
const unboundedExtent* = Extent(kind: bkOpen)

func boundedBytes*(n: int): TransferLimit = TransferLimit(kind: bkBytes, bytes: n)
const unlimited* = TransferLimit(kind: bkOpen)

# The two bounds each have the few operations their one kind of user needs.

func heldBytes*(b: Extent): int64 =
  ## What the extent counts now; an open extent holds nothing.
  case b.kind
  of bkBytes: b.bytes
  of bkOpen: 0

func pastEnd*[R: static Role](b: Extent; off: Pos[R]): bool =
  ## `off` lies beyond a counted end. An open extent has none to pass.
  case b.kind
  of bkBytes: off > Pos[R](b.bytes)
  of bkOpen: false

func cappedAt*(b: Extent; n: int64): Extent =
  ## The extent, or n bytes when it counts more.
  case b.kind
  of bkBytes: Extent(kind: bkBytes, bytes: min(b.bytes, n))
  of bkOpen: b

func roundedUp*(b: Extent; u: Unit): Extent =
  ## The extent rounded up to a whole number of units.
  case b.kind
  of bkBytes: Extent(kind: bkBytes, bytes: ceilTo(b.bytes, u))
  of bkOpen: b

func clampedTo*[R: static Role](b: Extent; p: Pos[R]): Pos[R] =
  ## `p`, or the extent's end when that is nearer.
  case b.kind
  of bkBytes: min(p, Pos[R](b.bytes))
  of bkOpen: p

func smaller*(a, b: TransferLimit): TransferLimit =
  ## The tighter of two limits; an open one yields to any count.
  case a.kind
  of bkOpen: b
  of bkBytes:
    case b.kind
    of bkOpen: a
    of bkBytes: TransferLimit(kind: bkBytes, bytes: min(a.bytes, b.bytes))

func admits*(b: TransferLimit; u: Unit): bool =
  ## The limit leaves room for at least one unit.
  case b.kind
  of bkBytes: b.bytes >= int(u)
  of bkOpen: true

func clampedTo*(b: TransferLimit; n: int; u: Unit): int =
  ## `n` bytes, held to the limit's largest whole number of units.
  case b.kind
  of bkBytes: min(n, roundedDown(int64(b.bytes), u))
  of bkOpen: n

func lessUnit*(b: TransferLimit; u: Unit): TransferLimit =
  ## Room left for one unit of source misalignment.
  case b.kind
  of bkBytes: TransferLimit(kind: bkBytes, bytes: b.bytes - int(u))
  of bkOpen: b

func `$`*(t: TransferLimit): string =
  ## The open trace line's `maxxfer`. An unlimited limit has always printed as
  ## the largest int, and the trace is held byte-identical.
  case t.kind
  of bkBytes: $t.bytes
  of bkOpen: $high(int)

func `$`*(p: Place): string =
  ## The `place=` word of the source's open trace line.
  case p.kind
  of spUnread: "unread"
  of spFile: p.device
  of spDisk: "disk:" & $p.disk
  of spNone: "none"

func ntVolumeDevice*(ntPath: string): string =
  ## The volume device of an NT path: `\Device\HarddiskVolume3\a\b` gives
  ## `\Device\HarddiskVolume3`. Empty for anything that does not start with a
  ## device name of two components (a DOS path, a bare `\Device`).
  const prefix = "\\Device\\"
  if ntPath.len <= prefix.len or ntPath[0 ..< prefix.len] != prefix: return ""
  var e = prefix.len
  while e < ntPath.len and ntPath[e] != '\\': inc e
  if e == prefix.len: return ""
  ntPath[0 ..< e]

func `==`*(a, b: Place): bool =
  case a.kind
  of spFile:
    case b.kind
    of spFile: a.device == b.device
    else: false
  of spDisk:
    case b.kind
    of spDisk: a.disk == b.disk
    else: false
  of spUnread, spNone: a.kind == b.kind
