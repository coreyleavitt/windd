## Shared test harness: run a command line inside a ConPTY pseudo console.
##
## Lifecycle (documented ConPTY contract, and the fix for s13's hang): the
## output pipe is read continuously on its own thread; the child is waited for
## with a timeout and killed if it overruns; only then ClosePseudoConsole, which
## flushes the last frame and ends the pipe; the reader is joined at EOF. One
## session at a time (the reader state is module-global).

import std/[locks, os, strutils]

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
proc ReadFile(h: pointer; buf: pointer; n: uint32; got: ptr uint32; ov: pointer): int32 {.importc.}
proc CloseHandle(h: pointer): int32 {.importc.}
proc SetHandleInformation(h: pointer; mask, flags: uint32): int32 {.importc.}
proc CancelIoEx(h: pointer; ov: pointer): int32 {.importc.}
proc TerminateProcess(h: pointer; code: uint32): int32 {.importc.}
proc GetLastError(): uint32 {.importc.}
proc WriteFile(h: pointer; buf: pointer; n: uint32; written: ptr uint32; ov: pointer): int32 {.importc.}
proc AttachConsole(pid: uint32): int32 {.importc.}
proc FreeConsole(): int32 {.importc.}
proc GenerateConsoleCtrlEvent(event, group: uint32): int32 {.importc.}
proc SetConsoleCtrlHandler(handler: pointer; add: int32): int32 {.importc.}
{.pop.}

const
  createNewProcessGroup* = 0x200'u32

var
  readerPipe: pointer
  inputWrite: pointer     # our end of the pseudo console's input pipe; ptyWrite types into it
  readerBuf: string
  readerLock: Lock
  readerEnded: bool
  reader: Thread[void]

initLock(readerLock)

proc readerDone(): bool =
  withLock readerLock: result = readerEnded

proc waitReaderDone(ms: int): bool =
  var waited = 0
  while not readerDone():
    if waited >= ms: return false
    sleep(5)
    waited += 5
  true

proc GetProcessTimes(h: pointer; c, e, k, u: ptr uint64): int32
  {.importc, stdcall, dynlib: "kernel32.dll".}

type PtySession* = object
  ok*: bool              ## the child was created
  why*: string           ## why not, when it was not
  pid*: uint32
  created*: uint64       ## its creation time (FILETIME), read at the start: see noChildrenSoon
  hProcess, hPC: pointer
  closed: bool
  pcClosed: bool         ## ClosePseudoConsole was already called (ptyCloseConsole)

type Pty* = object
  ok*: bool              ## created, exited by itself within the timeout, closed cleanly
  why*: string
  code*: int
  raw*: string

