## RFC-0009 s3c-parent: `relaunch` against a test Launcher. The launcher starts
## this very test exe as a child that exits with a chosen code (CreateProcessW),
## or reports that nothing started, with a chosen code. Container test: it
## creates processes and reads the parent's own handles.

import std/[options, os, strutils, unittest]
import vendor/results
import windd/[ambient, errors, relaunch, relaunchwire, role, sudoadvice, wide, win32, win32own, win32types]

const childFlag = "--child-exit="

proc exitProcessRaw(code: uint32) {.importc: "ExitProcess", stdcall, dynlib: "kernel32".}

func `==`(a, b: Launched): bool =
  a.kind == b.kind and (case a.kind
                        of lkNotStarted: a.code == b.code
                        of lkEnded: a.raw == b.raw)

# The child half: this exe, started by the launcher below, exits at once.
if paramCount() >= 1 and paramStr(1).startsWith(childFlag):
  # quit(int) saturates a status above 2^31-1, so the child ends by ExitProcess.
  exitProcessRaw(uint32(parseBiggestUInt(paramStr(1)[childFlag.len .. ^1])))

type LaunchMode = enum lmExit, lmFail, lmNullHandle

var
  mode = lmExit
  chosen = 0'u32            # the child's exit code (lmExit) or the failure code (lmFail)
  calls = 0
  seenExe, seenParams = ""
  seenHwnd: pointer

proc childLauncher(exe, params: string; hwnd: pointer
                  ): Result[Owned[OpenedProcess], uint32] {.nimcall, raises: [].} =
  inc calls
  seenExe = exe
  seenParams = params
  seenHwnd = hwnd
  case mode
  of lmFail: return err(chosen)
  of lmNullHandle: return ok(default(Owned[OpenedProcess]))
  of lmExit: discard
  var line = toWide("\"" & exe & "\" " & childFlag & $chosen)
  let app = toWide(exe)
  var si = StartupInfo(cb: uint32(sizeof(StartupInfo)))
  var pi: ProcessInformation
  if createProcessW(addr app[0], addr line[0], nil, nil, 0, 0, nil, nil, addr si, addr pi) == 0:
    return err(getLastErrorRaw())
  discard closeHandle(ThreadHandle(pi.hThread))
  var made = adopt(OpenedProcess(pi.hProcess))
  if made.isErr: return err(getLastErrorRaw())
  ok(move(made.get))

proc ran(m: LaunchMode; code: uint32; tail = "if=a of=b"): Result[Launched, WinddError] =
  mode = m
  chosen = code
  relaunch(newAmbient("", "windd", some(250'u32)), tail, childLauncher)

proc endedWith(code: uint32): Launched =
  let r = ran(lmExit, code)
  doAssert r.isOk, "relaunch failed"
  r.get

suite "relaunch waits for the child and reports its raw exit code":
  setup:
    calls = 0

  test "an exit code 0 to 4 is lkEnded with that code, mirrored by parentEnd":
    for code in 0'u32 .. 4'u32:
      let l = endedWith(code)
      check l == Launched(kind: lkEnded, raw: code)
      let e = parentEnd(l, stopped = false)
      check e.kind == peMirror
      check uint32(exitCode(e.class)) == code
    check calls == 5

  test "an attach-range code ends as could-not-attach, with the step and the error in the words":
    let code = attachExit(AttachFailure(step: asOpenParent, err: 5))
    let l = endedWith(code)
    check l == Launched(kind: lkEnded, raw: code)
    check parentEnd(l, false) == ParentEnd(kind: peFailed,
      words: "the elevated run could not attach (open-parent, error 5)")

  test "a crash status ends without a result, in hex":
    let l = endedWith(0xC0000005'u32)
    check l == Launched(kind: lkEnded, raw: 0xC0000005'u32)
    check parentEnd(l, false) == ParentEnd(kind: peFailed,
      words: "the elevated run ended without a result (code 0xC0000005)")

  test "a code outside the table is without a result, in decimal":
    let l = endedWith(5)
    check parentEnd(l, false) == ParentEnd(kind: peFailed,
      words: "the elevated run ended without a result (code 5)")

suite "a launch that starts nothing":
  setup:
    calls = 0

  test "the launcher's code is lkNotStarted, and parentEnd hands it to the launch error":
    for code in [1223'u32, 1260'u32]:
      let r = ran(lmFail, code)
      check r.isOk
      check r.get == Launched(kind: lkNotStarted, code: code)
      check parentEnd(r.get, false) == ParentEnd(kind: peNotStarted, code: code)
      check parentEnd(r.get, true) == ParentEnd(kind: peStopped)
    check calls == 2

  test "success with no process handle is a setup failure (exit 2), never a result":
    let r = ran(lmNullHandle, 0)
    check r.isErr
    check r.error.op in setupOps
    check "no process to wait for" in r.error.cause.text

  test "launchFailureWords names the policy blocks":
    check "software restriction or AppLocker" in launchFailureWords(1260)
    check "antivirus" in launchFailureWords(225)
    check "windd.exe is unsigned" in launchFailureWords(8235)
    check "declined" in launchFailureWords(1223)

suite "what the launcher is given":
  test "the child's line round-trips through entry and carries this process":
    discard ran(lmFail, 1223, "if=a of=\"b c\"")
    check seenExe.len > 0
    check seenExe == getAppFilename()
    let args = argsFromLine("\"" & seenExe & "\" " & seenParams)
    check args.isOk
    let e = entry(args.get)
    check e.isOk
    check e.get.kind == enElevated
    let r = e.get.relaunch
    check r.parent.pid == uint32(getCurrentProcessId())
    check r.parent.created != 0
    check r.stop == StdSource(kind: sdAbsent)
    check r.parentSid.isNone
    check r.progressInterval == some(250'u32)
    check e.get.userArgs == @["if=a", "of=b c"]
    check header(r) & " if=a of=\"b c\"" == seenParams

  test "the cwd on the wire is the process's cwd":
    discard ran(lmFail, 1223)
    let args = argsFromLine("\"" & seenExe & "\" " & seenParams)
    check entry(args.get).get.relaunch.cwd == getCurrentDir()
