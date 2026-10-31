## R4a (F93): a diagnostic is never cancelled. The report is a synchronous
## write; if it ran inside the cancellable region a press would abort it with
## ERROR_OPERATION_ABORTED and the message would be lost. Observed through its
## effect, with no hook in the production code: stderr is a pipe nobody reads,
## and the message is longer than the pipe holds, so the report blocks in its
## write; the press arrives while it is blocked; the pipe is then drained and
## must hold the whole message.
##
## The run is `runCli` itself on a worker thread (the thread the handler's
## cancel is aimed at), with the handler's logic driven through `handleCtrl`.

import std/[atomics, os, strutils, unittest]
import windd/[cli, interrupt, stop, wide, win32, win32io]

proc installed(): uint32 = 0
  ## The test drives the handler itself (handleCtrl); runCli installs none.

{.push stdcall, dynlib: "kernel32.dll".}
proc SetStdHandle(which: uint32; h: Handle): int32 {.importc.}
proc PeekNamedPipe(h: Handle; buf: pointer; size: uint32; read: ptr uint32;
                   avail: ptr uint32; left: ptr uint32): int32 {.importc.}
{.pop.}

const
  boundMs = 10000
  stdErrorHandle = 0xFFFFFFF4'u32
  pipeQuota = 4096

type Worker = object
  args: seq[string]
  ready, go, done: Handle
  me: Handle                  # a real handle to the worker thread
  code: Atomic[int]
  thread: Thread[ptr Worker]

proc workerMain(w: ptr Worker) {.thread.} =
  let proc0 = getCurrentProcess()
  doAssert duplicateHandle(proc0, getCurrentThread(), proc0, addr w.me, 0, 0,
                           DUPLICATE_SAME_ACCESS) != 0
  discard setEvent(w.ready)
  doAssert waitForSingleObject(w.go, boundMs.uint32) == WAIT_OBJECT_0
  {.cast(gcsafe).}:
    w.code.store(runCli(w.args, installed))
  discard setEvent(w.done)

proc pressMain() {.thread.} =
  discard handleCtrl(CTRL_C_EVENT)

proc queued(server: Handle): uint32 =
  var avail: uint32
  if PeekNamedPipe(server, nil, 0, nil, addr avail, nil) == 0: return 0
  avail

suite "a report is outside the cancellable region":
  test "a press while the report is blocked in its write does not cancel it":
    let name = toWide(r"\\.\pipe\windd-r4a-report-" & $getCurrentProcessId())
    let server = createNamedPipeW(unsafeAddr name[0], PIPE_ACCESS_INBOUND,
                                  PIPE_TYPE_BYTE or PIPE_WAIT, 1, 512, pipeQuota, 0, nil)
    doAssert server != invalidHandleValue
    let client = createFileW(unsafeAddr name[0], GENERIC_WRITE, 0, nil, OPEN_EXISTING, 0, nil)
    doAssert client != invalidHandleValue
    let savedErr = getStdHandle(stdErrorHandle)
    doAssert SetStdHandle(stdErrorHandle, client) != 0
    # A source that does not exist, spelled so long that the error message
    # (which names it) does not fit in the pipe.
    let spelling = "C:\\" & repeat('a', 20000)
    var w: Worker
    w.args = @["if=" & spelling, "of=nul"]
    w.ready = createEventW(nil, 1, 0, nil)
    w.go = createEventW(nil, 1, 0, nil)
    w.done = createEventW(nil, 1, 0, nil)
    createThread(w.thread, workerMain, addr w)
    doAssert waitForSingleObject(w.ready, boundMs.uint32) == WAIT_OBJECT_0
    initInterrupt(w.me)
    discard setEvent(w.go)

    # The report is blocked once the pipe is full.
    var waited = 0
    while queued(server) < pipeQuota and waited < boundMs:
      sleep(2)
      waited += 2
    let blocked = queued(server) >= pipeQuota

    var press: Thread[void]
    createThread(press, pressMain)
    check waitAny([stopSignal().waitable], boundMs.uint32) == 0
    # Only widens the window in which a cancel, if the report were cancellable,
    # lands before the pipe is drained; the verdict below does not depend on it.
    sleep(200)

    var got = 0
    var chunk: array[8192, byte]
    waited = 0
    while waited < boundMs:
      let n = queued(server)
      if n > 0:
        var read: DWORD
        if readFile(server, addr chunk[0], DWORD(min(n, uint32(chunk.len))),
                    addr read, nil) != 0:
          got += int(read)
      elif waitForSingleObject(w.done, 0) == WAIT_OBJECT_0:
        break
      else:
        sleep(1)
        waited += 1
    let finished = waitForSingleObject(w.done, 0) == WAIT_OBJECT_0
    # Whatever is left after the worker returned.
    while queued(server) > 0:
      var read: DWORD
      if readFile(server, addr chunk[0], DWORD(chunk.len), addr read, nil) == 0: break
      got += int(read)

    interruptDone()
    joinThread(press)
    if finished: joinThread(w.thread)
    discard SetStdHandle(stdErrorHandle, savedErr)
    discard closeHandle(client)
    discard closeHandle(server)
    check blocked                                 # the report did block in its write
    check finished
    check w.code.load() == 2                      # an open failure, as for any missing source
    check got > spelling.len                      # the whole message, newline included
