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

const errOperationAborted = 995'u32   # ERROR_OPERATION_ABORTED

type
  StopSignal* = object
    flag: ptr Atomic[bool]   # nil: no stop can ever be requested
    wake: Waitable           # a manual-reset event set after the flag, or nil

  Stopped* = object
    ## A stop is not an error: it carries nothing, because the code that asked
    ## already knows where it was.

  Answer*[T] = Result[T, Stopped]
    ## What a wait or a question comes back with: the answer, or the stop.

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

proc cancelledByStop*(s: StopSignal; code: uint32): bool =
  ## A call inside the cancellable region came back cancelled (995, or the Win32
  ## code of STATUS_CANCELLED) while the stop is set: the stop's own cancel
  ## (CancelSynchronousIo, CancelIoEx) is the only thing that asks for one.
  s.stopped and code == errOperationAborted

proc observed*(s: StopSignal; e: WinddError): WinddError =
  ## The one conversion for the pre-copy region's failures, applied where the
  ## region's calls come back (probe, openFile, openDevice): an open-class
  ## error cancelled while the stop is set is a stop. Writes and allocations
  ## are never cancelled, so a 995 there stays an ordinary error.
  if e.kind == ekIo and e.op == opOpen and s.cancelledByStop(e.code):
    stoppedAt(e.role, e.endpoint)
  else:
    e
