import std/[options, strutils, unittest]
import windd/[inventory, openinfo, plan, summary, units]

proc zero(): Unit = Unit(0)

suite "toUnit":
  test "the boundary values":
    for n in [0'u32, 1, 256, 511, 513, 4097, 65535, 65537, 131072, high(uint32)]:
      check toUnit(n).isNone
    for n in [512'u32, 1024, 4096, 32768, 65536]:
      check toUnit(n).isSome and int(toUnit(n).get) == int(n)
  test "mixing with int":
    let u = Unit(512)
    check u == 512
    check u < 1024
    check 100 < u
    check 1025 div u == 2
    check 1025 mod u == 1
    check int64(1025) mod u == 1'i64
    check min(u, Unit(1024)) == u
    check max(u, Unit(1024)) == Unit(1024)
  test "a zero unit divides loudly":
    expect DivByZeroDefect: discard 1024 div zero()
    expect DivByZeroDefect: discard 1024 mod zero()

suite "Pos":
  let a = Pos[spSrc](4096)
  let b = Pos[spDst](4096)
  test "a position moves by a count and two positions differ by a count":
    check a + 100 == Pos[spSrc](4196)
    check a + -96 == Pos[spSrc](4000)
    check a + 100 - a == 100'i64

    check (a + 700) mod 512 == 188'i64
  test "positions of one space compare":
    check a == Pos[spSrc](4096)
    check a < a + 1
    check a <= a
    check a + 1 > a
    check a >= a
    check not (a + 1 < a)
    check min(a, a + 1) == a
    check max(a, a + 1) == a + 1
  test "a position prints as its number":
    check $(a + 700) == "4796"
    check $Pos[spDst](-1) == "-1"
  test "the two spaces do not mix":
    check not compiles(a == b)
    check not compiles(a < b)
    check not compiles(a - b)
    check not compiles(min(a, b))
    check not compiles((var x = a; x = b))
    check not compiles([a, b])
    check not compiles(some(a) == some(b))
  test "a position is not a number and a count is not a position":
    check not compiles(a + a)
    check not compiles((let n: int64 = a; n))
    check not compiles((var x = a; x = 5'i64))
    check not compiles(a == 4096'i64)
    check compiles(Pos[spDst](5'i64) + 1)

suite "Unit past the plan boundary":
  test "the plan's unit is a Unit, not a number":
    check CopyPlan().unit is Unit
    check not compiles(CopyPlan(unit: 512))
    check compiles(CopyPlan(unit: Unit(512)))

suite "roundedDown":
  test "the largest multiple of the unit within the cap":
    check roundedDown(4096, Unit(512)) == 4096
    check roundedDown(4607, Unit(512)) == 4096
    check roundedDown(511, Unit(512)) == 0
    check roundedDown(0xFFFFFFFF'i64, Unit(4096)) == 4294963200

suite "Unit in the inventory":
  proc row(d: DiskInfo): seq[string] =
    for l in render(@[d], 200).splitLines:
      if l.startsWith("disk:"): return l.splitWhitespace
  const base = DiskInfo(number: 1, size: 1048576, vendor: "A", product: "B", serial: "C")
  test "sector sizes are Units and the adapter limit a TransferLimit":
    check DiskInfo().logicalSector is Option[Unit]
    check DiskInfo().physicalSector is Option[Unit]
    check DiskInfo().maxTransfer is Option[TransferLimit]
    check not compiles(DiskInfo(logicalSector: 512))
  test "an unanswered field renders the dash":
    check row(base)[6 .. 8] == @["-", "-", "-"]
  test "an answered field renders its size":
    var d = base
    d.logicalSector = some(Unit(512))
    d.physicalSector = some(Unit(4096))
    d.maxTransfer = some(boundedBytes(1048576))
    let r = row(d)
    check r[6 .. 7] == @["512", "4096"]
    check r[8] & " " & r[9] == humanIec(1048576)
  test "an unlimited adapter renders as such":
    var d = base
    d.maxTransfer = some(unlimited)
    check row(d)[8] == "unlimited"
