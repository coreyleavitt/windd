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
      ## for a probe, a source open and a device open.
    case kind*: SetbackKind
    of sbStopped: discard
    of sbFailed: err*: WinddError
    of sbRefused:
      refusal*: Refusal
      endpoint*: string
        ## What the user typed for the side that was refused, which the line names
        ## as `WinddError.endpoint` does: the adapter that refused knows it.
        ## A refusal is of a target, so it is the target's spelling.

proc classOf*(s: Setback): ExitClass =
  ## The class of a setback, a function of the value alone.
  case s.kind
  of sbStopped: ecStopped
  of sbFailed: failureClass(s.err)
  of sbRefused: ecUsage

proc `$`*(s: Setback): string =
  case s.kind
  of sbStopped: interruptedWhileOpening
  of sbFailed: $s.err
  of sbRefused: render(s.refusal, src = s.endpoint, dst = s.endpoint)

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
