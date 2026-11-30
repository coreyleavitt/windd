## RFC-0009 s3a (B5): the header's quoting is the reader's. Every header
## vector is split by the real CommandLineToArgvW (wide.argsFromLine) and
## entry() of the split must recover the Relaunch exactly. Container test, not
## pure: it calls Win32.

import std/[options, unittest]
import vendor/results
import windd/[relaunchwire, wide]

const console = StdSource(kind: sdConsole)

func withPaths(cwd, trace: string): Relaunch =
  Relaunch(parent: ParentId(pid: 4321, created: 133_800_000_000_123_456'u64),
           std: [console, sdParentOf(0x1F4), StdSource(kind: sdAbsent)],
           stop: StdSource(kind: sdAbsent), cwd: cwd, tracePath: trace,
           progressInterval: some(250'u32), parentSid: some("S-1-5-21-1-2-3-1001"))

let pathVectors = [
  ("C:\\work", "C:\\t.log"),
  ("C:\\a b\\c d", "C:\\a b\\t x.log"),
  ("C:\\dir\\", "C:\\logs\\"),                 # trailing backslash
  ("C:\\dir\\\\", "C:\\logs\\\\\\"),           # several trailing backslashes
  ("C:\\a b\\", ""),                           # absent trace path
  ("", ""),                                    # empty cwd, empty trace
  ("\\\\server\\share\\x y", "\\\\server\\share\\t.log"),
  ("C:\\q\"uote", "C:\\q\\\"uote\\"),          # quotes and backslash-quote runs
  ("C:\\\\\"", "\"\\\\"),
  ("C:\\caf\xC3\xA9 \xE6\x97\xA5\xE6\x9C\xAC", "C:\\\xF0\x9F\x98\x80 \xC3\xBC.log"),
  ("C:\\tab\there", "C:\\two  spaces\\"),
  ("C:\\100%\\%TEMP%\\%1", "C:\\^&|<>()\\t.log"),
  ("\\\\?\\C:\\very long", "\\\\?\\UNC\\server\\share\\"),
]

suite "the header through CommandLineToArgvW":
  test "every path vector is recovered exactly, with no user arguments":
    for (cwd, trace) in pathVectors:
      let r = withPaths(cwd, trace)
      let args = argsFromLine("\"windd.exe\" " & header(r))
      check args.isOk
      let e = entry(args.get)
      check e.isOk
      check e.get.kind == enElevated
      check e.get.relaunch == r
      check e.get.userArgs.len == 0

  test "the user's tail after the header splits as the user typed it":
    # The user tail is the raw text after the header, joined with one space,
    # exactly as lpParameters is built (`header & " " & tail`).
    for (cwd, trace) in pathVectors:
      for tail in ["", "if=a of=b", "-- --elevated \"\" \"a b\" x\\ \"y z\\\\\""]:
        let r = withPaths(cwd, trace)
        let typed = argsFromLine("\"windd.exe\" " & tail)
        check typed.isOk
        let line = "\"windd.exe\" " & header(r) & (if tail.len > 0: " " & tail else: "")
        let args = argsFromLine(line)
        check args.isOk
        let e = entry(args.get)
        check e.isOk
        check e.get.relaunch == r
        check e.get.userArgs == typed.get

  test "tailAfterProgram of the built line is the header and the tail":
    let r = withPaths("C:\\a b\\", "C:\\t\\")
    let line = "\"C:\\x y\\windd.exe\" " & header(r) & " if=a of=b"
    check tailAfterProgram(line) == header(r) & " if=a of=b"

  test "the tail splits the same as the whole line after its program":
    for line in ["windd.exe a  b", "\"a b\"c d", "  a b", "w \"x y\" \"\"", "w a\"b c\" d",
                 "\"unterminated", "w"]:
      let whole = argsFromLine(line)
      let tail = argsFromLine("p " & tailAfterProgram(line))
      check whole.isOk and tail.isOk
      check whole.get == tail.get
