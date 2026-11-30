## F102: only a copy needs Ctrl+C handling. --help, --version and `windd list`
## run (and take the system's default Ctrl+C) even where the handler cannot be
## installed; a copy that cannot be stopped does not start, exit 2, nothing
## created. A run with no console (DETACHED_PROCESS, redirected handles) was
## checked by hand against windd.exe --version, --help and list: the handler
## installs there (SetConsoleCtrlHandler needs no console), exit 0.

import std/[monotimes, options, os, sequtils, strutils, times, unittest]
import vendor/results
import windd/[ambient, cli, errors, interrupt, ports, probetypes, role, setback, spelling, stop, sudoadvice, uac, wide, win32error, win32own, wincodes]
import ../support/[launchers, scratch]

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
  result.ports.elevation.launch = neverLaunch
  result.policy = epAsk

proc runCaptured(args: seq[string]; run: Run; traceFile = ""): Captured =
  let errFile = scratchPath("s1bib", "err.txt")
  result.traceFile = if traceFile.len > 0: traceFile else: scratchPath("s1bib", "trace.txt")
  removeFile(result.traceFile)
  var run = run
  run.ambient = newAmbient(result.traceFile, "windd", none(uint32))
  let f = open(errFile, fmWrite)
  let saved = GetStdHandle(stdErrorHandle)
  doAssert SetStdHandle(stdErrorHandle, cast[pointer](getOsFileHandle(f))) != 0
  var phase = phNoCopy
  result.code = runCli(args, phase, run)
  interruptDone()
  discard SetStdHandle(stdErrorHandle, saved)
  close(f)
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

# ---- the verdict in runCopy (RFC-0009 s1b-i-c) --------------------------------

var
  fakeStandingNow = Standing(token: tkLimited, session: seInteractive, stdinConsole: true)
  fakeOpens = true
  opensAsked = 0
  fakeSudoState = ssAbsent
  sudoAsked = 0

proc fakeStanding(): Standing {.nimcall, raises: [].} =
  {.cast(gcsafe).}: fakeStandingNow

proc fakeSourceOpens(spec: OpenSpec; probed: Probed): bool {.nimcall, raises: [].} =
  {.cast(gcsafe).}:
    inc opensAsked
    fakeOpens

proc fakeSudo(): SudoState {.nimcall, raises: [].} =
  {.cast(gcsafe).}:
    inc sudoAsked
    fakeSudoState

proc device(): Result[Probed, Setback] =
  Result[Probed, Setback].ok(Probed(kind: obStorageDevice))

proc missing(role: Role; spelling: string): Result[Probed, Setback] =
  err(Setback(kind: sbFailed,
              err: inContext(systemCause(errFileNotFound), opOpen, role, 0, spelling)))

proc verdictRun(src, dst: Result[Probed, Setback]; token: TokenState;
                policy = epDeny; session = seInteractive): Run =
  ## A scripted run with a fake host: the token, the session, the source-open
  ## answer (`fakeOpens`) and the sudo state (`fakeSudoState`) are the test's.
  fakeStandingNow = Standing(token: token, session: session, stdinConsole: true)
  fakeOpens = true
  opensAsked = 0
  fakeSudoState = ssAbsent
  sudoAsked = 0
  result = scripted(src, dst)
  result.ports.elevation = ElevationPorts(standing: fakeStanding, sourceOpens: fakeSourceOpens,
                                          sudo: fakeSudo, launch: neverLaunch)
  result.policy = policy

const elevateSwitch = "elevate verdict=denied why=switch"

