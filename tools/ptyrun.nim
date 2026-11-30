## ptyrun.exe: run a command in a pseudo console for the host scripts (RFC-0002 s10a).
##
## The host scripts are PowerShell and cannot make a pseudo console, type at a
## console prompt, or send CTRL_BREAK; the Nim tests can (tests/e2e/conpty.nim),
## and this program is conpty.nim with a command line. It is a test tool: built by
## `dev.ps1 build` into bin\ptyrun.exe beside windd.exe, never part of windd.

import std/[algorithm, os, strutils, times]
import ../tests/e2e/conpty
import ../src/windd/version

proc setmode(fd, mode: cint): cint {.importc: "_setmode", header: "<io.h>".}

const helpText = """
ptyrun - run a command in a pseudo console; type an answer, pause, or send CTRL_BREAK or CTRL_C

usage: ptyrun.exe [options] -- command [args...]

options:
  --answer TEXT        type TEXT and Enter into the child's console
  --answer-on TEXT     type the answer once TEXT has appeared in the child's output
                       (a literal, not a regex; default: "to write disk")
  --break-after BYTES  send CTRL_BREAK once a progress line ("N bytes (") shows N >= BYTES
                       (the child must print progress, e.g. windd status=progress)
  --ctrl-c-after BYTES the same, sending CTRL_C; it may be given more than once, each
                       value one press at its own threshold in ascending order (not
                       with --break-after)
  --ctrl-c-on TEXT     send CTRL_C once, the first time TEXT appears in the child's output
                       (a literal, matched on the whole decoded output so far, so a TEXT
                       split across reads still matches; not with --break-after or
                       --ctrl-c-after). A press lands at a prompt or a mid-copy marker
                       with no timer.
  --stderr-file PATH   start the child with stderr on PATH (created, truncated); its stdin
                       and stdout stay the pseudo console's. Done through a relay: ptyrun
                       starts a copy of itself in the pseudo console, which opens PATH and
                       starts the command with that file as stderr and the console as the
                       other two, in a job that dies with the relay. Ctrl events the relay
                       receives are swallowed there and reach the command.
  --pause-at TEXT      when TEXT has appeared in the output, create <resume-file>.paused
                       and hold (no answer is typed) until --resume-file exists
  --resume-file PATH   the file whose existence ends the pause (required with --pause-at);
                       a pause plus an answer types the answer after the resume
  --timeout SEC        kill the child after SEC seconds (default 120)
  --cols N             pseudo console width (default 200; a line wider than this wraps)
  --version, --help

The child's exit code is ptyrun's exit code. A pseudo console merges the child's
stdout and stderr into one stream, so everything the child wrote is on ptyrun's
stdout, with the escape sequences removed and line ends as the console produces
them (CRLF); nothing is written to ptyrun's stderr except its own errors.

ptyrun's own exit codes: 124 the child was killed at --timeout, 125 ptyrun could
not run (bad usage, no pseudo console, a ctrl event that could not be sent).
The child's codes of 124 and 125 are indistinguishable from these.

The child starts in a new process group (so CTRL_BREAK can reach it) and sees the
environment ptyrun has. The command line is quoted as CommandLineToArgvW reads it.
Match texts are looked for in the output with escape sequences removed.
"""

const
  exitTimeout = 124
  exitUsage = 125

proc die(msg: string): int =
  stderr.writeLine "ptyrun: " & msg
  exitUsage

proc quoteArg(a: string): string =
  ## One argument as CommandLineToArgvW reads it back.
  if a.len > 0 and a.find({' ', '\t', '"'}) < 0: return a
  result = "\""
  var slashes = 0
  for c in a:
    if c == '\\':
      inc slashes
    elif c == '"':
      result.add repeat('\\', slashes * 2 + 1) & "\""
      slashes = 0
    else:
      result.add repeat('\\', slashes) & $c
      slashes = 0
  result.add repeat('\\', slashes * 2) & "\""

