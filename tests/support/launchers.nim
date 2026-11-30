## Launchers for a test's `ElevationPorts.launch`. A port that never relaunches
## carries `neverLaunch`: the launcher is never nil, and a run that reaches it
## ends the test binary with a Defect, so a launch nobody expected fails loudly.
##
## `scriptedLauncher` is the other kind: it reports what the test chose
## (`launchMode`, `launchCode`) and records what it was given. In `lmExit` it
## starts the running test exe as a child that exits with `launchCode`, so the
## test file calls `runAsLaunchChild()` first thing. `launchSleepMs` makes that
## child outlive the call by that long (a stop while the child runs).
##
## The launcher runs on `relaunch`'s worker thread, and a Nim thread frees its
## heap when it ends, so nothing it records is a Nim string: `launchExe()` and
## `launchParams()` read copies kept in shared memory.

import std/[os, strutils]
import vendor/results
import windd/[wide, win32, win32own, win32types]

const
  childFlag = "--child-exit="
  sleepFlag = "--child-sleep="

proc exitProcessRaw(code: uint32) {.importc: "ExitProcess", stdcall, dynlib: "kernel32".}

proc runAsLaunchChild*() =
  ## The child half: when this exe was started by `scriptedLauncher`, it ends
  ## (after its sleep, if any) with the chosen code. quit(int) saturates a
  ## status above 2^31-1, so the child ends by ExitProcess.
  if paramCount() >= 1 and paramStr(1).startsWith(childFlag):
    if paramCount() >= 2 and paramStr(2).startsWith(sleepFlag):
      sleep(int(parseBiggestUInt(paramStr(2)[sleepFlag.len .. ^1])))
    exitProcessRaw(uint32(parseBiggestUInt(paramStr(1)[childFlag.len .. ^1])))

proc neverLaunch*(exe, params: string; hwnd: pointer
                 ): Result[Owned[OpenedProcess], uint32] {.nimcall, raises: [].} =
  doAssert false, "the launcher was called: this test's run must not relaunch"
  err(0'u32)

type LaunchMode* = enum
  lmExit        ## a child that exits with `launchCode`
  lmFail        ## no process: the launcher reports `launchCode`
  lmNullHandle  ## success with no process handle
  lmBlock       ## blocks until `launchGate` is set (or 10 s), then fails with `launchCode`

var
  launchMode*: LaunchMode = lmExit
  launchCode*: uint32       ## the child's exit code (lmExit) or the failure code (lmFail)
  launchSleepMs*: int       ## lmExit: how long the child lives before it exits
  launchCalls*: int
  launchHwnd*: pointer
  launchEntered*: EventHandle  ## lmBlock: set when the launcher is inside (the test makes it)
  launchGate*: EventHandle     ## lmBlock: the test sets it to let the launcher return
  exeShared, paramsShared: cstring

proc keep(s: string): cstring =
  ## A copy in shared memory, which the worker thread's end does not free.
  result = cast[cstring](allocShared0(s.len + 1))
  if s.len > 0: copyMem(result, unsafeAddr s[0], s.len)

proc launchExe*(): string = (if exeShared == nil: "" else: $exeShared)
proc launchParams*(): string = (if paramsShared == nil: "" else: $paramsShared)

proc scriptedLauncher*(exe, params: string; hwnd: pointer
                      ): Result[Owned[OpenedProcess], uint32] {.nimcall, raises: [].} =
  {.cast(gcsafe).}:
    inc launchCalls
    exeShared = keep(exe)
    paramsShared = keep(params)
    launchHwnd = hwnd
    case launchMode
    of lmFail: return err(launchCode)
    of lmNullHandle: return ok(default(Owned[OpenedProcess]))
    of lmBlock:
      discard setEvent(launchEntered)
      discard waitForSingleObject(Waitable(launchGate), 10_000)
      return err(launchCode)
    of lmExit: discard
    var line = toWide("\"" & exe & "\" " & childFlag & $launchCode &
                      (if launchSleepMs > 0: " " & sleepFlag & $launchSleepMs else: ""))
    let app = toWide(exe)
    var si = StartupInfo(cb: uint32(sizeof(StartupInfo)))
    var pi: ProcessInformation
    if createProcessW(addr app[0], addr line[0], nil, nil, 0, 0, nil, nil, addr si, addr pi) == 0:
      return err(getLastErrorRaw())
    discard closeHandle(ThreadHandle(pi.hThread))
    var made = adopt(OpenedProcess(pi.hProcess))
    if made.isErr: return err(getLastErrorRaw())
    ok(move(made.get))
