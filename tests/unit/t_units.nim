import std/[options, unittest]
import windd/units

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
