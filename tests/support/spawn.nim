## The one way an e2e test runs a child process (F22).
##
## Every pipe is drained on its own thread, so no ordering of the child's
## stdout and stderr writes can deadlock the test (the old per-file helpers read
## stderr to EOF before stdout), and every wait has a deadline after which the
## child is killed and the test fails with what the child had written, so a hung
## windd fails one test instead of hanging the gate.
##
## `runWindd` is the common case: run to exit, return both streams. `spawn` is
## the same machinery for a test that must act while the child is alive:
##   - `holdErrLines = n` parks the stderr drain after n lines. The child then
##     blocks in its own stderr write once the pipe fills, which is a state the
##     test can synchronise on without a sleep or a race (`waitParked`);
##     `release` resumes the drain.
##   - `kill` ends a child that is meant to run until the test says so.
##
## Trap: unittest's `check` inside a helper does not fail the test; the raising
## helpers here (`runWindd`, `finishOk`) fail it by exception, the rest return
## values.

import std/[locks, monotimes, os, osproc, sequtils, streams, strtabs, strutils, times]
import trace_parse

const defaultTimeoutMs* = 120_000

proc inContainer*(): bool =
  ## True under tools/container.ps1 (dev.ps1 test), which sets the variable. A
  ## test that needs a facility the container has (NTFS compression on the
  ## scratch volume) fails there when it is missing; outside the container the
  ## scratch volume is the developer's and may be ReFS or exFAT, so it skips.
  getEnv("WINDD_IN_CONTAINER") == "1"

type
  Pipe = object
    lock: Lock
    buf: string
    stream: pointer        # a GC_ref'd Stream, touched only by the pump thread
    holdLines: int         # park after this many newlines; 0 = never
    parked, released, done: bool

  Child* = ref object
    p: Process
    program: string
    args: seq[string]
    outPipe, errPipe: ptr Pipe          # errPipe is nil when stderr is merged
    outThread, errThread: Thread[ptr Pipe]
    started: MonoTime
    finished: bool

  ChildRun* = object
    code*: int
    outp*, err*: string      ## err is empty when stderr was merged into outp
    timedOut*: bool
    trace*: seq[string]      ## non-empty lines of the WINDD_TRACE file, when the test read one (`readTrace`)

template output*(r: ChildRun): string =
  ## The merged stream, for runs started with `merge = true`.
  r.outp

proc pump(pp: ptr Pipe) {.thread.} =
  {.cast(gcsafe).}:
    let st = cast[Stream](pp.stream)
    var chunk = newString(4096)
    var hold = pp.holdLines
    var lines = 0
    while true:
      let n = st.readData(addr chunk[0], if hold > 0: 1 else: chunk.len)
      if n <= 0: break
      withLock pp.lock: pp.buf.add chunk[0 ..< n]
      if hold > 0 and chunk[0] == '\n':
        inc lines
        if lines >= hold:
          hold = 0
          withLock pp.lock: pp.parked = true
          while true:
            var go: bool
            withLock pp.lock: go = pp.released
            if go: break
            sleep(2)
    withLock pp.lock: pp.done = true

proc newPipe(s: Stream; holdLines: int): ptr Pipe =
  result = createShared(Pipe)
  initLock(result.lock)
  result.holdLines = holdLines
  GC_ref(s)
  result.stream = cast[pointer](s)

proc snapshot(pp: ptr Pipe): string =
  if pp == nil: return ""
  withLock pp.lock: result = pp.buf

proc spawn*(program: string; args: openArray[string] = [];
            env: openArray[(string, string)] = []; workingDir = "";
            merge = false; holdErrLines = 0): Child =
  ## Start `program`. `env` is added to this process's environment. With
  ## `merge`, stderr is folded into stdout (one stream, one drain thread).
  var envTab: StringTableRef = nil
  if env.len > 0:
    envTab = newStringTable(modeCaseInsensitive)
    for k, v in envPairs(): envTab[k] = v
    for (k, v) in env: envTab[k] = v
  let options = if merge: {poStdErrToStdOut} else: {}
  result = Child(program: program, args: @args, started: getMonoTime())
  result.p = startProcess(program, workingDir = workingDir, args = @args,
                          env = envTab, options = options)
  result.p.inputStream.close()          # the child sees EOF on stdin
  result.outPipe = newPipe(result.p.outputStream, 0)
  createThread(result.outThread, pump, result.outPipe)
  if not merge:
    result.errPipe = newPipe(result.p.errorStream, holdErrLines)
    createThread(result.errThread, pump, result.errPipe)