proc ptyStart*(cmdline: string; cols, rows: int; extraFlags: uint32 = 0;
               stdIn: pointer = nil; stdOut: pointer = nil;
               stdErr: pointer = nil): PtySession =
  ## `extraFlags` are added to the creation flags (EXTENDED_STARTUPINFO_PRESENT
  ## is always set), for example `createNewProcessGroup`.
  ## `stdIn`, `stdOut` and `stdErr` are optional handles the child gets as that
  ## standard stream. When any is given, exactly the given handles are made
  ## inheritable and listed in the attribute list's handle list, and the child
  ## inherits them (bInheritHandles TRUE); a stream not given is the pseudo
  ## console's, as with none given, which is the call without inheritance.
  var given: seq[pointer]       # the handle list: given, deduplicated
  for h in [stdIn, stdOut, stdErr]:
    if h != nil and h notin given: given.add h
  let attrCount = if given.len > 0: 2'u32 else: 1'u32
  var inR, inW, outR, outW, hPC: pointer
  template closeIf(h: pointer) =
    if h != nil: discard CloseHandle(h)
  template bail(msg: string) =
    ## A failure before the child exists: release every handle made so far.
    result.why = msg
    if hPC != nil: ClosePseudoConsole(hPC)
    closeIf inR; closeIf inW; closeIf outR; closeIf outW
    return
  if CreatePipe(addr inR, addr inW, nil, 0) == 0 or
     CreatePipe(addr outR, addr outW, nil, 0) == 0:
    bail "CreatePipe failed"
  let hr = CreatePseudoConsole(uint32(cols) or (uint32(rows) shl 16), inR, outW, 0, addr hPC)
  if hr != 0:
    hPC = nil
    bail "CreatePseudoConsole hr=0x" & toHex(int(hr), 8)
  var size: csize_t
  discard InitializeProcThreadAttributeList(nil, attrCount, 0, addr size)
  var attrs = newSeq[byte](int(size))
  if InitializeProcThreadAttributeList(addr attrs[0], attrCount, 0, addr size) == 0:
    bail "InitializeProcThreadAttributeList failed"
  if UpdateProcThreadAttribute(addr attrs[0], 0, 0x20016'u, hPC, csize_t(sizeof(pointer)),
                               nil, nil) == 0:
    bail "UpdateProcThreadAttribute failed"
  if given.len > 0:
    for h in given:
      if SetHandleInformation(h, 1'u32, 1'u32) == 0:     # HANDLE_FLAG_INHERIT
        bail "SetHandleInformation failed, error " & $GetLastError()
    # PROC_THREAD_ATTRIBUTE_HANDLE_LIST: `given` outlives CreateProcessW below.
    if UpdateProcThreadAttribute(addr attrs[0], 0, 0x20002'u, addr given[0],
                                 csize_t(given.len * sizeof(pointer)), nil, nil) == 0:
      bail "UpdateProcThreadAttribute (handle list) failed"
  var si: StartupInfoEx
  si.cb = uint32(sizeof(StartupInfoEx))
  si.attrList = addr attrs[0]
  # Without this the child inherits this process's (redirected) standard handles
  # instead of the pseudo console's.
  si.flags = 0x100'u32            # STARTF_USESTDHANDLES
  si.hStdInput = if stdIn != nil: stdIn else: cast[pointer](-1)
  si.hStdOutput = if stdOut != nil: stdOut else: cast[pointer](-1)
  si.hStdError = if stdErr != nil: stdErr else: cast[pointer](-1)
  var pi: ProcessInfo
  var cmd = newSeq[uint16](cmdline.len + 1)
  for i, c in cmdline: cmd[i] = uint16(ord(c))
  if CreateProcessW(nil, addr cmd[0], nil, nil, int32(given.len > 0), 0x80000'u32 or extraFlags, nil, nil,
                    addr si, addr pi) == 0:
    bail "CreateProcessW failed, error " & $GetLastError()
  discard CloseHandle(inR)               # the pseudo console holds its own copies
  discard CloseHandle(outW)
  discard CloseHandle(pi.hThread)
  readerPipe = outR
  inputWrite = inW
  withLock readerLock:
    readerBuf = ""
    readerEnded = false
  createThread(reader, proc () {.thread.} =
    {.cast(gcsafe).}:
      var buf = newString(65536)
      while true:
        var got: uint32
        if ReadFile(readerPipe, addr buf[0], 65536'u32, addr got, nil) == 0 or got == 0: break
        withLock readerLock: readerBuf.add buf[0 ..< int(got)]
      withLock readerLock: readerEnded = true)
  result.ok = true
  result.pid = pi.pid
  result.hProcess = pi.hProcess
  block:
    var x, k, u: uint64
    discard GetProcessTimes(pi.hProcess, addr result.created, addr x, addr k, addr u)
  result.hPC = hPC

proc ptyOutput*(): string =
  ## Everything the child has written so far.
  withLock readerLock: result = readerBuf

proc ptyWait*(s: PtySession; ms: uint32): bool =
  ## True when the child has exited.
  WaitForSingleObject(s.hProcess, ms) == 0

proc ptyKill*(s: PtySession) =
  discard TerminateProcess(s.hProcess, 1)

proc ptyFinish*(s: var PtySession): Pty =
  ## Always call (in a `finally`): kills a child still running, closes the
  ## pseudo console and joins the reader. Safe to call twice.
  if s.closed: return
  s.closed = true
  var code: uint32
  discard GetExitCodeProcess(s.hProcess, addr code)
  if WaitForSingleObject(s.hProcess, 0) != 0:
    result.why = "child still running at teardown (killed)"
    discard TerminateProcess(s.hProcess, 1)
    discard WaitForSingleObject(s.hProcess, 10000)
  else:
    result.ok = true
  result.code = int(code)
  if not s.pcClosed:
    s.pcClosed = true
    ClosePseudoConsole(s.hPC)
  # The reader ends at EOF, which ClosePseudoConsole produces. Bounded: if it
  # does not end, cancel its blocked read; if it still does not end, say so and
  # leave it (it holds no resource a later session needs, and is reported).
  if not waitReaderDone(10000):
    discard CancelIoEx(readerPipe, nil)
    if not waitReaderDone(5000):
      result.ok = false
      result.why = (if result.why.len > 0: result.why & "; " else: "") &
                   "ConPTY reader did not stop within 15 s"
  if readerDone():
    joinThread(reader)
    discard CloseHandle(readerPipe)      # only once nothing is reading it
    readerPipe = nil
  if inputWrite != nil:
    discard CloseHandle(inputWrite)
    inputWrite = nil
  result.raw = ptyOutput()
  discard CloseHandle(s.hProcess)

proc ptyCloseConsole*(s: var PtySession; ms: uint32): tuple[exited: bool, code: int] =
  ## Close the pseudo console while the child may still be running: the system
  ## sends the attached processes CTRL_CLOSE_EVENT. Then wait up to `ms` for the
  ## child to exit by itself and report its exit code (-1 when it did not exit
  ## in time; ptyFinish then kills it). The reader keeps draining the output pipe
  ## meanwhile, which ClosePseudoConsole needs to return. Call ptyFinish after.
  if s.pcClosed: return (false, -1)
  s.pcClosed = true
  ClosePseudoConsole(s.hPC)
  result.exited = WaitForSingleObject(s.hProcess, ms) == 0
  var code: uint32
  discard GetExitCodeProcess(s.hProcess, addr code)
  result.code = if result.exited: int(code) else: -1

proc runInPty*(cmdline: string; cols, rows: int; timeoutMs: uint32 = 60000): Pty =
  ## Start, wait for the child to exit by itself, tear down.
  var s = ptyStart(cmdline, cols, rows)
  if not s.ok:
    result.why = s.why
    return
  let exited = ptyWait(s, timeoutMs)
  var code: uint32
  discard GetExitCodeProcess(s.hProcess, addr code)
  result = ptyFinish(s)
  if exited:
    result.code = int(code)
    result.ok = true
  else:
    result.ok = false
    result.why = "child still running after " & $(timeoutMs div 1000) & " s (killed)"

proc ptyExitCode*(s: PtySession): int =
  var code: uint32
  discard GetExitCodeProcess(s.hProcess, addr code)
  int(code)

proc ptyWrite*(text: string): bool =
  ## Type `text` into the child's console (the pseudo console's input pipe). A
  ## line is read by the child on "\r". False when the session has no input pipe
  ## or the write failed.
  if inputWrite == nil or text.len == 0: return false
  var wrote: uint32
  WriteFile(inputWrite, unsafeAddr text[0], uint32(text.len), addr wrote, nil) != 0 and
    int(wrote) == text.len

proc ptySendCtrl*(pid: uint32; event: uint32): string =
  ## Send CTRL_C (0) or CTRL_BREAK (1) to the child of a session started with
  ## `createNewProcessGroup` (RFC-0001 s18). "" on success, else what failed.
  ## Detaches this process from any console, attaches to the child's pseudo
  ## console, sends, and detaches again before the pseudo console is closed.
  discard FreeConsole()
  if AttachConsole(pid) == 0:
    return "AttachConsole(" & $pid & ") failed, error " & $GetLastError() &
           " (no console to send a ctrl event through)"
  # This process must not be killed by the CTRL_C it sends to group 0.
  discard SetConsoleCtrlHandler(nil, 1)
  let group = if event == 0'u32: 0'u32 else: pid
  let sent = GenerateConsoleCtrlEvent(event, group)
  let err = GetLastError()
  discard FreeConsole()
  # Ctrl+C stays ignored for the life of the process: delivery to group 0 is
  # asynchronous and re-enabling it here raced the event (the test died with
  # STATUS_CONTROL_C_EXIT in about one run in four).
  if sent == 0:
    "GenerateConsoleCtrlEvent(" & $event & ", " & $group & ") failed, error " & $err
  else: ""

# ---- other processes, by pid: the relaunch tests' parent and child ------------

type ProcessEntryW {.pure.} = object
  dwSize, cntUsage, th32ProcessID: uint32
  th32DefaultHeapID: uint
  th32ModuleID, cntThreads, th32ParentProcessID: uint32
  pcPriClassBase: int32
  dwFlags: uint32
  szExeFile: array[260, uint16]

proc CreateToolhelp32Snapshot(flags, pid: uint32): pointer
  {.importc, stdcall, dynlib: "kernel32.dll".}
proc Process32FirstW(s: pointer; e: ptr ProcessEntryW): int32
  {.importc, stdcall, dynlib: "kernel32.dll".}
proc Process32NextW(s: pointer; e: ptr ProcessEntryW): int32
  {.importc, stdcall, dynlib: "kernel32.dll".}
proc OpenProcess(access: uint32; inherit: int32; pid: uint32): pointer
  {.importc, stdcall, dynlib: "kernel32.dll".}

proc pidsWithParent*(parent: uint32): seq[uint32] =
  ## The pids of every process whose recorded parent is `parent`, whatever its image.
  let snap = CreateToolhelp32Snapshot(0x2, 0)
  var e: ProcessEntryW
  e.dwSize = uint32(sizeof e)
  var more = Process32FirstW(snap, addr e)
  while more != 0:
    if e.th32ParentProcessID == parent: result.add e.th32ProcessID
    more = Process32NextW(snap, addr e)
  discard CloseHandle(snap)

proc openForWait*(pid: uint32): pointer =
  ## A handle to wait on and read the exit code of `pid` (nil when it is gone).
  ## Take it while the process is alive: a pid can be reused afterwards.
  OpenProcess(0x00100000'u32 or 0x1000'u32, 0, pid)    # SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION

proc gone*(h: pointer; ms: uint32): bool =
  ## Whether the process behind `h` has ended within `ms`.
  WaitForSingleObject(h, ms) == 0

proc exitOf*(h: pointer): int =
  var code: uint32
  if GetExitCodeProcess(h, addr code) == 0: -1 else: int(code)

proc describeChildren(parent: uint32): string =
  let snap = CreateToolhelp32Snapshot(0x2, 0)
  var e: ProcessEntryW
  e.dwSize = uint32(sizeof e)
  var more = Process32FirstW(snap, addr e)
  while more != 0:
    if e.th32ParentProcessID == parent or e.th32ProcessID == parent:
      var name = ""
      for u in e.szExeFile:
        if u == 0: break
        name.add char(u and 0xFF)
      let h = OpenProcess(0x1000'u32, 0, e.th32ProcessID)
      var c, x, k, u: uint64
      var state = "no handle"
      if h != nil:
        discard GetProcessTimes(h, addr c, addr x, addr k, addr u)
        let code = exitOf(h)
        state = if code == 259: "running" else: "ENDED code " & $code & " exit@" & $x
        discard CloseHandle(h)
      result.add "[pid " & $e.th32ProcessID & " ppid " & $e.th32ParentProcessID &
        " " & name & " created@" & $c & " " & state & "] "
    more = Process32NextW(snap, addr e)
  discard CloseHandle(snap)

proc childrenSince(parent: uint32; created: uint64): seq[uint32] =
  ## The pids recorded as children of `parent` that were created at or after
  ## `created`, the parent's own creation time. ParentProcessId is never cleared
  ## and pids are recycled, so a process started before the parent (the MSVC
  ## telemetry daemon vctip.exe, which outlives the cl.exe that spawned it and
  ## carries that cl's pid) can name a pid the parent later reuses: it is no
  ## child of the parent. A candidate that cannot be opened is counted.
  for pid in pidsWithParent(parent):
    let h = OpenProcess(0x1000'u32, 0, pid)
    if h == nil:
      result.add pid
      continue
    var c, x, k, u: uint64
    discard GetProcessTimes(h, addr c, addr x, addr k, addr u)
    discard CloseHandle(h)
    if c >= created: result.add pid

proc noChildrenSoon*(parent: uint32; created: uint64; ms = 3000): bool =
  ## Whether no process created after `parent` (creation time `created`) has it
  ## as its recorded parent within `ms`. An ended
  ## child stays listed while a handle to it is open, and the ended parent's
  ## handles are released a moment after it is signalled, so one look can see a
  ## child that has already ended.
  var waited = 0
  while childrenSince(parent, created).len > 0:
    if waited >= ms:
      echo "DIAG noChildrenSoon parent ", parent, ": ", describeChildren(parent)
      return false
    sleep(50)
    waited += 50
  true
