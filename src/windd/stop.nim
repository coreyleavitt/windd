## The stop signal: what Ctrl+C, Ctrl+Break and console close leave behind for
## the code that does the work. One value, so a flag without its wake (or the
## reverse) cannot be passed by mistake: a wait on `wake` ends because `flag`
## is already set, and `flag` alone is enough for a caller that never waits.
##
## This module owns no handler; interrupt.nim produces the process's signal.
## The engine, the CLI and devquery take the value and import nothing from the
## handler, so tests build their own with `initStop` and drive it by hand.

import std/atomics
import endpoint, errors

const
  errOperationAborted = 995'u32   # ERROR_OPERATION_ABORTED
  statusCancelled = 0xC0000120'u32
    # STATUS_CANCELLED, as an Nt query returns it, read as the code it compares to

type
  StopSignal* = object
    flag: ptr Atomic[bool]   # nil: no stop can ever be requested
    wake: Waitable           # a manual-reset event set after the flag, or nil

  Stopped* = object
    ## A stop is not an error: it carries nothing, because the code that asked
    ## already knows where it was.

  Answer*[T] = Result[T, Stopped]
    ## What a wait or a question comes back with: the answer, or the stop. A
    ## question the device simply does not answer is an answer (none, or the
    ## documented fallback), never an error.

  Asked*[T] = Answer[Result[T, WinddError]]
    ## A call with three outcomes: the value, the stop, or its own failure, so a
    ## stop cannot be mistaken for a failure. `?` does not cross the inner Result
    ## (it converts only to the same error type), so: `?` peels the stop where a
    ## failure is an answer, `through` passes both where a failure propagates,
    ## and `failed` and `answered` build the two inner outcomes.

template failed*(e: untyped): untyped =
  ## The call's own failure, in a proc that returns the three outcomes.
  typeof(result).ok(typeof(result.get).err(e))

template answered*(v: untyped): untyped =
  ## The call's value, in a proc that returns the three outcomes.
  typeof(result).ok(typeof(result.get).ok(v))

template answered*(): untyped =
  typeof(result).ok(typeof(result.get).ok())

template through*(a: untyped): untyped =
  ## The value of `a`; a stop or a failure returns from the proc as itself. The
  ## failure types must match: a caller with its own converts after a `?`.
  let asked = a
  if asked.isErr: return err(typeof(result), asked.error)
  if asked.get.isErr: return failed(asked.get.error)
  asked.get.get

proc noStop*(): StopSignal = StopSignal()
  ## No interrupt: `stopped` is always false and nothing wakes a wait.

proc initStop*(flag: ptr Atomic[bool]; wake: Waitable = Waitable(nil)): StopSignal =
  ## The flag must outlive the signal. The wake, when given, is set only after
  ## the flag is, so a wait that ends on it finds `stopped` true.
  doAssert flag != nil, "initStop: a stop signal needs its flag"
  StopSignal(flag: flag, wake: wake)

proc stopped*(s: StopSignal): bool =
  s.flag != nil and s.flag[].load()

proc waitable*(s: StopSignal): Waitable = s.wake
  ## What a multi-wait adds to wake on a stop; nil when nothing can wake it.

proc hasWake*(s: StopSignal): bool = pointer(s.wake) != nil
  ## Whether a wait can be woken by a stop (false for `noStop`, or a flag alone).

proc aborted*(code: uint32): bool =
  ## What a cancelled call comes back with, by its code alone: 995, or the raw
  ## STATUS_CANCELLED of an Nt query. For a wait that already knows who asked.
  code == errOperationAborted or code == statusCancelled

proc aborted*(s: StopSignal; code: uint32): bool =
  ## A call came back cancelled while the stop is set: the stop's own cancel
  ## (CancelSynchronousIo, CancelIoEx) is the only thing that asks for one.
  s.stopped and aborted(code)
