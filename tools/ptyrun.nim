## ptyrun.exe: run a command in a pseudo console for the host scripts (RFC-0002 s10a).
##
## The host scripts are PowerShell and cannot make a pseudo console, type at a
## console prompt, or send CTRL_BREAK; the Nim tests can (tests/e2e/conpty.nim),
## and this program is conpty.nim with a command line. It is a test tool: built by
## `dev.ps1 build` into bin\ptyrun.exe beside windd.exe, never part of windd.

import std/[os, strutils, times]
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
  --ctrl-c-after BYTES the same, sending CTRL_C (one of the two, not both)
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
  breakAfter: int64
  ctrlEvent: uint32          # CTRL_BREAK (1) for --break-after, CTRL_C (0) for --ctrl-c-after
  ctrlFlags: int             # how many of the two were given
  pauseAt, resumeFile: string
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
      try: o.breakAfter = parseBiggestInt(value(name))
      except ValueError: return name & " needs a number of bytes"
      o.ctrlEvent = (if name == "--break-after": 1'u32 else: 0'u32)
      inc o.ctrlFlags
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
  if o.ctrlFlags > 1: return "--break-after and --ctrl-c-after: pass one of them"

proc run(o: Opts): int =
  var cmd = ""
  for a in o.command:
    if cmd.len > 0: cmd.add ' '
    cmd.add quoteArg(a)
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
      if o.breakAfter >= 0 and not broke and progressBytes(text) >= o.breakAfter:
        broke = true
        let sent = ptySendCtrl(s.pid, o.ctrlEvent)
        if sent.len > 0:
          failure = sent
          ptyKill(s)
          break
  finally:
    let code = ptyExitCode(s)
    let r = ptyFinish(s)
    let outText = stripEscapes(r.raw)
    stdout.write outText
    stdout.flushFile()
    result = if killed: exitTimeout elif failure.len > 0: exitUsage else: code
    if killed: stderr.writeLine "ptyrun: the child was still running after " & $o.timeoutSec & " s and was killed"
    if failure.len > 0: stderr.writeLine "ptyrun: " & failure

proc main(): int =
  let args = commandLineParams()
  if args.len == 0 or "--help" in args[0 ..< (if "--" in args: args.find("--") else: args.len)]:
    stdout.write helpText
    return (if args.len == 0: exitUsage else: 0)
  if args[0] == "--version":
    echo "ptyrun " & winddVersion
    return 0
  var o = Opts(answerOn: "to write disk", breakAfter: -1, ctrlEvent: 1, timeoutSec: 120, cols: 200)
  let bad = parse(args, o)
  if bad.len > 0: return die(bad)
  run(o)

discard setmode(1, 0x8000)   # stdout binary: the console's CRLF is already in the text
quit main()