suite "an unelevated device run is denied before any open (RFC-0009 B1, B6)":
  test "tkLimited with a device target: exit 2, the words, the advice and the trace line":
    let r = runCaptured(@["if=in.bin", "of=disk:8"],
                        verdictRun(found(obFile), device(), tkLimited))
    check r.code == 2
    check "opening target disk:8: needs administrator rights; " &
          "elevation is turned off for this run" in r.err
    check "\n  run windd from an elevated prompt" in r.err
    check "(error 5)" notin r.err
    check r.trace.len == 3
    check r.trace[0].startsWith("probe role=src ")
    check r.trace[1].startsWith("probe role=dst ")
    check r.trace[2] == elevateSwitch
    check sudoAsked == 1

  test "a denied source is denied about the source, with no probe line for it, and the target is still probed":
    let r = runCaptured(@["if=disk:9", "of=out.bin"],
                        verdictRun(denial(rSrc, "disk:9"), found(obAbsent), tkLimited))
    check probeLog == @[rSrc, rDst]
    check r.code == 2
    check "opening source disk:9: needs administrator rights; " in r.err
    check "opening target" notin r.err
    check r.trace.len == 2
    check r.trace[0].startsWith("probe role=dst ")
    check r.trace[1] == elevateSwitch

  test "both sides denied: about the target when the target needs it, the source's probe line absent":
    let r = runCaptured(@["if=disk:9", "of=disk:8"],
                        verdictRun(denial(rSrc, "disk:9"), denial(rDst, "disk:8"), tkLimited))
    check r.code == 2
    check "opening target disk:8: needs administrator rights" in r.err
    check r.trace == @[elevateSwitch]


  test "an unopenable source (the measurement says no) is denied about the source":
    let run = verdictRun(device(), found(obAbsent), tkLimited)
    fakeOpens = false
    let r = runCaptured(@["if=disk:9", "of=out.bin"], run)
    check opensAsked == 1
    check r.code == 2
    check "opening source disk:9: needs administrator rights" in r.err
    check r.trace.len == 3
    check r.trace[2] == elevateSwitch

  test "the reason is the session's when a relaunch would have been asked":
    for (session, words, why) in [
        (seNoConsole, "this session has no console to approve the prompt at", "no-console"),
        (seNoDesktop, "this session has no visible desktop to show the approval prompt on",
         "no-desktop")]:
      let r = runCaptured(@["if=in.bin", "of=disk:8"],
                          verdictRun(found(obFile), device(), tkLimited, epAsk, session))
      check r.code == 2
      check words in r.err
      check r.trace[^1] == "elevate verdict=denied why=" & why

  test "with a launcher not yet built, a relaunch verdict is the switch's denial":
    let r = runCaptured(@["if=in.bin", "of=disk:8"],
                        verdictRun(found(obFile), device(), tkLimited, epAsk))
    check r.code == 2
    check "elevation is turned off for this run" in r.err
    check r.trace[^1] == elevateSwitch
    check r.trace.len == 3

  test "the sudo state shapes the advice":
    var run = verdictRun(found(obFile), device(), tkLimited)
    fakeSudoState = ssDisabled
    let r = runCaptured(@["if=in.bin", "of=disk:8"], run)
    check "sudo for Windows is installed but off" in r.err

suite "the verdict lets every other run proceed":
  const bytes = 4096

  proc fileCopy(token: TokenState): Captured =
    writeFile(copySrc, newString(bytes))
    removeFile(copyDst)
    var run = verdictRun(found(obFile), found(obAbsent), token)
    run.ports.probe = realRun().ports.probe
    result = runCaptured(@["if=" & copySrc, "of=" & copyDst], run)
    removeFile(copySrc)
    removeFile(copyDst)

  test "tkElevated and tkUnknown copy, and ask neither the source open nor sudo":
    for token in [tkElevated, tkUnknown]:
      let r = fileCopy(token)
      check r.code == 0
      check opensAsked == 0
      check sudoAsked == 0
      check r.trace.allIt(not it.startsWith("elevate "))

  test "tkLimited with no need copies, asks the source open once and never sudo":
    let r = fileCopy(tkLimited)
    check r.code == 0
    check opensAsked == 1
    check sudoAsked == 0
    check r.trace.allIt(not it.startsWith("elevate "))

  test "tkElevated and tkUnknown with a denied probe report that side as today":
    for token in [tkElevated, tkUnknown]:
      let r = runCaptured(@["if=disk:9", "of=out.bin"],
                          verdictRun(denial(rSrc, "disk:9"), found(obAbsent), token))
      check probeLog == @[rSrc, rDst]
      check r.code == 2
      check "opening source" in r.err
      check "(error 5)" in r.err
      check "elevation is turned off" notin r.err
      check opensAsked == 0
      check r.trace.allIt(not it.startsWith("elevate "))

suite "admission ends before the verdict":
  proc endsInAdmission(args: seq[string]; src, dst: Result[Probed, Setback]; code: int) =
    let r = runCaptured(args, verdictRun(src, dst, tkLimited))
    check r.code == code
    check opensAsked == 0
    check sudoAsked == 0
    check r.trace.allIt(not it.startsWith("elevate "))

  test "conv=excl on a device is a usage refusal":
    endsInAdmission(@["if=in.bin", "of=disk:8", "conv=excl"], found(obFile), device(), 1)

  test "an absent device source is a failed probe":
    endsInAdmission(@["if=disk:99", "of=out.bin"], missing(rSrc, "disk:99"), found(obAbsent), 2)

  test "a nul source is a refusal":
    endsInAdmission(@["if=nul", "of=out.bin"], found(obNull), found(obAbsent), 1)
