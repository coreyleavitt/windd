## s13 gate: status=progress through the real exe.
##
## Redirected stderr is the UTF-8 whole-line path. The console path is driven
## through a ConPTY pseudo console (CreatePseudoConsole, 40 columns), so
## GetConsoleMode succeeds in the child and its progress goes through
## WriteConsoleW with the \r redraw.
##
## How the interval vectors discriminate (F20). A copy that must outlast an
## interval is made to by construction: the source is a sparse 256 GiB file
## (tests/support/bigfile.nim) read in 4 KiB transfers into `nul`, a copy that
## runs for hours, so at any moment the test looks it is mid-copy. The test
## watches stderr for a bounded time and then kills it. With the default
## interval (1000 ms) a line appears after one second, so:
##   - a long interval is honoured only if nothing has appeared after 2.5 s;
##   - a bad value (non-numeric, zero, negative) falls back to 1000 ms only if
##     the first line appears no sooner than about a second after the start
##     (a fallback to 1 ms, or to 0, prints at once) and does appear at all.
##
## Trap: unittest's `check` inside a helper proc does not fail the test, so
## helpers return a value and the test body checks it.

import std/[os, re, strutils, unittest]
import ../support/[bigfile, scratch, spawn]
import conpty

let exe = getEnv("WINDD_EXE")

var counter = 0

proc scratch(name: string): string =
  inc counter
  track(getTempDir() / ("windd_s13_" & $getCurrentProcessId() & "_" & $counter & "_" & name))

proc run(args: openArray[string]; intervalMs = ""): ChildRun =
  if intervalMs.len > 0:
    runWindd(exe, args, env = {"WINDD_PROGRESS_INTERVAL_MS": intervalMs})
  else:
    runWindd(exe, args)

proc bytesOf(n: int): string =
  result = newString(n)
  for i in 0 ..< n: result[i] = char(i mod 251)

const
  xfer = 4096
  total = 16 * 1024 * 1024
  hugeSize = 256'i64 * 1024 * 1024 * 1024
  rate = r"(Infinity B/s|[0-9.]+ [kMGTPEZY]?B/s)"

let progressRe = re(r"^([0-9]+) bytes( \([^)]*\))? copied, [0-9]+ s, " & rate & "$")

proc errLines(s: string): seq[string] =
  s.strip(leading = false, trailing = true, chars = {'\n', '\r'}).splitLines

proc progressBytes(l: string): int =
  var m: array[3, string]
  if l.match(progressRe, m): parseInt(m[0]) else: -1

var hugePath = ""

proc hugeSource(): string =
  ## Created on first use; a failure to create it fails the test that needs it.
  if hugePath.len == 0:
    let p = scratch("huge.bin")
    writeFile(p, "")
    extendSparse(p, hugeSize)
    hugePath = p
  hugePath

proc startLong(interval: string): Child =
  ## windd copying the huge source to nul with status=progress, still running
  ## when this returns and for hours after.
  spawn(exe, ["if=" & hugeSource(), "of=nul", "bs=" & $xfer, "--transfer-size=" & $xfer,
              "status=progress"], env = {"WINDD_PROGRESS_INTERVAL_MS": interval})

suite "status=progress, redirected":
  let sp = scratch("src.bin")
  writeFile(sp, bytesOf(total))
  let args = @["if=" & sp, "bs=" & $xfer, "--transfer-size=" & $xfer, "status=progress"]

  test "whole GNU-pattern lines before the three summary lines, no carriage return":
    let dp = scratch("dst.bin")
    let r = run(args & @["of=" & dp], intervalMs = "1")
    check r.code == 0
    check '\r' notin r.err
    check r.err.endsWith("\n")
    let l = r.err.errLines
    # At least one progress line: the copy is 4096 transfers, far longer than
    # the 1 ms interval, and the loop below needs a line to look at.
    check l.len >= 4
    if l.len >= 4:
      let n = l.len - 3
      check l[n] == $(total div xfer) & "+0 records in"
      check l[n + 1] == $(total div xfer) & "+0 records out"
      check l[n + 2].startsWith($total & " bytes (")
      var last = 0
      var ok = true
      for i in 0 ..< n:
        let b = l[i].progressBytes
        if b < 0 or b < last or (b mod xfer != 0 and b != total): ok = false
        last = b
      check ok
    check readFile(dp) == readFile(sp)
    removeFile(dp)

  test "default status and noxfer print no progress with the variable set":
    let dp = scratch("dst.bin")
    let base = @["if=" & sp, "of=" & dp, "bs=" & $xfer, "--transfer-size=" & $xfer]
    let d = run(base, intervalMs = "1")
    let n = run(base & @["status=noxfer"], intervalMs = "1")
    let z = run(base & @["status=none"], intervalMs = "1")
    check d.err.errLines.len == 3
    check n.err.errLines.len == 2
    check z.err == ""
    removeFile(dp)

  removeFile(sp)

