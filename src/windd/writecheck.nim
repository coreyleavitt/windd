## The decisions of a device write session (RFC-0002 s8b), apart from making the
## calls: whether the write handle still names what the guard cleared (the pin
## and the extent, step 2; the re-enumerated volumes, step 5), and the words the
## session says (the locked line, the holders hint and trace, the update
## warning). Pure: devicewrite.nim reads the handle and calls these on what it
## read, so each decision is tested on data.

include "warnings.inc"
include "strict.inc"

import std/[algorithm, options, sequtils, strutils]
import diskpin, errors, guard, holderwords, inventory, outcome, trace

{.push raises: [], tags: [], noSideEffect.}

type
  Finished* = object
    ## How the session ended once the copy had started: the engine's outcome, the
    ## flush's error (cli's `copyClass` classes it with the ending) and the
    ## update's failure, which is a warning line and exit 0.
    outcome*: Outcome
    flush*: Option[WinddError]
    updateFailed*: Option[Cause]

func volumeExtentMatches*(got: VolumePin; c: Clearance): bool =
  ## Step 2 of a volume target: whether the extent read on the write handle is
  ## the one the guard cleared (the volume itself has not moved). A disk
  ## clearance has no extent, so nothing matches it.
  case c.kind
  of ckVolume: got == c.extent
  of ckDisk: false

func diskPinMatches*(got: DiskPin; c: Clearance): bool =
  ## Step 2: whether the pin read for the write is the one the guard cleared
  ## (the disk under the handle is the one confirmed). Not a match is
  ## `wTargetChanged`.
  got == c.pin

func stillConfirmed*(now: openArray[VolumeInfo]; c: Clearance): bool =
  ## Whether the volumes enumerated once the locks are held are the ones
  ## confirmed. A disk target: the same GUID set, exactly (`guids`). A volume
  ## target: a volume with the confirmed GUID path still sits at the confirmed
  ## extent (another volume at that extent, or the GUID gone or moved, is a
  ## change); the disk's other volumes are not this write's.
  case c.kind
  of ckDisk:
    var found: seq[string] = @[]
    for v in now: found.add v.guidPath
    return sorted(found) == guids(c.volumes)
  of ckVolume: discard
  let e = c.extent
  for v in now:
    if v.guidPath == c.member.guidPath:
      return v.extents == @[(disk: e.disk, off: e.off, len: e.len)]
  false

# ---- the words -----------------------------------------------------------------

func lockedLine*(s: VolumeSet): string =
  ## `locked and dismounted E:, F: on disk N`: each member by `memberWord`.
  ## Empty for a set with no member.
  if s.members.len == 0: return ""
  "locked and dismounted " & s.members.mapIt(memberWord(it)).join(", ") & " on disk " & $s.disk

func withHolders*(e: WinddError; busy: VolumeMember; r: HoldersReport): WinddError =
  ## The busy-exhausted lock error with the walk's words as its hint (after the
  ## code): `locking target \?\Volume{G}\: Access is denied (error 5); E: is in
  ## use; held by: pwsh.exe (51000) \Device\HarddiskVolume4\held.bin; ...`.
  result = e
  result.hint = inUseWords(memberWord(busy), r)

func holdersEvent*(busy: VolumeMember; r: HoldersReport): TraceEvent =
  ## The `holders` trace line of the walk's report, for the busy member.
  TraceEvent(kind: teHolders, holdersVol: busy.guidPath, found: r.holders.len,
             uninspectable: r.uninspectable.len, stalled: r.stalled, visited: r.visited,
             named: r.named)

func writtenAndFlushed*(f: Finished): bool =
  ## Whether the session may say the disk was written and flushed: the copy
  ## ran to its end and the flush was good.
  f.outcome.ending.kind == ekEnded and f.flush.isNone

func updateFailedLine*(disk: int; c: Cause; wroteAndFlushed: bool): string =
  ## The warning when IOCTL_DISK_UPDATE_PROPERTIES failed (a warning, never an
  ## exit class; printed under every status=). After a good write and flush
  ## (`writtenAndFlushed`) it says so; otherwise it claims neither, only that
  ## Windows did not re-read the partition table.
  let how = " (" & $c & "): unplug and replug it, or for a fixed disk run Update-HostStorageCache"
  if wroteAndFlushed:
    "warning: disk " & $disk & " was written and flushed, but Windows did not re-read its " &
      "partition table" & how
  else:
    "warning: Windows did not re-read disk " & $disk & "'s partition table" & how &
      " before using it"
