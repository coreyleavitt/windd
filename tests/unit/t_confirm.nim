## RFC-0002 s5 gate: the confirmation. The token is cut from the cell text
## `windd list` prints, the answer is folded before it is compared, --yes needs
## no answer, and no console without --yes refuses. The console read itself is
## in output.nim; the container reaches only its non-console arm (stdin is a
## pipe here), and s12's host test owns the console arm.

import std/[options, strutils, unittest]
import vendor/results
import windd/[guard, inventory, openinfo, operands, printable, refusal, sysfacts]
import ../support/guarddisk

const
  devA = "\\Device\\HarddiskVolume5"
  devX = "\\Device\\HarddiskVolume9"
  pin = DiskPin(identity: DiskIdentity(kind: dikRaw), serial: "SN", size: 64 * 1024 * 1024)

proc diskWith(serial: string; size = 64'i64 * 1024 * 1024): DiskInfo =
  DiskInfo(number: 3, bus: btUsb, serial: printable(serial), size: size, vendor: lit("ACME"),
           product: lit("Stick"),
           volumes: @[VolumeInfo(guidPath: "\\\\?\\Volume{a}\\", device: devA,
                                 mountPoints: @[lit("E:\\")],
                                 extents: @[(disk: 3, off: 0'i64, len: size)])],
           pin: some(pin), attrs: some(DiskAttrs()), writable: some(true), pool: some(pkNone))

proc cleared(d: DiskInfo): Clearance =
  let facts = SystemFacts(system: some(devX), boot: some(devX), pagefiles: some(@[devX]),
                          dump: some(none(string)), host: some(newSeq[string]()))
  let nowhere = Place(kind: spNone)
  let r = guardDisk(d, [], some(pin), [whSource: nowhere, whTrace: nowhere, whCwd: nowhere,
                             whImage: nowhere], facts, GuardFlags())
  doAssert r.isOk
  r.get

func words(r: Refusal): string = render(r, spelled("SRC", "disk:3"))

suite "the token":
  test "a serial of four or more characters gives its last four":
    check token(cleared(diskWith("WD-1234567F3A"))) == "7F3A"
    check token(cleared(diskWith("ABCD"))) == "ABCD"
  test "a shorter serial is the whole serial":
    check token(cleared(diskWith("A1"))) == "A1"
  test "serial '-' falls back to the SIZE cell, with its space":
    let d = diskWith("   ")
    check cellText(d, dcSerial) == "-"
    check token(cleared(d)) == cellText(d, dcSize)
    check " " in token(cleared(d))
  test "a serial that render clips still gives the unclipped last four":
    let d = diskWith("0123456789ABCDEF-LONG-SERIAL-9Z8Y")
    let table = render(@[d], 60, ["ok"])
    check "9Z8Y" notin table.splitLines[1]      # the table cut it
    check cellText(d, dcSerial) == "0123456789ABCDEF-LONG-SERIAL-9Z8Y"
    check token(cleared(d)) == "9Z8Y"
  test "the token is cut from the cell function render uses":
    let d = diskWith("XYZ12345")
    check token(cleared(d)) == cellText(d, dcSerial)[^4 .. ^1]
    check cellText(d, dcSerial) in render(@[d], 0, ["ok"])

suite "the prompt":
  test "the list block with its volumes, then the instruction":
    let c = cleared(diskWith("WD-1234567F3A"))
    let p = promptText(c, 0)
    check p.startsWith(render(@[c.disk], 0, ["ok"]))
    check p.endsWith("Type 7F3A to write disk 3:\n")
    check "E:\\" in p
  test "a narrow width clips the block but not the instruction":
    let c = cleared(diskWith("WD-1234567F3A"))
    check promptText(c, 40).endsWith("Type 7F3A to write disk 3:\n")
  test "a weak pin says so before the instruction, and a strong one adds nothing":
    let weak = DiskPin(identity: DiskIdentity(kind: dikRaw), serial: "", size: 64 * 1024 * 1024)
    var d = diskWith("")
    d.pin = some(weak)
    let facts = SystemFacts(system: some(devX), boot: some(devX), pagefiles: some(@[devX]),
                            dump: some(none(string)), host: some(newSeq[string]()))
    let nowhere = Place(kind: spNone)
    let r = guardDisk(d, [], some(weak), [whSource: nowhere, whTrace: nowhere, whCwd: nowhere,
                                          whImage: nowhere], facts, GuardFlags())
    check r.isOk
    let p = promptText(r.get, 0)
    check "cannot be told from another disk of the same size" in p
    check p.endsWith("Type 64 MiB to write disk 3:\n")
    check "cannot be told" notin promptText(cleared(diskWith("WD-1234567F3A")), 0)
  test "--yes sends the prompt to stderr unless status=none":
    check promptToStderr(true, none(Status))
    check promptToStderr(true, some(stProgress))
    check promptToStderr(true, some(stNoxfer))
    check not promptToStderr(true, some(stNone))
    check not promptToStderr(false, none(Status))      # typed: the prompt is the dialogue

suite "the answer":
  let c = cleared(diskWith("WD-1234567F3A"))
  proc typed(s: string): Result[Confirmed, Refusal] = answer(c, false, some(s))
  test "the exact token is accepted":
    check typed("7F3A").isOk
  test "case-insensitive":
    check typed("7f3a").isOk
  test "leading and trailing whitespace is trimmed":
    check typed("  7F3A \t").isOk
  test "a wrong answer refuses":
    let r = typed("7F3B")
    check r.isErr
    check "not confirmed" in words(r.error)
    check "disk:3" in words(r.error)
  test "an empty answer refuses":
    check typed("").isErr
    check typed("   ").isErr
  test "yes, the token with extra text, or a prefix refuses":
    check typed("yes").isErr
    check typed("7F3A 7F3A").isErr
    check typed("F3A").isErr
  test "inner whitespace runs collapse (a SIZE token has a space)":
    let s = cleared(diskWith(""))
    check token(s) == "64 MiB"
    check answer(s, false, some("64 MiB")).isOk
    check answer(s, false, some("  64    mib ")).isOk
    check answer(s, false, some("64MiB")).isErr
  test "--yes accepts with no typed answer, and ignores a wrong one":
    check answer(c, true, none(string)).isOk
    check answer(c, true, some("nope")).isOk
  test "no console without --yes refuses as wNoTerminal":
    let r = answer(c, false, none(string))
    check r.isErr
    check "console" in words(r.error)
    check "--yes" in words(r.error)
    check words(r.error) != words(typed("x").error)
  test "how the confirmation was given is readable":
    check answer(c, true, none(string)).get.how == chYes
    check answer(c, false, some("7f3a")).get.how == chTyped
    check answer(c, true, none(string)).get.clearance.disk.number == 3
