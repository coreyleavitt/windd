## What the probe found an operand to be, and what a target's open takes from
## that and from conv=. Pure data, split from probe.nim so the planner-side
## modules (admit, operands, openplan, trace) name the kinds without reaching
## the Win32 queries that produce them.

include "warnings.inc"
include "strict.inc"

import std/options
import diskpin, identity
from win32types import DeviceNumber

{.push raises: [], tags: [], noSideEffect.}

type
  ObjectKind* = enum
    ## What the probe found an operand to be (probe.nim); admit.nim's input. The
    ## string is the word the `probe` trace line carries (RFC-0001 Trace). The
    ## `ob` prefix keeps the members clear of `ok`, the Result constructor.
    obFile = "file"
    obDirectory = "directory"
    obStorageDevice = "device"   ## disk, volume, partition, CD or DVD
    obNull = "null"
    obPipe = "pipe"
    obCharDevice = "char"
    obAbsent = "absent"          ## OPEN_EXISTING failed with file or path not found

  Probed* = object
    kind*: ObjectKind
    deviceType*: uint32          ## FileFsDeviceInformation; 0 for obAbsent
    id*: Option[FileIdentity]    ## probe() on obFile only; none when neither query
                                 ## answers. reclassify leaves it none: the caller
                                 ## has the handle's identity from queryHandleInfo.
    deviceNumber*: Option[DeviceNumber]  ## obStorageDevice only (IOCTL_STORAGE_GET_DEVICE_NUMBER, caAny on the
                                 ## probe handle); none when unread, never a refusal here: the guard refuses.
    pin*: Option[DiskPin]        ## obStorageDevice on a disk's device number only, read as the write
                                 ## session reads it (devquery.readDiskPin): on the probe handle for a
                                 ## whole disk, through a zero-access open of the disk for a volume
                                 ## (RFC-0002 s13a); none when any part was unread.
    extent*: Option[ProbedExtent] ## obStorageDevice on a volume only (a disk type with a partition
                                 ## number): its one extent, or that it has several
                                 ## (devquery.readVolumeExtent); none when unread.

  TargetKind* = enum
    ## What a device write targets: the one fact admit, the guard and the write
    ## plan share.
    tkDisk     ## the whole disk: disk:N, or a path whose device number is a disk's
    tkVolume   ## one volume of a disk: vol:X, or a path whose device number is a partition's

  TargetDisposition* = enum
    tdAlways      ## the default and conv=notrunc
    tdCreateNew   ## conv=excl: an existing target fails
    tdExisting    ## conv=nocreat: an absent target fails

  PinKind* = enum
    pkAbsent        ## the probe found nothing at the leaf
    pkIdentified    ## the probe found a file and read its identity
    pkUnidentified  ## the probe found a file and could not read its identity

  TargetPin* = object
    ## What the probe saw of a target, narrowed to what the open can use.
    case seen*: PinKind
    of pkAbsent, pkUnidentified: discard
    of pkIdentified:
      id*: FileIdentity    ## the file the open must turn out to be

func targetPin*(id: Option[FileIdentity]): TargetPin =
  ## What the probe saw of a file at the leaf. Total: whether a file that could
  ## not be identified may be opened is the plan's decision, which knows the
  ## disposition.
  if id.isSome: TargetPin(seen: pkIdentified, id: id.get)
  else: TargetPin(seen: pkUnidentified)
