## R4a (F93), L5 (F108): a diagnostic is never cancelled. The report is a
## synchronous write; if it ran inside the cancellable region a press would
## abort it with ERROR_OPERATION_ABORTED and the message would be lost.
## Observed through its effect, with no hook in the production code: stderr is
## a pipe nobody reads, and the message is longer than the pipe holds, so the
## report blocks in its write; the press arrives while it is blocked; the pipe
## is then drained and must hold the whole message.
##
## One scenario per kind of report the pre-copy phase makes: a failed probe, a
## failed target open (the reported open error), and a usage failure (a source
## that is a directory). A trace line is not here: it is a file append, which
## nothing a test can arrange makes block (a pipe or device trace path is
## refused by `traceTargetRefused`), and the buffered-reopen stop is reached
## through the seam exe (t_interrupt, ".nobuf.blockunit.").
##
## The run is `runCli` itself on a worker thread (the thread the handler's
## cancel is aimed at), with the handler's logic driven through `handleCtrl`.

import std/[atomics, os, strutils, unittest]
import vendor/results
import windd/[cli, errors, interrupt, wide, win32]
import ../support/scratch

proc installed(): Result[void, Cause] = ok()

proc quietRun(): Run =
  result = realRun()
  result.ports.installStop = installed
  ## The test drives the handler itself (handleCtrl); runCli installs none.

{.push stdcall, dynlib: "kernel32.dll".}
proc SetStdHandle(which: uint32; h: pointer): int32 {.importc.}
proc PeekNamedPipe(h: WinFileHandle; buf: pointer; size: uint32; read: ptr uint32;
                   avail: ptr uint32; left: ptr uint32): int32 {.importc.}
{.pop.}

const
  boundMs = 10000
  stdErrorHandle = 0xFFFFFFF4'u32
  pipeQuota = 4096

type
  Worker = object
    args: seq[string]
    ready, go, done: EventHandle
    me: ThreadHandle                # a real handle to the worker thread
    code: Atomic[int]
    thread: Thread[ptr Worker]

  Report = object
    blocked, finished: bool     # the report blocked in its write; the run ended
    code: int
    got: int                    # bytes that reached the pipe

proc workerMain(w: ptr Worker) {.thread.} =
  let proc0 = getCurrentProcess()
  doAssert duplicateHandle(proc0, getCurrentThread(), proc0, addr w.me, 0, 0,
                           DUPLICATE_SAME_ACCESS) != 0
  discard setEvent(w.ready)
  doAssert waitForSingleObject(waitable(w.go), boundMs.uint32) == WAIT_OBJECT_0
  {.cast(gcsafe).}:
    var phase = phNoCopy
    w.code.store(runCli(w.args, phase, quietRun()))
  discard setEvent(w.done)

proc pressMain() {.thread.} =
  discard handleCtrl(CTRL_C_EVENT)

proc queued(server: WinFileHandle): uint32 =
  var avail: uint32
  if PeekNamedPipe(server, nil, 0, nil, addr avail, nil) == 0: return 0
  avail

var scenarios = 0

