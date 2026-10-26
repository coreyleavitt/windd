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

  test "a long interval prints no progress line on a fast copy":
    let dp = scratch("dst.bin")
    putEnv("WINDD_PROGRESS_INTERVAL_MS", "600000")
    let r = run(args & @["of=" & dp])
    delEnv("WINDD_PROGRESS_INTERVAL_MS")
    check r.code == 0
    check r.err.errLines.len == 3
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
    let dp = scratch("dst.bin")
    putEnv("WINDD_PROGRESS_INTERVAL_MS", "soon")
    let r = run(args & @["of=" & dp])
    delEnv("WINDD_PROGRESS_INTERVAL_MS")
    check r.code == 0
    check r.err.errLines.len == 3
    removeFile(dp)

  removeFile(sp)

# ---- the console path, through a ConPTY pseudo console ----

type
  StartupInfoEx {.pure.} = object
    cb: uint32
    reserved, desktop, title: pointer
    x, y, xSize, ySize, xCount, yCount, fill: uint32
    flags: uint32
    showWindow, cbReserved2: uint16
    reserved2: pointer
    hStdInput, hStdOutput, hStdError: pointer
    attrList: pointer
  ProcessInfo {.pure.} = object
    hProcess, hThread: pointer
    pid, tid: uint32

{.push stdcall, dynlib: "kernel32.dll".}
proc CreatePipe(r, w: ptr pointer; sa: pointer; size: uint32): int32 {.importc.}
proc CreatePseudoConsole(size: uint32; hIn, hOut: pointer; flags: uint32;
                         hPC: ptr pointer): int32 {.importc.}
proc ClosePseudoConsole(hPC: pointer) {.importc.}
proc InitializeProcThreadAttributeList(l: pointer; count, flags: uint32;
                                       size: ptr csize_t): int32 {.importc.}
proc UpdateProcThreadAttribute(l: pointer; flags: uint32; attr: uint; value: pointer;
                               size: csize_t; prev, retSize: pointer): int32 {.importc.}
proc CreateProcessW(app, cmd: pointer; pa, ta: pointer; inherit: int32; flags: uint32;
                    env, dir: pointer; si: ptr StartupInfoEx; pi: ptr ProcessInfo): int32 {.importc.}
proc WaitForSingleObject(h: pointer; ms: uint32): uint32 {.importc.}
proc GetExitCodeProcess(h: pointer; code: ptr uint32): int32 {.importc.}
proc PeekNamedPipe(h: pointer; buf: pointer; size: uint32; read, avail, left: ptr uint32): int32 {.importc.}
proc ReadFile(h: pointer; buf: pointer; n: uint32; got: ptr uint32; ov: pointer): int32 {.importc.}
proc CloseHandle(h: pointer): int32 {.importc.}
{.pop.}

var closing: pointer

type Pty = object
  ok: bool
  why: string
  code: int
  raw: string

proc runInPty(cmdline: string; cols, rows: int): Pty =
  var inR, inW, outR, outW, hPC: pointer
  if CreatePipe(addr inR, addr inW, nil, 0) == 0 or
     CreatePipe(addr outR, addr outW, nil, 0) == 0:
    result.why = "CreatePipe failed"
    return
  let hr = CreatePseudoConsole(uint32(cols) or (uint32(rows) shl 16), inR, outW, 0, addr hPC)
  if hr != 0:
    result.why = "CreatePseudoConsole hr=0x" & toHex(int(hr), 8)
    return
  var size: csize_t
  discard InitializeProcThreadAttributeList(nil, 1, 0, addr size)
  var attrs = newSeq[byte](int(size))
  if InitializeProcThreadAttributeList(addr attrs[0], 1, 0, addr size) == 0:
    result.why = "InitializeProcThreadAttributeList failed"
    return
  if UpdateProcThreadAttribute(addr attrs[0], 0, 0x20016'u, hPC, csize_t(sizeof(pointer)),
                               nil, nil) == 0:
    result.why = "UpdateProcThreadAttribute failed"
    return
  var si: StartupInfoEx
  si.cb = uint32(sizeof(StartupInfoEx))
  si.attrList = addr attrs[0]
  # Without this the child inherits this process's (redirected) standard handles
  # instead of the pseudo console's.
  si.flags = 0x100'u32            # STARTF_USESTDHANDLES
  si.hStdInput = cast[pointer](-1)
  si.hStdOutput = cast[pointer](-1)
  si.hStdError = cast[pointer](-1)
  var pi: ProcessInfo
  var cmd = newSeq[uint16](cmdline.len + 1)
  for i, c in cmdline: cmd[i] = uint16(ord(c))
  if CreateProcessW(nil, addr cmd[0], nil, nil, 0, 0x80000'u32, nil, nil, addr si,
                    addr pi) == 0:
    result.why = "CreateProcessW failed"
    return
  discard CloseHandle(inR)               # the pseudo console holds its own copies
  discard CloseHandle(outW)
  discard WaitForSingleObject(pi.hProcess, 60000)
  var code: uint32
  discard GetExitCodeProcess(pi.hProcess, addr code)
  result.code = int(code)
  # Closing the pseudo console flushes the final frame and ends the output
  # pipe. Before Windows 11 24H2 it can block until the pipe is drained, so
  # it runs on its own thread while this one reads to the end.
  closing = hPC
  var th: Thread[void]
  createThread(th, proc () {.thread.} = ClosePseudoConsole(closing))
  var buf = newString(65536)
  while true:
    var got: uint32
    if ReadFile(outR, addr buf[0], 65536'u32, addr got, nil) == 0 or got == 0: break
    result.raw.add buf[0 ..< int(got)]
  joinThread(th)
  discard CloseHandle(pi.hProcess)
  result.ok = true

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
      let tail = r.raw[r.raw.rfind("\x1B[H") .. ^1]
      check re"\r\n512\+0 records in\r\n512\+0 records out\r\n[0-9]+ bytes" in tail
      check readFile(dp) == readFile(sp)
      removeFile(dp)
      removeFile(sp)