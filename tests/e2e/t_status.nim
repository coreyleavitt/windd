## s13 gate: status=progress through the real exe.
##
## Redirected stderr is the UTF-8 whole-line path. The console path is driven
## through a ConPTY pseudo console (CreatePseudoConsole, 40 columns), so
## GetConsoleMode succeeds in the child and its progress goes through
## WriteConsoleW with the \r redraw.
##
## Trap: unittest's `check` inside a helper proc does not fail the test, so
## helpers return a value and the test body checks it.

import std/[os, osproc, re, streams, strutils, unittest]
import conpty

let exe = getEnv("WINDD_EXE")

type Run = object
  code: int
  err, outp: string

var counter = 0

proc scratch(name: string): string =
  inc counter
  getTempDir() / ("windd_s13_" & $getCurrentProcessId() & "_" & $counter & "_" & name)

proc drain(s: Stream): string =
  ## Not readAll: on a process pipe it did not return while the child wrote many
  ## small stderr lines (observed in the container).
  while true:
    let c = s.readStr(512)
    if c.len == 0: break
    result.add c

proc run(args: openArray[string]): Run =
  let p = startProcess(exe, args = @args, options = {})
  result.err = p.errorStream.drain()
  result.outp = p.outputStream.drain()
  result.code = p.waitForExit()
  p.close()

proc bytesOf(n: int): string =
  result = newString(n)
  for i in 0 ..< n: result[i] = char(i mod 251)

const
  xfer = 4096
  total = 2 * 1024 * 1024
  rate = r"(Infinity B/s|[0-9.]+ [kMGTPEZY]?B/s)"

let progressRe = re(r"^([0-9]+) bytes( \([^)]*\))? copied, [0-9]+ s, " & rate & "$")

proc errLines(s: string): seq[string] =
  s.strip(leading = false, trailing = true, chars = {'\n', '\r'}).splitLines

proc progressBytes(l: string): int =
  var m: array[3, string]
  if l.match(progressRe, m): parseInt(m[0]) else: -1

proc elapsedMs(summary: string): float =
  ## The elapsed time the final summary line reports ("..., 0.0123 s, ..."), in
  ## milliseconds; -1 when the line has no such field.
  var m: array[1, string]
  if summary.find(re"copied, ([0-9.eE+-]+) s,", m) >= 0: parseFloat(m[0]) * 1000.0
  else: -1.0

proc maxProgressLines(r: Run; intervalMs: int): int =
  ## Timing-independent bound: progress is at most one line per interval (RFC-0001
  ## / progress.nim), so a copy that took E ms prints at most floor(E / I) of
  ## them, however slow the machine. The epsilon absorbs the summary's "%g"
  ## rounding of the elapsed seconds. -1 when the summary cannot be read.
  let l = r.err.errLines
  if l.len < 3: return -1
  let e = l[l.len - 1].elapsedMs
  if e < 0: return -1
  int(e / float(intervalMs) + 1e-3)

suite "status=progress, redirected":
  let sp = scratch("src.bin")
  writeFile(sp, bytesOf(total))
  let args = @["if=" & sp, "bs=" & $xfer, "--transfer-size=" & $xfer, "status=progress"]

  test "whole GNU-pattern lines before the three summary lines, no carriage return":
    let dp = scratch("dst.bin")
    putEnv("WINDD_PROGRESS_INTERVAL_MS", "1")
    let r = run(args & @["of=" & dp])
    delEnv("WINDD_PROGRESS_INTERVAL_MS")
    check r.code == 0
    check '\r' notin r.err
    check r.err.endsWith("\n")
    let l = r.err.errLines
    check l.len >= 5
    if l.len >= 5:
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

  test "a long interval prints at most one progress line per interval":
    let dp = scratch("dst.bin")
    putEnv("WINDD_PROGRESS_INTERVAL_MS", "600000")
    let r = run(args & @["of=" & dp])
    delEnv("WINDD_PROGRESS_INTERVAL_MS")
    check r.code == 0
    let bound = r.maxProgressLines(600000)
    check bound >= 0
    check r.err.errLines.len - 3 <= bound   # 0 unless the copy took ten minutes
    removeFile(dp)

  test "default status and noxfer print no progress with the variable set":
    let dp = scratch("dst.bin")
    putEnv("WINDD_PROGRESS_INTERVAL_MS", "1")
    let d = run(@["if=" & sp, "of=" & dp, "bs=" & $xfer, "--transfer-size=" & $xfer])
    let n = run(@["if=" & sp, "of=" & dp, "bs=" & $xfer, "--transfer-size=" & $xfer,
                  "status=noxfer"])
    let z = run(@["if=" & sp, "of=" & dp, "bs=" & $xfer, "--transfer-size=" & $xfer,
                  "status=none"])
    delEnv("WINDD_PROGRESS_INTERVAL_MS")
    check d.err.errLines.len == 3
    check n.err.errLines.len == 2
    check z.err == ""
    removeFile(dp)

  test "a bad interval falls back to the default":
    # A small copy, so the bound is usually 0; the assertion is the bound, not 0:
    # a slow machine that lets the copy cross a second still passes, while an
    # interval that fell back to something tiny still fails.
    let dp = scratch("dst.bin")
    let small = scratch("small.bin")
    writeFile(small, bytesOf(16 * xfer))
    putEnv("WINDD_PROGRESS_INTERVAL_MS", "soon")
    let r = run(@["if=" & small, "bs=" & $xfer, "--transfer-size=" & $xfer,
                  "status=progress", "of=" & dp])
    delEnv("WINDD_PROGRESS_INTERVAL_MS")
    check r.code == 0
    let bound = r.maxProgressLines(1000)
    check bound >= 0
    check r.err.errLines.len - 3 <= bound
    removeFile(small)
    removeFile(dp)

  removeFile(sp)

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
      check f.len >= 3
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
      let tail = r.raw[r.raw.rfind("\x1B[H") .. ^1].replace(re"\x1B\[[0-9;?]*[A-Za-z]", "")
      check re"\r\n512\+0 records in\r\n512\+0 records out\r\n[0-9]+ bytes" in tail
      check readFile(dp) == readFile(sp)
      removeFile(dp)
      removeFile(sp)