## F102: only a copy needs Ctrl+C handling. --help, --version and `windd list`
## run (and take the system's default Ctrl+C) even where the handler cannot be
## installed; a copy that cannot be stopped does not start, exit 2, nothing
## created. A run with no console (DETACHED_PROCESS, redirected handles) was
## checked by hand against windd.exe --version, --help and list: the handler
## installs there (SetConsoleCtrlHandler needs no console), exit 0.

import std/[monotimes, os, sequtils, strutils, times, unittest]
import vendor/results
import windd/[cli, errors, interrupt, ports, probetypes, role, setback, spelling, stop, uac, wide, win32error, win32own, wincodes]
import ../support/scratch

{.push stdcall, dynlib: "kernel32.dll".}
proc SetStdHandle(which: uint32; h: pointer): int32 {.importc.}
proc GetStdHandle(which: uint32): pointer {.importc.}
{.pop.}

const stdErrorHandle = 0xFFFFFFF4'u32

var calls = 0
var phase = phNoCopy

proc failing(): Result[void, Cause] =
  inc calls
  err(systemCause(errAccessDenied))

proc runWith(install: proc (): Result[void, Cause] {.nimcall, raises: [].}): Run =
  ## The product's run, with only the Ctrl+C setup replaced.
  result = realRun()
  result.ports.installStop = install

suite "Ctrl+C handling is installed for a copy only":
  setup:
    calls = 0

  test "--help and --version never ask for it, and succeed when it would fail":
    check runCli(@["--help"], phase, runWith(failing)) == 0
    check runCli(@["--version"], phase, runWith(failing)) == 0
    check calls == 0

  test "list never asks for it":
    discard runCli(@["list"], phase, runWith(failing))
    check calls == 0

  test "a copy that cannot install it exits 2 and creates nothing":
    let dir = getTempDir() / "windd-f102"
    createDir(dir)
    let src = dir / "src.bin"
    let dst = dir / "dst.bin"
    writeFile(src, "data")
    removeFile(dst)
    check runCli(@["if=" & src, "of=" & dst], phase, runWith(failing)) == 2
    check calls == 1
    check not fileExists(dst)
    removeDir(dir)

var probed: seq[Role]

proc stoppedProbe(path: string; role: Role; stop: StopSignal; spec: SpecKind
                  ): Result[Probed, Setback] =
  probed.add role
  err(Setback(kind: sbStopped))

suite "the run's probe is a port":
  test "the copy asks the run's probe port, not probe.nim, and its answer decides":
    probed = @[]
    var run = realRun()   # its installStop is the real one, which the copy asks for
    run.ports.probe = stoppedProbe
    check runCli(@["if=no-such-source.bin", "of=no-such-target.bin"], phase, run) == 4
    interruptDone()
    check probed == @[rSrc]

# ---- per-side admission and the deferred tracer (RFC-0009 s1b-i-b) ------------

type Captured = object
  code: int
  err: string        # what the run wrote to stderr
  traceFile: string
  traced: bool       # the trace file exists
  trace: seq[string]

var
  fakeProbes: array[Role, Result[Probed, Setback]]
  probeLog: seq[Role]
  fakeNs = 0'i64
let fakeBase = getMonoTime()
let copySrc = scratchPath("s1bib", "src.bin")
let copyDst = scratchPath("s1bib", "dst.bin")

proc scriptedProbe(path: string; role: Role; stop: StopSignal; spec: SpecKind
                   ): Result[Probed, Setback] =
  {.cast(gcsafe).}:
    probeLog.add role
    fakeProbes[role]

proc fakeNow(): MonoTime {.nimcall, raises: [], gcsafe.} =
  {.cast(gcsafe).}:
    result = fakeBase + initDuration(nanoseconds = fakeNs)

proc fakeHold(reason: string): Awake {.nimcall, raises: [].} =
  Awake(ok: true)

proc found(k: ObjectKind): Result[Probed, Setback] =
  Result[Probed, Setback].ok(Probed(kind: k))

proc stoppedSetback(): Result[Probed, Setback] =
  Result[Probed, Setback].err(Setback(kind: sbStopped))

proc denial(role: Role; spelling: string): Result[Probed, Setback] =
  err(Setback(kind: sbFailed,
              err: inContext(systemCause(errAccessDenied), opOpen, role, 0, spelling)))

proc limitedStanding(): Standing {.nimcall, raises: [].} =
  Standing(token: tkLimited, session: seInteractive, stdinConsole: true)

proc relaunchableRun(): Run =
  ## A run that could ask for elevation: an unelevated interactive token and
  ## the policy that allows asking (the product's policy is the constant epDeny).
  result = realRun()
  result.ports.elevation.standing = limitedStanding
  result.policy = epAsk

