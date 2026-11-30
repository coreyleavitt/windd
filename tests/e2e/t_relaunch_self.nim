## RFC-0009 s3c-seam: the relaunch end to end in the container. The producer is
## the seam exe (WINDD_SEAM_EXE): `.limited.` makes the run answer a limited
## token on an interactive desktop and `.needsrc.` makes the source a device
## that needs administrator rights, so a file copy relaunches. The launcher is
## the container's (faults.nim): CreateProcessW with a hidden console, a
## scrubbed environment and another working directory, so what the child
## knows of the parent's cwd and trace path arrived through the wire alone.

import std/[os, strutils, unittest]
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

proc runSeam(args: string; traceFile: string): Relaunched =
  ## The seam exe on a pseudo console, to its exit, with the trace path in the
  ## environment (the parent's: it reaches the child only through the wire).
  putEnv("WINDD_TRACE", traceFile)
  defer: delEnv("WINDD_TRACE")
  var s = ptyStart("\"" & seamExe & "\" " & args, 120, 25)
  doAssert s.ok, s.why
  result.pid = s.pid
  try:
    doAssert ptyWait(s, 90000), "the relaunched copy did not end within 90 s"
  finally:
    result.pty = ptyFinish(s)
  result.trace = readTrace(traceFile)

proc cameByRelaunch(r: Relaunched): bool =
  ## The child's first trace line, and so a run that was relaunched (a direct
  ## run's first line is a probe).
  r.trace.len > 0 and r.trace[0] == "elevate via=relaunch parent=" & $r.pid & " user=unknown"

suite "the relaunch through the seam exe":
  test "the seam exe exists":
    check seamExe.len > 0 and fileExists(seamExe)

  test "a limited file copy that needs its source relaunches and lands byte-exact":
    let sp = scratchPath("relaunch", "src.limited.needsrc.bin")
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
    let sp = scratchPath("relaunch", "src.limited.needsrc.bin")
    let missing = scratchPath("relaunch", "absent-dir") / "dst.bin"
    writeFile(sp, "x")
    let r = runSeam("if=" & sp & " of=" & missing, scratchPath("relaunch", "trace.txt"))
    check r.pty.ok
    check r.pty.code == 2     # ecOpen: the child's own class, mirrored
    check cameByRelaunch(r)

  test "the child's first trace line, no note, and the cwd crosses":
    let dir = scratchDir("windd-relaunch", "cwd" & $getCurrentProcessId())
    writeFile(dir / "src.limited.needsrc.bin", "relative-cwd-marker")
    let here = getCurrentDir()
    var r: Relaunched
    try:
      setCurrentDir(dir)
      r = runSeam("if=src.limited.needsrc.bin of=out.bin", dir / "trace.txt")
    finally:
      setCurrentDir(here)
    check r.pty.ok
    check r.pty.code == 0
    check fileExists(dir / "out.bin") and readFile(dir / "out.bin") == "relative-cwd-marker"
    check cameByRelaunch(r)
    check not r.pty.raw.contains("note:")

  test "a clean exit leaves no windd process behind":
    let sp = scratchPath("relaunch", "src.limited.needsrc.bin")
    let dp = scratchPath("relaunch", "dst.bin")
    writeFile(sp, "gone")
    let r = runSeam("if=" & sp & " of=" & dp, scratchPath("relaunch", "trace.txt"))
    check r.pty.ok
    check r.pty.code == 0
    check cameByRelaunch(r)
    check childrenOf(r.pid, "windd.exe").len == 0
