## attachspike.exe: RFC-0009 s2's throwaway child. It does what s3's elevated
## child will do, and reports each step: FreeConsole, AttachConsole to the
## parent, pull the parent's redirected std handles by DuplicateHandle (a 0
## means a console handle, replaced by CONIN$/CONOUT$), then print to stdout
## and stderr, read one line from the console, report the console width, the
## cwd and WINDD_TRACE, and tick for up to 120 s with a Ctrl+C handler that exits 4.
## Its facts also go to attachspike-<parent pid>.log beside the exe, since the
## console it writes to belongs to the parent. Driven by
## bench/relaunch_spike.ps1; built by bench/build_attachspike.nim.
## `--probe-wire <parent pid> <letters>` (RFC-0009 s1-probe-wire) is a second,
## short mode: no console work; it logs GetCommandLineW (raw UTF-16 to
## attachspike-<pid>-cmdline.bin), its parent pid (NtQueryInformationProcess),
## job membership, TokenUser SID and elevation, and per drive letter what it
## sees, to attachspike-<pid>-wire.log, then exits 0.
## `--session-line` (RFC-0009 s1-probe-ct) is a third: it prints one line to stdout
## with the inputs of `sessionOf` as this process sees them (GetConsoleMode on
## stdin and stderr, session id, WSF_VISIBLE, GetConsoleWindow NULL) and the
## `Session` windd's own sessionOf gives, then exits 0.
## `--hold`, `--probe-w` and `--probe-r` (RFC-0009 s1-probe-env, included from
## bench/attachspike_env.nim): a console holder, the Break-handler-across-attach
## probe and the close-delivery probe.
## `--probe-o` (RFC-0009 s1-probe-o, included from bench/attachspike_o.nim): the
## over-the-shoulder, Administrator-protection and credential-share child.
## Never part of windd.

import std/[os, strutils]
import ../src/windd/uac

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

type PBI = object
  exitStatus: int
  peb: pointer
  affinity, basePriority: int
  pid, ppid: int

{.push stdcall, dynlib: "kernel32".}
proc GetCommandLineW(): ptr Utf16Char {.importc.}
proc IsProcessInJob(p: Handle, job: Handle, res: ptr int32): int32 {.importc.}
proc QueryInformationJobObject(job: Handle, cls: uint32, info: pointer, n: uint32,
                               ret: ptr uint32): int32 {.importc.}
proc GetConsoleProcessList(list: ptr uint32, n: uint32): uint32 {.importc.}
proc GetDriveTypeW(root: WideCString): uint32 {.importc.}
proc QueryDosDeviceW(name: WideCString, buf: ptr Utf16Char, n: uint32): uint32 {.importc.}
proc GetCurrentProcessId(): uint32 {.importc.}
proc CloseHandle(h: Handle): int32 {.importc.}
{.pop.}
{.push stdcall, dynlib: "advapi32".}
proc OpenProcessToken(p: Handle, access: uint32, tok: ptr Handle): int32 {.importc.}
proc GetTokenInformation(tok: Handle, cls: uint32, info: pointer, n: uint32,
                         ret: ptr uint32): int32 {.importc.}
proc ConvertSidToStringSidW(sid: pointer, s: ptr ptr Utf16Char): int32 {.importc.}
{.pop.}
{.push stdcall, dynlib: "ntdll".}
proc NtQueryInformationProcess(p: Handle, cls: uint32, info: pointer, n: uint32,
                               ret: ptr uint32): int32 {.importc.}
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

proc wideLen(p: ptr Utf16Char): int =
  let a = cast[ptr UncheckedArray[Utf16Char]](p)
  while a[result].int != 0: inc result

proc wstr(p: ptr Utf16Char): string = $cast[WideCString](p)

proc sidOf(proc0: Handle): string =
  var tok: Handle
  if OpenProcessToken(proc0, 8, addr tok) == 0: return "open-token-failed " & $GetLastError()
  var buf: array[256, byte]
  var n: uint32
  if GetTokenInformation(tok, 1, addr buf[0], 256, addr n) == 0: return "gti-failed " & $GetLastError()
  let sidp = cast[ptr pointer](addr buf[0])[]
  var w: ptr Utf16Char
  if ConvertSidToStringSidW(sidp, addr w) == 0: return "sidstr-failed"
  result = wstr(w)
  var et, el: uint32
  discard GetTokenInformation(tok, 18, addr et, 4, addr n)
  discard GetTokenInformation(tok, 20, addr el, 4, addr n)
  result.add " elevationtype=" & $et & " elevated=" & $el
  discard CloseHandle(tok)

