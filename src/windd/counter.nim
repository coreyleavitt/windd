## Atomics that hold on vcc. Nim 2.2.10's std/atomics `fetchAdd`
## (patched Nim too) is broken there: its compare-exchange loop never assigns
## `result`, so it returns 0 whatever the counter held, and never reloads the
## expected value after a failed exchange, so two threads bumping one counter can
## spin for ever. RFC-0002 s14a met both (every match of the holder walk landed
## in slot 0). These two procs reload on every try and return what they saw.
##
## `exchange` is broken there too, for every element narrower than 8 bytes: std's
## vcc `exchange` is `interlockedExchange(addr(location.value), cast[int64](desired))`
## (lib/pure/concurrency/atomics.nim, Nim v2.2.10, line 256), which picks the 64-bit
## overload whatever the field's size, so exchanging an `Atomic[bool]`, an enum or an
## int32 reads and writes 8 bytes at the field and clobbers its neighbours.
## (`load`, `store` and `compareExchange` size the intrinsic by `nonAtomicType` and
## are right.) The `exchange` here is a compare-exchange loop at the field's own width.
## A module that exchanges imports `std/atomics except exchange` and this module: with
## both in scope the call is ambiguous, which the compiler refuses.

include "warnings.inc"

import std/atomics

{.push raises: [].}

proc exchange*[T: bool | enum | SomeInteger](
    a: var Atomic[T]; desired: T;
    order: MemoryOrder = moSequentiallyConsistent): T {.inline.} =
  ## `a = desired`, atomically: the value before, at the field's own width. A
  ## compare-exchange loop that reloads on every try (a failed vcc exchange does
  ## not update `expected`).
  while true:
    var expected = a.load(moAcquire)
    if a.compareExchange(expected, desired, order, moAcquire): return expected

proc tick*(a: var Atomic[int]): int =
  ## `a += 1`, atomically: the value before the increment, which only this call
  ## ever sees, so it serves as a distinct number per caller.
  while true:
    var expected = a.load(moAcquire)
    if a.compareExchange(expected, expected + 1, moAcquireRelease): return expected

proc bump*(a: var Atomic[int]) =
  ## `a += 1`, atomically, the result not needed.
  discard tick(a)