proc stripEscapes(raw: string): string =
  ## The output without CSI and OSC sequences, which a pseudo console interleaves
  ## with the text.
  result = newStringOfCap(raw.len)
  var i = 0
  while i < raw.len:
    if raw[i] != '\x1B':
      result.add raw[i]
      inc i
    elif i + 1 < raw.len and raw[i + 1] == '[':
      i += 2
      while i < raw.len and not (raw[i] in {'@' .. '~'}): inc i
      inc i
    elif i + 1 < raw.len and raw[i + 1] == ']':
      i += 2
      while i < raw.len and raw[i] != '\x07' and
            not (raw[i] == '\x1B' and i + 1 < raw.len and raw[i + 1] == '\\'): inc i
      i += (if i < raw.len and raw[i] == '\x1B': 2 else: 1)
    else:
      i += 2

proc progressBytes(text: string): int64 =
  ## The largest N of any "N bytes (" in the text, 0 when none.
  var at = text.find(" bytes (")
  while at >= 0:
    var s = at
    while s > 0 and text[s - 1] in Digits: dec s
    if s < at:
      try: result = max(result, parseBiggestInt(text[s ..< at]))
      except ValueError: discard
    at = text.find(" bytes (", at + 1)

type Opts = object
  answer: string
  haveAnswer: bool
  answerOn: string
  breakAts: seq[int64]       # the thresholds, ascending; one event each
  ctrlEvent: uint32          # CTRL_BREAK (1) for --break-after, CTRL_C (0) for --ctrl-c-after
  ctrlFlags: int             # how many kinds were given (--break-after or --ctrl-c-after, --ctrl-c-on)
  breakGiven, cAfterGiven: int
  pauseAt, resumeFile: string
  ctrlOn: string          # --ctrl-c-on: press CTRL_C when this text appears
  stderrFile: string
  timeoutSec: int
  cols: int
  command: seq[string]

proc parse(args: seq[string]; o: var Opts): string =
  ## "" when valid, else the usage error. --help and --version are the caller's.
  var i = 0
  template value(name: string): string =
    if i + 1 >= args.len: return name & " needs a value"
    inc i
    args[i]
  while i < args.len:
    case args[i]
    of "--": o.command = args[i + 1 .. ^1]; break
    of "--answer": o.answer = value("--answer"); o.haveAnswer = true
    of "--answer-on": o.answerOn = value("--answer-on")
    of "--break-after", "--ctrl-c-after":
      let name = args[i]
      try: o.breakAts.add parseBiggestInt(value(name))
      except ValueError: return name & " needs a number of bytes"
      if o.breakAts[^1] < 0: return name & " needs a number of bytes"
      o.ctrlEvent = (if name == "--break-after": 1'u32 else: 0'u32)
      if name == "--break-after": inc o.breakGiven else: inc o.cAfterGiven
    of "--ctrl-c-on":
      o.ctrlOn = value("--ctrl-c-on")
      if o.ctrlOn.len == 0: return "--ctrl-c-on needs text"
      inc o.ctrlFlags
    of "--stderr-file": o.stderrFile = value("--stderr-file")
    of "--pause-at": o.pauseAt = value("--pause-at")
    of "--resume-file": o.resumeFile = value("--resume-file")
    of "--timeout":
      try: o.timeoutSec = parseInt(value("--timeout"))
      except ValueError: return "--timeout needs a number of seconds"
    of "--cols":
      try: o.cols = parseInt(value("--cols"))
      except ValueError: return "--cols needs a number"
    else: return "unknown option " & args[i] & " (the command goes after --)"
    inc i
  if o.command.len == 0: return "no command: usage is ptyrun.exe [options] -- command [args...]"
  if (o.pauseAt.len > 0) != (o.resumeFile.len > 0):
    return "--pause-at and --resume-file go together"
  if o.answerOn.len == 0: return "--answer-on needs text"
  o.ctrlFlags += int(o.breakGiven > 0) + int(o.cAfterGiven > 0)
  if o.breakGiven > 1: return "--break-after: pass it once"
  if o.ctrlFlags > 1: return "--break-after, --ctrl-c-after and --ctrl-c-on: pass one of them"
  o.breakAts.sort()

