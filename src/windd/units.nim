## A device's I/O unit: the sector size every transfer is aligned to. A power of
## two from 512 to 64 KiB, holding the BYTE VALUE (no shift) so that each use,
## a `div` or a `mod`, is by the unit itself: a zero unit that slipped past
## `toUnit` raises DivByZeroDefect (exit 6) where it is used, loudly, rather
## than aligning to nothing.
##
## A byte position in one side of a copy: the source or the target. The two are
## different types, so one cannot stand where the other is wanted; the plan's
## named functions and endpoint.nim's issuers are the only places the sides meet.
## Imports nothing from Win32.

include "warnings.inc"
include "strict.inc"

import std/options

{.push raises: [], tags: [], noSideEffect.}

type
  Unit* = distinct int

  Space* = enum spSrc, spDst
  Pos*[S: static Space] = distinct int64

func `==`*(a, b: Unit): bool {.borrow.}
func `<`*(a, b: Unit): bool {.borrow.}
func `==`*(a: Unit; b: int): bool {.borrow.}
func `<`*(a: Unit; b: int): bool {.borrow.}
func `<`*(a: int; b: Unit): bool {.borrow.}
func `div`*(a: int; b: Unit): int {.borrow.}
func `mod`*(a: int; b: Unit): int {.borrow.}
func `div`*(a: int64; b: Unit): int64 {.borrow.}
func `mod`*(a: int64; b: Unit): int64 {.borrow.}
func roundedDown*(cap: int64; unit: Unit): int =
  ## The largest multiple of the unit within cap: the one rounding every
  ## transfer bound shares.
  int(cap div unit * int64(unit))

func min*(a, b: Unit): Unit {.borrow.}
func max*(a, b: Unit): Unit {.borrow.}

# A generic refuses `{.borrow.}` (fact d), so these are bodies. The tag lives in
# the type alone: every one compiles to the int64 operation.
func `+`*[S: static Space](p: Pos[S]; n: int64): Pos[S] {.inline.} = Pos[S](int64(p) + n)
func `-`*[S: static Space](a, b: Pos[S]): int64 {.inline.} = int64(a) - int64(b)
func `mod`*[S: static Space](p: Pos[S]; n: int): int64 {.inline.} = int64(p) mod n
func `==`*[S: static Space](a, b: Pos[S]): bool {.inline.} = int64(a) == int64(b)
func `<`*[S: static Space](a, b: Pos[S]): bool {.inline.} = int64(a) < int64(b)
func `<=`*[S: static Space](a, b: Pos[S]): bool {.inline.} = int64(a) <= int64(b)
func min*[S: static Space](a, b: Pos[S]): Pos[S] {.inline.} = (if a <= b: a else: b)
func max*[S: static Space](a, b: Pos[S]): Pos[S] {.inline.} = (if b <= a: a else: b)
func `$`*[S: static Space](p: Pos[S]): string = $int64(p)

func toUnit*(n: uint32): Option[Unit] =
  ## The only way to make a Unit from a driver's number: a power of two from 512
  ## to 64 KiB. `n - 1` wraps at 0, and the `n >= 512` test comes first.
  if n >= 512 and n <= 65536 and (n and (n - 1)) == 0:
    some(Unit(int(n)))   # 65536 at most
  else:
    none(Unit)
