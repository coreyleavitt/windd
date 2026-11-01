## The value types an endpoint is described by: its geometry, what it can do,
## and everything it was when it opened. Pure data, split from endpoint.nim so
## the planner-side modules (plan, admit, openplan, nobuf, trace) name them
## without the method machinery or the Io transfer record.

include "warnings.inc"
include "strict.inc"

import std/options
import errors, identity
export errors, identity

{.push raises: [], tags: [].}

type
  Cap* = enum cRead, cWrite, cResize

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
