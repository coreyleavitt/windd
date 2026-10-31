## R4b (F90): the source's open-time read probe waits on the stop. The probe's
## read goes to a pipe that nobody writes to (`faults.hungReadHandle`, through
## the `probeHandle` hook), so it stays pending until cancelled; only the stop
## can end it. The open runs on a worker with a bound: a probe that ignores
## the stop leaves the worker blocked, and the test then cancels the read
## itself to release it and fails, rather than hanging the suite.

import std/[atomics, os, strutils, unittest]
import vendor/results
import windd/[endpoint, errors, faults, stop, win32, win32file]
import ../support/teststop

const boundMs = 10000'u32

type
  Run = object
    path: string
    stop: StopSignal
    hung: Atomic[int]          # the pending read's handle, once made
    ready: Handle              # set when the probe's read is about to be issued
    done: Handle
    outcome: Atomic[int]       # 0 = opened, else ErrorKind ord + 1
    text: string               # the error as rendered; read after `done`
    thread: Thread[ptr Run]

proc runMain(r: ptr Run) {.thread.} =
  var hooks = realHooks()
  hooks.probeHandle = proc (spelling: string; h: Handle): Handle =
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
      r.text = $res.error
      r.outcome.store(int(res.error.kind) + 1)
  discard setEvent(r.done)

suite "the source read probe honours the stop (F90)":
  test "a stop ends a pending probe read: ekStopped at the open, not a hang":
    let dir = getTempDir() / "windd-r4b"
    createDir(dir)
    let path = dir / "probe.bin"
    writeFile(path, newString(4096))
    let ts = newTestStop()
    var r: Run
    r.path = path
    r.stop = ts.sig
    r.ready = createEventW(nil, 1, 0, nil)
    r.done = createEventW(nil, 1, 0, nil)
    createThread(r.thread, runMain, addr r)
    check waitForSingleObject(r.ready, boundMs) == WAIT_OBJECT_0
    ts.trigger()
    let returned = waitForSingleObject(r.done, boundMs) == WAIT_OBJECT_0
    if not returned:
      # Release what the stop did not (the read may not have been issued yet
      # on the first try).
      for _ in 1 .. 10:
        discard cancelIoEx(cast[Handle](r.hung.load()), nil)
        if waitForSingleObject(r.done, 1000) == WAIT_OBJECT_0: break
    joinThread(r.thread)
    check returned
    check r.outcome.load() == int(ekStopped) + 1
    check "interrupted" in r.text
    for h in [r.ready, r.done]: discard closeHandle(h)

  test "a read that completed before the stop is simply its result":
    let dir = getTempDir() / "windd-r4b"
    createDir(dir)
    let path = dir / "done.bin"
    writeFile(path, newString(4096))
    let ts = newTestStop()
    ts.trigger()
    let r = openSourceFile(path, path, stop = ts.sig)
    check r.isOk
