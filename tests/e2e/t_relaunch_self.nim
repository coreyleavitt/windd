## RFC-0009 s3c-seam: the relaunch end to end in the container. The producer is
## the seam exe (WINDD_SEAM_EXE): `.limited.` makes the run answer a limited
## token on an interactive desktop and `.needsrc.` makes the source a device
## that needs administrator rights, so a file copy relaunches. `.ctlaunch.` makes the launcher
## the container's (faults.nim; the container cannot `runas`): CreateProcessW with a hidden console, a
## scrubbed environment and another working directory, so what the child
## knows of the parent's cwd and trace path arrived through the wire alone.

import std/[monotimes, os, osproc, re, sequtils, strutils, times, unittest]

import windd/relaunchwire
import ../support/[scratch, spawn]
import conpty

const K = 1024
let seamExe = getEnv("WINDD_SEAM_EXE")

type ProcessEntry = object
  dwSize, cntUsage, th32ProcessID: uint32
  th32DefaultHeapID: uint
  th32ModuleID, cntThreads, th32ParentProcessID: uint32
  pcPriClassBase: int32
  dwFlags: uint32
  szExeFile: array[260, uint16]

proc createSnapshot(flags, pid: uint32): pointer {.importc: "CreateToolhelp32Snapshot", stdcall, dynlib: "kernel32".}
proc firstProcess(s: pointer; e: ptr ProcessEntry): int32 {.importc: "Process32FirstW", stdcall, dynlib: "kernel32".}
proc nextProcess(s: pointer; e: ptr ProcessEntry): int32 {.importc: "Process32NextW", stdcall, dynlib: "kernel32".}
proc closeHandle(h: pointer): int32 {.importc: "CloseHandle", stdcall, dynlib: "kernel32".}

proc childrenOf(parent: uint32; image: string): seq[uint32] =
  ## The pids of the processes named `image` whose recorded parent is `parent`.
  let snap = createSnapshot(0x2, 0)
  var e: ProcessEntry
  e.dwSize = uint32(sizeof e)
  var more = firstProcess(snap, addr e)
  while more != 0:
    var name = ""
    for u in e.szExeFile:
      if u == 0: break
      name.add char(u and 0xFF)
    if e.th32ParentProcessID == parent and name.toLowerAscii == image: result.add e.th32ProcessID
    more = nextProcess(snap, addr e)
  discard closeHandle(snap)

