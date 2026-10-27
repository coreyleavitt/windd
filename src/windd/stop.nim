## The stop signal: what Ctrl+C, Ctrl+Break and console close leave behind for
## the code that does the work. One value, so a flag without its wake (or the
## reverse) cannot be passed by mistake: a wait on `wake` ends because `flag`
## is already set, and `flag` alone is enough for a caller that never waits.
##
## This module owns no handler; interrupt.nim produces the process's signal.
## The engine, the CLI and devquery take the value and import nothing from the
## handler, so tests build their own with `initStop` and drive it by hand.

import std/atomics
import endpoint

type
  StopSignal* = object
    flag: ptr Atomic[bool]   # nil: no stop can ever be requested
    wake: Waitable           # a manual-reset event set after the flag, or nil

proc noStop*(): StopSignal = StopSignal()
  ## No interrupt: `stopped` is always false and nothing wakes a wait.

proc initStop*(flag: ptr Atomic[bool]; wake: Waitable = Waitable(nil)): StopSignal =
  ## The flag must outlive the signal. The wake, when given, is set only after
  ## the flag is, so a wait that ends on it finds `stopped` true.
  doAssert flag != nil, "initStop: a wake needs its flag"
  StopSignal(flag: flag, wake: wake)

proc stopped*(s: StopSignal): bool =
  s.flag != nil and s.flag[].load()

proc waitable*(s: StopSignal): Waitable = s.wake
  ## What a multi-wait adds to wake on a stop; nil when nothing can wake it.

proc hasWake*(s: StopSignal): bool = pointer(s.wake) != nil
  ## Whether a wait can be woken by a stop (false for `noStop`, or a flag alone).
