## What the pre-copy phase comes back with when it does not come back with a
## value: the stop, or a failure. A stop is not an error, so `WinddError` has no
## way to say one; inside the adapters it is `Stopped`, beside the failure
## (stop.nim's `Asked`), and it becomes `sbStopped` here, once, at each adapter's
## exit.

include "warnings.inc"

import vendor/results
import errors, stop

{.push raises: [].}

type
  SetbackKind* = enum
    sbStopped   ## the stop request ended it: an interrupt, not a failure
    sbFailed    ## it failed on its own, or was refused: `err` says how

  Setback* = object
    created*: bool
      ## A handle of this open had created the file before it ended, in either
      ## of the two opens (an unbuffered one that created it and was then
      ## refused, whose buffered reopen then failed, still created it). False
      ## for a probe, a source open and a device open.
    case kind*: SetbackKind
    of sbStopped: discard
    of sbFailed: err*: WinddError

proc classOf*(s: Setback): ExitClass =
  ## The class of a setback, a function of the value alone.
  case s.kind
  of sbStopped: ecStopped
  of sbFailed: failureClass(s.err)

proc `$`*(s: Setback): string =
  case s.kind
  of sbStopped: interruptedWhileOpening
  of sbFailed: $s.err

proc setback*[T](a: Asked[T]; stop: StopSignal; created = false): Result[T, Setback] =
  ## The one conversion, at an adapter's exit. A failure of an open-class call
  ## that came back cancelled under the stop is also the stop: the synchronous
  ## calls (CreateFileW, a storage query) never pass through the question layer,
  ## and CancelSynchronousIo is what ends them. Writes and allocations are never
  ## cancelled, so a 995 there stays an ordinary error.
  if a.isErr:
    return Result[T, Setback].err(Setback(created: created, kind: sbStopped))
  if a.get.isOk:
    return Result[T, Setback].ok(a.get.get)
  let e = a.get.error
  if e.kind == ekIo and e.op == opOpen and stop.aborted(e.cause):
    Result[T, Setback].err(Setback(created: created, kind: sbStopped))
  else:
    Result[T, Setback].err(Setback(created: created, kind: sbFailed, err: e))
