## RFC-0007 s12a, fact r: one generic owner, with the per-kind `failure` and
## `release` resolved where it is instantiated. Both failure values of the family
## live in this one file: NULL (events, threads, tokens) and INVALID_HANDLE_VALUE
## (files, find handles, device info sets), so the dispatch is proven once. The
## kinds are local, so the mixin reaches a kind win32own has never heard of.

import std/unittest
import vendor/results
import windd/[errors, wide, win32, win32own]

proc SetLastError(code: uint32) {.importc, stdcall, dynlib: "kernel32.dll".}

type
  NullKind = distinct pointer
  MinusKind = distinct pointer

var releasedNull, releasedMinus: seq[pointer]

proc release(h: NullKind) = releasedNull.add pointer(h)
proc release(h: MinusKind) = releasedMinus.add pointer(h)
proc failure(_: typedesc[NullKind]): NullKind = NullKind(nil)
proc failure(_: typedesc[MinusKind]): MinusKind = MinusKind(invalidHandleValue)

let live = cast[pointer](0x1234)

proc clearLog() =
  releasedNull.setLen 0
  releasedMinus.setLen 0

suite "the per-kind failure value":
  setup: clearLog()

  test "NULL is a NullKind's failure, with the code the failed create left":
    SetLastError(5)
    let r = adopt(NullKind(nil))
    check r.isErr
    check isWin32(r.error, errAccessDenied)

  test "INVALID_HANDLE_VALUE is a MinusKind's failure, with the code the failed create left":
    SetLastError(5)
    let r = adopt(MinusKind(invalidHandleValue))
    check r.isErr
    check isWin32(r.error, errAccessDenied)

  test "each kind's failure is a handle to the other":
    block:
      var r = adopt(NullKind(invalidHandleValue))
      check r.isOk
    check releasedNull == @[invalidHandleValue]
    check releasedMinus.len == 0

suite "release, by kind and once":
  setup: clearLog()

  test "a NullKind goes through its own release":
    block:
      var r = adopt(NullKind(live))
      check r.isOk
      check pointer(borrow(r.get)) == live
      check held(r.get)
    check releasedNull == @[live]
    check releasedMinus.len == 0

  test "a MinusKind goes through its own release":
    block:
      var r = adopt(MinusKind(live))
      check r.isOk
    check releasedMinus == @[live]
    check releasedNull.len == 0

  test "a move releases once, in the new owner, and leaves the old one empty":
    var kept: Owned[MinusKind]
    block:
      var r = adopt(MinusKind(live))
      var moved = move(r.get)
      check held(moved)
      check not held(r.get)
      kept = move(moved)
      check not held(moved)
    check releasedMinus.len == 0
    kept = Owned[MinusKind]()
    check releasedMinus == @[live]

  test "an empty owner of a -1 kind releases nothing":
    block:
      var empty: Owned[MinusKind]
      check not held(empty)
    check releasedMinus.len == 0

  test "surrender hands the raw handle on and releases nothing, then or later":
    releasedMinus.setLen(0)
    var raw: MinusKind
    block:
      var r = adopt(MinusKind(live))
      raw = surrender(move(r.get))
      check not held(r.get)
    check pointer(raw) == live
    check releasedMinus.len == 0

suite "the real kinds":
  test "an adopted event is closed when its owner goes":
    let ev = createEventW(nil, 1, 0, nil)
    block:
      var r = adopt(ev)
      check r.isOk
      check waitForSingleObject(waitable(ev), 0) == WAIT_TIMEOUT
    check waitForSingleObject(waitable(ev), 0) == WAIT_FAILED

  test "a create that failed is the system's reason, from the create":
    let name = toWide("not\\a\\namespace")      # no such object directory
    let r = adopt(createEventW(nil, 1, 0, unsafeAddr name[0]))
    check r.isErr
    check isWin32(r.error, Win32Code(3))
    check r.error.text.len > 0

  # A find handle and a device info set are heap objects, not kernel handles, so a
  # use after the owner released them is not a safe probe: only the adoption is.
  test "a find handle is adopted as the one the create returned":
    var name: array[260, uint16]
    let raw = findFirstVolumeW(addr name[0], DWORD(name.len))
    block:
      var r = adopt(raw)
      require r.isOk
      check pointer(borrow(r.get)) == pointer(raw)

  test "a find handle that failed is the system's reason, from the create":
    let r = adopt(findFirstVolumeW(nil, 0))
    check r.isErr
    check r.error.text.len > 0

  test "a device info set that failed is the system's reason, from the create":
    # No class and no DIGCF_ALLCLASSES: ERROR_INVALID_PARAMETER.
    let r = adopt(setupDiGetClassDevsW(nil, nil, nil, 0))
    check r.isErr
    check isWin32(r.error, Win32Code(87))

  test "a device info set is adopted as the one the create returned":
    var guid: array[16, byte]
    let raw = setupDiGetClassDevsW(addr guid[0], nil, nil, DIGCF_PRESENT or DIGCF_DEVICEINTERFACE)
    block:
      var r = adopt(raw)
      require r.isOk
      check pointer(borrow(r.get)) == pointer(raw)
