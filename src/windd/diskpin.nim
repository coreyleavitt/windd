## The disk identity and the pin (RFC-0002 Identity pin), split from inventory.nim
## so probetypes can carry a pin without importing the inventory (which reaches
## operands, which imports probetypes). Pure data and its comparison.

include "warnings.inc"
include "strict.inc"

import std/strutils

{.push raises: [], tags: [], noSideEffect.}

type
  DiskIdentityKind* = enum
    dikMbr    ## an MBR disk: its 32-bit signature
    dikGpt    ## a GPT disk: its disk GUID
    dikRaw    ## a blank disk: no partition table, so no signature (allowed)

  DiskIdentity* = object
    ## What the partition table says the disk is. A blank disk is its own arm,
    ## not an error and not a zero signature.
    case kind*: DiskIdentityKind
    of dikMbr: signature*: uint32
    of dikGpt: guid*: array[16, byte]   ## as the kernel lays a GUID out in memory
    of dikRaw: discard

  DiskPin* = object
    ## The identity the user confirmed (RFC-0002 Identity pin): the layout
    ## identity, the serial and DISK_GEOMETRY_EX.DiskSize. Read with no access,
    ## so the inventory, the probe and the write handle can each produce one;
    ## `==` is what they are compared with.
    identity*: DiskIdentity
    serial*: string
    size*: int64

  VolumePin* = object
    ## The identity of a volume target (RFC-0002 s13a): the disk it is on and its
    ## one extent there, as IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS answers it on
    ## the volume's handle. Read with no access, so the probe, the inventory
    ## (`VolumeInfo.extents`) and the write handle each produce one; a volume
    ## with more than one extent has no pin (the guard refuses the disk as
    ## spanned or pooled first).
    disk*: int
    off*, len*: int64

type
  ProbedExtentKind* = enum
    peOne      ## the volume has the one extent a write can be pinned to
    peSpanned  ## the volume has more than one extent (a spanned or striped dynamic volume)

  ProbedExtent* = object
    ## What the probe read of a volume's extents when it read the count: the one
    ## extent, or that there are several. A spanned volume is a different answer
    ## from an unread one (the guard refuses the first as spanned and the second
    ## as unread), so it is an arm rather than the absence of a pin.
    case kind*: ProbedExtentKind
    of peOne: pin*: VolumePin
    of peSpanned: count*: int

func `==`*(a, b: DiskIdentity): bool =
  # Both sides are narrowed to their arm, which strictCaseObjects requires.
  case a.kind
  of dikMbr:
    case b.kind
    of dikMbr: a.signature == b.signature
    of dikGpt, dikRaw: false
  of dikGpt:
    case b.kind
    of dikGpt: a.guid == b.guid
    of dikMbr, dikRaw: false
  of dikRaw: b.kind == dikRaw

func isWeak*(p: DiskPin): bool =
  ## Whether the pin holds nothing that tells this disk from another of its size:
  ## no partition table (a blank disk has no signature) and no serial. Two blank
  ## disks of one capacity behind bridges that report no serial pin equal, so a
  ## renumber between them is not caught by the compare. Nothing the Win32 API
  ## offers on such a disk distinguishes it (its model and revision are shared by
  ## clones), so the weakness is said, never papered over with an invented
  ## identity.
  p.identity.kind == dikRaw and p.serial.len == 0

func `==`*(a, b: DiskPin): bool =
  a.identity == b.identity and a.serial == b.serial and a.size == b.size


func guidText(g: array[16, byte]): string =
  ## Data1, Data2 and Data3 are little endian in memory; Data4 is in order.
  func h(g: array[16, byte]; idx: openArray[int]): string =
    result = ""
    for k in idx: result.add toHex(BiggestInt(g[k]), 2).toLowerAscii
  "{" & h(g, [3, 2, 1, 0]) & "-" & h(g, [5, 4]) & "-" & h(g, [7, 6]) & "-" &
    h(g, [8, 9]) & "-" & h(g, [10, 11, 12, 13, 14, 15]) & "}"

func `$`*(i: DiskIdentity): string =
  ## "mbr:cafebabe", "gpt:{GUID}" or "raw", for traces and messages.
  case i.kind
  of dikMbr: "mbr:" & toHex(BiggestInt(i.signature), 8).toLowerAscii
  of dikGpt: "gpt:" & guidText(i.guid)
  of dikRaw: "raw"

func `$`*(p: DiskPin): string =
  $p.identity & "/" & p.serial & "/" & $p.size
