## What the probe found an operand to be. Pure data, split from probe.nim so the
## planner-side modules (admit, openplan, trace) name the kinds without
## reaching the Win32 queries that produce them.

import std/options
import identity

{.push raises: [], tags: [].}

type
  ObjectKind* = enum
    ## What the probe found an operand to be (probe.nim); admit.nim's input.
    okFile, okDirectory
    okStorageDevice   ## disk, volume, partition, CD or DVD
    okNull, okPipe, okCharDevice
    okAbsent          ## OPEN_EXISTING failed with file or path not found

  Probed* = object
    kind*: ObjectKind
    deviceType*: uint32          ## FileFsDeviceInformation; 0 for okAbsent
    id*: Option[FileIdentity]    ## probe() on okFile only; none when neither query
                                 ## answers. reclassify leaves it none: the caller
                                 ## has the handle's identity from queryHandleInfo.