proc runCaptured(args: seq[string]; run: Run; traceFile = ""): Captured =
  let errFile = scratchPath("s1bib", "err.txt")
  result.traceFile = if traceFile.len > 0: traceFile else: scratchPath("s1bib", "trace.txt")
  removeFile(result.traceFile)
  putEnv("WINDD_TRACE", result.traceFile)
  let f = open(errFile, fmWrite)
  let saved = GetStdHandle(stdErrorHandle)
  doAssert SetStdHandle(stdErrorHandle, cast[pointer](getOsFileHandle(f))) != 0
  var phase = phNoCopy
  result.code = runCli(args, phase, run)
  interruptDone()
  discard SetStdHandle(stdErrorHandle, saved)
  close(f)
  delEnv("WINDD_TRACE")
  result.err = readFile(errFile)
  result.traced = fileExists(result.traceFile)
  if result.traced:
    result.trace = readFile(result.traceFile).splitLines.filterIt(it.len > 0)

proc scripted(src, dst: Result[Probed, Setback]): Run =
  probeLog = @[]
  fakeProbes[rSrc] = src
  fakeProbes[rDst] = dst
  result = realRun()
  result.ports.probe = scriptedProbe

suite "a denied side does not end admission":
  test "a denied source still probes the target, and the source is the side reported":
    let r = runCaptured(@["if=disk:9", "of=out.bin"],
                        scripted(denial(rSrc, "disk:9"), found(obAbsent)))
    check probeLog == @[rSrc, rDst]
    check r.code == 2
    check "opening source" in r.err
    check "(error 5)" in r.err
    check "opening target" notin r.err

  test "with both sides denied the side reported is the source":
    let r = runCaptured(@["if=disk:9", "of=disk:8"],
                        scripted(denial(rSrc, "disk:9"), denial(rDst, "disk:8")))
    check probeLog == @[rSrc, rDst]
    check r.code == 2
    check "opening source" in r.err
    check "opening target" notin r.err

  test "a denied target alone is reported as the target, after the source's probe line":
    let r = runCaptured(@["if=in.bin", "of=disk:8"],
                        scripted(found(obFile), denial(rDst, "disk:8")))
    check probeLog == @[rSrc, rDst]
    check r.code == 2
    check "opening target" in r.err
    check r.trace.len == 1
    check r.trace[0].startsWith("probe role=src ")

  test "conv=excl on a device whose probe was denied is a usage refusal from the spelling":
    let r = runCaptured(@["if=in.bin", "of=disk:8", "conv=excl"],
                        scripted(found(obFile), denial(rDst, "disk:8")))
    check r.code == 1
    check "conv=excl: the target exists" in r.err
    check "opening target" notin r.err

  test "a file under a device prefix that is denied is an ordinary opening source error 5":
    let spelling = "\\\\.\\C:\\dir\\f"
    let r = runCaptured(@["if=" & spelling, "of=out.bin"],
                        scripted(denial(rSrc, spelling), found(obAbsent)))
    check probeLog == @[rSrc]            # not a denied side: admission ends at it
    check r.code == 2
    check "opening source" in r.err
    check "(error 5)" in r.err

suite "the deferred tracer (RFC-0009 B8)":
  const bytes = 64 * 1024

  proc copyTrace(run: Run): Captured =
    let src = copySrc
    let dst = copyDst
    writeFile(src, newString(bytes))
    removeFile(dst)
    fakeNs = 0
    var run = run
    run.ports.copy.now = fakeNow
    run.ports.copy.hold = fakeHold
    result = runCaptured(@["if=" & src, "of=" & dst], run)
    removeFile(src)
    removeFile(dst)

  test "a relaunchable run's trace of a completed copy is the live trace":
    let live = copyTrace(realRun())
    let deferred = copyTrace(relaunchableRun())
    check live.code == 0
    check deferred.code == 0
    check live.trace.len > 3
    check live.trace[0].startsWith("probe role=src ")
    check deferred.trace == live.trace
    check deferred.trace.len == live.trace.len

  test "a stop between the probes leaves a trace on the live path and none on the relaunchable one":
    var live = scripted(found(obFile), stoppedSetback())
    let l = runCaptured(@["if=in.bin", "of=out.bin"], live)
    check l.code == 4
    check l.traced
    check l.trace.len == 1
    check l.trace[0].startsWith("probe role=src ")
    var later = relaunchableRun()
    discard scripted(found(obFile), stoppedSetback())
    later.ports.probe = scriptedProbe
    let d = runCaptured(@["if=in.bin", "of=out.bin"], later)
    check d.code == 4
    check not d.traced
    check probeLog == @[rSrc, rDst]