proc run(o: Opts): int =
  var nextAt = 0
  var cmd = ""
  for a in o.command:
    if cmd.len > 0: cmd.add ' '
    cmd.add quoteArg(a)
  if o.stderrFile.len > 0:
    cmd = quoteArg(getAppFilename()) & " --relay-stderr " & quoteArg(absolutePath(o.stderrFile)) &
          " -- " & cmd
  var s = ptyStart(cmd, o.cols, 25, createNewProcessGroup)
  if not s.ok: return die("cannot start the pseudo console: " & s.why)
  var failure = ""
  var killed = false
  var paused, resumed, answered, broke = false
  let deadline = epochTime() + float(o.timeoutSec)
  try:
    while not ptyWait(s, 20):
      if epochTime() > deadline:
        killed = true
        ptyKill(s)
        break
      let text = stripEscapes(ptyOutput())
      if o.pauseAt.len > 0 and not paused and text.contains(o.pauseAt):
        paused = true
        writeFile(o.resumeFile & ".paused", "")
      if paused and not resumed and fileExists(o.resumeFile): resumed = true
      if o.haveAnswer and not answered and text.contains(o.answerOn) and
         (o.pauseAt.len == 0 or resumed):
        answered = true
        if not ptyWrite(o.answer & "\r"):
          failure = "could not type the answer"
          ptyKill(s)
          break
      if o.ctrlOn.len > 0 and not broke and text.contains(o.ctrlOn):
        broke = true
        let sent = ptySendCtrl(s.pid, 0'u32)
        if sent.len > 0:
          failure = sent
          ptyKill(s)
          break
      # Every threshold already reached is pressed now, in order, so two equal
      # thresholds are two presses back to back (a second press mid-stop).
      while nextAt < o.breakAts.len and progressBytes(text) >= o.breakAts[nextAt]:
        inc nextAt
        let sent = ptySendCtrl(s.pid, o.ctrlEvent)
        if sent.len > 0:
          failure = sent
          ptyKill(s)
          break
      if failure.len > 0: break
  finally:
    let code = ptyExitCode(s)
    let r = ptyFinish(s)
    let outText = stripEscapes(r.raw)
    stdout.write outText
    stdout.flushFile()
    result = if killed: exitTimeout elif failure.len > 0: exitUsage else: code
    if killed: stderr.writeLine "ptyrun: the child was still running after " & $o.timeoutSec & " s and was killed"
    if failure.len > 0: stderr.writeLine "ptyrun: " & failure

# ---- the relay behind --stderr-file -------------------------------------------
# Run inside the pseudo console, so its standard handles are the console's. It
# opens the file, makes it its own stderr, and starts the command with no
# STARTF_USESTDHANDLES and handle inheritance on, which hands the command the
# console for stdin and stdout and the file for stderr. (ptyStart with a given
# stderr cannot: a stream it is not given becomes an invalid handle.)

type
  SecAttrs {.pure.} = object
    length: uint32
    descriptor: pointer
    inherit: int32

{.push stdcall, dynlib: "kernel32.dll".}
proc CreateFileW(name: pointer; access, share: uint32; sa: ptr SecAttrs; disposition, flags: uint32;
                 template0: pointer): pointer {.importc.}
proc SetStdHandle(which: uint32; h: pointer): int32 {.importc.}
proc CreateProcessW(app, cmd: pointer; pa, ta: pointer; inherit: int32; flags: uint32;
                    env, dir: pointer; si, pi: pointer): int32 {.importc.}
proc WaitForSingleObject(h: pointer; ms: uint32): uint32 {.importc.}
proc GetExitCodeProcess(h: pointer; code: ptr uint32): int32 {.importc.}
proc SetConsoleCtrlHandler(handler: pointer; add: int32): int32 {.importc.}
proc CreateJobObjectW(sa, name: pointer): pointer {.importc.}
proc SetInformationJobObject(job: pointer; cls: int32; info: pointer; size: uint32): int32 {.importc.}
proc AssignProcessToJobObject(job, process: pointer): int32 {.importc.}
proc ResumeThread(h: pointer): uint32 {.importc.}
{.pop.}

proc relayCtrl(kind: uint32): int32 {.stdcall.} = 1   # swallowed: the command's own handler decides

proc relayMain(args: seq[string]): int =
  ## args: PATH -- command [args...]
  template fail(msg: string): untyped =
    stdout.writeLine "ptyrun: " & msg
    stdout.flushFile()
    return exitUsage
  if args.len < 3 or args[1] != "--": fail "bad relay arguments"
  var sa = SecAttrs(length: uint32(sizeof(SecAttrs)), inherit: 1)
  var wide = newSeq[uint16](args[0].len + 1)   # ASCII paths, as conpty.nim's command lines
  for i, c in args[0]: wide[i] = uint16(ord(c))
  # GENERIC_WRITE, share read and write, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL
  let h = CreateFileW(addr wide[0], 0x40000000'u32, 3'u32, addr sa, 2'u32, 0x80'u32, nil)
  if h == cast[pointer](-1): fail "cannot open the stderr file " & args[0]
  if SetStdHandle(0xFFFFFFF4'u32, h) == 0: fail "cannot set stderr"
  discard SetConsoleCtrlHandler(cast[pointer](relayCtrl), 1)
  var cmd = ""
  for a in args[2 .. ^1]:
    if cmd.len > 0: cmd.add ' '
    cmd.add quoteArg(a)
  var wcmd = newSeq[uint16](cmd.len + 1)
  for i, c in cmd: wcmd[i] = uint16(ord(c))
  var si: array[104, byte]                 # STARTUPINFOW, cb only
  cast[ptr uint32](addr si[0])[] = 104
  var pi: array[24, byte]                  # PROCESS_INFORMATION: hProcess, hThread, pid, tid
  # Suspended, so the command is in the job before it runs: when the relay is killed
  # (--timeout) the command goes with it.
  if CreateProcessW(nil, addr wcmd[0], nil, nil, 1, 0x4'u32, nil, nil, addr si, addr pi) == 0:
    fail "cannot start " & args[2]
  let proc0 = cast[ptr pointer](addr pi[0])[]
  let thread = cast[ptr pointer](addr pi[8])[]
  let job = CreateJobObjectW(nil, nil)
  var limits: array[144, byte]             # JOBOBJECT_EXTENDED_LIMIT_INFORMATION
  cast[ptr uint32](addr limits[16])[] = 0x2000'u32   # JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
  if job != nil and SetInformationJobObject(job, 9, addr limits[0], 144) != 0:
    discard AssignProcessToJobObject(job, proc0)
  discard ResumeThread(thread)
  discard WaitForSingleObject(proc0, 0xFFFFFFFF'u32)
  var code: uint32
  if GetExitCodeProcess(proc0, addr code) == 0: fail "no exit code"
  int(cast[int32](code))

proc main(): int =
  let args = commandLineParams()
  if args.len == 0 or "--help" in args[0 ..< (if "--" in args: args.find("--") else: args.len)]:
    stdout.write helpText
    return (if args.len == 0: exitUsage else: 0)
  if args[0] == "--relay-stderr": return relayMain(args[1 .. ^1])
  if args[0] == "--version":
    echo "ptyrun " & winddVersion
    return 0
  var o = Opts(answerOn: "to write disk", ctrlEvent: 1, timeoutSec: 120, cols: 200)
  let bad = parse(args, o)
  if bad.len > 0: return die(bad)
  run(o)

discard setmode(1, 0x8000)   # stdout binary: the console's CRLF is already in the text
proc exitProcess(code: uint32) {.importc: "ExitProcess", stdcall, dynlib: "kernel32".}
let exitWith = main()
if exitWith > high(int32): exitProcess(uint32(exitWith))   # an NTSTATUS relayed exactly: quit saturates
quit exitWith