proc describe(c: Child): string =
  c.program & " " & c.args.join(" ")

proc elapsedMs*(c: Child): int =
  int((getMonoTime() - c.started).inMilliseconds)

proc running*(c: Child): bool = c.p.running

proc outText*(c: Child): string = snapshot(c.outPipe)
  ## Everything the child has written to stdout so far.
proc errText*(c: Child): string = snapshot(c.errPipe)
  ## Everything the child has written to stderr so far.

proc waitErrContains*(c: Child; needle: string; timeoutMs: int): bool =
  ## True once stderr holds `needle`; false when the child exited without it
  ## or the deadline passed.
  let deadline = getMonoTime() + initDuration(milliseconds = timeoutMs)
  while true:
    if needle in c.errText: return true
    if not c.running:
      return needle in c.errText     # one last look: the drain may have caught up
    if getMonoTime() > deadline: return false
    sleep(2)

proc waitParked*(c: Child; timeoutMs: int): bool =
  ## True once the held stderr drain has read its lines and parked.
  let deadline = getMonoTime() + initDuration(milliseconds = timeoutMs)
  while getMonoTime() < deadline:
    var parked: bool
    withLock c.errPipe.lock: parked = c.errPipe.parked
    if parked: return true
    if not c.running:
      withLock c.errPipe.lock: parked = c.errPipe.parked
      return parked
    sleep(2)

proc release*(c: Child) =
  ## Resume a parked stderr drain.
  if c.errPipe != nil:
    withLock c.errPipe.lock: c.errPipe.released = true

proc kill*(c: Child) =
  if c.p.running: c.p.terminate()

proc freePipe(pp: ptr Pipe) =
  if pp == nil: return
  GC_unref(cast[Stream](pp.stream))
  deinitLock(pp.lock)
  reset(pp.buf)
  freeShared(pp)

proc finish*(c: Child; timeoutMs = defaultTimeoutMs): ChildRun =
  ## Wait for the child to exit (killing it at the deadline), drain both pipes
  ## to EOF and release everything. Call once.
  doAssert not c.finished, "finish called twice"
  c.finished = true
  let deadline = getMonoTime() + initDuration(milliseconds = timeoutMs)
  while c.p.running and getMonoTime() < deadline: sleep(5)
  if c.p.running:
    result.timedOut = true
    c.p.terminate()
  release(c)                            # a parked drain would never see EOF
  result.code = c.p.waitForExit()
  if result.timedOut: result.code = -1
  joinThread(c.outThread)
  if c.errPipe != nil: joinThread(c.errThread)
  result.outp = snapshot(c.outPipe)
  result.err = snapshot(c.errPipe)
  freePipe(c.outPipe)
  freePipe(c.errPipe)
  c.p.close()

proc finishOk*(c: Child; timeoutMs = defaultTimeoutMs): ChildRun =
  ## `finish`, failing the test with the child's output when it hit the deadline.
  let d = describe(c)
  result = c.finish(timeoutMs)
  if result.timedOut:
    raise newException(CatchableError,
      "child did not exit within " & $timeoutMs & " ms (killed): " & d &
      "\nstdout: " & result.outp & "\nstderr: " & result.err)

proc runWindd*(program: string; args: openArray[string] = [];
               env: openArray[(string, string)] = []; workingDir = "";
               merge = false; timeoutMs = defaultTimeoutMs): ChildRun =
  ## Run to exit with both pipes drained concurrently. Raises (failing the
  ## calling test) when the child outlives `timeoutMs`.
  spawn(program, args, env, workingDir, merge).finishOk(timeoutMs)

proc readTrace*(traceFile: string): seq[string] =
  ## The non-empty lines windd wrote to `traceFile`, which is removed; empty
  ## when the run wrote none.
  if fileExists(traceFile):
    result = readFile(traceFile).splitLines.filterIt(it.len > 0)
    removeFile(traceFile)

proc field*(line, key: string): string =
  ## The value of `key=value` in a trace line; "" when the key is absent.
  parseTraceLine(line).get(key)

proc linesOf*(r: ChildRun; prefix: string): seq[string] =
  r.trace.filterIt(it.startsWith(prefix))

proc xferSize*(r: ChildRun): string =
  ## The `size=` of the run's one xfer line, read as a field so the fields
  ## later slices add never break a test; "" unless there is exactly one xfer
  ## line and it is followed (somewhere) by exactly one `done` line.
  let x = r.linesOf("xfer ")
  if x.len != 1 or r.linesOf("done ").len != 1: return ""
  field(x[0], "size")
