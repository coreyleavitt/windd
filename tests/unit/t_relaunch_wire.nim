## RFC-0009 s3a (B5): the relaunch wire header and its one parse, the raw tail
## after the program token, and the child's Ambient. Pure.

import std/[options, strutils, unittest]
import vendor/results
import windd/[ambient, errors, operands, relaunchwire]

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

suite "userMatch (RFC-0009 s3e)":
  const mine = "S-1-5-21-1-2-3-1001"

  test "the same string is same":
    check userMatch(some(mine), mine) == umSame

  test "a different well-formed string is other":
    check userMatch(some("S-1-5-21-1-2-3-1002"), mine) == umOther
    check userMatch(some("S-1-5-18"), mine) == umOther

  test "an absent field is unknown":
    check userMatch(none(string), mine) == umUnknown

  test "a malformed field is unknown, never other":
    for bad in ["", "S-", "S-1", "1-5-21", "S-1 5", "S-1-", "S-1-5--1", "S-2-5-18",
                "S-1-5-021", "S-1-5-4294967296", "s-1-5-18", "S-1-5-18-", "S-1-x",
                "S-1-5-1-2-3-4-5-6-7-8-9-10-11-12-13-14-15-16"]:
      check userMatch(some(bad), mine) == umUnknown

  test "a malformed own string is unknown":
    check userMatch(some(mine), "garbage") == umUnknown

  test "a SID with no subauthority and the longest SID are well formed":
    check userMatch(some("S-1-5"), "S-1-5") == umSame
    let longest = "S-1-5-1-2-3-4-5-6-7-8-9-10-11-12-13-14-15"
    check userMatch(some(longest), longest) == umSame

  test "the decoder and userMatch share one grammar":
    check isSidString(mine)
    check not isSidString("S-1-5-018")

suite "otherUserNote (RFC-0009 s3e)":
  test "names the account":
    check otherUserNote("HOST\\admin") ==
      "windd: running as HOST\\admin; files it creates belong to that account"

  test "the SID string stands as the name when it is all there is":
    check otherUserNote("S-1-5-21-1-2-3-1001") ==
      "windd: running as S-1-5-21-1-2-3-1001; files it creates belong to that account"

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

