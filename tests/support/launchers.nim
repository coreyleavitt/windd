## Launchers for a test's `ElevationPorts.launch`. A port that never relaunches
## carries `neverLaunch`: the launcher is never nil, and a run that reaches it
## ends the test binary with a Defect, so a launch nobody expected fails loudly.
##
## `scriptedLauncher` is the other kind: it reports what the test chose
## (`launchMode`, `launchCode`) and records what it was given. In `lmExit` it
## starts the running test exe as a child that exits with `launchCode`, so the
## test file calls `runAsLaunchChild()` first thing.

import std/[os, strutils]
import vendor/results
import windd/[wide, win32, win32own, win32types]

const childFlag = "--child-exit="

proc exitProcessRaw(code: uint32) {.importc: "ExitProcess", stdcall, dynlib: "kernel32".}

proc runAsLaunchChild*() =
  ## The child half: when this exe was started by `scriptedLauncher`, it ends
  ## at once with the chosen code. quit(int) saturates a status above 2^31-1,
  ## so the child ends by ExitProcess.
  if paramCount() >= 1 and paramStr(1).startsWith(childFlag):
    exitProcessRaw(uint32(parseBiggestUInt(paramStr(1)[childFlag.len .. ^1])))

proc neverLaunch*(exe, params: string; hwnd: pointer
                 ): Result[Owned[OpenedProcess], uint32] {.nimcall, raises: [].} =
  doAssert false, "the launcher was called: this test's run must not relaunch"
  err(0'u32)

type LaunchMode* = enum
  lmExit        ## a child that exits with `launchCode`
  lmFail        ## no process: the launcher reports `launchCode`
  lmNullHandle  ## success with no process handle

var
  launchMode*: LaunchMode = lmExit
  launchCode*: uint32       ## the child's exit code (lmExit) or the failure code (lmFail)
  launchCalls*: int
  launchExe*, launchParams*: string
  launchHwnd*: pointer

proc scriptedLauncher*(exe, params: string; hwnd: pointer
                      ): Result[Owned[OpenedProcess], uint32] {.nimcall, raises: [].} =
  {.cast(gcsafe).}:
    inc launchCalls
    launchExe = exe
    launchParams = params
    launchHwnd = hwnd
    case launchMode
    of lmFail: return err(launchCode)
    of lmNullHandle: return ok(default(Owned[OpenedProcess]))
    of lmExit: discard
    var line = toWide("\"" & exe & "\" " & childFlag & $launchCode)
    let app = toWide(exe)
    var si = StartupInfo(cb: uint32(sizeof(StartupInfo)))
    var pi: ProcessInformation
    if createProcessW(addr app[0], addr line[0], nil, nil, 0, 0, nil, nil, addr si, addr pi) == 0:
      return err(getLastErrorRaw())
    discard closeHandle(ThreadHandle(pi.hThread))
    var made = adopt(OpenedProcess(pi.hProcess))
    if made.isErr: return err(getLastErrorRaw())
    ok(move(made.get))
