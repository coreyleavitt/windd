## The file and nul copy's wiring (RFC-0003 wiring audit, W5 and W6), through
## `runCli` itself with the two ports it takes: the buffer budget, and the
## session ports' clock and power request, as the device session takes them.
##
## W5: a budget that cannot hold one slot is refused before `xfer`, as the
## device session refuses it (the allocation failure, exit 2, no xfer, no done,
## no flush, no summary); the cut notices of a budget that does fit print
## before the copy runs, not after it.
## W6: the done line's ns times the copy call alone, not the power request.
##
## stderr is captured by pointing the process's standard error at a file: every
## output call reads the handle afresh.

import std/[monotimes, options, os, sequtils, strutils, times, unittest]
import windd/[alignedbuf, ambient, cli, errors, shape, wide, win32own]
import vendor/results
import ../support/scratch

{.push stdcall, dynlib: "kernel32.dll".}
proc SetStdHandle(which: uint32; h: pointer): int32 {.importc.}
proc GetStdHandle(which: uint32): pointer {.importc.}
{.pop.}

const
  stdErrorHandle = 0xFFFFFFF4'u32
  awakeNs = 5_000_000_000'i64
  windowBytes = 64 * 1024

var
  fakeNs = 0'i64                # the fake clock's reading
  stepNs = 0'i64                # what each reading advances it by
let fakeBase = getMonoTime()

proc fakeNow(): MonoTime {.nimcall, raises: [], gcsafe.} =
  {.cast(gcsafe).}:
    result = fakeBase + initDuration(nanoseconds = fakeNs)
    fakeNs += stepNs

proc fakeHold(reason: string): Awake {.nimcall, raises: [].} =
  {.cast(gcsafe).}:
    fakeNs += awakeNs
  Awake(ok: true)

type Run = object
  code: int
  err: string               # what the run wrote to stderr
  trace: seq[string]
  phase: Phase

proc run(args: seq[string]; budget = memoryBudget; fake = false; alloc: BufAlloc = nil;
         interval = none(uint32)): Run =
  let src = scratchPath("w5", "src.bin")
  let dst = scratchPath("w5", "dst.bin")
  let traceFile = scratchPath("w5", "trace.txt")
  let errFile = scratchPath("w5", "err.txt")
  writeFile(src, newString(windowBytes))
  removeFile(dst)
  removeFile(traceFile)
  var run = realRun()
  run.ambient = newAmbient(traceFile, "windd", interval)
  run.budget = budget
  if alloc != nil: run.ports.copy.alloc = alloc
  if fake:
    fakeNs = 0
    run.ports.copy.now = fakeNow
    run.ports.copy.hold = fakeHold
  let f = open(errFile, fmWrite)
  let saved = GetStdHandle(stdErrorHandle)
  doAssert SetStdHandle(stdErrorHandle, cast[pointer](getOsFileHandle(f))) != 0
  result.phase = phNoCopy
  result.code = runCli(@["if=" & src, "of=" & dst] & args, result.phase, run)
  discard SetStdHandle(stdErrorHandle, saved)
  close(f)
  result.err = readFile(errFile)
  result.trace = readFile(traceFile).splitLines.filterIt(it.len > 0)
  removeFile(src)
  removeFile(dst)

proc named(r: Run; word: string): seq[string] =
  r.trace.filterIt(it.startsWith(word & " "))

suite "a file copy's budget":
  test "one slot that does not fit is refused before xfer, as the device session refuses it":
    let r = run(@["conv=fsync"], budget = 1)
    check r.code == 2
    check r.named("xfer").len == 0
    check r.named("awake").len == 0
    check r.named("done").len == 0
    check r.named("flush").len == 0
    check r.named("open").len == 2          # the target open is still traced
    check "windd: " in r.err
    check "bytes requested" in r.err
    check "--queue-depth" notin r.err        # depth 1, one slot: only a smaller window helps
    check "records in" notin r.err          # no summary of a copy that never ran
    check r.phase == phBeforeCopy

  test "the cut notices print before the copy runs, not after it":
    # status=progress prints a line at the copy's first write when each clock
    # reading is two seconds apart; the notice must precede it.
    stepNs = 2_000_000_000'i64
    let r = run(@["--queue-depth=4", "--transfer-size=64K", "status=progress"],
                budget = 4 * windowBytes, fake = true)
    stepNs = 0
    check r.code == 0
    let cut = r.err.find("windd: queue depth reduced from 4 reads and 4 writes")
    let first = r.err.find("bytes (")
    check cut >= 0
    check first >= 0
    check cut < first
    check r.err.count("queue depth reduced") == 1

  test "the progress interval is the run's ambient, not the environment's":
    # Each clock reading is two seconds apart: a one second meter prints at
    # the first write, a meter whose interval is an hour does not.
    stepNs = 2_000_000_000'i64
    let short = run(@["--queue-depth=4", "--transfer-size=64K", "status=progress"],
                    budget = 4 * windowBytes, fake = true)
    let long = run(@["--queue-depth=4", "--transfer-size=64K", "status=progress"],
                   budget = 4 * windowBytes, fake = true, interval = some(3_600_000'u32))
    stepNs = 0
    # the summary line has the same form: the meter's line is the one more
    check short.err.count("bytes (") == long.err.count("bytes (") + 1

  test "status=none prints no cut notice":
    let r = run(@["--queue-depth=4", "--transfer-size=64K", "status=none"],
                budget = 4 * windowBytes)
    check r.code == 0
    check "reduced" notin r.err

suite "a file copy's done line":
  test "ns times the copy call alone: the power request is not in it":
    let r = run(@[], fake = true)
    check r.code == 0
    let d = r.named("done")
    check d.len == 1
    check d[0].contains(" ns=0 ")
    check fakeNs == awakeNs

var asked = 0

suite "a file copy's allocator":
  test "the supplied allocator is the one the copy uses: a refusal is the allocation failure":
    proc refusing(size: int): AllocResult {.closure, raises: [], gcsafe.} =
      {.cast(gcsafe).}: inc asked
      AllocResult.err(systemCause(errNotEnoughMemory))
    let r = run(@[], alloc = refusing)
    check asked == 1
    check r.code == 2
    check "windd: allocating the transfer buffers: " in r.err
    check "bytes requested" in r.err
