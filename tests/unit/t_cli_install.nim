## F102: only a copy needs Ctrl+C handling. --help, --version and `windd list`
## run (and take the system's default Ctrl+C) even where the handler cannot be
## installed; a copy that cannot be stopped does not start, exit 2, nothing
## created. A run with no console (DETACHED_PROCESS, redirected handles) was
## checked by hand against windd.exe --version, --help and list: the handler
## installs there (SetConsoleCtrlHandler needs no console), exit 0.

import std/[monotimes, options, os, sequtils, strutils, times, unittest]
import vendor/results
import windd/[ambient, attach, cli, errors, interrupt, ports, stopwait, win32, relaunchwire, probetypes, role, setback, spelling, stop, sudoadvice, uac, wide, win32error, win32own, wincodes]
import ../support/[launchers, press, scratch]

runAsLaunchChild()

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
    var r1 = runWith(failing)
    var r2 = runWith(failing)
    check runCli(@["--help"], phase, r1) == 0
    check runCli(@["--version"], phase, r2) == 0
    check calls == 0

  test "list never asks for it":
    var r = runWith(failing)
    discard runCli(@["list"], phase, r)
    check calls == 0

  test "a copy that cannot install it exits 2 and creates nothing":
    let dir = getTempDir() / "windd-f102"
    createDir(dir)
    let src = dir / "src.bin"
    let dst = dir / "dst.bin"
    writeFile(src, "data")
    removeFile(dst)
    var r = runWith(failing)
    check runCli(@["if=" & src, "of=" & dst], phase, r) == 2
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
  ## A run that could ask for elevation: an unelevated interactive token (the
  ## operands carry the policy: no --no-elevate asks).
  result = realRun()
  result.ports.elevation.standing = limitedStanding
  result.ports.elevation.launch = neverLaunch

proc runCaptured(args: seq[string]; given: sink Run; traceFile = ""; invocation = "windd"): Captured =
  let errFile = scratchPath("s1bib", "err.txt")
  result.traceFile = if traceFile.len > 0: traceFile else: scratchPath("s1bib", "trace.txt")
  removeFile(result.traceFile)
  var run = given
  run.ambient = newAmbient(result.traceFile, invocation, none(uint32))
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

  proc copyTrace(given: sink Run): Captured =
    let src = copySrc
    let dst = copyDst
    writeFile(src, newString(bytes))
    removeFile(dst)
    fakeNs = 0
    var run = given
    run.ports.copy.now = fakeNow
    run.ports.copy.hold = fakeHold
    result = runCaptured(@["if=" & src, "of=" & dst], move(run))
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
    let l = runCaptured(@["if=in.bin", "of=out.bin"], move(live))
    check l.code == 4
    check l.traced
    check l.trace.len == 1
    check l.trace[0].startsWith("probe role=src ")
    var later = relaunchableRun()
    discard scripted(found(obFile), stoppedSetback())
    later.ports.probe = scriptedProbe
    let d = runCaptured(@["if=in.bin", "of=out.bin"], move(later))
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

var fakeDrives: set[char] = {}

proc fakeDriveSet(): set[char] {.nimcall, raises: [].} =
  {.cast(gcsafe).}: fakeDrives

var
  fakeAutoDeny = false
  autoDenyAsked = 0

proc fakeConsentAutoDenies(): bool {.nimcall, raises: [].} =
  {.cast(gcsafe).}:
    inc autoDenyAsked
    fakeAutoDeny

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
                session = seInteractive; stdinConsole = true; stderrConsole = false): Run =
  ## A scripted run with a fake host: the token, the session, the source-open
  ## answer (`fakeOpens`) and the sudo state (`fakeSudoState`) are the test's.
  fakeStandingNow = Standing(token: token, session: session, stdinConsole: stdinConsole,
                             stderrConsole: stderrConsole)
  fakeDrives = {}
  fakeOpens = true
  opensAsked = 0
  fakeSudoState = ssAbsent
  sudoAsked = 0
  fakeAutoDeny = false
  autoDenyAsked = 0
  result = scripted(src, dst)
  result.ports.elevation = ElevationPorts(standing: fakeStanding, sourceOpens: fakeSourceOpens,
                                          sudo: fakeSudo, launch: neverLaunch,
                                          sessionDrives: fakeDriveSet,
                                          consentAutoDenies: fakeConsentAutoDenies)

