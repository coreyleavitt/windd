## Included by attachspike.nim: the children of RFC-0009 s1-probe-env.
## `--hold <ms> <log> [flag]`   a console holder (process A of fact w): a Break/C
##   handler that returns TRUE; when <flag> appears it generates CTRL_BREAK then
##   CTRL_C on its console (group 0), from a process that is not the prober.
## `--probe-w <pidA> <plain|ignore|late> <self|holder> <log> <flag>`  fact w.
## `--probe-r <parent pid> <log> <hold ms>`  fact r: attach, hold an exclusive
##   lock file, tick on the console, log CTRL_CLOSE and the unlock, watch the parent.
## Every line goes to <log> (append) with GetTickCount64 stamps, because the
## console these run on may die with the test.

{.push stdcall, dynlib: "kernel32".}
proc GenerateConsoleCtrlEvent(ev, group: uint32): int32 {.importc.}
proc GetTickCount64(): uint64 {.importc.}
proc WaitForSingleObject(h: Handle, ms: uint32): uint32 {.importc.}
proc DeleteFileW(name: WideCString): int32 {.importc.}
{.pop.}

const
  appendData = 0x4'u32
  openAlways = 4'u32
  synchronizeAcc = 0x100000'u32
  evNames: array[8, cstring] = ["handler: CTRL_C (0)\r\n", "handler: CTRL_BREAK (1)\r\n",
    "handler: CTRL_CLOSE (2)\r\n", "handler: event 3\r\n", "handler: event 4\r\n",
    "handler: CTRL_LOGOFF (5)\r\n", "handler: CTRL_SHUTDOWN (6)\r\n", "handler: other\r\n"]

var
  envLog: Handle = invalid
  lockH: Handle = invalid
  lockPath: WideCString
  evCount: array[8, int]
  pidTag: array[24, char]
  pidTagLen: int
  closeSeen: bool
  watchClose: bool

proc stampLine(prefix: cstring, v: uint64) =
  # heap-free: safe in a console handler thread
  var buf: array[96, char]
  var i = 0
  var p = 0
  while prefix[p] != '\0' and i < 60:
    buf[i] = prefix[p]; inc i; inc p
  var digits: array[24, char]
  var d = 0
  var x = v
  if x == 0:
    digits[0] = '0'
    d = 1
  while x > 0:
    digits[d] = char(ord('0') + int(x mod 10))
    x = x div 10
    inc d
  while d > 0:
    dec d
    buf[i] = digits[d]
    inc i
  buf[i] = '\r'
  buf[i + 1] = '\n'
  var n: uint32
  {.cast(gcsafe).}:
    discard WriteFile(envLog, addr buf[0], (i + 2).uint32, addr n, nil)

proc envOpen(path: string) =
  envLog = CreateFileW(newWideCString(path), appendData, shareRW, nil, openAlways, 0, 0)
  let tag = "pid " & $GetCurrentProcessId() & " "
  pidTagLen = tag.len
  for i in 0 ..< tag.len: pidTag[i] = tag[i]

proc note(s: string, tag = "") =
  let line = $GetTickCount64() & " " & tag & s & "\r\n"
  var n: uint32
  discard WriteFile(envLog, unsafeAddr line[0], line.len.uint32, addr n, nil)

proc cstrLen(s: cstring): int =
  while s[result] != '\0': inc result

proc probeCtrl(t: uint32): int32 {.stdcall, gcsafe, raises: [].} =
  # no Nim heap: this is a thread the console made
  let k = if t > 6: 7 else: int(t)
  {.cast(gcsafe).}:
    atomicInc(evCount[k])
    var tn: uint32
    discard WriteFile(envLog, addr pidTag[0], pidTagLen.uint32, addr tn, nil)
    var n: uint32
    discard WriteFile(envLog, evNames[k], cstrLen(evNames[k]).uint32, addr n, nil)
    stampLine("  at ", GetTickCount64())
    if t == 2 and watchClose and not closeSeen:
      closeSeen = true
      if lockH != invalid:
        discard CloseHandle(lockH)
        lockH = invalid
        discard DeleteFileW(lockPath)
        stampLine("  unlock landed at ", GetTickCount64())
      Sleep(300)
      stampLine("  close handler done at ", GetTickCount64())
  if t <= 1: 1 else: 0

proc counts(): string =
  "counts: ctrl_c=" & $evCount[0] & " ctrl_break=" & $evCount[1] & " close=" & $evCount[2] &
    " other=" & $(evCount[3] + evCount[4] + evCount[5] + evCount[6] + evCount[7])

