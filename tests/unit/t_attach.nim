## RFC-0009 s3c-child: `attachToParent` against a parent this test exe makes
## real. The test exe spawns itself as the child (CreateProcessW) with a mode
## flag; the child builds a `Relaunch` naming the true parent (or a wrong one),
## calls `attachToParent` and ends with `attachExit` of the failure, or with a
## code of its own checks. Container test: it creates processes and a console.

import std/[os, strutils, unittest]
import vendor/results
import windd/[attach, relaunchwire, uac, wide, wincodes, win32, win32own, win32types]

const childFlag = "--attach-child="

proc exitProcessRaw(code: uint32) {.importc: "ExitProcess", stdcall, dynlib: "kernel32".}



proc timesOf(p: OpenedProcess): uint64 =
  var c, x: FileTime
  doAssert getProcessTimes(p, addr c, addr x, addr x, addr x) != 0
  (uint64(c.high) shl 32) or uint64(c.low)

proc ownParent(): ParentId =
  ## What the child's parent really is: for a vector whose parent is not this exe.
  var pbi: ProcessBasicInformation
  let st = ntQueryInformationProcess(cast[OpenedProcess](getCurrentProcess()),
                                     processBasicInformationClass, addr pbi,
                                     uint32(sizeof pbi), nil)
  doAssert ntOk(st)
  let o = openProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, DWORD(pbi.inheritedFromUniqueProcessId))
  doAssert pointer(o) != nil
  result = ParentId(pid: uint32(pbi.inheritedFromUniqueProcessId), created: timesOf(o))
  discard closeHandle(o)

proc runAsAttachChild() =
  ## The child half. Arguments: <flag>pid.created.cwd.outHandle, where pid is
  ## `self` for the true parent, and an out handle of 0 is an absent stdout.
  if paramCount() < 1 or not paramStr(1).startsWith(childFlag): return
  let f = paramStr(1)[childFlag.len .. ^1].split(',')
  var parent = ownParent()
  if f[0] != "self":
    parent = ParentId(pid: uint32(parseBiggestUInt(f[0])), created: parseBiggestUInt(f[1]))
  let outH = parseBiggestUInt(f[3])
  let stopH = if f.len > 4: parseBiggestUInt(f[4]) else: 0'u64
  let r = Relaunch(parent: parent,
    std: [StdSource(kind: sdConsole),
          if outH == 0: StdSource(kind: sdAbsent) else: sdParentOf(uint(outH)),
          StdSource(kind: sdAbsent)],
    stop: (if stopH == 0: StdSource(kind: sdAbsent) else: sdParentOf(uint(stopH))), cwd: f[2])
  var a = attachToParent(r)
  if a.isErr: exitProcessRaw(attachExit(a.error))
  # attached: what the wire promised is what this process now has
  var mode: DWORD
  if getConsoleMode(getStdHandle(STD_INPUT_HANDLE), addr mode) == 0: exitProcessRaw(0x71)
  if outH != 0:
    var written: DWORD
    let msg = "attached"
    if writeStdFile(getStdHandle(STD_OUTPUT_HANDLE), unsafeAddr msg[0], DWORD(msg.len),
                    addr written, nil) == 0: exitProcessRaw(0x72)
  if pointer(getStdHandle(STD_ERROR_HANDLE)) != nil: exitProcessRaw(0x73)
  var wbuf = newSeq[uint16](512)
  let n = int(getCurrentDirectoryW(DWORD(wbuf.len), addr wbuf[0]))
  if n == 0 or fromWide(wbuf.toOpenArray(0, n - 1)).toLowerAscii != f[2].toLowerAscii:
    exitProcessRaw(0x74)
  if stopH != 0:
    # the stop event arrived as a duplicate that can be waited on and not set
    var h = intoHandles(move(a.get))
    if waitForSingleObject(Waitable(pointer(borrow(h.stop))), 0) != WAIT_OBJECT_0: exitProcessRaw(0x75)
    if setEvent(borrow(h.stop)) != 0: exitProcessRaw(0x76)
  exitProcessRaw(0)

runAsAttachChild()

proc selfPath(): string = getAppFilename()

