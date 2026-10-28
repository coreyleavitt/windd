## The admission decision: which opener runs for an operand, or why none does.
## Pure: it reads what the spelling says (spelling.nim's Hint) and what the
## probe found (endpoint.nim's ObjectKind), and returns the role's route or the one
## canonical Refusal. The CLI opens, prints and exits; it decides nothing here.

import std/options
import vendor/results
import endpoint, errors, spelling

type
  SrcRoute* = enum
    srFile      ## openFile: a file, present or yet to be created
    srDevice    ## openDevice: a disk or volume, read-only
  DstRoute* = enum
    dsFile      ## openFile: a file, present or yet to be created
    dsNull      ## the null endpoint

proc deviceTarget(spelling: string): string =
  "device targets are not supported (planned: RFC-0002, safe device writes): " & spelling

proc refusedBySpelling*(hint: Hint): bool =
  ## disk:N and vol:X are devices by their spelling, so as a target the
  ## spelling alone refuses them: the caller need not wait for a probe (it
  ## reports the refusal before it probes the source). admitTarget is where
  ## that is decided; this only says whether the probe can matter.
  hint != hkPath

proc streamsRefusal(spelling: string): Refusal =
  Refusal(msg: "pipes and character devices are not supported " &
               "(planned: RFC-0006, streams): " & spelling)

proc admitSource*(spelling: string; probed: ObjectKind): Result[SrcRoute, Refusal] =
  ## `spelling` is what the user typed; refusals name it. The hint does not
  ## matter to a source: the probe decides.
  case probed
  of okFile, okAbsent: ok(srFile)   # an absent source fails to open, exit 2
  of okStorageDevice: ok(srDevice)
  of okNull: err(Refusal(msg: "nul is not a source: " & spelling))
  of okDirectory: err(Refusal(msg: "source is a directory: " & spelling))
  of okPipe, okCharDevice: err(streamsRefusal(spelling))

proc admitTarget*(spelling: string; hint: Hint;
                  probed: Option[ObjectKind]): Result[DstRoute, Refusal] =
  ## The one decision on a target, and the only place a device target is
  ## refused. `probed` is what the probe found, or none where no probe result
  ## exists to consult: only for a spelling `refusedBySpelling` (a probe taken
  ## for the trace may have failed, and cannot change the refusal). A path
  ## spelling must come with its probe.
  if refusedBySpelling(hint):
    return err(Refusal(msg: deviceTarget(spelling)))
  doAssert probed.isSome, "admitTarget: a path target is decided by its probe"
  case probed.get
  of okFile, okAbsent: ok(dsFile)
  of okNull: ok(dsNull)
  of okStorageDevice: err(Refusal(msg: deviceTarget(spelling)))
  of okDirectory: err(Refusal(msg: "target is a directory: " & spelling))
  of okPipe, okCharDevice: err(streamsRefusal(spelling))
