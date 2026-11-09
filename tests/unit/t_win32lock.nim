## RFC-0002 s7b gate: the volume lock adapter. Every mapping is driven through the
## `LockPort` seam with a scripted fake whose handles are real (scratch files), so
## nothing needs a volume; the one real call locks the container's own C: volume,
## which fails for whatever reason the container's file system gives, and the test
## asserts the class and the volume's name, never the cause. The success path is s11's.

import std/[os, sequtils, strutils, tables, unittest]
import vendor/results
import windd/[devquery, errors, inventory, lockplan, setback, stop, trace, wide, win32, win32error,
              win32lock, win32own, wincodes]
import ../support/[scratch, teststop]

{.push raises: [].}  # the fakes only; the suites below may raise

const
  volA = "\\\\?\\Volume{aaaa}\\"
  volB = "\\\\?\\Volume{bbbb}\\"
  devA = "\\\\?\\Volume{aaaa}"
  devB = "\\\\?\\Volume{bbbb}"

var
  log: seq[string]                       # every call, in order
  openCodes: Table[string, seq[uint32]]  # per device: the code of each open (0 ok)
  lockCodes: Table[string, seq[uint32]]  # per device: the code of each lock attempt
  dismountCodes: Table[string, uint32]
  unlockCodes: Table[string, uint32]
  owner: Table[pointer, string]          # handle to its device
  scratchFile: string
  stopOnWait: TestStop                   # triggered by the first wait
  stopOnOpen: TestStop                   # triggered by an open that fails (the cancel's 995)
  stopOnControl: string                  # "lock:<dev>" or "dismount:<dev>": stop answer
  nextIn: Table[string, int]

proc nextCode(t: var Table[string, seq[uint32]]; key: string): uint32 =
  let k = key
  let i = nextIn.getOrDefault(k, 0)
  nextIn[k] = i + 1
  let codes = t.getOrDefault(key)
  if codes.len == 0: return 0
  codes[min(i, codes.len - 1)]

proc codeResult(code: uint32): Called[void] =
  if code == 0: ok(Result[void, Cause].ok())
  else: ok(Result[void, Cause].err(systemCause(Win32Code(code))))

proc fakeOpen(device: string; stop: StopSignal): Result[Owned[WinFileHandle], Cause] =
  log.add "open " & device
  let code = nextCode(openCodes, "open:" & device)
  if code != 0:
    if stopOnOpen != nil: trigger(stopOnOpen)
    return Result[Owned[WinFileHandle], Cause].err(systemCause(Win32Code(code)))
  let w = toWide(scratchFile)
  var made = adopt(createFile(unsafeAddr w[0], GENERIC_READ, FILE_SHARE_READ or FILE_SHARE_WRITE,
                              OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL))
  doAssert made.isOk
  owner[pointer(borrow(made.get))] = device
  result = move(made)

proc fakeControl(h: WinFileHandle; code: VolumeControl; stop: StopSignal): Called[void] =
  let dev = owner.getOrDefault(pointer(h), "?")
  if uint32(code) == uint32(ctlLock):
    log.add "lock " & dev
    if stopOnControl == "lock:" & dev: return err(Stopped())
    return codeResult(nextCode(lockCodes, "lock:" & dev))
  if uint32(code) == uint32(ctlDismount):
    log.add "dismount " & dev
    if stopOnControl == "dismount:" & dev: return err(Stopped())
    return codeResult(dismountCodes.getOrDefault(dev, 0))
  log.add "unlock " & dev
  codeResult(unlockCodes.getOrDefault(dev, 0))

proc fakeWait(ms: int; stop: StopSignal): bool =
  log.add "wait " & $ms
  if stopOnWait != nil:
    trigger(stopOnWait)
  stop.stopped

const fakePort = LockPort(open: fakeOpen, control: fakeControl, wait: fakeWait)

proc clearAll() =
  log = @[]
  openCodes.clear(); lockCodes.clear(); dismountCodes.clear(); unlockCodes.clear()
  owner.clear(); nextIn.clear()
  stopOnWait = nil
  stopOnOpen = nil
  stopOnControl = ""