proc probeWire(a: seq[string]): int =
  let me = GetCurrentProcessId()
  let ppid = a[1]
  let dir = getAppDir()
  var log = open(dir / ("attachspike-" & ppid & "-wire.log"), fmWrite)
  proc note(s: string) =
    log.writeLine s
    log.flushFile
  let cl = GetCommandLineW()
  let n = wideLen(cl)
  note "cmdline-units=" & $n
  var f = open(dir / ("attachspike-" & ppid & "-cmdline.bin"), fmWrite)
  discard f.writeBuffer(cl, n * 2)
  f.close
  note "pid=" & $me
  var info: PBI
  var rl: uint32
  let st = NtQueryInformationProcess(GetCurrentProcess(), 0, addr info, sizeof(PBI).uint32, addr rl)
  note "ntstatus=" & $st & " ppid=" & $info.ppid & " callerpid=" & ppid
  var inJob: int32
  note "injob=" & $(IsProcessInJob(GetCurrentProcess(), 0, addr inJob) != 0 and inJob != 0)
  var ids: array[512, uint32]  # JOBOBJECT_BASIC_PROCESS_ID_LIST: two uint32 counts, 8-aligned ids
  var jr: uint32
  if QueryInformationJobObject(0, 3, addr ids[0], sizeof(ids).uint32, addr jr) != 0:
    let cnt = ids[1].int
    var s = ""
    for i in 0 ..< min(cnt, 250): s.add " " & $(cast[ptr UncheckedArray[uint64]](addr ids[2])[i])
    note "jobpids(" & $cnt & "):" & s
  else:
    note "jobpids err=" & $GetLastError()
  var cl2: array[32, uint32]
  let cc = GetConsoleProcessList(addr cl2[0], 32)
  var s2 = ""
  for i in 0 ..< min(cc.int, 32): s2.add " " & $cl2[i]
  note "consoleprocs(" & $cc & "):" & s2
  note "tokenuser=" & sidOf(GetCurrentProcess())
  let parent = OpenProcess(0x1000, 0, parseUInt(ppid).uint32)
  if parent != 0:
    var pj: int32
    note "parentinjob=" & $(IsProcessInJob(parent, 0, addr pj) != 0 and pj != 0)
  else:
    note "parentopen err=" & $GetLastError()
  if a.len > 2:
    for ch in a[2]:
      let root = $ch & ":\\"
      let t = GetDriveTypeW(newWideCString(root))
      let h = CreateFileW(newWideCString(root), 0x80, 7, nil, openExisting, 0x02000000, 0)
      let oe = if h == invalid: GetLastError() else: 0'u32
      var buf: array[1024, Utf16Char]
      let q = QueryDosDeviceW(newWideCString($ch & ":"), addr buf[0], buf.len.uint32)
      let tgt = if q == 0: "err " & $GetLastError() else: wstr(addr buf[0])
      note "letter " & $ch & ": drivetype=" & $t & " open=" & $(h != invalid) & " err=" & $oe &
           " dosdevice=[" & tgt & "]"
  note "done"
  0

type UserObjFlags = object
  inherit, reserved: int32
  flags: uint32

{.push stdcall, dynlib: "kernel32".}
proc GetConsoleMode(h: Handle, mode: ptr uint32): int32 {.importc.}
proc GetConsoleWindow(): Handle {.importc.}
proc ProcessIdToSessionId(pid: uint32, sid: ptr uint32): int32 {.importc.}
{.pop.}
{.push stdcall, dynlib: "user32".}
proc GetProcessWindowStation(): Handle {.importc.}
proc GetUserObjectInformationW(h: Handle, idx: int32, info: pointer, n: uint32,
                               ret: ptr uint32): int32 {.importc.}
{.pop.}

proc sessionLine(): int =
  var m: uint32
  let stdinCon = GetConsoleMode(GetStdHandle(stdIds[0]), addr m) != 0
  let stderrCon = GetConsoleMode(GetStdHandle(stdIds[2]), addr m) != 0
  var sid: uint32
  let sidOk = ProcessIdToSessionId(GetCurrentProcessId(), addr sid) != 0
  var uf: UserObjFlags
  var rl: uint32
  let winsta = GetProcessWindowStation()
  let ufOk = winsta != 0 and
             GetUserObjectInformationW(winsta, 1, addr uf, sizeof(uf).uint32, addr rl) != 0
  let visible = ufOk and (uf.flags and 1'u32) != 0   # WSF_VISIBLE
  let noWindow = GetConsoleWindow() == 0
  let sess = sessionOf(stdinCon, stderrCon, sid, visible)
  echo "session: stdinConsole=" & $stdinCon & " stderrConsole=" & $stderrCon &
       " sessionId=" & $sid & (if sidOk: "" else: "(failed)") &
       " winstaVisible=" & $visible & (if ufOk: "" else: "(query failed)") &
       " consoleWindowNull=" & $noWindow & " sessionOf=" & $sess
  0

include attachspike_env
include attachspike_o

proc main(): int =
  let a = commandLineParams()
  if a.len == 1 and a[0] == "--session-line": return sessionLine()
  if a.len >= 3 and a[0] == "--hold": return holdMode(a)
  if a.len == 7 and a[0] == "--probe-w": return probeW(a)
  if a.len == 4 and a[0] == "--probe-r": return probeR(a)
  if a.len >= 2 and a[0] == "--probe-wire": return probeWire(a)
  if a.len >= 5 and a[0] == "--probe-o": return probeO(a)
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