proc pattern(n: int): string =
  result = newString(n)
  for i in 0 ..< n: result[i] = char(((uint64(i) + 1) * 2654435761'u64 shr 7) and 0xFF)

type Relaunched = object
  pty: Pty
  pid: uint32
  trace: seq[string]
  created: uint64
  shelled: bool   ## started through cmd.exe, so `pid` is cmd's and not the parent's

proc runSeam(args: string; traceFile: string; redirs = ""; cols = 300): Relaunched =
  ## The seam exe on a pseudo console, to its exit, with the trace path in the
  ## environment (the parent's: it reaches the child only through the wire).
  putEnv("WINDD_TRACE", traceFile)
  defer: delEnv("WINDD_TRACE")
  ## `redirs` are cmd.exe redirections (`2>NUL`): the run is started through
  ## `cmd /c`, so the redirected streams are the shell's and the others stay the
  ## pseudo console's.
  let line = if redirs.len == 0: "\"" & seamExe & "\" " & args
             else: "cmd.exe /c \"\"" & seamExe & "\" " & args & " " & redirs & "\""
  var s = ptyStart(line, cols, 25)
  doAssert s.ok, s.why
  result.pid = s.pid
  result.created = s.created
  result.shelled = redirs.len > 0
  try:
    doAssert ptyWait(s, 90000), "the relaunched copy did not end within 90 s"
  finally:
    result.pty = ptyFinish(s)
  result.trace = readTrace(traceFile)

proc cameByRelaunch(r: Relaunched): bool =
  ## The child's first trace line, and so a run that was relaunched (a direct
  ## run's first line is a probe).
  if r.shelled:
    r.trace.len > 0 and r.trace[0].startsWith("elevate via=relaunch parent=") and
      r.trace[0].endsWith(" user=same")
  else:
    r.trace.len > 0 and r.trace[0] == "elevate via=relaunch parent=" & $r.pid & " user=same"



# ---- the relay: a run whose standard error is absent (a NULL handle)

proc createProcessW(app, cmd: pointer; pa, ta: pointer; inherit: int32; flags: uint32;
                    env, cwd: pointer; si, pi: pointer): int32 {.importc: "CreateProcessW", stdcall, dynlib: "kernel32".}
proc setStdHandle(which: uint32; h: pointer): int32 {.importc: "SetStdHandle", stdcall, dynlib: "kernel32".}
proc getStdHandle(which: uint32): pointer {.importc: "GetStdHandle", stdcall, dynlib: "kernel32".}
proc waitFor(h: pointer; ms: uint32): uint32 {.importc: "WaitForSingleObject", stdcall, dynlib: "kernel32".}
proc exitCodeOf(h: pointer; code: ptr uint32): int32 {.importc: "GetExitCodeProcess", stdcall, dynlib: "kernel32".}

proc relayMain() =
  ## Run under the pty in place of the seam exe's own start: take away this
  ## process's standard error (stdin and stdout stay the console's, so the run
  ## is still interactive), then start the seam exe from WINDD_RELAY_CMD with no
  ## STARTF_USESTDHANDLES and bInheritHandles FALSE, so it takes the console
  ## and the standard handle values as they stand. Exits with its code.
  if setStdHandle(0xFFFFFFF4'u32, nil) == 0: quit(200)       # STD_ERROR_HANDLE
  if getStdHandle(0xFFFFFFF4'u32) != nil: quit(201)
  var cmd = newSeq[uint16](0)
  for c in getEnv("WINDD_RELAY_CMD"): cmd.add uint16(ord(c))
  cmd.add 0
  var si: array[104, byte]                                   # STARTUPINFOW
  cast[ptr uint32](addr si[0])[] = 104
  var pi: array[24, byte]                                    # PROCESS_INFORMATION
  if createProcessW(nil, addr cmd[0], nil, nil, 0, 0, nil, nil, addr si, addr pi) == 0:
    quit(202)
  let h = cast[ptr pointer](addr pi[0])[]
  discard waitFor(h, 0xFFFFFFFF'u32)
  var code: uint32
  if exitCodeOf(h, addr code) == 0: quit(203)
  quit(int(code))

if paramCount() >= 1 and paramStr(1) == "--relay-no-stderr":
  relayMain()

proc runRelayed(args: string; traceFile: string): Relaunched =
  ## `runSeam` with the seam exe started by the relay: its standard error is
  ## absent. The relay is the process the pty starts, so `pid` is its pid and
  ## the relay's exit is the seam exe's.
  putEnv("WINDD_TRACE", traceFile)
  putEnv("WINDD_RELAY_CMD", "\"" & seamExe & "\" " & args)
  defer:
    delEnv("WINDD_TRACE")
    delEnv("WINDD_RELAY_CMD")
  var s = ptyStart("\"" & getAppFilename() & "\" --relay-no-stderr", 300, 25)
  doAssert s.ok, s.why
  result.pid = s.pid
  result.created = s.created
  result.shelled = true     # the parent is the seam exe under the relay, not `pid`
  try:
    doAssert ptyWait(s, 90000), "the relayed copy did not end within 90 s"
  finally:
    result.pty = ptyFinish(s)
  result.trace = readTrace(traceFile)

suite "the relaunch through the seam exe":
  test "the seam exe exists":
    check seamExe.len > 0 and fileExists(seamExe)

  test "a limited file copy that needs its source relaunches and lands byte-exact":
    let sp = scratchPath("relaunch", "src.limited.ctlaunch.needsrc.bin")
    let dp = scratchPath("relaunch", "dst.bin")
    let data = pattern(3 * 64 * K + 77)
    writeFile(sp, data)
    removeFile(dp)
    let r = runSeam("if=" & sp & " of=" & dp, scratchPath("relaunch", "trace.txt"))
    check r.pty.ok
    check r.pty.code == 0
    check fileExists(dp) and readFile(dp) == data
    check cameByRelaunch(r)

  test "the exit code mirrors the child's class":
    let sp = scratchPath("relaunch", "src.limited.ctlaunch.needsrc.bin")
    let missing = scratchPath("relaunch", "absent-dir") / "dst.bin"
    writeFile(sp, "x")
    let r = runSeam("if=" & sp & " of=" & missing, scratchPath("relaunch", "trace.txt"))
    check r.pty.ok
    check r.pty.code == 2     # ecOpen: the child's own class, mirrored
    check cameByRelaunch(r)

  test "the child's first trace line, no note, and the cwd crosses":
    let dir = scratchDir("windd-relaunch", "cwd" & $getCurrentProcessId())
    writeFile(dir / "src.limited.ctlaunch.needsrc.bin", "relative-cwd-marker")
    let here = getCurrentDir()
    var r: Relaunched
    try:
      setCurrentDir(dir)
      r = runSeam("if=src.limited.ctlaunch.needsrc.bin of=out.bin", dir / "trace.txt")
    finally:
      setCurrentDir(here)
    check r.pty.ok
    check r.pty.code == 0
    check fileExists(dir / "out.bin") and readFile(dir / "out.bin") == "relative-cwd-marker"
    check cameByRelaunch(r)
    check not r.pty.raw.contains("note:")
    check not r.pty.raw.contains("running as")   # the same account: no note (the other arm is s5c's operator row)

  test "a clean exit leaves no windd process behind":
    let sp = scratchPath("relaunch", "src.limited.ctlaunch.needsrc.bin")
    let dp = scratchPath("relaunch", "dst.bin")
    writeFile(sp, "gone")
    let r = runSeam("if=" & sp & " of=" & dp, scratchPath("relaunch", "trace.txt"))
    check r.pty.ok
    check r.pty.code == 0
    check cameByRelaunch(r)
    check childrenOf(r.pid, "windd.exe").len == 0

# ---- part 2: streams, denials, the environment, the notice, the line, the parent check

let csi = re"\x1B\[[0-9;?]*[A-Za-z]"
let osc = re"\x1B\][^\x07]*\x07"

proc plain(r: Relaunched): string = r.pty.raw.replace(osc, "").replace(csi, "")

proc noChild(r: Relaunched): bool =
  ## No relaunched run was made: the first trace line is not the child's, and
  ## nothing is left under the parent.
  not cameByRelaunch(r) and childrenOf(r.pid, "windd.exe").len == 0

proc input(name, text: string): string =
  ## A scratch file with `text`, for a `<` redirection.
  result = scratchPath("relaunch", name)
  writeFile(result, text)

suite "the relaunch through the seam exe: std streams":
  test "redirected stderr lands in its file and the copy relaunches":
    let sp = scratchPath("relaunch", "src.limited.ctlaunch.needsrc.bin")
    let dp = scratchPath("relaunch", "dst.bin")
    let ep = scratchPath("relaunch", "err.txt")
    writeFile(sp, "stderr-to-file")
    let r = runSeam("if=" & sp & " of=" & dp, scratchPath("relaunch", "trace.txt"), "2>" & ep)
    check r.pty.ok
    check r.pty.code == 0
    check readFile(dp) == "stderr-to-file"
    check cameByRelaunch(r)
    check readFile(ep).contains("bytes")          # the child's summary
    check not r.plain.contains("bytes")           # and not on the pty

  test "stdin from a file and stdout to a file cross (nothing more is claimed)":
    ## A file copy reads neither stream: the claim is that the run relaunches,
    ## completes and exits 0 with those handles in place of the console's.
    let sp = scratchPath("relaunch", "src.limited.ctlaunch.needsrc.bin")
    let dp = scratchPath("relaunch", "dst.bin")
    let op = scratchPath("relaunch", "out.txt")
    writeFile(sp, "std-cross")
    let r = runSeam("if=" & sp & " of=" & dp, scratchPath("relaunch", "trace.txt"),
                    "<" & input("in.txt", "typed") & " >" & op)
    check r.pty.ok
    check r.pty.code == 0
    check readFile(dp) == "std-cross"
    check cameByRelaunch(r)


  test "an absent stderr (a NULL handle) crosses: the run relaunches and completes":
    ## The seam exe is started by a relay that took its own standard error away
    ## (SetStdHandle NULL), with the console inherited and no std handles passed.
    ## Proved: a run with an absent stderr and a console stdin/stdout relaunches,
    ## copies byte-exact and exits 0, and the child's summary, which goes to
    ## stderr, is on neither the pty nor anywhere else: stderr stayed absent
    ## rather than turning into the console. The trace carries no field for the
    ## wire's stream kinds, so the sdAbsent value itself is not read back.
    let sp = scratchPath("relaunch", "src.limited.ctlaunch.needsrc.bin")
    let dp = scratchPath("relaunch", "dst.bin")
    let data = pattern(2 * 64 * K + 5)
    writeFile(sp, data)
    removeFile(dp)
    let r = runRelayed("if=" & sp & " of=" & dp, scratchPath("relaunch", "trace.txt"))
    check r.pty.ok
    check r.pty.code == 0
    check fileExists(dp) and readFile(dp) == data
    check cameByRelaunch(r)
    check not r.plain.contains("bytes")

suite "the relaunch through the seam exe: the console and the desktop":
  test "2>NUL alone relaunches":
    let sp = scratchPath("relaunch", "src.limited.ctlaunch.needsrc.bin")
    let dp = scratchPath("relaunch", "dst.bin")
    writeFile(sp, "err-nul")
    let r = runSeam("if=" & sp & " of=" & dp, scratchPath("relaunch", "trace.txt"), "2>NUL")
    check r.pty.ok and r.pty.code == 0
    check readFile(dp) == "err-nul"
    check cameByRelaunch(r)

  test "<NUL alone relaunches":
    let sp = scratchPath("relaunch", "src.limited.ctlaunch.needsrc.bin")
    let dp = scratchPath("relaunch", "dst.bin")
    writeFile(sp, "in-nul")
    let r = runSeam("if=" & sp & " of=" & dp, scratchPath("relaunch", "trace.txt"), "<NUL")
    check r.pty.ok and r.pty.code == 0
    check readFile(dp) == "in-nul"
    check cameByRelaunch(r)

  test "2>NUL with <NUL is denied for want of a console, and no child starts":
    let sp = scratchPath("relaunch", "src.limited.ctlaunch.needsrc.bin")
    let dp = scratchPath("relaunch", "dst.bin")
    let op = scratchPath("relaunch", "out.txt")
    writeFile(sp, "both-nul")
    ## stderr is on a file because the words cannot go to NUL: the denial
    ## is read from the file.
    let ep = scratchPath("relaunch", "err.txt")
    let r = runSeam("if=" & sp & " of=" & dp, scratchPath("relaunch", "trace.txt"),
                    "<NUL 2>" & ep)
    check r.pty.ok
    check r.pty.code == 2
    check readFile(ep).contains("this session has no console to approve the prompt at")
    check not fileExists(dp)
    check noChild(r)
    check r.trace.anyIt(it == "elevate verdict=denied why=no-console")

  test ".nodesk. is denied for want of a desktop":
    let sp = scratchPath("relaunch", "src.limited.ctlaunch.nodesk.needsrc.bin")
    let dp = scratchPath("relaunch", "dst.bin")
    writeFile(sp, "no-desk")
    let r = runSeam("if=" & sp & " of=" & dp, scratchPath("relaunch", "trace.txt"))
    check r.pty.ok
    check r.pty.code == 2
    check r.plain.contains("this session has no visible desktop to show the approval prompt on")
    check not fileExists(dp)
    check noChild(r)

  test "a .needdst. target with stdin from a file and no --yes is refused, no child":
    let sp = scratchPath("relaunch", "src.bin")
    let dp = scratchPath("relaunch", "dst.limited.ctlaunch.needdst.bin")
    writeFile(sp, "needs-dst")
    let r = runSeam("if=" & sp & " of=" & dp, scratchPath("relaunch", "trace.txt"),
                    "<" & input("in.txt", "typed"))
    check r.pty.ok
    check r.pty.code == 1
    check r.plain.contains("refused: confirming a write needs a console to type at (pass --yes to write without asking)")
    check not fileExists(dp)
    check noChild(r)

suite "the relaunch through the seam exe: environment, notice, line":
  proc progressLines(r: Relaunched): int =
    ## The `N bytes (` lines on the pty: the progress meter's, plus the
    ## summary's one.
    r.plain.findAll(re"[0-9]+ bytes \(").len

  proc progressRun(interval: string): Relaunched =
    let sp = scratchPath("relaunch", "src.limited.ctlaunch.needsrc.bin")
    let dp = scratchPath("relaunch", "dst.bin")
    writeFile(sp, pattern(16 * 1024 * K))
    if interval.len > 0: putEnv("WINDD_PROGRESS_INTERVAL_MS", interval)
    defer: delEnv("WINDD_PROGRESS_INTERVAL_MS")
    result = runSeam("if=" & sp & " of=" & dp & " bs=64K status=progress",
                     scratchPath("relaunch", "trace.txt"))

  test "WINDD_PROGRESS_INTERVAL_MS in the parent reaches the child through the wire":
    ## The launcher's environment is SystemRoot alone, so the interval can
    ## only have arrived as the wire's field. Without it the default second
    ## shows the summary line only.
    let plainRun = progressRun("")
    check plainRun.pty.ok and plainRun.pty.code == 0
    check cameByRelaunch(plainRun)
    check progressLines(plainRun) == 1
    let fast = progressRun("1")
    check fast.pty.ok and fast.pty.code == 0
    check cameByRelaunch(fast)
    check progressLines(fast) > 2

  test "the notice appears once on the console":
    let sp = scratchPath("relaunch", "src.limited.ctlaunch.needsrc.bin")
    let dp = scratchPath("relaunch", "dst.bin")
    writeFile(sp, "notice")
    let r = runSeam("if=" & sp & " of=" & dp, scratchPath("relaunch", "trace.txt"))
    check r.pty.ok and r.pty.code == 0
    check r.plain.count(elevationNotice) == 1

  test "with stderr redirected the notice is on the pty and not in the file":
    let sp = scratchPath("relaunch", "src.limited.ctlaunch.needsrc.bin")
    let dp = scratchPath("relaunch", "dst.bin")
    let ep = scratchPath("relaunch", "err.txt")
    writeFile(sp, "notice")
    let r = runSeam("if=" & sp & " of=" & dp, scratchPath("relaunch", "trace.txt"), "2>" & ep)
    check r.pty.ok and r.pty.code == 0
    check r.plain.count(elevationNotice) == 1
    check not readFile(ep).contains("needs administrator rights")

  proc padded(dir: string; units: int): string =
    ## A target spelling of `units` units: `dir\` then `.\` runs and the name.
    let tail = "dst.bin"
    let head = dir & "\\"
    head & repeat(".\\", (units - head.len - tail.len) div 2) & tail

  test "a line over 32766 units is denied before the launch":
    let sp = scratchPath("relaunch", "src.limited.ctlaunch.needsrc.bin")
    let dir = scratchDir("windd-relaunch", "long" & $getCurrentProcessId())
    writeFile(sp, "long")
    let r = runSeam("if=" & sp & " of=" & padded(dir, 32630), scratchPath("relaunch", "trace.txt"))
    check r.pty.ok
    check r.pty.code == 2
    check r.plain.contains("the command line is too long to pass to the elevated run")
    check r.trace.anyIt(it == "elevate verdict=denied why=too-long")
    check not fileExists(dir / "dst.bin")
    check noChild(r)

suite "the child's parent check":
  proc direct(header: string): Relaunched =
    ## The seam exe started on a console with a hand-built header; its parent
    ## is this process.
    var s = ptyStart("\"" & seamExe & "\" " & header & " if=a of=b", 300, 25)
    doAssert s.ok, s.why
    result.pid = s.pid
    result.created = s.created
    try:
      doAssert ptyWait(s, 30000), "the exe did not end within 30 s"
    finally:
      result.pty = ptyFinish(s)

  proc wire(pid: uint32; created: uint64): string =
    header(Relaunch(parent: ParentId(pid: pid, created: created),
                    std: [StdSource(kind: sdConsole), StdSource(kind: sdConsole),
                          StdSource(kind: sdConsole)],
                    stop: StdSource(kind: sdAbsent), cwd: getTempDir(), tracePath: ""))

  test "the right parent with the wrong creation time fails at the creation check":
    let r = direct(wire(uint32(getCurrentProcessId()), 1))
    check r.pty.ok
    check uint32(r.pty.code) == attachExit(AttachFailure(step: asCheckCreated, err: 0))

  test "a live process that is not its parent fails at the parent check":
    var other = startProcess("ping.exe", args = ["-n", "30", "127.0.0.1"], options = {poUsePath})
    try:
      let r = direct(wire(uint32(other.processID), 1))
      check r.pty.ok
      check uint32(r.pty.code) == attachExit(AttachFailure(step: asCheckParentPid, err: 0))
    finally:
      other.terminate
      other.close

  test "a pid that names no process fails at the open":
    let r = direct(wire(0x7FFFFFF0'u32, 1))
    check r.pty.ok
    check uint32(r.pty.code) == attachExit(AttachFailure(step: asOpenParent, err: 87))  # ERROR_INVALID_PARAMETER

# ---- s4a: the child's stop channel (RFC-0009 B4) ------------------------------

proc traceHas(path, needle: string): bool =
  try: needle in readFile(path)
  except IOError: false

proc stopLines(trace: seq[string]): seq[string] = trace.filterIt(it.startsWith("stop via="))

suite "the child's stop channel":
  ## The parent is the seam exe in its own process group under the pty, so a
  ## CTRL_BREAK sent to that group reaches the parent alone: the child is in a
  ## group of its own (the container launcher's CREATE_NEW_PROCESS_GROUP, which
  ## stands for the runas child) and gets the stop only through the wire's event.
  ## The source's name carries `.hang.`: its read never completes, so only a stop
  ## ends the copy, and the child's own `fault hang pending` trace line says the
  ## copy is under way and the child is attached.
  proc startHung(sp, dp, tp: string): PtySession =
    putEnv("WINDD_TRACE", tp)
    defer: delEnv("WINDD_TRACE")
    result = ptyStart("\"" & seamExe & "\" if=" & sp & " of=" & dp & " bs=4096", 300, 25,
                      createNewProcessGroup)
    doAssert result.ok, result.why

  proc waitPending(s: PtySession; tp: string): string =
    ## "" once the child's read is pending, else what went wrong.
    var waited = 0
    while not traceHas(tp, "fault hang pending"):
      if ptyWait(s, 20): return "the run ended before the read was pending"
      waited += 20
      if waited > 60000: return "no pending-read trace line within 60 s"

  test "a stop that reaches the parent alone reaches the child through the event: exit 4":
    let sp = scratchPath("relaunch", "src.hang.limited.ctlaunch.needsrc.bin")
    let dp = scratchPath("relaunch", "dst.bin")
    let tp = scratchPath("relaunch", "trace.txt")
    writeFile(sp, newString(1024 * 1024))
    removeFile(dp)
    removeFile(tp)
    var s = startHung(sp, dp, tp)
    var why = ""
    var code = -1
    try:
      why = waitPending(s, tp)
      if why.len == 0:
        why = ptySendCtrl(s.pid, 1'u32)          # CTRL_BREAK to the parent's group
      if why.len == 0:
        if ptyWait(s, 20000): code = ptyExitCode(s)
        else: why = "the run was still going 20 s after the stop (killed)"
    finally:
      discard ptyFinish(s)
    let trace = readTrace(tp)
    if why.len > 0: echo "vector failed: ", why
    check why.len == 0
    check code == 4
    check stopLines(trace) == @["stop via=parent-event"]
    check trace.anyIt(it.startsWith("done "))      # the ordinary stop tail
    check noChildrenSoon(s.pid, s.created)

  test "the parent killed mid-copy: the child stops itself (parent-death) and nothing is left":
    let sp = scratchPath("relaunch", "src.hang.limited.ctlaunch.needsrc.bin")
    let dp = scratchPath("relaunch", "dst.bin")
    let tp = scratchPath("relaunch", "trace.txt")
    writeFile(sp, newString(1024 * 1024))
    removeFile(dp)
    removeFile(tp)
    var s = startHung(sp, dp, tp)
    var why = ""
    var childCode = -1
    var childEnded = false
    try:
      why = waitPending(s, tp)
      if why.len == 0:
        let kids = pidsWithParent(s.pid)
        if kids.len != 1:
          why = "expected one child of the parent, found " & $kids.len
        else:
          let h = openForWait(kids[0])
          if h == nil:
            why = "could not open the child"
          else:
            ptyKill(s)                          # TerminateProcess on the parent
            childEnded = gone(h, 20000)
            childCode = if childEnded: exitOf(h) else: -1
            if not childEnded: why = "the child outlived its parent by 20 s"
    finally:
      discard ptyFinish(s)
    let trace = readTrace(tp)
    if why.len > 0: echo "vector failed: ", why
    check why.len == 0
    check childCode == 4
    check stopLines(trace) == @["stop via=parent-death"]
    check trace.anyIt(it.startsWith("done "))
    check noChildrenSoon(s.pid, s.created)

  test "a press latched during a slow launch: exit 4 at once, and no child ever starts":
    let sp = scratchPath("relaunch", "src.slowlaunch.limited.ctlaunch.needsrc.bin")
    let dp = scratchPath("relaunch", "dst.bin")
    let tp = scratchPath("relaunch", "trace.txt")
    writeFile(sp, "latched")
    removeFile(dp)
    removeFile(tp)
    putEnv("WINDD_TRACE", tp)
    var s = ptyStart("\"" & seamExe & "\" if=" & sp & " of=" & dp, 300, 25, createNewProcessGroup)
    delEnv("WINDD_TRACE")
    check s.ok
    var why = ""
    var code = -1
    try:
      var waited = 0
      while not ptyOutput().contains("administrator"):       # the notice: the launch is next
        if ptyWait(s, 20):
          why = "the run ended before the notice"
          break
        waited += 20
        if waited > 60000:
          why = "no notice within 60 s"
          break
      if why.len == 0: why = ptySendCtrl(s.pid, 0'u32)       # CTRL_C, during the 3 s launch
      if why.len == 0:
        if ptyWait(s, 2500): code = ptyExitCode(s)           # well inside the launch's own delay
        else: why = "the parent did not exit within 2.5 s of the press"
    finally:
      discard ptyFinish(s)
    let trace = readTrace(tp)
    if why.len > 0: echo "vector failed: ", why
    check why.len == 0
    check code == 4
    check trace.anyIt(it == "elevate outcome=stopped")      # the parent's own line (after its probes)
    check not trace.anyIt(it.startsWith("elevate via=relaunch"))   # no child wrote one
    sleep(4000)                                              # past the launch's delay: no late child
    check noChildrenSoon(s.pid, s.created)
    check not fileExists(dp)

  test "a clean exit with a live watcher: the copy completes, the run ends promptly, nothing is left":
    let sp = scratchPath("relaunch", "src.limited.ctlaunch.needsrc.bin")
    let dp = scratchPath("relaunch", "dst.bin")
    let data = pattern(2 * 64 * K + 3)
    writeFile(sp, data)
    removeFile(dp)
    let t0 = getMonoTime()
    let r = runSeam("if=" & sp & " of=" & dp, scratchPath("relaunch", "trace.txt"))
    let ms = (getMonoTime() - t0).inMilliseconds
    check r.pty.ok and r.pty.code == 0
    check readFile(dp) == data
    check cameByRelaunch(r)
    check stopLines(r.trace).len == 0
    check ms < 30000
    check noChildrenSoon(r.pid, r.created)