proc setOf(guids: varargs[string]): VolumeSet =
  result = VolumeSet(disk: 3)
  for g in guids: result.members.add VolumeMember(guidPath: g, device: "\\Device\\x")

proc lines(evs: seq[TraceEvent]): seq[string] =
  for e in evs: result.add render(e)

proc failureOf(r: LockRun): WinddError =
  doAssert r.held.isErr and r.held.error.kind == sbFailed
  r.held.error.err

const
  denied = 5'u32
  sharing = 32'u32
  other = 87'u32

{.pop.}

suite "win32lock through the port":
  setup:
    clearAll()
    scratchFile = scratchDir("windd-s7b", "f") / "f.bin"
    writeFile(scratchFile, "x")

  test "a held set: locks in order, then dismounts, events in order, device names without the slash":
    var run = lockSet(setOf(volA, volB), noStop(), fakePort)
    check run.held.isOk
    check log == @["open " & devA, "lock " & devA, "open " & devB, "lock " & devB,
                   "dismount " & devA, "dismount " & devB]
    check lines(run.events) == @[
      "lock vol=" & volA & " disk=3 attempt=1", "lock vol=" & volB & " disk=3 attempt=1",
      "dismount vol=" & volA, "dismount vol=" & volB]
    var h = move(run.held.get)
    let released = release(h)
    check lines(released) == @["unlock vol=" & volA, "unlock vol=" & volB]
    check log[^2 ..^ 1] == @["unlock " & devA, "unlock " & devB]

  test "release is idempotent":
    var run = lockSet(setOf(volA), noStop(), fakePort)
    var h = move(run.held.get)
    check release(h).len == 1
    let before = log.len
    check release(h).len == 0
    check log.len == before

  test "a failed unlock is swallowed and still closes":
    unlockCodes[devA] = 1117'u32
    var run = lockSet(setOf(volA), noStop(), fakePort)
    var h = move(run.held.get)
    check lines(release(h)) == @["unlock vol=" & volA]
    check release(h).len == 0

  test "a busy lock is retried after the schedule's wait, then held":
    lockCodes["lock:" & devA] = @[denied, sharing, 0'u32]
    let run = lockSet(setOf(volA), noStop(), fakePort)
    check run.held.isOk
    check log == @["open " & devA, "lock " & devA, "wait 100", "open " & devA, "lock " & devA,
                   "wait 200", "open " & devA, "lock " & devA, "dismount " & devA]
    check lines(run.events)[0 .. 2] == @[
      "lock vol=" & volA & " disk=3 attempt=1", "lock vol=" & volA & " disk=3 attempt=2",
      "lock vol=" & volA & " disk=3 attempt=3"]

  test "an open refused as access denied is busy too":
    openCodes["open:" & devA] = @[denied, 0'u32]
    let run = lockSet(setOf(volA), noStop(), fakePort)
    check run.held.isOk
    check "wait 100" in log

  test "busy through the whole schedule is exit 2, opLock, the last cause, the volume named":
    lockCodes["lock:" & devA] = @[denied]
    let run = lockSet(setOf(volA), noStop(), fakePort)
    check run.held.isErr
    let e = failureOf(run)
    check e.op == opLock
    check isWin32(e.cause, errAccessDenied)
    check failureClass(e) == ecOpen
    check exitCode(failureClass(e)) == 2
    check volA in $e
    check log.count("lock " & devA) == maxAttempts
    check log.count("wait 2000") == 6

  test "busy exhaustion reports the last attempt's cause":
    var codes: seq[uint32]
    for i in 0 ..< maxAttempts - 1: codes.add denied
    codes.add sharing
    lockCodes["lock:" & devA] = codes
    let e = failureOf(lockSet(setOf(volA), noStop(), fakePort))
    check isWin32(e.cause, errSharingViolation)

  test "another lock failure is exit 2 at once, with no wait, and names the volume":
    lockCodes["lock:" & devB] = @[other]
    let run = lockSet(setOf(volA, volB), noStop(), fakePort)
    let e = failureOf(run)
    check e.op == opLock
    check isWin32(e.cause, Win32Code(other))
    check volB in $e
    check volA notin $e
    check "wait 100" notin log
    check "dismount " & devA notin log
    # the volume already locked is unlocked again, and said so
    check lines(run.events)[^1] == "unlock vol=" & volA
    check log[^1] == "unlock " & devA

  test "a dismount failure is exit 2, opDismount, names the volume, and unlocks every held volume":
    dismountCodes[devB] = other
    let run = lockSet(setOf(volA, volB), noStop(), fakePort)
    let e = failureOf(run)
    check e.op == opDismount
    check exitCode(failureClass(e)) == 2
    check volB in $e
    check lines(run.events)[^2 ..^ 1] == @["unlock vol=" & volA, "unlock vol=" & volB]

  test "a stop during the wait is exit 4 and unlocks what it held":
    lockCodes["lock:" & devB] = @[denied]
    stopOnWait = newTestStop()
    let run = lockSet(setOf(volA, volB), stopOnWait.sig, fakePort)
    check run.held.isErr
    check run.held.error.kind == sbStopped
    check classOf(run.held.error) == ecStopped
    check exitCode(classOf(run.held.error)) == 4
    check log.count("wait 100") == 1
    check lines(run.events)[^1] == "unlock vol=" & volA

  test "an open that fails 995 under the stop is exit 4 and unlocks what it held":
    openCodes["open:" & devB] = @[995'u32]
    stopOnOpen = newTestStop()
    let run = lockSet(setOf(volA, volB), stopOnOpen.sig, fakePort)
    check run.held.isErr
    check run.held.error.kind == sbStopped
    check classOf(run.held.error) == ecStopped
    check log == @["open " & devA, "lock " & devA, "open " & devB, "unlock " & devA]
    check lines(run.events)[^1] == "unlock vol=" & volA

  test "the same 995 with no stop is still a lock failure, exit 2":
    openCodes["open:" & devB] = @[995'u32]
    let run = lockSet(setOf(volA, volB), noStop(), fakePort)
    let e = failureOf(run)
    check e.op == opLock
    check exitCode(failureClass(e)) == 2
    check lines(run.events)[^1] == "unlock vol=" & volA

  test "a stop answered by the lock call is exit 4, with no more calls":
    stopOnControl = "lock:" & devA
    let run = lockSet(setOf(volA, volB), noStop(), fakePort)
    check run.held.error.kind == sbStopped
    check log == @["open " & devA, "lock " & devA]

  test "a stop answered by the dismount is exit 4 and unlocks the locked volumes":
    stopOnControl = "dismount:" & devA
    let run = lockSet(setOf(volA, volB), noStop(), fakePort)
    check run.held.error.kind == sbStopped
    check lines(run.events)[^2 ..^ 1] == @["unlock vol=" & volA, "unlock vol=" & volB]

  test "an empty set is held with no call":
    let run = lockSet(setOf(), noStop(), fakePort)
    check run.held.isOk
    check log.len == 0

suite "Held":
  test "cannot be copied":
    # Named hook call: a bare `var b = a` is judged after `compiles` has answered.
    var a = Held()
    var b = Held()
    check not compiles(`=copy`(b, a))

suite "win32lock against the container's own volume":
  test "locking C: fails as an exit-2 setup failure that names the volume":
    let root = toWide("C:\\")
    var buf = newSeq[uint16](260)
    check getVolumeNameForVolumeMountPointW(unsafeAddr root[0], addr buf[0], DWORD(buf.len)) != 0
    var n = 0
    while n < buf.len and buf[n] != 0: inc n
    let guid = fromWide(buf.toOpenArray(0, n - 1))
    check guid.startsWith("\\\\?\\Volume{")
    var run = lockSet(setOf(guid), noStop())
    if run.held.isOk:
      var h = move(run.held.get)
      discard release(h)
      checkpoint("the container's C: volume was locked")
      fail()
    else:
      let e = failureOf(run)
      check e.op == opLock
      check exitCode(failureClass(e)) == 2
      check guid in $e
