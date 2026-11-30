## An atomic operation touches its own field and nothing beside it. Nim 2.2.10's
## std/atomics on vcc implements `exchange` with a 64-bit intrinsic whatever the
## element's size (`cast[int64](desired)`, atomics.nim line 256), so exchanging a
## 1-byte `Atomic[bool]` or enum wrote 8 bytes: the neighbours were overwritten.
## `counter.exchange` holds for the narrow types. Every op is run on each element
## type the repo uses, between sentinel fields, and on the interrupt's real state
## (the press that follows a stop reads `handling` and `rounds`).

import std/[importutils, unittest]
import std/atomics except exchange
import windd/[counter, stopkind, win32]
import windd/interrupt {.all.}

privateAccess(Interrupt)

type
  Pip = enum pA, pB, pC

  Flanked[T] = object
    before: array[3, uint8]     # unaligned filler so the cell sits at an odd offset
    cell: Atomic[T]
    after: array[16, uint8]     # the bytes a 64-bit write at the cell would reach

const sentinel = 0xAB'u8

proc flanked[T](): Flanked[T] =
  result = Flanked[T]()
  for i in 0 ..< result.before.len: result.before[i] = sentinel
  for i in 0 ..< result.after.len: result.after[i] = sentinel

proc intact[T](f: Flanked[T]): bool =
  for b in f.before:
    if b != sentinel: return false
  for b in f.after:
    if b != sentinel: return false
  true

template exercise(T: typedesc; a, b: untyped) =
  var f = flanked[T]()
  f.cell.store(a)
  check f.intact
  check f.cell.exchange(b) == a
  check f.cell.load() == b
  check f.intact
  var expected = b
  check f.cell.compareExchange(expected, a)
  check f.cell.load() == a
  check f.intact
  check f.cell.exchange(a) == a
  check f.intact

suite "an atomic op leaves its neighbours alone":
  test "bool":
    exercise(bool, false, true)
  test "enum":
    exercise(Pip, pA, pC)
  test "the repo's StopKind":
    exercise(StopKind, skNone, skClose)
  test "int8 and int16 and int32 and uint32":
    exercise(int8, 1'i8, 2'i8)
    exercise(int16, 1'i16, 2'i16)
    exercise(int32, 1'i32, 2'i32)
    exercise(uint32, 1'u32, 2'u32)

suite "the interrupt state":
  test "exchanging `handling` leaves waiter, rounds and closeWait intact":
    initInterrupt(ThreadHandle(nil))
    state.waiter.store(true)
    state.rounds.store(0x1234_5678_9ABC)
    state.closeWait.store(0xCAFE'u32)
    state.via.store(ord(svParentEvent))
    state.kind.store(skInterrupt)
    check not state.handling.exchange(true)
    check state.handling.exchange(true)
    var expected = skInterrupt
    check state.kind.compareExchange(expected, skClose)
    check state.waiter.load()
    check state.rounds.load() == 0x1234_5678_9ABC
    check state.closeWait.load() == 0xCAFE'u32
    check state.via.load() == ord(svParentEvent)
    check state.kind.load() == skClose
    interruptDone()
