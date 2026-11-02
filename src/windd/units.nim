## A device's I/O unit: the sector size every transfer is aligned to. A power of
## two from 512 to 64 KiB, holding the BYTE VALUE (no shift) so that each use,
## a `div` or a `mod`, is by the unit itself: a zero unit that slipped past
## `toUnit` raises DivByZeroDefect (exit 6) where it is used, loudly, rather
## than aligning to nothing. Imports nothing from Win32.

include "warnings.inc"
include "strict.inc"

import std/options

{.push raises: [], tags: [].}

type
  Unit* = distinct int

proc `==`*(a, b: Unit): bool {.borrow.}
proc `<`*(a, b: Unit): bool {.borrow.}
proc `==`*(a: Unit; b: int): bool {.borrow.}
proc `<`*(a: Unit; b: int): bool {.borrow.}
proc `<`*(a: int; b: Unit): bool {.borrow.}
proc `div`*(a: int; b: Unit): int {.borrow.}
proc `mod`*(a: int; b: Unit): int {.borrow.}
proc `div`*(a: int64; b: Unit): int64 {.borrow.}
proc `mod`*(a: int64; b: Unit): int64 {.borrow.}
proc min*(a, b: Unit): Unit {.borrow.}
proc max*(a, b: Unit): Unit {.borrow.}

func toUnit*(n: uint32): Option[Unit] =
  ## The only way to make a Unit from a driver's number: a power of two from 512
  ## to 64 KiB. `n - 1` wraps at 0, and the `n >= 512` test comes first.
  if n >= 512 and n <= 65536 and (n and (n - 1)) == 0:
    some(Unit(int(n)))   # 65536 at most
  else:
    none(Unit)
