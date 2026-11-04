## R4b (F90): the source's open-time read probe waits on the stop. The probe's
## read goes to a pipe that nobody writes to (`faults.hungReadHandle`, through
## the `probeHandle` hook), so it stays pending until cancelled; only the stop
## can end it. The open runs on a worker with a bound: a probe that ignores
## the stop leaves the worker blocked, and the test then cancels the read
## itself to release it and fails, rather than hanging the suite.

import std/[atomics, os, strutils, unittest]
import vendor/results
import windd/[endpoint, errors, faults, refusal, setback, stop, wide, win32, win32file]
import ../support/teststop

const boundMs = 10000'u32

type
  Run = object
    path: string
    stop: StopSignal
    hung: Atomic[int]          # the pending read's handle, once made
    ready: EventHandle         # set when the probe's read is about to be issued
    done: EventHandle
    outcome: Atomic[int]       # 0 = opened, else SetbackKind ord + 1
    text: string               # the error as rendered; read after `done`
    thread: Thread[ptr Run]

proc runMain(r: ptr Run) {.thread.} =
  var hooks = realHooks()
  hooks.probeHandle = proc (spelling: string; h: WinFileHandle): WinFileHandle =
    let hung = hungReadHandle()
    r.hung.store(cast[int](hung))
    discard setEvent(r.ready)
    hung
  # The hooks are plain closures (not annotated gcsafe); this worker owns them.
  {.cast(gcsafe).}:
    let res = openSourceFile(r.path, r.path, hooks = hooks, stop = r.stop)
    if res.isOk:
      r.outcome.store(0)
    else:
      r.text = render(res.error, spelled(r.path, r.path))
      r.outcome.store(int(res.error.kind) + 1)
  discard setEvent(r.done)

var pipes = 0

proc loadedPipe(server, client: var WinFileHandle): bool =
  ## The client end of a private pipe (overlapped) that already holds 64 KiB,
  ## so a read of any unit on it completes at issue.
  inc pipes
  let name = toWide(r"\\.\pipe\windd-t-probestop-" & $getCurrentProcessId() & "-" & $pipes)
  server = createNamedPipeW(unsafeAddr name[0], PIPE_ACCESS_OUTBOUND,
                            PIPE_TYPE_BYTE or PIPE_WAIT, 1, 65536, 65536, 0, nil)
  if pointer(server) == invalidHandleValue: return false
  client = createFile(unsafeAddr name[0], GENERIC_READ, NO_SHARE, OPEN_EXISTING,
                      FILE_ATTRIBUTE_NORMAL or FILE_FLAG_OVERLAPPED)
  if pointer(client) == invalidHandleValue: return false
  var data = newString(65536)
  var n: DWORD
  writeFile(server, addr data[0], 65536, addr n, nil) != 0 and n == 65536

suite "the source read probe honours the stop (F90)":
  test "a stop ends a pending probe read: sbStopped at the open, not a hang":
    let dir = getTempDir() / "windd-r4b"
    createDir(dir)
    defer: removeDir(dir)
    let path = dir / "probe.bin"
    writeFile(path, newString(4096))
    let ts = newTestStop()
    var r: Run
    r.path = path
    r.stop = ts.sig
    r.ready = createEventW(nil, 1, 0, nil)
    r.done = createEventW(nil, 1, 0, nil)
    createThread(r.thread, runMain, addr r)
    check waitForSingleObject(waitable(r.ready), boundMs) == WAIT_OBJECT_0
    ts.trigger()
    let returned = waitForSingleObject(waitable(r.done), boundMs) == WAIT_OBJECT_0
    if not returned:
      # Release what the stop did not (the read may not have been issued yet
      # on the first try).
      for _ in 1 .. 10:
        discard cancelIoEx(cast[WinFileHandle](r.hung.load()), nil)
        if waitForSingleObject(waitable(r.done), 1000) == WAIT_OBJECT_0: break
    joinThread(r.thread)
    check returned
    check r.outcome.load() == int(sbStopped) + 1
    check "interrupted" in r.text
    for h in [r.ready, r.done]: discard closeHandle(h)

  test "a read that completed before the stop is simply its result":
    # The probe's read goes to a pipe that already holds more than a unit, so
    # it completes at issue; the stop is set in the hook, immediately before
    # the read is issued, and so is up while the probe finishes it. Nothing
    # here depends on a disk read outrunning a cancel.
    let dir = getTempDir() / "windd-r4b"
    createDir(dir)
    defer: removeDir(dir)
    let path = dir / "done.bin"
    writeFile(path, newString(4096))
    let ts = newTestStop()
    var server, client: WinFileHandle
    doAssert loadedPipe(server, client)
    defer:
      discard closeHandle(client)
      discard closeHandle(server)
    var hooks = realHooks()
    hooks.probeHandle = proc (spelling: string; h: WinFileHandle): WinFileHandle =
      ts.trigger()
      client
    let r = openSourceFile(path, path, hooks = hooks, stop = ts.sig)
    check ts.sig.stopped
    check r.isOk