proc holdMode(a: seq[string]): int =
  # a: --hold <ms> <log> [flag]
  envOpen(a[2])
  discard SetConsoleCtrlHandler(nil, 0)   # the launcher's "ignore Ctrl+C" flag is inherited
  note "pid=" & $GetCurrentProcessId() & " handler=" & $SetConsoleCtrlHandler(probeCtrl, 1), "holder: "
  let flag = if a.len > 3: a[3] else: ""
  var fired = false
  let until = GetTickCount64() + parseUInt(a[1]).uint64
  while GetTickCount64() < until:
    if flag.len > 0 and not fired and fileExists(flag):
      fired = true
      Sleep(300)
      let ev = readFile(flag).strip
      note "gen " & ev & "=" & $GenerateConsoleCtrlEvent(if ev == "break": 1 else: 0, 0), "holder: "
    Sleep(50)
  note counts(), "holder: "
  0

proc probeW(a: seq[string]): int =
  # a: --probe-w <pidA> <plain|ignore|late> <self|holder> <break|ctrlc> <log> <flag>
  let pidA = parseUInt(a[1]).uint32
  let mode = a[2]
  let delivery = a[3]
  let ev = a[4]
  envOpen(a[5])
  note "pid=" & $GetCurrentProcessId() & " mode=" & mode & " delivery=" & delivery & " event=" & ev, "child: "
  note "inherited-ignore cleared=" & $SetConsoleCtrlHandler(nil, 0), "child: "
  var cl: array[32, uint32]
  note "console processes before switch=" & $GetConsoleProcessList(addr cl[0], 32), "child: "
  if mode != "late":
    if mode == "ignore": note "ignore(nil,TRUE)=" & $SetConsoleCtrlHandler(nil, 1), "child: "
    note "register=" & $SetConsoleCtrlHandler(probeCtrl, 1), "child: "
  note "free=" & $FreeConsole(), "child: "
  let att = AttachConsole(pidA)
  note "attach=" & $att & " err=" & $(if att == 0: GetLastError() else: 0'u32), "child: "
  if att == 0: return 3
  if mode == "late":
    note "ignore(nil,TRUE)=" & $SetConsoleCtrlHandler(nil, 1), "child: "
    note "register=" & $SetConsoleCtrlHandler(probeCtrl, 1), "child: "
  let n = GetConsoleProcessList(addr cl[0], 32)
  var hasA = false
  for i in 0 ..< min(int(n), 32):
    if cl[i] == pidA: hasA = true
  note "console processes after switch=" & $n & " holder-on-it=" & $hasA, "child: "
  if delivery == "self":
    Sleep(300)
    note "gen " & ev & "=" & $GenerateConsoleCtrlEvent(if ev == "break": 1 else: 0, 0), "child: "
    Sleep(1000)
  else:
    let f = open(a[6], fmWrite)
    f.write(ev)
    f.close()
    Sleep(3000)
  note counts(), "child: "
  0

proc probeR(a: seq[string]): int =
  # a: --probe-r <parent pid> <log> <hold ms>
  let ppid = parseUInt(a[1]).uint32
  envOpen(a[2])
  lockPath = newWideCString(a[2] & ".lock")
  lockH = CreateFileW(lockPath, genericRW, 0, nil, 2, 0, 0)
  note "pid=" & $GetCurrentProcessId() & " lock held=" & $(lockH != invalid), "child: "
  watchClose = true
  note "ignore(nil,TRUE)=" & $SetConsoleCtrlHandler(nil, 1), "child: "
  let parent = OpenProcess(synchronizeAcc, 0, ppid)
  note "free=" & $FreeConsole(), "child: "
  let att = AttachConsole(ppid)
  note "attach=" & $att & " err=" & $(if att == 0: GetLastError() else: 0'u32), "child: "
  if att == 0: return 3
  # fact w: a handler registered before FreeConsole is lost, so register after the attach
  note "register=" & $SetConsoleCtrlHandler(probeCtrl, 1), "child: "
  let co = CreateFileW(newWideCString("CONOUT$"), genericRW, shareRW, nil, openExisting, 0, 0)
  discard SetStdHandle(stdIds[1], co)
  let ticks = int(parseUInt(a[3]) div 200)
  var parentGone = false
  for i in 1 .. ticks:
    say co, "copy: block " & $i & " (probe-r)"
    if not parentGone and parent != 0 and WaitForSingleObject(parent, 0) == 0:
      parentGone = true
      note "parent exited (seen)", "child: "
    if i mod 5 == 0: note "tick " & $i, "child: "
    Sleep(200)
  note "done, " & counts() & " closeSeen=" & $closeSeen, "child: "
  0