suite "attachExit":
  test "the code is the customer bit, the step and the low word of the error":
    check attachExit(AttachFailure(step: asIgnoreCtrlC, err: 0)) == 0xE000_0000'u32
    check attachExit(AttachFailure(step: asOpenParent, err: 5)) == 0xE001_0005'u32
    check attachExit(AttachFailure(step: asSetCwd, err: 0xFFFF)) == (
      0xE000_0000'u32 or (uint32(ord(asSetCwd)) shl 16) or 0xFFFF'u32)

  test "an error above 16 bits is truncated to its low word":
    check attachExit(AttachFailure(step: asOpenParent, err: 0x1_0005'u32)) ==
      attachExit(AttachFailure(step: asOpenParent, err: 5))

  test "every step stays below the CLR and C++ exception codes":
    for s in AttachStep:
      check attachExit(AttachFailure(step: s, err: 0xFFFF)) < 0xE043_4352'u32

suite "childEnd":
  test "0..6 are the exit classes, 5 is not one":
    check childEnd(0) == ChildEnd(kind: ceExited, class: ecOk)
    check childEnd(1) == ChildEnd(kind: ceExited, class: ecUsage)
    check childEnd(2) == ChildEnd(kind: ceExited, class: ecOpen)
    check childEnd(3) == ChildEnd(kind: ceExited, class: ecCopy)
    check childEnd(4) == ChildEnd(kind: ceExited, class: ecStopped)
    check childEnd(5) == ChildEnd(kind: ceNoResult, code: 5)
    check childEnd(6) == ChildEnd(kind: ceExited, class: ecInternal)

  test "every class the enum has is recognised by its own code":
    for c in ExitClass:
      check childEnd(uint32(exitCode(c))) == ChildEnd(kind: ceExited, class: c)

  test "the second press status is killed":
    check childEnd(0xC000_013A'u32) == ChildEnd(kind: ceKilled)

  test "STILL_ACTIVE and a crash status are no result":
    check childEnd(259) == ChildEnd(kind: ceNoResult, code: 259)
    check childEnd(0xC000_0005'u32) == ChildEnd(kind: ceNoResult, code: 0xC000_0005'u32)
    check childEnd(7) == ChildEnd(kind: ceNoResult, code: 7)

  test "the CLR and C++ exception codes are no result":
    check childEnd(0xE043_4352'u32).kind == ceNoResult
    check childEnd(0xE06D_7363'u32).kind == ceNoResult

  test "an attach code names its step and error":
    check childEnd(0xE001_0005'u32) ==
      ChildEnd(kind: ceNotAttached, step: asOpenParent, err: 5)

  test "the attach range edges: first and last valid, one past is no result":
    check childEnd(0xE000_0000'u32).kind == ceNotAttached
    check childEnd(0xE000_0000'u32 or (uint32(ord(high(AttachStep))) shl 16) or 0xFFFF'u32).kind ==
      ceNotAttached
    check childEnd(0xE000_0000'u32 or (uint32(ord(high(AttachStep)) + 1) shl 16)).kind ==
      ceNoResult
    check childEnd(0xDFFF_FFFF'u32).kind == ceNoResult

suite "attachExit through childEnd":
  test "every step and error round-trips, a wide error by its low word":
    for s in AttachStep:
      for err in [0'u32, 5, 0xFFFF, 0x1_0005'u32]:
        let e = childEnd(attachExit(AttachFailure(step: s, err: err)))
        check e == ChildEnd(kind: ceNotAttached, step: s, err: err and 0xFFFF'u32)

suite "parentEnd":
  const
    ended = [0'u32, 1, 2, 3, 4, 6]
    classes = [ecOk, ecUsage, ecOpen, ecCopy, ecStopped, ecInternal]

  func lk(raw: uint32): Launched = Launched(kind: lkEnded, raw: raw)

  test "an exit class is mirrored, stopped or not":
    for stopped in [false, true]:
      for i in 0 ..< ended.len:
        check parentEnd(lk(ended[i]), stopped) ==
          ParentEnd(kind: peMirror, class: classes[i])

  test "the killed status is a kill only when the parent's stop is set":
    check parentEnd(lk(0xC000_013A'u32), true) ==
      ParentEnd(kind: peKilled, status: 0xC000_013A'u32)
    let f = parentEnd(lk(0xC000_013A'u32), false)
    check f.kind == peFailed
    check f.words == "the elevated run ended without a result (code 0xC000013A)"

  test "a launch that did not start is the code, unless a stop beats it":
    let n = Launched(kind: lkNotStarted, code: 1223)
    check parentEnd(n, false) == ParentEnd(kind: peNotStarted, code: 1223)
    check parentEnd(n, true) == ParentEnd(kind: peStopped)

  test "an attach failure names its step and decimal error":
    for stopped in [false, true]:
      let f = parentEnd(lk(attachExit(AttachFailure(step: asOpenParent, err: 5))), stopped)
      check f.kind == peFailed
      check f.words == "the elevated run could not attach (open-parent, error 5)"

  test "every step has its own lowercase name":
    var seen: seq[string]
    for s in AttachStep:
      let w = parentEnd(lk(attachExit(AttachFailure(step: s, err: 1))), false).words
      check w notin seen
      seen.add w
      check w.startsWith "the elevated run could not attach ("

  test "the open without SeDebugPrivilege names the privilege":
    let w = parentEnd(lk(attachExit(AttachFailure(step: asOpenParentNoDebug, err: 5))), false).words
    check "SeDebugPrivilege" in w
    check "error 5" in w
    check "SeDebugPrivilege" notin
      parentEnd(lk(attachExit(AttachFailure(step: asOpenParent, err: 5))), false).words

  test "the earlier steps keep their ordinals; the new one is appended":
    check ord(asOpenParent) == 1 and ord(asSetCwd) == 9
    check ord(asOpenParentNoDebug) == 10 and high(AttachStep) == asOpenParentNoDebug

  test "no result words: small codes decimal, high-bit codes hex":
    check parentEnd(lk(259), false).words ==
      "the elevated run ended without a result (code 259)"
    check parentEnd(lk(5), false).words ==
      "the elevated run ended without a result (code 5)"
    check parentEnd(lk(0xC000_0005'u32), true).words ==
      "the elevated run ended without a result (code 0xC0000005)"
    check parentEnd(lk(0xE043_4352'u32), false).words ==
      "the elevated run ended without a result (code 0xE0434352)"

  test "exhaustive: every Launched kind under both stops has exactly one end":
    for stopped in [false, true]:
      check parentEnd(Launched(kind: lkNotStarted, code: 0), stopped).kind ==
        (if stopped: peStopped else: peNotStarted)
      for raw in [0'u32, 4, 5, 259, 0xC000_013A'u32, 0xC000_0005'u32,
                  attachExit(AttachFailure(step: asSetCwd, err: 3))]:
        let e = parentEnd(lk(raw), stopped)
        case childEnd(raw).kind
        of ceExited: check e.kind == peMirror
        of ceKilled: check e.kind == (if stopped: peKilled else: peFailed)
        of ceNotAttached, ceNoResult: check e.kind == peFailed

# ---- the pre-launch check (B5) ---------------------------------------------

import windd/spelling

func pth(s: string): OperandPath =
  OperandPath(kind: esPath, spelling: s)

const
  substParent = "Z:\\a"            # Z: is a subst of C:\dir
  substCrossed = "C:\\dir\\a"

proc verdict(paths: seq[string]; parent = substParent; crossed = substCrossed;
             units = 100; drives = {'Z'}): Result[void, LaunchDenied] =
  var ps: seq[OperandPath]
  for s in paths: ps.add pth(s)
  launchable(units, ps, parent, crossed, drives)

suite "launchable":
  test "fact m: a whole line of 32766 units launches, 32767 is denied":
    check verdict(@[], units = 32766).isOk
    check verdict(@[], units = 32767).error == ldTooLong
    check verdict(@[], units = 40000).error == ldTooLong

  test "a relative operand under a subst cwd names the same file":
    check verdict(@["x"]).isOk
    check verdict(@["..\\x", "sub\\.\\y", "a/b"]).isOk

  test "\\x is rooted at the cwd's drive: a different file once the cwd crosses":
    check verdict(@["\\x"]).error == ldCwdMismatch

  test "..\\..\\x climbs past the subst root the crossed path does not have":
    check verdict(@["..\\..\\x"]).error == ldCwdMismatch

  test "a junction cwd is untouched: nothing is resolved, nothing differs":
    for cwd in ["C:\\junc\\a", "C:\\junc\\a\\"]:
      check verdict(@["\\x", "..\\..\\x", "q"], parent = cwd, crossed = cwd).isOk

  test "a mapped drive crosses to its share root, where \\x and .. agree":
    let r = verdict(@["\\x", "..\\..\\..\\x", "y"], parent = "Y:\\a",
                    crossed = "\\\\server\\share\\a", drives = {'Y'})
    check r.isOk

  test "a drive-relative operand is denied wherever it is":
    check verdict(@["D:img"]).error == ldDriveRelative
    check verdict(@["d:"], parent = "C:\\a", crossed = "C:\\a").error ==
      ldDriveRelative

  test "an absolute operand on a per-session drive is denied, any case":
    check verdict(@["Z:\\f"]).error == ldSessionDrive
    check verdict(@["z:/f"]).error == ldSessionDrive
    check verdict(@["Z:\\t.log"]).error == ldSessionDrive  # a subst trace path

  test "an absolute operand on a global drive, a UNC and a device are fine":
    check verdict(@["C:\\f", "\\\\srv\\sh\\f", "\\\\.\\PhysicalDrive1"]).isOk

  test "only esPath operands are examined":
    let r = launchable(10, @[OperandPath(kind: esDisk, spelling: "D:img")],
                       substParent, substCrossed, {'Z'})
    check r.isOk

  test "the crossed cwd must fit SetCurrentDirectoryW (MAX_PATH - 1 with the slash)":
    let fits = "C:\\" & repeat('a', 255) & "\\"        # 259 chars
    check fits.len == 259
    check verdict(@[], parent = fits, crossed = fits).isOk
    let bare = "C:\\" & repeat('a', 256)               # 259, slash added: 260
    check verdict(@[], parent = bare, crossed = bare).error == ldCwdTooLong
    let over = "C:\\" & repeat('a', 256) & "\\"
    check verdict(@[], parent = over, crossed = over).error == ldCwdTooLong

suite "crossedPath":
  test "a subst target replaces the drive prefix":
    check crossedPath("Z:\\a\\b.log", "\\??\\C:\\Users\\x\\dir") ==
      some("C:\\Users\\x\\dir\\a\\b.log")
    check crossedPath("z:\\", "\\??\\C:\\dir") == some("C:\\dir\\")
    check crossedPath("Z:", "\\??\\C:\\dir") == some("C:\\dir")

  test "a redirector target becomes the UNC spelling of the share":
    check crossedPath("Y:\\a\\b",
      "\\Device\\LanmanRedirector\\;Y:0000000000012345\\server\\share") ==
      some("\\\\server\\share\\a\\b")
    check crossedPath("Y:\\",
      "\\Device\\LanmanRedirector\\;Y:0000000000012345\\server\\share\\sub") ==
      some("\\\\server\\share\\sub\\")
    check crossedPath("Y:\\f", "\\??\\UNC\\server\\share") ==
      some("\\\\server\\share\\f")

  test "a letter with no usable target, or a path off a letter, has no crossing":
    check crossedPath("Z:\\a", "").isNone
    check crossedPath("Z:\\a", "\\Device\\HarddiskVolume3").isNone
    check crossedPath("Z:\\a", "\\Device\\LanmanRedirector\\;Z:1").isNone
    check crossedPath("Z:a", "\\??\\C:\\dir").isNone
    check crossedPath("\\\\srv\\sh\\a", "\\??\\C:\\dir").isNone
    check crossedPath("rel\\a", "\\??\\C:\\dir").isNone

suite "launch denied words":
  test "every denial has its own non-empty words, none naming a UNC spelling":
    var seen: seq[string]
    for d in LaunchDenied:
      let w = launchDeniedWords(d)
      check w.len > 0
      check w notin seen
      seen.add w
      check "UNC spelling" notin w
    check "not visible to the elevated run" in launchDeniedWords(ldSessionDrive)
    check "drive-relative" in launchDeniedWords(ldDriveRelative)

  test "the error is an open failure, exit 2, with no sudo advice":
    for d in LaunchDenied:
      let e = launchDeniedError(rSrc, d)
      check e.op == opOpen
      check e.role == rSrc
      check exitCode(failureClass(e)) == 2
      check "sudo" notin e.hint
