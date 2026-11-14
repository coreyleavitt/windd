## A device's I/O unit: the sector size every transfer is aligned to. A power of
## two from 512 to 64 KiB, holding the BYTE VALUE (no shift) so that each use,
## a `div` or a `mod`, is by the unit itself. The type is a range over
## 512..65536, so a made Unit is never zero: a constant outside it does not
## compile and a computed one raises RangeDefect (exit 6) where it is made.
## Only an unset Unit field (the type's default) is zero, and a `div` by it
## raises DivByZeroDefect where it is used, loudly, rather than aligning to
## nothing.
##
## A byte position in one side of a copy: the source or the target. The two are
## different types, so one cannot stand where the other is wanted; the plan's
## named functions and endpoint.nim's issuers are the only places the sides meet.
## Imports nothing from Win32.

include "warnings.inc"
include "strict.inc"

import std/options
import role
export Role

{.push raises: [], tags: [], noSideEffect.}

type
  Unit* = distinct range[512 .. 65536]

  Pos*[R: static Role] = distinct int64

const defaultUnit* = Unit(512)
  ## The smallest unit and the one assumed where none was reported: a device
  ## that did not say its logical sector, a buffered handle whose filesystem gave
  ## none, the floor of a nul endpoint's unit. No sector is smaller, so a bound
  ## computed over it under-refuses and never over-refuses.

func `==`*(a: Unit; b: int): bool = int(a) == b
func `==`*(a, b: Unit): bool = int(a) == int(b)
  ## Two units: what an Option[Unit] compares by.
func `div`*(a: int; b: Unit): int = a div int(b)
func `mod`*(a: int; b: Unit): int = a mod int(b)
func `div`*(a: int64; b: Unit): int64 = a div int64(b)
func `mod`*(a: int64; b: Unit): int64 = a mod int64(b)
# Every rounding to a unit lives here. The core is over non-negative int64
# (positions and lengths; a negative value is outside the contract): `div` and
# `mod` truncate, so these agree with floor and ceiling only from zero up.
func floorTo*(n: int64; unit: Unit): int64 =
  ## The largest multiple of the unit not above n.
  n - n mod unit

func ceilTo*(n: int64; unit: Unit): int64 =
  ## The smallest multiple of the unit not below n. The sum is formed only
  ## when n is off a boundary, so it overflows (an OverflowDefect, never a
  ## wrap) only within one unit of high(int64). The callers' bounds clear that:
  ## operands caps offsets at 2^62 and plan clamps a length to maxCopyBytes
  ## (2^61).
  let r = n mod unit
  if r == 0: n else: n + (int64(unit) - r)

func roundedDown*(cap: int64; unit: Unit): int =
  ## floorTo of a transfer bound, as the int an I/O length is: the one
  ## rounding every transfer bound shares.
  int(floorTo(cap, unit))

func roundedUp*(n: int64; unit: Unit): int =
  ## ceilTo of a byte count, as the int an I/O length is.
  int(ceilTo(n, unit))

func min*(a, b: Unit): Unit = (if int(a) <= int(b): a else: b)
func max*(a, b: Unit): Unit = (if int(b) <= int(a): a else: b)

# A generic refuses `{.borrow.}` (fact d), so these are bodies. The tag lives in
# the type alone: every one compiles to the int64 operation.
func `+`*[R: static Role](p: Pos[R]; n: int64): Pos[R] {.inline.} = Pos[R](int64(p) + n)
func `-`*[R: static Role](a, b: Pos[R]): int64 {.inline.} = int64(a) - int64(b)
func `mod`*[R: static Role](p: Pos[R]; n: int): int64 {.inline.} = int64(p) mod n
func `==`*[R: static Role](a, b: Pos[R]): bool {.inline.} = int64(a) == int64(b)
func `<`*[R: static Role](a, b: Pos[R]): bool {.inline.} = int64(a) < int64(b)
func `<=`*[R: static Role](a, b: Pos[R]): bool {.inline.} = int64(a) <= int64(b)
func min*[R: static Role](a, b: Pos[R]): Pos[R] {.inline.} = (if a <= b: a else: b)
func max*[R: static Role](a, b: Pos[R]): Pos[R] {.inline.} = (if b <= a: a else: b)
func `$`*[R: static Role](p: Pos[R]): string = $int64(p)
func floorTo*[R: static Role](p: Pos[R]; unit: Unit): Pos[R] = Pos[R](floorTo(int64(p), unit))
func ceilTo*[R: static Role](p: Pos[R]; unit: Unit): Pos[R] = Pos[R](ceilTo(int64(p), unit))

func toUnit*(n: uint32): Option[Unit] =
  ## The only way to make a Unit from a driver's number: a power of two from 512
  ## to 64 KiB. `n - 1` wraps at 0, and the `n >= 512` test comes first.
  if n >= 512 and n <= 65536 and (n and (n - 1)) == 0:
    some(Unit(int(n)))   # 65536 at most
  else:
    none(Unit)
