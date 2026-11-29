## attachspike.exe: RFC-0009 s2's throwaway child. It does what s3's elevated
## child will do, and reports each step: FreeConsole, AttachConsole to the
## parent, pull the parent's redirected std handles by DuplicateHandle (a 0
## means a console handle, replaced by CONIN$/CONOUT$), then print to stdout
## and stderr, read one line from the console, report the console width, the
## cwd and WINDD_TRACE, and tick for up to 120 s with a Ctrl+C handler that exits 4.
## Its facts also go to attachspike-<parent pid>.log beside the exe, since the
## console it writes to belongs to the parent. Driven by
## tests/host/relaunch_spike.ps1; built by bench/build_attachspike.nim.
## Never part of windd.

import std/[os, strutils]

type
  Handle = int
  Coord = object
    x, y: int16
  SmallRect = object
    left, top, right, bottom: int16
  Csbi = object
    size, cursor: Coord
    attrs: uint16
    window: SmallRect
    maxSize: Coord
  CtrlHandler = proc (t: uint32): int32 {.stdcall, gcsafe, raises: [].}

{.push stdcall, dynlib: "kernel32".}
proc FreeConsole(): int32 {.importc.}
proc AttachConsole(pid: uint32): int32 {.importc.}
proc GetLastError(): uint32 {.importc.}
proc OpenProcess(access: uint32, inherit: int32, pid: uint32): Handle {.importc.}
proc GetCurrentProcess(): Handle {.importc.}
proc DuplicateHandle(srcProc, src, dstProc: Handle, dst: ptr Handle, access: uint32,
                     inherit: int32, opts: uint32): int32 {.importc.}
proc SetStdHandle(which: uint32, h: Handle): int32 {.importc.}
proc GetStdHandle(which: uint32): Handle {.importc.}
proc GetFileType(h: Handle): uint32 {.importc.}
proc CreateFileW(name: WideCString, access, share: uint32, sa: pointer,
                 disp, flags: uint32, tmpl: Handle): Handle {.importc.}
proc WriteFile(h: Handle, buf: pointer, n: uint32, written: ptr uint32, ov: pointer): int32 {.importc.}
proc ReadConsoleW(h: Handle, buf: pointer, n: uint32, got: ptr uint32, ctl: pointer): int32 {.importc.}
proc GetConsoleScreenBufferInfo(h: Handle, info: ptr Csbi): int32 {.importc.}
proc SetConsoleCtrlHandler(h: CtrlHandler, add: int32): int32 {.importc.}
proc ExitProcess(code: uint32) {.importc.}
proc GetCurrentDirectoryW(n: uint32, buf: ptr Utf16Char): uint32 {.importc.}
proc GetEnvironmentVariableW(name: WideCString, buf: ptr Utf16Char, n: uint32): uint32 {.importc.}
proc Sleep(ms: uint32) {.importc.}
{.pop.}