suite "status=progress interval, on a copy that outlasts it":
  test "a long interval prints no progress line while the copy runs":
    let c = startLong("600000")
    while c.running and c.elapsedMs < 2500: sleep(10)
    let alive = c.running
    let seen = c.errText
    c.kill()
    discard c.finish()
    check alive                     # still copying, so the silence is the interval's
    check seen == ""                # the default (1000 ms) would have printed twice

  for bad in ["soon", "0", "-5", "1.5", "12x"]:
    test "an interval of '" & bad & "' falls back to one second":
      let c = startLong(bad)
      let seen = c.waitErrContains(" copied, ", 30000)
      let at = c.elapsedMs
      let first = c.errText.errLines[0]
      c.kill()
      discard c.finish()
      check seen
      check at >= 900               # not 1 ms and not 0: nothing before about a second
      check first.progressBytes >= 0

  if hugePath.len > 0: removeFile(hugePath)

# ---- the console path, through a ConPTY pseudo console ----

proc frames(raw: string): seq[string] =
  ## ConPTY renders each \r redraw as a cursor-home (ESC [ H) followed by the
  ## new text. Split on that, drop the other escape sequences, keep the text up
  ## to the first line break (the last frame is followed by the summary).
  let csi = re"\x1B\[[0-9;?]*[A-Za-z]"
  let osc = re"\x1B\][^\x07]*\x07"
  let parts = raw.split("\x1B[H")
  for i in 1 ..< parts.len:
    var t = parts[i].replace(osc, "").replace(csi, "")
    let nl = t.find("\r\n")
    if nl >= 0: t = t[0 ..< nl]
    result.add t

proc consoleRun(cols: int): tuple[pty: Pty, dp, sp: string] =
  result.sp = scratch("src.bin")
  result.dp = scratch("dst.bin")
  writeFile(result.sp, bytesOf(total))
  putEnv("WINDD_PROGRESS_INTERVAL_MS", "1")
  result.pty = runInPty("\"" & exe & "\" if=" & result.sp & " of=" & result.dp &
                        " bs=" & $xfer & " --transfer-size=" & $xfer & " status=progress",
                        cols, 25)
  delEnv("WINDD_PROGRESS_INTERVAL_MS")

suite "status=progress, console (ConPTY)":
  for cols in [40, 20]:
    test "redraws in place and clips to the console width, " & $cols & " columns":
      let (r, dp, sp) = consoleRun(cols)
      check r.ok
      if not r.ok: echo "ConPTY failed: ", r.why
      check r.code == 0
      let f = r.raw.frames
      # How many frames the renderer shows depends on its repaint cadence, so
      # only that there is at least one (the copy ran for many 1 ms intervals).
      # Every frame there is must obey the clip; each unclipped line is longer
      # than the console, so the widest is held to the clip width.
      check f.len >= 1
      var starts = true
      var widest = 0
      var clipped = true
      for t in f:
        if not t.startsWith(re"[0-9]+ bytes \("): starts = false
        widest = max(widest, t.len)
        if t.len > cols - 1: clipped = false         # never reaches the last column
        if "/s" in t and cols < 60: clipped = false  # the rate is past the clip
      check starts
      check clipped
      check widest >= cols - 3                       # and it was long enough to need it
      # The unfinished line is ended once, then the three summary lines.
      # The whole stream is now drained to EOF, so the renderer's own mode
      # sequences (cursor show, etc.) can sit between the lines; drop them.
      let home = r.raw.rfind("\x1B[H")
      check home >= 0
      if home >= 0:
        let tail = r.raw[home .. ^1].replace(re"\x1B\[[0-9;?]*[A-Za-z]", "")
        let recs = $(total div xfer)
        check tail.contains(re("\\r\\n" & recs & "\\+0 records in\\r\\n" & recs &
                               "\\+0 records out\\r\\n[0-9]+ bytes"))
      check readFile(dp) == readFile(sp)
      removeFile(dp)
      removeFile(sp)
