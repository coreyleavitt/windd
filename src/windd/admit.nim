## The admission decision: which opener runs for an operand, or why none does.
## Pure: it reads what the spelling says (spelling.nim's SpecKind) and what the
## probe found (probetypes.nim's ObjectKind), and returns the role's route or the one
## canonical Refusal. The CLI opens, prints and exits; it decides nothing here.

include "warnings.inc"
include "strict.inc"

import vendor/results
import probetypes, refusal, spelling

{.push raises: [], tags: [], noSideEffect.}

type
  SrcRoute* = enum
    srFile      ## openFile: a file, present or yet to be created
    srDevice    ## openDevice: a disk or volume, read-only
  DstKind* = enum
    dsNull      ## the null endpoint
    dsFile      ## openFile: a file, present or yet to be created
  DstRoute* = object
    case kind*: DstKind
    of dsNull: discard
    of dsFile:
      pin*: TargetPin   ## what the probe saw, which the open is held to

func refusedBySpelling*(kind: SpecKind): bool =
  ## disk:N and vol:X are devices by their spelling, so as a target the
  ## spelling alone refuses them: the caller need not wait for a probe (it
  ## reports the refusal before it probes the source, with
  ## `deviceTargetRefusal`). A path spelling is decided by its probe.
  kind != esPath

func deviceTargetRefusal*(spelling: string): Refusal =
  ## The refusal of a target a disk: or vol: spelling names, whatever a probe
  ## found: no probe result is needed or consulted.
  refusal(Why(kind: wFeature, feature: fDeviceTarget, operand: spelling))

func streamsRefusal(spelling: string): Refusal =
  refusal(Why(kind: wFeature, feature: fPipe, operand: spelling))

func admitSource*(spelling: string; probed: ObjectKind): Result[SrcRoute, Refusal] =
  ## `spelling` is what the user typed; refusals name it. The spelling does not
  ## matter to a source: the probe decides.
  case probed
  of obFile, obAbsent: ok(srFile)   # an absent source fails to open, exit 2
  of obStorageDevice: ok(srDevice)
  of obNull: err(refusal(Why(kind: wNulSource, spelling: spelling)))
  of obDirectory: err(refusal(Why(kind: wSourceDirectory, spelling: spelling)))
  of obPipe, obCharDevice: err(streamsRefusal(spelling))

func admitTarget*(spelling: string; probed: Probed): Result[DstRoute, Refusal] =
  ## The decision on a path-spelled target, by what its probe found (a
  ## spelling `refusedBySpelling` never reaches here: it has
  ## `deviceTargetRefusal`). A device behind a path spelling is refused with
  ## the same text.
  case probed.kind
  of obFile: ok(DstRoute(kind: dsFile, pin: targetPin(probed.id)))
  of obAbsent: ok(DstRoute(kind: dsFile, pin: TargetPin(seen: pkAbsent)))
  of obNull: ok(DstRoute(kind: dsNull))
  of obStorageDevice: err(deviceTargetRefusal(spelling))
  of obDirectory: err(refusal(Why(kind: wTargetDirectory, spelling: spelling)))
  of obPipe, obCharDevice: err(streamsRefusal(spelling))