const elevateSwitch = "elevate verdict=denied why=switch"

suite "an unelevated device run is denied before any open (RFC-0009 B1, B6)":
  test "tkLimited with a device target: exit 2, the words, the advice and the trace line":
    let r = runCaptured(@["if=in.bin", "of=disk:8", "--no-elevate"],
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
    let r = runCaptured(@["if=disk:9", "of=out.bin", "--no-elevate"],
                        verdictRun(denial(rSrc, "disk:9"), found(obAbsent), tkLimited))
    check probeLog == @[rSrc, rDst]
    check r.code == 2
    check "opening source disk:9: needs administrator rights; " in r.err
    check "opening target" notin r.err
    check r.trace.len == 2
    check r.trace[0].startsWith("probe role=dst ")
    check r.trace[1] == elevateSwitch

  test "both sides denied: about the target when the target needs it, the source's probe line absent":
    let r = runCaptured(@["if=disk:9", "of=disk:8", "--no-elevate"],
                        verdictRun(denial(rSrc, "disk:9"), denial(rDst, "disk:8"), tkLimited))
    check r.code == 2
    check "opening target disk:8: needs administrator rights" in r.err
    check r.trace == @[elevateSwitch]


  test "an unopenable source (the measurement says no) is denied about the source":
    var run = verdictRun(device(), found(obAbsent), tkLimited)
    fakeOpens = false
    let r = runCaptured(@["if=disk:9", "of=out.bin", "--no-elevate"], move(run))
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
                          verdictRun(found(obFile), device(), tkLimited, session))
      check r.code == 2
      check words in r.err
      check r.trace[^1] == "elevate verdict=denied why=" & why

  test "the sudo state shapes the advice":
    var run = verdictRun(found(obFile), device(), tkLimited)
    fakeSudoState = ssDisabled
    let r = runCaptured(@["if=in.bin", "of=disk:8", "--no-elevate"], move(run))
    check "sudo for Windows is installed but off" in r.err

