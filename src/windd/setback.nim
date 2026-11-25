## What the pre-copy phase comes back with when it does not come back with a
## value: the stop, a failure, or a refusal. A stop is not an error, so
## `WinddError` has no way to say one; inside the adapters it is `Stopped`, beside
## the failure (stop.nim's `Asked`), and it becomes `sbStopped` here, once, at each
## adapter's exit. A refusal is not an error either: no call failed, so it has no
## operation or cause, and no code a stop could be mistaken for.

include "warnings.inc"

import vendor/results
import errors, refusal, stop

{.push raises: [].}

type
  SetbackKind* = enum
    sbStopped   ## the stop request ended it: an interrupt, not a failure
    sbFailed    ## it failed on its own: `err` says how
    sbRefused   ## windd will not open this target, and nothing was written:
                ## `refusal` is the reason; the line is `render` of it

  Setback* = object
    created*: bool
      ## A handle of this open had created the file before it ended, in either
      ## of the two opens (an unbuffered one that created it and was then
      ## refused, whose buffered reopen then failed, still created it). False
      ## for a probe and a source open. The resolve step's refusal
      ## (`resolveShape`) carries the target's own `facts.created`, on either
      ## target, so this is the one reading of it; a device open creates
      ## nothing, so it is false there.
    case kind*: SetbackKind
    of sbStopped: discard
    of sbFailed: err*: WinddError
    of sbRefused:
      refusal*: Refusal

proc classOf*(s: Setback): ExitClass =
  ## The class of a setback, a function of the value alone.
  case s.kind
  of sbStopped: ecStopped
  of sbFailed: failureClass(s.err)
  of sbRefused: ecUsage

func `$`*(s: Setback): string {.error: "a setback names its operand: render(s, spellings)".}
  ## The generic object `$` would print the fields; a setback has words only with the
  ## operands' spellings.

proc render*(s: Setback; spellings: Spellings): string =
  ## The setback in words. A refusal names its operand by the spelling the caller
  ## gives for its side, as `render` of a `Refusal` does; a setback carries none.
  case s.kind
  of sbStopped: interruptedWhileOpening
  of sbFailed: $s.err
  of sbRefused: render(s.refusal, spellings)

proc setbackOf*(e: WinddError; stop: StopSignal; created = false): Setback =
  ## A failed call, at an adapter's exit. A failure of an open-class call that
  ## came back cancelled under the stop is also the stop: the synchronous calls
  ## (CreateFileW, a storage query) never pass through the question layer, and
  ## CancelSynchronousIo is what ends them. Writes and allocations are never
  ## cancelled, so a 995 there stays an ordinary error.
  if e.op == opOpen and stop.aborted(e.cause):
    Setback(created: created, kind: sbStopped)
  else:
    Setback(created: created, kind: sbFailed, err: e)

proc setback*[T](a: Asked[T]; stop: StopSignal; created = false): Result[T, Setback] =
  ## The one conversion, at an adapter's exit.
  if a.isErr:
    return Result[T, Setback].err(Setback(created: created, kind: sbStopped))
  if a.get.isOk:
    return Result[T, Setback].ok(a.get.get)
  Result[T, Setback].err(setbackOf(a.get.error, stop, created))
