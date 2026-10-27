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

proc spellingRefusal*(spelling: string; hint: Hint): Option[Refusal] =
  ## The target's decision the spelling alone settles: disk:N and vol:X are
  ## devices, so as a target they are refused before the source is even
  ## probed. The one place this is decided; admitTarget does not repeat it.
  if hint != hkPath:
    some(Refusal(msg: deviceTarget(spelling)))
  else:
    none(Refusal)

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

proc admitTarget*(spelling: string; probed: ObjectKind): Result[DstRoute, Refusal] =
  ## The probe's half of the target decision; `spellingRefusal` is the
  ## spelling's half, taken first by the caller.
  case probed
  of okFile, okAbsent: ok(dsFile)
  of okNull: ok(dsNull)
  of okStorageDevice: err(Refusal(msg: deviceTarget(spelling)))
  of okDirectory: err(Refusal(msg: "target is a directory: " & spelling))
  of okPipe, okCharDevice: err(streamsRefusal(spelling))