suite "the verdict lets every other run proceed":
  const bytes = 4096

  proc fileCopy(token: TokenState): Captured =
    writeFile(copySrc, newString(bytes))
    removeFile(copyDst)
    var run = verdictRun(found(obFile), found(obAbsent), token)
    run.ports.probe = realRun().ports.probe
    result = runCaptured(@["if=" & copySrc, "of=" & copyDst], move(run))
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
      let r = runCaptured(@["if=disk:9", "of=out.bin", "--no-elevate"],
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

# ---- the relaunch arm (RFC-0009 s3c-parent) ------------------------------------

const
  notice = "windd: needs administrator rights; approve the elevation prompt " &
           "(it may be a flashing taskbar button)"
  probeSrc = "probe role=src "
  probeDst = "probe role=dst "

proc askRun(stdinConsole = true; stderrConsole = false): Run =
  ## A run that asks: an unelevated interactive token, a file source and a
  ## device target, the test's launcher in place. Without --no-elevate it asks.
  result = verdictRun(found(obFile), device(), tkLimited, stdinConsole = stdinConsole,
                      stderrConsole = stderrConsole)
  result.ports.elevation.launch = scriptedLauncher
  launchCalls = 0
  launchMode = lmFail
  launchCode = 1223

suite "a relaunch verdict that is denied before the launch":
  setup:
    launchCalls = 0

  test "--no-elevate is the switch's denial and the launcher is not called":
    var run = askRun()
    run.ports.elevation.launch = neverLaunch
    let r = runCaptured(@["if=in.bin", "of=disk:8", "--no-elevate"], move(run))
    check r.code == 2
    check "needs administrator rights; elevation is turned off for this run" in r.err
    check r.trace[^1] == elevateSwitch
    check notice notin r.err

  test "no --no-elevate asks: the launcher is called once":
    let r = runCaptured(@["if=in.bin", "of=disk:8"], askRun())
    check launchCalls == 1
    check elevateSwitch notin r.trace

  test "a device target with no console to type at and no --yes is the no-terminal refusal":
    var run = askRun(stdinConsole = false)
    run.ports.elevation.launch = neverLaunch
    let r = runCaptured(@["if=in.bin", "of=disk:8"], move(run))
    check r.code == 1
    check "windd: refused: confirming a write needs a console to type at " &
          "(pass --yes to write without asking): disk:8" in r.err
    check r.trace.len == 2
    check r.trace[0].startsWith(probeSrc)
    check r.trace[1].startsWith(probeDst)
    check notice notin r.err

  test "--yes answers the confirmation, so the run goes on to ask":
    let r = runCaptured(@["if=in.bin", "of=disk:8", "--yes"], askRun(stdinConsole = false))
    check launchCalls == 1

  proc denied(args: seq[string]; why, words: string; invocation = "") =
    var run = askRun()
    run.ports.elevation.launch = neverLaunch
    let line = if invocation.len > 0: invocation else: "windd " & args.join(" ")
    let r = runCaptured(args, move(run), invocation = line)
    check r.code == 2
    check words in r.err
    check r.trace.len == 3
    check r.trace[0].startsWith(probeSrc)
    check r.trace[1].startsWith(probeDst)
    check r.trace[2] == "elevate verdict=denied why=" & why
    check notice notin r.err

  test "a drive-relative path":
    denied(@["if=D:img", "of=disk:8"], "drive-relative",
           "a drive-relative path cannot be passed to the elevated run")

  test "a path on a per-session drive":
    var run = askRun()
    run.ports.elevation.launch = neverLaunch
    fakeDrives = {'D'}
    let r = runCaptured(@["if=D:\\in.bin", "of=disk:8"], move(run), invocation = "windd if=D:\\in.bin of=disk:8")
    check r.code == 2
    check "a drive letter used here is not visible to the elevated run" in r.err
    check r.trace[^1] == "elevate verdict=denied why=session-drive"

  test "a line over the limit by one unit is denied, and at the limit it goes":
    # The padding is measured: one launch that fails records the line's length.
    let traceFile = scratchPath("s3cp", "long-trace.txt")
    const stem = "if=\\\\?\\C:\\"
    proc lineOf(pad: int): string = "windd " & stem & 'a'.repeat(pad) & " of=disk:8"
    var probe = askRun()
    discard runCaptured(lineOf(1).splitWhitespace[1 .. ^1], move(probe), traceFile, lineOf(1))
    check launchCalls == 1
    let have = (toWide("\"" & launchExe() & "\" " & launchParams())).len - 1
    let atLimit = 1 + (maxLineUnits - have)
    var go = askRun()
    discard runCaptured(lineOf(atLimit).splitWhitespace[1 .. ^1], move(go), traceFile, lineOf(atLimit))
    check launchCalls == 1
    var over = askRun()
    over.ports.elevation.launch = neverLaunch
    let r = runCaptured(lineOf(atLimit + 1).splitWhitespace[1 .. ^1], move(over), traceFile,
                        lineOf(atLimit + 1))
    check r.code == 2
    check "the command line is too long to pass to the elevated run" in r.err
    check r.trace[^1] == "elevate verdict=denied why=too-long"

suite "the cwd crosses a per-session drive (subst)":
  # A `subst` drive is the real per-session letter: QueryDosDeviceW says
  # `\??\C:\dir`, so the crossed cwd is the target's spelling.
  let base = scratchDir("s3cp", "subst")
  const letter = "Q:"

  proc withSubst(target: string; body: proc ()) =
    let made = execShellCmd("subst " & letter & " \"" & target & "\" >nul 2>&1")
    doAssert made == 0, "subst could not make " & letter
    let saved = getCurrentDir()
    try:
      setCurrentDir(letter & "\\")
      body()
    finally:
      setCurrentDir(saved)
      discard execShellCmd("subst " & letter & " /d >nul 2>&1")

  test "a rooted path would name another file in the crossed cwd":
    let dir = base / "mismatch"
    createDir(dir)
    withSubst(dir) do:
      var run = askRun()
      run.ports.elevation.launch = neverLaunch
      fakeDrives = {'Q'}
      let r = runCaptured(@["if=\\in.bin", "of=disk:8"], move(run), invocation = "windd if=\\in.bin of=disk:8")
      check r.code == 2
      check "this directory is on a drive the elevated run cannot see" in r.err
      check r.trace[^1] == "elevate verdict=denied why=cwd-mismatch"

  test "a crossed cwd over 259 units is denied":
    var dir = base / "deep"
    while dir.len < 200:
      dir = dir / 'd'.repeat(40)
    createDir(dir)
    withSubst(dir) do:
      createDir(letter & "\\" & 'e'.repeat(40))
      setCurrentDir(letter & "\\" & 'e'.repeat(40))
      var run = askRun()
      run.ports.elevation.launch = neverLaunch
      fakeDrives = {'Q'}
      let r = runCaptured(@["if=in.bin", "of=disk:8"], move(run), invocation = "windd if=in.bin of=disk:8")
      check r.code == 2
      check "the current directory is too long for the elevated run" in r.err
      check r.trace[^1] == "elevate verdict=denied why=cwd-too-long"

suite "a launch that does not end in a result (RFC-0009 s3c-parent)":
  proc launched(mode: LaunchMode; code: uint32; args = @["if=in.bin", "of=disk:8"];
                stderrConsole = false; autoDeny = false): Captured =
    var run = askRun(stderrConsole = stderrConsole)
    fakeAutoDeny = autoDeny
    launchMode = mode
    launchCode = code
    runCaptured(args, move(run))

  test "a declined prompt (1223): launchError, exit 2, the outcome line after the probes":
    let r = launched(lmFail, 1223)
    check r.code == 2
    check "the elevation prompt was declined (error 1223)" in r.err
    check r.trace.len == 3
    check r.trace[0].startsWith(probeSrc)
    check r.trace[1].startsWith(probeDst)
    check r.trace[2] == "elevate outcome=declined code=1223"

  test "a 1223 with the consent policy auto-denying: refused by policy, not declined":
    let r = launched(lmFail, 1223, autoDeny = true)
    check r.code == 2
    check "the elevation was refused by policy without a prompt" in r.err
    check "ConsentPromptBehaviorUser=0" in r.err
    check "(error 1223)" in r.err
    check "declined" notin r.err
    check r.trace[^1] == "elevate outcome=policy-refused code=1223"

  test "a 1223 with the port saying false is still declined":
    let r = launched(lmFail, 1223)
    check "the elevation prompt was declined (error 1223)" in r.err
    check r.trace[^1] == "elevate outcome=declined code=1223"
    check autoDenyAsked == 1

  test "the consent port is read only on 1223":
    let r = launched(lmFail, 1260, autoDeny = true)
    check "software restriction or AppLocker" in r.err
    check r.trace[^1] == "elevate outcome=failed code=1260"
    check autoDenyAsked == 0

  test "a launch that fails (1260): the same, with the policy's words":
    let r = launched(lmFail, 1260)
    check r.code == 2
    check "software restriction or AppLocker" in r.err
    check r.trace[^1] == "elevate outcome=failed code=1260"

  test "the elevation advice follows the launch error":
    let r = launched(lmFail, 1223)
    check "(error 1223); run windd from an elevated prompt" in r.err

  test "the launcher is given the header and then the user's arguments, as typed":
    var run = askRun()
    discard runCaptured(@["if=in.bin", "of=disk:8"], move(run),
                        invocation = "\"C:\\x y\\windd.exe\"  if=in.bin   of=disk:8")
    check launchCalls == 1
    check launchParams().endsWith(" if=in.bin   of=disk:8")
    check entry(argsFromLine("\"" & launchExe() & "\" " & launchParams()).get).get.kind == enElevated

  test "a mirrored exit: the child's class is the parent's code, and the parent writes no trace":
    for code in 0'u32 .. 4'u32:
      let r = launched(lmExit, code)
      check r.code == int(code)
      check not r.traced
      check r.trace.len == 0

  test "a crash status is exit 2 with its words, and no trace":
    let r = launched(lmExit, 0xC0000005'u32)
    check r.code == 2
    check "the elevated run ended without a result (code 0xC0000005)" in r.err
    check not r.traced

  test "success with no process handle is a setup failure about the target":
    let r = launched(lmNullHandle, 0)
    check r.code == 2
    check "no process to wait for" in r.err
    check "opening target disk:8" in r.err

suite "the pre-launch notice (RFC-0009 B2)":
  test "stderr a console: the notice is on stderr, once, before the launch":
    let r = runCaptured(@["if=in.bin", "of=disk:8"], askRun(stderrConsole = true))
    check r.err.startsWith(notice & "\n")
    check r.err.count(notice) == 1

  test "stderr not a console: the notice is not on stderr (it goes to the console)":
    let r = runCaptured(@["if=in.bin", "of=disk:8"], askRun(stderrConsole = false))
    check notice notin r.err
    check noticeTo(false) == ntConsole
    check noticeTo(true) == ntStderr

  test "no notice on a run that is denied or proceeds":
    var run = askRun(stderrConsole = true)
    run.ports.elevation.launch = neverLaunch
    check notice notin runCaptured(@["if=in.bin", "of=disk:8", "--no-elevate"], move(run)).err

# ---- the hidden entry (RFC-0009 s3c-child) ------------------------------------

const stdOutputHandle = 0xFFFFFFF5'u32

type AttachMode = enum amOk, amFail

var
  attachMode = amOk
  attachCalls = 0
  attachSaw: Relaunch
  attachMatch = umSame
  attachName = ""

proc fakeAttach(r: Relaunch): Result[Attached, AttachFailure] {.nimcall, raises: [].} =
  ## Stands for attachToParent: it mints an Attached holding no handle, or fails
  ## at the parent check.
  {.cast(gcsafe).}:
    inc attachCalls
    attachSaw = r
    case attachMode
    of amOk: ok(mintAttached(r.parent.pid, attachMatch, attachName))
    of amFail: err(AttachFailure(step: asCheckCreated, err: 0))

let hiddenTrace = scratchPath("s3cchild", "trace.txt")

proc hiddenRelaunch(): Relaunch =
  Relaunch(parent: ParentId(pid: 4321, created: 133_800_000_000_123_456'u64),
           std: [StdSource(kind: sdConsole), StdSource(kind: sdConsole),
                 StdSource(kind: sdConsole)],
           stop: StdSource(kind: sdAbsent), cwd: "C:\\work", tracePath: hiddenTrace)

proc hiddenRun(): Run =
  ## A child that attached: an unelevated token (a hidden run that did not get
  ## administrator rights), the fake attacher in place, sudo giving advice.
  result = verdictRun(found(obFile), device(), tkLimited)
  fakeSudoState = ssInline
  result.ports.attach = fakeAttach

type Hidden = object
  code: int
  err, outText: string
  trace: seq[string]
  traced: bool

proc runHidden(line: string; run: var Run): Hidden =
  ## runMain on the split of `line` (the whole raw line, program token first),
  ## with stdout and stderr captured to files.
  attachCalls = 0
  attachSaw = Relaunch()
  removeFile(hiddenTrace)
  let errFile = scratchPath("s3cchild", "err.txt")
  let outFile = scratchPath("s3cchild", "out.txt")
  run.ambient = newAmbient("", line, none(uint32))
  let args = argsFromLine(line)
  doAssert args.isOk
  let fe = open(errFile, fmWrite)
  let fo = open(outFile, fmWrite)
  let savedE = GetStdHandle(stdErrorHandle)
  let savedO = GetStdHandle(stdOutputHandle)
  doAssert SetStdHandle(stdErrorHandle, cast[pointer](getOsFileHandle(fe))) != 0
  doAssert SetStdHandle(stdOutputHandle, cast[pointer](getOsFileHandle(fo))) != 0
  var phase = phNoCopy
  result.code = runMain(args.get, phase, run)
  interruptDone()
  discard SetStdHandle(stdErrorHandle, savedE)
  discard SetStdHandle(stdOutputHandle, savedO)
  close(fe)
  close(fo)
  result.err = readFile(errFile)
  result.outText = readFile(outFile)
  result.traced = fileExists(hiddenTrace)
  if result.traced:
    result.trace = readFile(hiddenTrace).splitLines.filterIt(it.len > 0)

proc hiddenLine(tail = "if=in.bin of=disk:8"): string =
  "\"C:\\bin\\windd.exe\" " & header(hiddenRelaunch()) & (if tail.len > 0: " " & tail else: "")

proc hidden(line: string): Hidden =
  var run = hiddenRun()
  runHidden(line, run)

suite "the hidden entry attaches, then runs the user's arguments as relaunched":
  setup:
    attachMode = amOk
    attachMatch = umSame
    attachName = ""

  test "a malformed header is usage: nothing attaches":
    let r = hidden("\"windd.exe\" --elevated=1.2 \"C:\\w\" \"\" if=a of=b")
    check r.code == 1
    check "malformed relaunch header" in r.err
    check attachCalls == 0

  test "missing path arguments are usage: nothing attaches":
    let r = hidden("\"windd.exe\" " & header(hiddenRelaunch()).split(' ')[0])
    check r.code == 1
    check attachCalls == 0

  test "a line whose header is not the canonical one is usage":
    # the same fields with a doubled space: the same split, not the same text
    let tampered = header(hiddenRelaunch()).replace(" \"C:", "  \"C:")
    let r = hidden("\"windd.exe\" " & tampered & " if=in.bin of=disk:8")
    check r.code == 1
    check attachCalls == 0

  test "a tkLimited hidden run with a need is denied as relaunched, exit 2, never launched":
    let r = hidden(hiddenLine())
    check r.code == 2
    check attachCalls == 1
    check attachSaw.parent.pid == 4321
    check "the elevated run did not receive administrator rights" in r.err
    check r.trace[^1] == "elevate verdict=denied why=relaunched"

  test "the child's invocation is its image and the user's tail, never the header":
    let r = hidden(hiddenLine())
    check "run: sudo windd.exe if=in.bin of=disk:8" in r.err
    check "--elevated" notin r.err

  test "a hidden line with no user arguments has the image alone as its invocation":
    let r = hidden(hiddenLine(""))
    check r.code == 1
    check "--elevated" notin r.err
    check attachCalls == 1

  test "the child's first trace line names the parent, before any probe":
    let r = hidden(hiddenLine())
    check r.traced
    check r.trace[0] == "elevate via=relaunch parent=4321 user=same"
    check "running as" notin r.err

  test "another account: the note once on stderr, the trace field other":
    attachMatch = umOther
    attachName = "HOST\admin"
    let r = hidden(hiddenLine())
    check r.trace[0] == "elevate via=relaunch parent=4321 user=other"
    check r.err.count("running as") == 1
    check "windd: running as HOST\admin; files it creates belong to that account" in r.err
    check r.outText == ""

  test "an unknown account: no note, the trace field unknown":
    attachMatch = umUnknown
    attachName = "HOST\admin"
    let r = hidden(hiddenLine())
    check r.trace[0] == "elevate via=relaunch parent=4321 user=unknown"
    check "running as" notin r.err
    check r.trace[1].startsWith("probe role=src ")

  test "a failing attach exits with the attach code and writes nothing":
    attachMode = amFail
    let r = hidden(hiddenLine())
    check r.code == int(attachExit(AttachFailure(step: asCheckCreated, err: 0)))
    check r.err == ""
    check r.outText == ""
    check not r.traced

suite "a stop at the relaunch (RFC-0009 s4a)":
  var latched: Press

  proc pressedBeforeCapture(): set[char] {.nimcall, raises: [].} =
    ## The drives port is read after the last stop check and before the yield:
    ## a press landing here is the one only `yieldStop` can see. The handler
    ## thread waits for the main thread (this is not yet waiter mode).
    try: pressAsync(addr latched, CTRL_C_EVENT)
    except CatchableError: doAssert false, "no thread for the press"
    doAssert waitAny([stopSignal().waitable], 5000'u32) == 0
    {}

  test "a press latched before the yield: exit 4, the stopped line, no launch":
    var run = askRun()
    run.ports.elevation.sessionDrives = pressedBeforeCapture
    let r = runCaptured(@["if=in.bin", "of=disk:8"], move(run))
    release(addr latched)
    check r.code == 4
    check launchCalls == 0
    check r.trace.len > 0
    check r.trace[^1] == "elevate outcome=stopped"
