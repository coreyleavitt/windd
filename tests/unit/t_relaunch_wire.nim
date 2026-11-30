## RFC-0009 s3a (B5): the relaunch wire header and its one parse, the raw tail
## after the program token, and the child's Ambient. Pure.

import std/[options, strutils, unittest]
import vendor/results
import windd/[ambient, operands, relaunchwire]

const
  console = StdSource(kind: sdConsole)
  absent = StdSource(kind: sdAbsent)

func full(): Relaunch =
  Relaunch(parent: ParentId(pid: 4321, created: 133_800_000_000_123_456'u64),
           std: [console, sdParentOf(0x1F4), sdParentOf(0)],
           stop: sdParentOf(0xDEADBEEF'u),
           cwd: "C:\\Users\\a b\\dir\\", tracePath: "C:\\t\\trace.log",
           progressInterval: some(250'u32), parentSid: some("S-1-5-21-1-2-3-1001"))

func bare(): Relaunch =
  Relaunch(parent: ParentId(pid: 0, created: 0), std: [absent, absent, absent],
           stop: absent, cwd: "", tracePath: "")

func fakeSplit(r: Relaunch): seq[string] =
  ## The three header arguments as the reader hands them over: the paths are
  ## the two values themselves. That the quoting yields exactly these through
  ## CommandLineToArgvW is t_relaunch_cmdline's proof.
  @[header(r).split(' ')[0], r.cwd, r.tracePath]

proc roundTrip(r: Relaunch; user: seq[string]): Entry =
  let e = entry(fakeSplit(r) & user)
  check e.isOk
  e.get

suite "header and entry":
  test "every field round-trips":
    let e = roundTrip(full(), @["if=a", "of=b"])
    check e.kind == enElevated
    check e.relaunch == full()
    check e.userArgs == @["if=a", "of=b"]

  test "absent trace path, interval, stop and sid round-trip":
    let e = roundTrip(bare(), @[])
    check e.kind == enElevated
    check e.relaunch == bare()
    check e.relaunch.tracePath == ""
    check e.relaunch.progressInterval.isNone
    check e.relaunch.parentSid.isNone
    check e.relaunch.stop.kind == sdAbsent
    check e.userArgs.len == 0

  test "the fields are ASCII with no space, quote or backslash":
    let h = header(full())
    let field = h.split(' ')[0]
    check field.startsWith("--elevated=1.")
    for c in field: check c in {'a' .. 'z', '0' .. '9', '.', '-', '=', 'S'}
    check field == "--elevated=1.4321.133800000000123456.c.h1f4.h0.hdeadbeef.250.S-1-5-21-1-2-3-1001"

  test "the extreme values round-trip":
    var r = bare()
    r.parent = ParentId(pid: high(uint32), created: high(uint64))
    r.std[ssErr] = sdParentOf(high(uint))
    r.progressInterval = some(high(uint32))
    check roundTrip(r, @[]).relaunch == r

  test "user arguments are positional: `--`, `--elevated`, empty, spaced, quoted":
    let user = @["--", "--elevated", "--elevated=1.2", "", "a b", "\"q\"", "if=C:\\x\\"]
    let e = roundTrip(full(), user)
    check e.userArgs == user
    check e.relaunch == full()

  test "a line without the header is the user's, whatever it holds":
    for args in [newSeq[string](), @["--"], @["--elevated"], @["--help"],
                 @["if=a", "--elevated=1.2"], @["", "--elevated=x"]]:
      let e = entry(args)
      check e.isOk
      check e.get.kind == enUser
      check e.get.args == args

suite "a malformed hidden line is a usage error":
  func good(): string = header(full()).split(' ')[0]

  proc bad(args: seq[string]) =
    let e = entry(args)
    check e.isErr
    check not e.error.showUsage

  test "missing path arguments":
    bad(@[good()])
    bad(@[good(), "C:\\x"])

  test "field count and version":
    bad(@["--elevated=", "c", "t"])
    bad(@["--elevated=1.2.3", "c", "t"])
    bad(@[good() & ".-", "c", "t"])
    bad(@[good().replace("=1.", "=2."), "c", "t"])

  test "non-canonical or out-of-range numbers":
    for g in [good().replace("4321", "04321"), good().replace("4321", "+4321"),
              good().replace("4321", "4294967296"), good().replace("4321", ""),
              good().replace("4321", "x"),
              good().replace("133800000000123456", "18446744073709551616"),
              good().replace(".250.", ".4294967296."), good().replace(".250.", ".0250."),
              good().replace(".250.", ".."), good().replace(".h1f4.", ".h01f4."),
              good().replace(".h1f4.", ".h1F4."), good().replace(".h1f4.", ".h."),
              good().replace(".h1f4.", ".x1f4."),
              good().replace("hdeadbeef", "h1ffffffffffffffff0")]:
      bad(@[g, "c", "t"])

  test "a bad sid":
    for g in [good().replace("S-1-5-21-1-2-3-1001", ""), good().replace("S-1-5-21-1-2-3-1001", "S-"),
              good().replace("S-1-5-21-1-2-3-1001", "1-5-21"), good().replace("S-1-5-21-1-2-3-1001", "S-1 5")]:
      bad(@[g, "c", "t"])

suite "tailAfterProgram":
  test "a plain line":
    check tailAfterProgram("windd.exe if=a of=b") == "if=a of=b"
    check tailAfterProgram("windd.exe") == ""

  test "a quoted program, with and without text after the closing quote":
    check tailAfterProgram("\"C:\\a b\\windd.exe\" if=a") == "if=a"
    check tailAfterProgram("\"a b\"c d") == "c d"
    check tailAfterProgram("\"a b\"") == ""

  test "an unterminated quote runs to the end":
    check tailAfterProgram("\"a b") == ""
    check tailAfterProgram("\"") == ""

  test "leading whitespace is an empty program token":
    check tailAfterProgram("  a b") == "a b"
    check tailAfterProgram("\ta b") == "a b"

  test "separating whitespace is dropped, the rest is byte for byte":
    check tailAfterProgram("w  \t if=\"a  b\"  of=c  ") == "if=\"a  b\"  of=c  "
    check tailAfterProgram("w \"\" \\ %1 %TEMP% \xC3\xBC") == "\"\" \\ %1 %TEMP% \xC3\xBC"

  test "an empty line":
    check tailAfterProgram("") == ""
    check tailAfterProgram("   ") == ""

  test "an unquoted token ends at whitespace even before a quote":
    check tailAfterProgram("a\"b c\" d") == "c\" d"

suite "ambientOf":
  test "the trace path and interval come from the wire":
    let a = ambientOf(full(), "if=a of=b")
    check a.tracePath == "C:\\t\\trace.log"
    check a.progressInterval == some(250'u32)

  test "the invocation is the image name and the user's tail, never the header":
    let r = full()
    let a = ambientOf(r, "if=a of=b")
    check a.invocation == "windd.exe if=a of=b"
    check "--elevated" notin a.invocation
    check r.cwd notin a.invocation
    check ambientOf(r, "").invocation == "windd.exe"

  test "absent wire values stay absent":
    let a = ambientOf(bare(), "x")
    check a.tracePath == ""
    check a.progressInterval.isNone

  test "the constructor holds its three fields":
    let a = newAmbient("t", "inv", some(5'u32))
    check a == Ambient(tracePath: "t", invocation: "inv", progressInterval: some(5'u32))
