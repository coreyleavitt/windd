## The admission decision: which opener runs for an operand, or why none does.
## Pure: it reads what the spelling says (spelling.nim's SpecKind) and what the
## probe found (probetypes.nim's ObjectKind), and returns the role's route or the one
## canonical Refusal. The CLI opens, prints and exits; it decides nothing here.

include "warnings.inc"
include "strict.inc"

import std/options
import vendor/results
import devdesc, errors, probetypes, refusal, spelling

{.push raises: [], tags: [], noSideEffect.}

type
  SrcRoute* = enum
    srFile      ## openFile: a file, present or yet to be created
    srDevice    ## openDevice: a disk or volume, read-only
  DstKind* = enum
    dsNull      ## the null endpoint
    dsFile      ## openFile: a file, present or yet to be created
    dsDisk      ## the device write session (RFC-0002): a disk, by the probe's
                ## device number and pin, which the guard judges
  DstRoute* = object
    case kind*: DstKind
    of dsNull, dsDisk: discard
    of dsFile:
      pin*: TargetPin   ## what the probe saw, which the open is held to

func volumeTargetRefusal(): Refusal =
  ## A volume as the target, by its spelling (vol:X) or by the probe's device
  ## number (a partition of a disk behind a path spelling): RFC-0002 s13a writes
  ## volumes, and s13b retires this.
  aboutSide(Why(kind: wFeature, feature: fVolumeTarget), rDst)

func streamsRefusal(role: Role): Refusal =
  aboutSide(Why(kind: wFeature, feature: fPipe), role)

func admitSource*(probed: ObjectKind): Result[SrcRoute, Refusal] =
  ## A refusal is about the source, which `render` names by the spelling the user
  ## typed. The spelling does not matter to a source: the probe decides.
  case probed
  of obFile, obAbsent: ok(srFile)   # an absent source fails to open, exit 2
  of obStorageDevice: ok(srDevice)
  of obNull: err(aboutSide(Why(kind: wNulSource), rSrc))
  of obDirectory: err(aboutSide(Why(kind: wSourceDirectory), rSrc))
  of obPipe, obCharDevice: err(streamsRefusal(rSrc))

func admitTarget*(probed: Probed; spec: SpecKind): Result[DstRoute, Refusal] =
  ## The decision on a target, by what its probe found and, for a storage device,
  ## what the spelling claimed. A disk (disk:N, or a path whose device number is
  ## a whole disk's, or one with no device number at all, which the guard then
  ## refuses as unread) takes the disk route; a volume (vol:X, or a path whose
  ## device number names a partition) is refused until RFC-0002 s13b. An absent
  ## device spelling never reaches here: its probe fails (exit 2).
  case probed.kind
  of obFile: ok(DstRoute(kind: dsFile, pin: targetPin(probed.id)))
  of obAbsent: ok(DstRoute(kind: dsFile, pin: TargetPin(seen: pkAbsent)))
  of obNull: ok(DstRoute(kind: dsNull))
  of obStorageDevice:
    case spec
    of esVolume: err(volumeTargetRefusal())
    of esDisk: ok(DstRoute(kind: dsDisk))
    of esPath:
      if probed.deviceNumber.isSome and isVolumeNumber(probed.deviceNumber.get):
        err(volumeTargetRefusal())
      else: ok(DstRoute(kind: dsDisk))
  of obDirectory: err(aboutSide(Why(kind: wTargetDirectory), rDst))
  of obPipe, obCharDevice: err(streamsRefusal(rDst))
