## The admission decision: which opener runs for an operand, or why none does.
## Pure: it reads what the spelling says (spelling.nim's SpecKind) and what the
## probe found (probetypes.nim's ObjectKind), and returns the role's route or the one
## canonical Refusal. The CLI opens, prints and exits; it decides nothing here.

include "warnings.inc"
include "strict.inc"

import vendor/results
import errors, openinfo, probetypes, spelling

{.push raises: [], tags: [].}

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

func deviceTarget(spelling: string): string =
  "device targets are not supported (planned: RFC-0002, safe device writes): " & spelling

func refusedBySpelling*(kind: SpecKind): bool =
  ## disk:N and vol:X are devices by their spelling, so as a target the
  ## spelling alone refuses them: the caller need not wait for a probe (it
  ## reports the refusal before it probes the source, with
  ## `deviceTargetRefusal`). A path spelling is decided by its probe.
  kind != esPath

func deviceTargetRefusal*(spelling: string): Refusal =
  ## The refusal of a target a disk: or vol: spelling names, whatever a probe
  ## found: no probe result is needed or consulted.
  Refusal(msg: deviceTarget(spelling))

func streamsRefusal(spelling: string): Refusal =
  Refusal(msg: "pipes and character devices are not supported " &
               "(planned: RFC-0006, streams): " & spelling)

func admitSource*(spelling: string; probed: ObjectKind): Result[SrcRoute, Refusal] =
  ## `spelling` is what the user typed; refusals name it. The spelling does not
  ## matter to a source: the probe decides.
  case probed
  of okFile, okAbsent: ok(srFile)   # an absent source fails to open, exit 2
  of okStorageDevice: ok(srDevice)
  of okNull: err(Refusal(msg: "nul is not a source: " & spelling))
  of okDirectory: err(Refusal(msg: "source is a directory: " & spelling))
  of okPipe, okCharDevice: err(streamsRefusal(spelling))

func admitTarget*(spelling: string; probed: Probed): Result[DstRoute, Refusal] =
  ## The decision on a path-spelled target, by what its probe found (a
  ## spelling `refusedBySpelling` never reaches here: it has
  ## `deviceTargetRefusal`). A device behind a path spelling is refused with
  ## the same text.
  case probed.kind
  of okFile: ok(DstRoute(kind: dsFile, pin: targetPin(probed.id)))
  of okAbsent: ok(DstRoute(kind: dsFile, pin: TargetPin(seen: pkAbsent)))
  of okNull: ok(DstRoute(kind: dsNull))
  of okStorageDevice: err(Refusal(msg: deviceTarget(spelling)))
  of okDirectory: err(Refusal(msg: "target is a directory: " & spelling))
  of okPipe, okCharDevice: err(streamsRefusal(spelling))
