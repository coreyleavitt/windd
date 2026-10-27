## The admission decision: which opener runs for an operand, or why none does.
## Pure: it reads what the spelling says (spelling.nim's Hint) and what the
## probe found (endpoint.nim's ObjectKind), and returns a Route or the one
## canonical Refusal. The CLI opens, prints and exits; it decides nothing here.

import std/options
import vendor/results
import endpoint, errors, spelling

type
  Route* = enum
    rtFile      ## openFile: a file, present or yet to be created
    rtDevice    ## openDevice: a disk or volume, read-only (sources only)
    rtNull      ## the null endpoint (targets only)

proc deviceTarget(spelling: string): string =
  "device targets are not supported (planned: RFC-0002, safe device writes): " & spelling

proc spellingRefusal*(role: Role; spelling: string; hint: Hint): Option[Refusal] =
  ## The part of the decision the spelling alone settles: disk:N and vol:X are
  ## devices, so as a target they are refused before the source is even
  ## probed. Only the target role has such a refusal.
  if role == rDst and hint != hkPath:
    some(Refusal(msg: deviceTarget(spelling)))
  else:
    none(Refusal)

proc admit*(role: Role; spelling: string; hint: Hint;
            probed: ObjectKind): Result[Route, Refusal] =
  ## `spelling` is what the user typed for this side; refusals name it.
  let r = spellingRefusal(role, spelling, hint)
  if r.isSome: return err(r.get)
  let streams = Refusal(msg: "pipes and character devices are not supported " &
                             "(planned: RFC-0006, streams): " & spelling)
  case role
  of rSrc:
    case probed
    of okFile, okAbsent: ok(rtFile)   # an absent source fails to open, exit 2
    of okStorageDevice: ok(rtDevice)
    of okNull: err(Refusal(msg: "nul is not a source: " & spelling))
    of okDirectory: err(Refusal(msg: "source is a directory: " & spelling))
    of okPipe, okCharDevice: err(streams)
  of rDst:
    case probed
    of okFile, okAbsent: ok(rtFile)
    of okNull: ok(rtNull)
    of okStorageDevice: err(Refusal(msg: deviceTarget(spelling)))
    of okDirectory: err(Refusal(msg: "target is a directory: " & spelling))
    of okPipe, okCharDevice: err(streams)
