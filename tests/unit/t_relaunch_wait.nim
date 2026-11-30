## RFC-0009 s3c-parent: `relaunch` against a test Launcher. The launcher starts
## this very test exe as a child that exits with a chosen code (CreateProcessW),
## or reports that nothing started, with a chosen code. Container test: it
## creates processes and reads the parent's own handles.

import std/[monotimes, options, os, strutils, times, unittest]
import vendor/results
import windd/[ambient, elevation, errors, interrupt, relaunch, relaunchwire, role, stop, sudoadvice, wide, win32, win32own, win32types]
import ../support/launchers

runAsLaunchChild()

func `==`(a, b: Launched): bool =
  a.kind == b.kind and (case a.kind
                        of lkNotStarted: a.code == b.code
                        of lkEnded: a.raw == b.raw)

proc ownThreadHandle(): ThreadHandle =
  let me = getCurrentProcess()
  doAssert duplicateHandle(me, getCurrentThread(), me, addr result, 0, 0,
                           DUPLICATE_SAME_ACCESS) != 0

proc ranFull(m: LaunchMode; code: uint32; tail = "if=a of=b"; stopFirst = false
            ): Result[Relaunched, WinddError] =
  ## One relaunch, as the CLI makes it: the interrupt state is fresh, the stop is
  ## yielded, the capture carries the stop event's value. `stopFirst` presses
  ## Ctrl+C after the yield (a waiter's press returns at once, true).
  initInterrupt(ownThreadHandle())
  var yr = yieldStop()
  doAssert yr.isOk
  if stopFirst: doAssert handleCtrl(CTRL_C_EVENT)
  launchMode = m
  launchCode = code
  let c = capture(newAmbient("", "windd", some(250'u32)), sessionDrives(),
                  stopSignal().waitable)
  if c.isErr: return err(c.error)
  relaunch(c.get, tail, scriptedLauncher, move(yr.get))

proc ran(m: LaunchMode; code: uint32; tail = "if=a of=b"): Result[Launched, WinddError] =
  let r = ranFull(m, code, tail)
  if r.isErr: return err(r.error)
  ok(r.get.launched)


proc endedWith(code: uint32): Launched =
  let r = ran(lmExit, code)
  doAssert r.isOk, "relaunch failed"
  r.get

suite "relaunch waits for the child and reports its raw exit code":
  setup:
    launchCalls = 0

  test "an exit code 0 to 4 is lkEnded with that code, mirrored by parentEnd":
    for code in 0'u32 .. 4'u32:
      let l = endedWith(code)
      check l == Launched(kind: lkEnded, raw: code)
      let e = parentEnd(l, stopped = false)
      check e.kind == peMirror
      check uint32(exitCode(e.class)) == code
    check launchCalls == 5

  test "an attach-range code ends as could-not-attach, with the step and the error in the words":
    let code = attachExit(AttachFailure(step: asOpenParent, err: 5))
    let l = endedWith(code)
    check l == Launched(kind: lkEnded, raw: code)
    check parentEnd(l, false) == ParentEnd(kind: peFailed,
      words: "the elevated run could not attach (open-parent, error 5)")

  test "a crash status ends without a result, in hex":
    let l = endedWith(0xC0000005'u32)
    check l == Launched(kind: lkEnded, raw: 0xC0000005'u32)
    check parentEnd(l, false) == ParentEnd(kind: peFailed,
      words: "the elevated run ended without a result (code 0xC0000005)")

  test "a code outside the table is without a result, in decimal":
    let l = endedWith(5)
    check parentEnd(l, false) == ParentEnd(kind: peFailed,
      words: "the elevated run ended without a result (code 5)")

suite "a launch that starts nothing":
  setup:
    launchCalls = 0

  test "the launcher's code is lkNotStarted, and parentEnd hands it to the launch error":
    for code in [1223'u32, 1260'u32]:
      let r = ran(lmFail, code)
      check r.isOk
      check r.get == Launched(kind: lkNotStarted, code: code)
      check parentEnd(r.get, false) == ParentEnd(kind: peNotStarted, code: code)
      check parentEnd(r.get, true) == ParentEnd(kind: peStopped)
    check launchCalls == 2

  test "success with no process handle is a setup failure (exit 2), never a result":
    let r = ran(lmNullHandle, 0)
    check r.isErr
    check r.error.op in setupOps
    check "no process to wait for" in r.error.cause.text

  test "launchFailureWords names the policy blocks":
    check "software restriction or AppLocker" in launchFailureWords(1260)
    check "antivirus" in launchFailureWords(225)
    check "windd.exe is unsigned" in launchFailureWords(8235)
    check "declined" in launchFailureWords(1223)

suite "what the launcher is given":
  test "the child's line round-trips through entry and carries this process":
    discard ran(lmFail, 1223, "if=a of=\"b c\"")
    check launchExe().len > 0
    check launchExe() == getAppFilename()
    let args = argsFromLine("\"" & launchExe() & "\" " & launchParams())
    check args.isOk
    let e = entry(args.get)
    check e.isOk
    check e.get.kind == enElevated
    let r = e.get.relaunch
    check r.parent.pid == uint32(getCurrentProcessId())
    check r.parent.created != 0
    check r.stop == sdParentOf(cast[uint](pointer(stopSignal().waitable)))
    check r.parentSid.isSome and isSidString(r.parentSid.get)
    check r.parentSid == ownUserSid()
    check r.progressInterval == some(250'u32)
    check e.get.userArgs == @["if=a", "of=b c"]
    check header(r) & " if=a of=\"b c\"" == launchParams()

  test "the cwd on the wire is the process's cwd":
    discard ran(lmFail, 1223)
    let args = argsFromLine("\"" & launchExe() & "\" " & launchParams())
    check entry(args.get).get.relaunch.cwd == getCurrentDir()

proc gate() =
  ## The blocking launcher's two events, fresh.
  launchEntered = createEventW(nil, 1, 0, nil)
  launchGate = createEventW(nil, 1, 0, nil)

proc pressed() = doAssert handleCtrl(CTRL_C_EVENT)

var pressDelayMs: int

proc pressAfterDelay() {.thread.} =
  sleep(pressDelayMs)
  discard handleCtrl(CTRL_C_EVENT)

proc ranPressedAfter(delayMs: int; m: LaunchMode; code: uint32
                    ): Result[Relaunched, WinddError] =
  ## One relaunch whose stop is pressed `delayMs` after the wait begins, on a
  ## thread of its own as the system runs the handler.
  initInterrupt(ownThreadHandle())
  var yr = yieldStop()
  doAssert yr.isOk
  launchMode = m
  launchCode = code
  let c = capture(newAmbient("", "windd", none(uint32)), sessionDrives(),
                  stopSignal().waitable)
  if c.isErr: return err(c.error)
  pressDelayMs = delayMs
  var presser: Thread[void]
  createThread(presser, pressAfterDelay)
  result = relaunch(c.get, "if=a of=b", scriptedLauncher, move(yr.get))
  joinThread(presser)

suite "the stop reaches the parent's wait (RFC-0009 s4a)":
  setup:
    launchCalls = 0
    launchSleepMs = 0

  test "ceKilled with the stop set is the parent's own end, without it a failure":
    let k = ParentEnd(kind: peKilled, status: killedStatus)
    check parentEnd(Launched(kind: lkEnded, raw: 0xC000013A'u32), true) == k
    check parentEnd(Launched(kind: lkEnded, raw: 0xC000013A'u32), false) ==
      ParentEnd(kind: peFailed,
        words: "the elevated run ended without a result (code 0xC000013A)")

  test "a stop beats a decline and a failed launch, through the real wait":
    for code in [1223'u32, 1260'u32]:
      let r = ranFull(lmFail, code, stopFirst = true)
      check r.isOk
      check r.get.stopped
      check parentEnd(r.get.launched, r.get.stopped) == ParentEnd(kind: peStopped)
    let n = ranFull(lmFail, 1223)
    check n.isOk
    check not n.get.stopped
    check parentEnd(n.get.launched, n.get.stopped) == ParentEnd(kind: peNotStarted, code: 1223)

  test "a stop while the launcher blocks ends the wait at once and does not join it":
    gate()
    initInterrupt(ownThreadHandle())
    var yr = yieldStop()
    check yr.isOk
    launchMode = lmBlock
    launchCode = 1223
    let c = capture(newAmbient("", "windd", none(uint32)), sessionDrives(),
                    stopSignal().waitable)
    check c.isOk
    var presser: Thread[void]
    proc pressWhenEntered() {.thread.} =
      discard waitForSingleObject(Waitable(launchEntered), 5000)
      discard handleCtrl(CTRL_C_EVENT)
    createThread(presser, pressWhenEntered)
    let t0 = getMonoTime()
    let r = relaunch(c.get, "if=a of=b", scriptedLauncher, move(yr.get))
    let ms = (getMonoTime() - t0).inMilliseconds
    check r.isOk
    check r.get.stopped
    check parentEnd(r.get.launched, r.get.stopped) == ParentEnd(kind: peStopped)
    check ms < 3000          # the launcher blocks for up to 10 s
    discard setEvent(launchGate)
    joinThread(presser)

  test "a stop while the child runs: the parent waits for the child, then the stop decides":
    launchSleepMs = 1200
    let t0 = getMonoTime()
    let r = ranPressedAfter(250, lmExit, 0xC000013A'u32)
    check (getMonoTime() - t0).inMilliseconds >= 1000    # the child's life
    check r.isOk
    check r.get.stopped
    check r.get.launched == Launched(kind: lkEnded, raw: 0xC000013A'u32)
    check parentEnd(r.get.launched, r.get.stopped) ==
      ParentEnd(kind: peKilled, status: killedStatus)

  test "a child's 0xC000013A with no stop is without a result":
    let r = ranFull(lmExit, 0xC000013A'u32)
    check r.isOk
    check not r.get.stopped
    check parentEnd(r.get.launched, r.get.stopped).kind == peFailed

  test "a stop with a child that then exits normally mirrors the child":
    launchSleepMs = 1200
    let r = ranPressedAfter(250, lmExit, 3)
    check r.isOk
    check r.get.stopped
    check parentEnd(r.get.launched, r.get.stopped).kind == peMirror

  test "yieldStop after a latched press is an err, and nothing launches":
    initInterrupt(ownThreadHandle())
    discard yieldStop()        # waiter mode: the press below returns at once
    pressed()
    let again = yieldStop()
    check again.isErr
    check launchCalls == 0