proc pressDuringReport(args: seq[string]): Report =
  ## Run `args` with stderr a pipe nobody reads, press Ctrl+C once the report
  ## is blocked in its write, then drain and count what arrived.
  inc scenarios
  let name = toWide(r"\\.\pipe\windd-r4a-report-" & $getCurrentProcessId() & "-" & $scenarios)
  let server = createNamedPipeW(unsafeAddr name[0], PIPE_ACCESS_INBOUND,
                                PIPE_TYPE_BYTE or PIPE_WAIT, 1, 512, pipeQuota, 0, nil)
  doAssert pointer(server) != invalidHandleValue
  let client = createFile(unsafeAddr name[0], GENERIC_WRITE, NO_SHARE, OPEN_EXISTING, NO_FLAGS)
  doAssert pointer(client) != invalidHandleValue
  let savedErr = pointer(getStdHandle(stdErrorHandle))
  doAssert SetStdHandle(stdErrorHandle, pointer(client)) != 0
  var w: Worker
  w.args = args
  w.ready = createEventW(nil, 1, 0, nil)
  w.go = createEventW(nil, 1, 0, nil)
  w.done = createEventW(nil, 1, 0, nil)
  createThread(w.thread, workerMain, addr w)
  doAssert waitForSingleObject(waitable(w.ready), boundMs.uint32) == WAIT_OBJECT_0
  initInterrupt(ThreadHandle(w.me))
  discard setEvent(w.go)

  # The report is blocked once the pipe is full.
  var waited = 0
  while queued(server) < pipeQuota and waited < boundMs:
    sleep(2)
    waited += 2
  result.blocked = queued(server) >= pipeQuota

  var press: Thread[void]
  createThread(press, pressMain)
  # Wait for the handler's first pass through {check region, cancel}, not for
  # the stop signal: the flag and event are up before that pass, so a drain
  # that followed them could unblock the write before the cancel was issued
  # and the test would pass with reports cancellable again (F115).
  waited = 0
  while cancelRounds() < 1 and waited < boundMs:
    sleep(1)
    inc waited
  doAssert cancelRounds() >= 1, "the handler never made its first cancel pass"

  var chunk: array[8192, byte]
  waited = 0
  while waited < boundMs:
    let n = queued(server)
    if n > 0:
      var read: DWORD
      if readFile(server, addr chunk[0], DWORD(min(n, uint32(chunk.len))),
                  addr read, nil) != 0:
        result.got += int(read)
    elif waitForSingleObject(waitable(w.done), 0) == WAIT_OBJECT_0:
      break
    else:
      sleep(1)
      waited += 1
  result.finished = waitForSingleObject(waitable(w.done), 0) == WAIT_OBJECT_0
  # Whatever is left after the worker returned.
  while queued(server) > 0:
    var read: DWORD
    if readFile(server, addr chunk[0], DWORD(chunk.len), addr read, nil) == 0: break
    result.got += int(read)

  interruptDone()
  joinThread(press)
  if result.finished: joinThread(w.thread)
  result.code = w.code.load()
  discard SetStdHandle(stdErrorHandle, savedErr)
  for h in [client, server]: discard closeHandle(h)
  for ev in [w.ready, w.go, w.done]: discard closeHandle(ev)

proc longDir(root: string; chars: int; create: bool): string =
  ## `\\?\<root>\ddd...\ddd...` made of 200-character components, `chars` long
  ## at least; every level exists afterwards when `create`.
  var p = r"\\?\" & root

  if create: createDir(p)
  while p.len < chars:
    p = p / repeat('d', 200)
    if create: createDir(p)
  p

suite "a report is outside the cancellable region":
  test "a press while the probe's report is blocked in its write does not cancel it":
    # A source that does not exist, spelled so long that the error message
    # (which names it) does not fit in the pipe.
    let spelling = "C:\\" & repeat('a', 20000)
    let r = pressDuringReport(@["if=" & spelling, "of=nul"])
    check r.blocked                               # the report did block in its write
    check r.finished
    check r.code == 2                             # an open failure, as for any missing source
    check r.got > spelling.len                    # the whole message, newline included

  test "a press while the target-open report is blocked in its write does not cancel it":
    # The target is absent (its directory is, so the probe finds nothing) and
    # its open fails; the source is a real file.
    let dir = getTempDir() / ("windd-l5-open-" & $getCurrentProcessId())
    createDir(dir)
    defer: removeTree(dir)
    let src = dir / "src.bin"
    writeFile(src, newString(4096))
    let target = longDir(dir / "nodir", pipeQuota + 500, create = false) / "t.bin"
    let r = pressDuringReport(@["if=" & src, "of=" & target])
    check r.blocked
    check r.finished
    check r.code == 2
    check r.got > target.len

  test "a press while a usage failure is blocked in its write does not cancel it":
    # A source that is a directory is refused by name, after its probe.
    let dir = getTempDir() / ("windd-l5-usage-" & $getCurrentProcessId())
    createDir(dir)
    defer: removeTree(r"\\?\" & dir)
    let made = longDir(dir / "srcdir", pipeQuota + 500, create = true)

    let r = pressDuringReport(@["if=" & made, "of=nul"])
    check r.blocked
    check r.finished
    check r.code == 1
    check r.got > made.len
