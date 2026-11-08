## An atomic counter that holds on vcc. Nim 2.2.10's std/atomics `fetchAdd`
## (patched Nim too) is broken there: its compare-exchange loop never assigns
## `result`, so it returns 0 whatever the counter held, and never reloads the
## expected value after a failed exchange, so two threads bumping one counter can
## spin for ever. RFC-0002 s14a met both (every match of the holder walk landed
## in slot 0). These two procs reload on every try and return what they saw;
## nothing under src calls `fetchAdd`.

include "warnings.inc"

import std/atomics

{.push raises: [].}

proc tick*(a: var Atomic[int]): int =
  ## `a += 1`, atomically: the value before the increment, which only this call
  ## ever sees, so it serves as a distinct number per caller.
  while true:
    var expected = a.load(moAcquire)
    if a.compareExchange(expected, expected + 1, moAcquireRelease): return expected

proc bump*(a: var Atomic[int]) =
  ## `a += 1`, atomically, the result not needed.
  discard tick(a)