const
  stdIds = [0xFFFFFFF6'u32, 0xFFFFFFF5'u32, 0xFFFFFFF4'u32]  # input, output, error
  stdNames = ["stdin", "stdout", "stderr"]
  invalid = -1
  processDupHandle = 0x40'u32
  duplicateSameAccess = 2'u32
  genericRW = 0xC0000000'u32
  shareRW = 3'u32
  openExisting = 3'u32
  ctrlMsg: cstring = "spike: ctrl\r\n"

var outH, errH: Handle

proc say(h: Handle, s: string) =
  let line = s & "\r\n"
  var n: uint32
  discard WriteFile(h, unsafeAddr line[0], line.len.uint32, addr n, nil)

proc onCtrl(t: uint32): int32 {.stdcall, gcsafe, raises: [].} =
  # Only a CTRL_C (0) or CTRL_BREAK (1) ends the spike with 4; it uses no Nim
  # heap, since this runs on a thread the console made.
  if t <= 1:
    var n: uint32
    {.cast(gcsafe).}:
      discard WriteFile(outH, ctrlMsg, ctrlMsg.len.uint32, addr n, nil)
    ExitProcess(4)
  0

proc fromWide(buf: openArray[Utf16Char], n: int): string =
  var w = newSeq[Utf16Char](n + 1)
  for i in 0 ..< n: w[i] = buf[i]
  $cast[WideCString](addr w[0])

proc main(): int =
  let a = commandLineParams()
  if a.len == 1 and a[0] == "--version":
    echo "attachspike 1"
    return 0
  if a.len != 5 or a[0] != "--spike-attach":
    stderr.writeLine "usage: attachspike --spike-attach <parent pid> <h0> <h1> <h2>"
    return 2
  let ppid = parseUInt(a[1]).uint32
  let vals = [parseBiggestInt(a[2]), parseBiggestInt(a[3]), parseBiggestInt(a[4])]
  var log = open(getAppDir() / ("attachspike-" & a[1] & ".log"), fmWrite)
  proc note(s: string) =
    log.writeLine s
    log.flushFile

  note "free=" & $FreeConsole()
  let att = AttachConsole(ppid)
  note "attach=" & $att & " err=" & $(if att == 0: GetLastError() else: 0'u32)
  let parent = OpenProcess(processDupHandle, 0, ppid)
  note "openparent=" & $(parent != 0) & " err=" & $(if parent == 0: GetLastError() else: 0'u32)
  for i in 0 .. 2:
    let before = GetStdHandle(stdIds[i])
    var h: Handle = invalid
    var how: string
    if vals[i] != 0:
      let ok = DuplicateHandle(parent, vals[i].Handle, GetCurrentProcess(), addr h, 0, 0, duplicateSameAccess)
      how = "dup ok=" & $ok & " err=" & $(if ok == 0: GetLastError() else: 0'u32)
    else:
      h = CreateFileW(newWideCString(if i == 0: "CONIN$" else: "CONOUT$"), genericRW, shareRW, nil,
                      openExisting, 0, 0)
      how = "console open=" & $(h != invalid) & " err=" & $(if h == invalid: GetLastError() else: 0'u32)
    discard SetStdHandle(stdIds[i], h)
    note stdNames[i] & ": value=" & $vals[i] & " afterattach=" & $before & " " & how &
         " type=" & $GetFileType(h)
  outH = GetStdHandle(stdIds[1])
  errH = GetStdHandle(stdIds[2])
  discard SetConsoleCtrlHandler(nil, 0)
  note "ctrlhandler=" & $SetConsoleCtrlHandler(onCtrl, 1)

  say outH, "spike: stdout line"
  say errH, "spike: stderr line"

  let conin = CreateFileW(newWideCString("CONIN$"), genericRW, shareRW, nil, openExisting, 0, 0)
  say outH, "spike: type a line and press Enter:"
  var buf: array[256, Utf16Char]
  var got: uint32
  let r = ReadConsoleW(conin, addr buf[0], buf.len.uint32, addr got, nil)
  let typed = fromWide(buf, got.int).strip(chars = {'\r', '\n'})
  note "read ok=" & $r & " err=" & $(if r == 0: GetLastError() else: 0'u32) & " text=[" & typed & "]"
  say outH, "spike: read [" & typed & "]"

  let conout = CreateFileW(newWideCString("CONOUT$"), genericRW, shareRW, nil, openExisting, 0, 0)
  var info: Csbi
  let w = GetConsoleScreenBufferInfo(conout, addr info)
  let width = int(info.window.right) - int(info.window.left) + 1
  note "csbi ok=" & $w & " width=" & $width & " buffer=" & $info.size.x
  say outH, "spike: width " & $width

  var cwd: array[1024, Utf16Char]
  let cn = GetCurrentDirectoryW(cwd.len.uint32, addr cwd[0])
  var ev: array[1024, Utf16Char]
  let en = GetEnvironmentVariableW(newWideCString("WINDD_TRACE"), addr ev[0], ev.len.uint32)
  let cwdS = fromWide(cwd, cn.int)
  let envS = (if en == 0: "<unset>" else: fromWide(ev, en.int))
  note "cwd=" & cwdS
  note "WINDD_TRACE=" & envS
  say outH, "spike: cwd " & cwdS
  say outH, "spike: WINDD_TRACE " & envS

  for i in 1 .. 600:
    say outH, "spike: tick " & $i & " bytes (200 ms) -- press Ctrl+C now"
    Sleep(200)
  note "done"
  say outH, "spike: done"
  0

quit main()