proc runChild(args: string; viaCmd = false): uint32 =
  ## Spawns this exe as the child and returns its exit code.
  var line = "\"" & selfPath() & "\" " & childFlag & args
  if viaCmd: line = "cmd.exe /c \"" & line & "\""
  var wl = toWide(line)
  var si = StartupInfo(cb: uint32(sizeof(StartupInfo)))
  var pi: ProcessInformation
  doAssert createProcessW(nil, addr wl[0], nil, nil, 0, 0, nil, nil, addr si, addr pi) != 0
  discard closeHandle(ThreadHandle(pi.hThread))
  discard waitForSingleObject(Waitable(pi.hProcess), INFINITE)
  var code: DWORD
  doAssert getExitCodeProcess(OpenedProcess(pi.hProcess), addr code) != 0
  discard closeHandle(OpenedProcess(pi.hProcess))
  uint32(code)

proc me(): ParentId =
  var c, x: FileTime
  doAssert getProcessTimes(getCurrentProcess(), addr c, addr x, addr x, addr x) != 0
  ParentId(pid: uint32(currentProcessId()),
           created: (uint64(c.high) shl 32) or uint64(c.low))

proc argsFor(p: ParentId; cwd = "C:\\"; outH = 0'u; stopH = 0'u): string =
  $p.pid & "," & $p.created & "," & cwd & "," & $outH & (if stopH != 0: "," & $stopH else: "")

suite "attachToParent checks the parent before it touches the console":
  test "a pid that names no process fails at open-parent":
    let code = runChild(argsFor(ParentId(pid: 0xFFFFFFF0'u32, created: 1)))
    check code == attachExit(AttachFailure(step: asOpenParent, err: 87))

  test "a live process that is not the child's parent fails at check-parent-pid":
    # cmd.exe is the child's real parent; the wire names this exe, which opens
    let code = runChild(argsFor(me()), viaCmd = true)
    check code == attachExit(AttachFailure(step: asCheckParentPid, err: 0))

  test "the true parent with a wrong creation time fails at check-created":
    var p = me()
    p.created += 1
    let code = runChild(argsFor(p))
    check code == attachExit(AttachFailure(step: asCheckCreated, err: 0))

proc allocConsoleRaw(): int32 {.importc: "AllocConsole", stdcall, dynlib: "kernel32".}

proc ensureConsole() =
  ## The test host may have none; the child inherits this one and attaches to it.
  let name = toWide("CONOUT$")
  let h = createFile(addr name[0], GENERIC_READ or GENERIC_WRITE,
                     FILE_SHARE_READ or FILE_SHARE_WRITE, OPEN_EXISTING, NO_FLAGS)
  if pointer(h) == invalidHandleValue: doAssert allocConsoleRaw() != 0
  else: discard closeHandle(h)

suite "attachToParent attaches to the real parent":
  test "a parent that is another program fails at check-image":
    let code = runChild("self,0,C:\\,0", viaCmd = true)
    check code == attachExit(AttachFailure(step: asCheckImage, err: 0))

  test "the true parent: console, a duplicated stdout, an absent stderr and the cwd":
    ensureConsole()
    let dir = getTempDir() / "windd_attach_cwd"
    createDir(dir)
    let outPath = dir / "out.txt"
    removeFile(outPath)
    let w = toWide(outPath)
    let h = createFile(addr w[0], GENERIC_WRITE, FILE_SHARE_READ or FILE_SHARE_WRITE,
                       CREATE_NEW, FILE_ATTRIBUTE_NORMAL)
    doAssert pointer(h) != invalidHandleValue
    let code = runChild(argsFor(me(), dir, cast[uint](h)))
    discard closeHandle(h)
    check code == 0
    check readFile(outPath) == "attached"

  test "the parent's stop event is duplicated with SYNCHRONIZE only: it can be waited on, not set":
    ensureConsole()
    let ev = createEventW(nil, 1, 1, nil)        # manual-reset, already set
    doAssert pointer(ev) != nil
    let code = runChild(argsFor(me(), "C:\\", 0, cast[uint](ev)))
    discard closeHandle(ev)
    check code == 0

suite "Provenance carries its evidence in one variant":
  test "a user run holds none and a relaunched run holds its Attached":
    let u = Provenance(origin: orUser)
    check u.origin == orUser
    let p = Provenance(origin: orRelaunched, attached: mintAttached())
    check p.origin == orRelaunched
