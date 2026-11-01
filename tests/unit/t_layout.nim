## layout.nim: a field is present when its bytes lie inside the limit, and is
## read out by value from an unaligned buffer. The offsets are written out
## from the declaration, not derived, so a layout change shows here.

import std/unittest
import windd/layout

type
  Probe = object
    tag: byte            # @0
    flag: byte           # @1
    count: uint32        # @4
    big: uint64          # @8

proc buf(n: int): seq[byte] =
  result = newSeq[byte](n)
  for i in 0 ..< n: result[i] = byte(i + 1)

suite "present":
  test "a field is present from the byte its last byte is inside the limit":
    check not present(0, Probe, tag)
    check present(1, Probe, tag)
    check present(2, Probe, flag)
    check not present(7, Probe, count)
    check present(8, Probe, count)
    check not present(15, Probe, big)
    check present(16, Probe, big)
  test "an absurd limit neither overflows nor admits a field":
    check not present(-1, Probe, tag)
    check not present(low(int), Probe, big)
    check present(high(int), Probe, big)
  test "the limit expression is evaluated once":
    var calls = 0
    proc lim(): int =
      inc calls
      16
    check present(lim(), Probe, big)
    check calls == 1

suite "read":
  test "copies the field out by value, at its offset":
    let b = buf(16)
    check read(b, Probe, tag) == 1'u8
    check read(b, Probe, flag) == 2'u8
    check read(b, Probe, count) == 0x08070605'u32
    check read(b, Probe, big) == 0x100F0E0D0C0B0A09'u64
  test "reads from a slice that does not start at an aligned address":
    let b = buf(17)
    check read(b.toOpenArray(1, 16), Probe, count) == 0x09080706'u32
  test "a read past the buffer is a Defect, never a read past it":
    let b = buf(15)
    expect AssertionDefect:
      discard read(b, Probe, big)
