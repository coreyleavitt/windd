## R2b (F52): the overlapped wait behind devquery.ioctl is stop-aware.
## `awaitOverlapped` is the wait itself, with the wait's answer read back into
## its three outcomes, extracted so it can be driven with an
## operation the test controls: a read on an overlapped named pipe stays
## pending until the client writes. The wait is the same code for any
## overlapped operation; a real pending DeviceIoControl (an oplock request, via
## `devquery.ioctl`) is driven in t_stop_device. Everything is signalled before
## the wait but the flag-only case, which completes its operation from a thread.
##
## RFC-0007 s29a: stopwait's four guarantees, each driven through `awaitOrStop`
## and `settling`, with an operation the test scripts and against the same pipe.

import std/[atomics, os, unittest]
import vendor/results
import windd/[devquery, endpoint, errors, stop, stopwait, wide, win32, win32error, win32handle, win32io, wincodes]
import ../support/[manualendpoint, rawoff, teststop]

const
  cancelled = errOperationAborted
  livenessBoundMs = 5000'u64
    ## The longest a thread here waits for a state another thread must reach. A
    ## liveness bound only: a state that arrives does so at once, and one that
    ## does not fails the test red instead of hanging it.

proc reached(c: ptr Atomic[int]; atLeast: int): bool =
  ## Poll `c` until it holds `atLeast` or the liveness bound passes.
  let t0 = getTickCount64()
  while c[].load() < atLeast:
    if getTickCount64() - t0 >= livenessBoundMs: return false
    sleep(1)
  true

type Pending = object
  server, client: WinFileHandle
  ev: EventHandle
  ov: Overlapped
  buf: array[16, byte]
  got: DWORD

proc open(p: var Pending; name: string): bool =
  let wname = toWide(name)
  p.server = createNamedPipeW(unsafeAddr wname[0], PIPE_ACCESS_INBOUND or DWORD(FILE_FLAG_OVERLAPPED),
                              PIPE_TYPE_BYTE or PIPE_WAIT, 1, 512, 512, 0, nil)
  if pointer(p.server) == invalidHandleValue: return false
  p.client = createFile(unsafeAddr wname[0], GENERIC_WRITE, NO_SHARE, OPEN_EXISTING, NO_FLAGS)
  if pointer(p.client) == invalidHandleValue: return false
  p.ev = createEventW(nil, 1, 0, nil)
  p.ov = Overlapped(hEvent: p.ev)
  readFile(p.server, addr p.buf[0], 16, nil, addr p.ov) == 0 and
    lastError() == errIoPending

proc poke(p: Pending) =
  var one = [byte 9]
  var n: DWORD
  discard writeFile(p.client, addr one[0], 1, addr n, nil)

proc close(p: Pending) =
  for h in [p.server, p.client]: discard closeHandle(h)
  discard closeHandle(p.ev)

type Awaited = object
  ## A mark of `awaitOrStop` (stopwait.marks) that a helper thread waits for, from
  ## the count read before the call: the mark rising is the wait having taken
  ## that path, so what the helper does next is ordered after it, not after a
  ## guess. `seen` says whether it rose within the liveness bound.
  at: Mark
  base: int
  seen: Atomic[int]

proc awaiting(m: Mark): Awaited =
  Awaited(at: m, base: marks[m].load())

proc awaitMark(a: ptr Awaited) =
  if reached(addr marks[a.at], a.base + 1): a.seen.store(1)

type Poker = object
  pending: ptr Pending
  waited: Awaited          # the wait has taken the no-wake settle path (mkNoWake: the stop has no wake)

proc pokeAfterEntry(k: ptr Poker) {.thread.} =
  awaitMark(addr k.waited)
  k.pending[].poke()

suite "awaitOverlapped":
  test "a stop cancels the pending operation and reports 995 once it has settled":
    var p: Pending
    check p.open(r"\\.\pipe\windd-r2b-stopwait-1")
    let ts = newTestStop()
    ts.trigger()
    let r = awaitOverlapped(p.server, addr p.ov, ts.sig, addr p.got)
    check r.isErr                            # the stop, from where the wait cancelled it
    discard getOverlappedResult(p.server, addr p.ov, addr p.got, 0)
    check lastError() == cancelled      # settled as aborted, not still pending
    p.close()

  test "a 995 nobody asked for is an ordinary error, not a stop":
    var p: Pending
    check p.open(r"\\.\pipe\windd-r3b-stopwait-5")
    discard cancelIoEx(p.server, addr p.ov)            # cancelled by someone else
    let ts = newTestStop()                             # a stop exists but is not set
    let r = awaitOverlapped(p.server, addr p.ov, ts.sig, addr p.got)
    check r.isOk
    check r.get.isErr
    if r.isOk and r.get.isErr:
      check r.get.error.isWin32(cancelled)
    p.close()

  test "a completion beats a stop that is also signalled":
    var p: Pending
    check p.open(r"\\.\pipe\windd-r2b-stopwait-2")
    p.poke()
    let ts = newTestStop()
    ts.trigger()
    let r = awaitOverlapped(p.server, addr p.ov, ts.sig, addr p.got)
    check r.isOk
    if r.isOk: check r.get.get == 1
    p.close()

  test "without a stop it waits for the operation":
    var p: Pending
    check p.open(r"\\.\pipe\windd-r2b-stopwait-3")
    p.poke()
    let r = awaitOverlapped(p.server, addr p.ov, noStop(), addr p.got)
    check r.isOk
    if r.isOk: check r.get.get == 1
    p.close()

  test "a flag with no wake is not waited on: the pending operation is waited for, not cancelled":
    # The operation is still pending when the wait starts and the flag is
    # already up; it completes later, from another thread. A wait that took
    # the flag for a stop would cancel it and report an error.
    var p: Pending
    check p.open(r"\\.\pipe\windd-r2b-stopwait-4")
    let ts = newTestStop(withWake = false)
    ts.trigger()
    var poker: Thread[ptr Poker]
    var k = Poker(pending: addr p, waited: awaiting(mkNoWake))
    createThread(poker, pokeAfterEntry, addr k)
    let r = awaitOverlapped(p.server, addr p.ov, ts.sig, addr p.got)
    joinThread(poker)
    check k.waited.seen.load() == 1      # the pending operation was settled with no wait taken (the stop has no wake), then completed
    check r.isOk
    if r.isOk: check r.get.get == 1
    p.close()

  test "a flag with no wake still reads a cancelled operation as the stop":
    # Nothing woke the wait, and something cancelled the operation with the flag
    # up: the handler's cancel, as far as anything here can tell.
    var p: Pending
    check p.open(r"\\.\pipe\windd-s29b-stopwait-1")
    discard cancelIoEx(p.server, addr p.ov)
    let ts = newTestStop(withWake = false)
    ts.trigger()
    check awaitOverlapped(p.server, addr p.ov, ts.sig, addr p.got).isErr
    p.close()

# An operation that finishes only after the wait has seen the stop and cancelled
# it, with a cancel that reaches nothing: it completes despite the cancel. A
# hand-held OVERLAPPED and IOSB: the status word is the test's to write.
type LateCompletion = object
  ev: EventHandle
  ov: Overlapped
  iosb: IoStatusBlock
  waited: Awaited          # the wait has taken the stop and asked for the cancel
  thread: Thread[ptr LateCompletion]

proc completeLate(l: ptr LateCompletion) {.thread.} =
  # Completes only once the wait has taken the stop's wake and cancelled (mkCancel).
  awaitMark(addr l.waited)
  l.ov.internal = 0
  l.ov.internalHigh = 1
  l.iosb.status = nil
  discard setEvent(l.ev)

proc startLate(l: var LateCompletion) =
  l.ev = createEventW(nil, 1, 0, nil)
  l.waited = awaiting(mkCancel)
  l.ov = Overlapped(hEvent: l.ev, internal: uint(uint32(STATUS_PENDING)))
  l.iosb = IoStatusBlock(status: cast[pointer](uint(uint32(STATUS_PENDING))))
  createThread(l.thread, completeLate, addr l)

suite "an operation that completes despite the cancel stays a success":
  test "awaitOverlapped":
    var l: LateCompletion
    l.startLate()
    let ts = newTestStop()
    ts.trigger()
    var got: DWORD
    let r = awaitOverlapped(WinFileHandle(l.ev), addr l.ov, ts.sig, addr got)
    joinThread(l.thread)
    check l.waited.seen.load() == 1      # the completion came after the stop's cancel
    discard closeHandle(l.ev)
    check r.isOk
    if r.isOk: check r.get.get == 1

  test "settled":
    var l: LateCompletion
    l.startLate()
    let ts = newTestStop()
    ts.trigger()
    let r = settled(WinFileHandle(l.ev), l.iosb, STATUS_PENDING, ts.sig)
    joinThread(l.thread)
    check l.waited.seen.load() == 1      # the completion came after the stop's cancel
    discard closeHandle(l.ev)
    check r.isOk
    if r.isOk: check r.get == NtStatus(0)

  test "settled answers the stop for a status the stop's cancel left, pending or not":
    var iosb: IoStatusBlock
    let ts = newTestStop()
    check settled(WinFileHandle(nil), iosb, STATUS_CANCELLED, ts.sig).get == STATUS_CANCELLED
    ts.trigger()
    check settled(WinFileHandle(nil), iosb, STATUS_CANCELLED, ts.sig).isErr
    check settled(WinFileHandle(nil), iosb, NtStatus(0), ts.sig).get == NtStatus(0)

# An operation the test scripts: what it answers, and what was asked of it. It
# stays pending until something settles it, unless `pollsLeft` says otherwise.
type Scripted = ref object
  isPending: bool
  pollsLeft: int           # negative: pending until settled; else polls until it completes
  wakeOn: Waitable
  answers: Settled
  log: seq[string]

proc scripted(answers = sdOk; isPending = true; wakeOn = Waitable(nil); pollsLeft = -1): Scripted =
  Scripted(isPending: isPending, wakeOn: wakeOn, answers: answers, pollsLeft: pollsLeft)

proc pending(s: Scripted): bool =
  if s.pollsLeft == 0: s.isPending = false
  if s.pollsLeft > 0: dec s.pollsLeft
  s.isPending

proc wake(s: Scripted): Waitable = s.wakeOn

proc cancel(s: Scripted) = s.log.add "cancel"

proc settle(s: Scripted): Settled =
  s.log.add "settle"
  s.isPending = false
  s.answers

proc unsignalled(): Waitable = waitable(createEventW(nil, 1, 0, nil))

# FSCTL_REQUEST_OPLOCK stays pending until another handle breaks the oplock, so
# it is an ioctl the test can leave in flight (t_stop_device holds why it is not
# a pipe's). A break before the request reaches nothing, so the breaker repeats
# until the answer is in.
const breakRetryMs = 50
  ## The breaker's retry period, a pacing between attempts that each re-check
  ## `answered`: it orders nothing.

type Breaker = object
  path: seq[uint16]
  answered: Atomic[bool]
  thread: Thread[ptr Breaker]

proc breakOplock(b: ptr Breaker) {.thread.} =
  while not b.answered.load():
    let h = createFile(unsafeAddr b.path[0], GENERIC_WRITE,
                       FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE,
                       OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL)
    var one = [byte 9]
    var n: DWORD
    discard writeFile(h, addr one[0], 1, addr n, nil)
    discard closeHandle(h)
    sleep(breakRetryMs)

suite "a shielded step issues its ioctls after the stop":
  ## The cleanup a stop leaves to run (flush, IOCTL_DISK_UPDATE_PROPERTIES,
  ## unlock) is ioctls. Both halves of the shield are in play: the call is not
  ## refused, and its wait does not end on the stop's wake, already signalled.
  test "an ioctl issued on `quiet` with the stop up completes":
    const oplockInput = [byte 1, 0, 12, 0, 1, 0, 0, 0, 1, 0, 0, 0]
      # version 1, length 12, level read, REQUEST_OPLOCK_INPUT_FLAG_REQUEST
    let path = getTempDir() / ("windd-s30a-" & $getCurrentProcessId() & ".bin")
    writeFile(path, newString(4096))
    defer: removeFile(path)
    var b: Breaker
    b.path = toWide(path)
    let h = createFile(unsafeAddr b.path[0], GENERIC_READ,
                       FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE,
                       OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL or FILE_FLAG_OVERLAPPED)
    doAssert pointer(h) != invalidHandleValue
    var input = oplockInput
    var output: array[24, byte]
    let ts = newTestStop()
    ts.trigger()
    check callBytes(h, fsctlRequestOplock, input, output, ts.sig).isErr
      # the stop refuses it
    var answer: Called[int]
    ts.sig.shielded(quiet):
      check ts.sig.isShielded
      createThread(b.thread, breakOplock, addr b)
      answer = callBytes(h, fsctlRequestOplock, input, output, quiet)
    b.answered.store(true)
    joinThread(b.thread)
    discard closeHandle(h)
    check not ts.sig.isShielded
    check answer.isOk      # not the stop
    if answer.isOk: check answer.get.isOk

suite "awaitOrStop guarantee 1: never a wait on what already polls complete":
  test "a stop up does not outrank an operation that has finished":
    # Its wake never signals: a wait on it could only end on the stop.
    let s = scripted(isPending = false, wakeOn = unsignalled())
    let ts = newTestStop()
    ts.trigger()
    check awaitOrStop(s, ts.sig).isOk
    check s.log == @["settle"]

type Presser = object
  stop: ptr TestStop
  looked: Awaited          # the wait has looked at the stop and found it down

proc pressInRefusedWait(pr: ptr Presser) {.thread.} =
  ## Sets the stop once the refused wait has looked at it and found it down
  ## (mkLook): the wait is in its loop and polling, whatever the cadence.
  awaitMark(addr pr.looked)
  pr.stop[].trigger()

suite "awaitOrStop guarantee 2: nothing left pending, and a refused wait stays stop-aware":
  test "a refused wait, then the transfer completes: settled uncancelled, no stop (F88)":
    let s = scripted(pollsLeft = 3)                # a nil wake: the OS refuses the wait
    let ts = newTestStop()
    check awaitOrStop(s, ts.sig).isOk
    check s.log == @["settle"]
    check not s.isPending

  test "a refused wait and a stop set from a thread: cancelled, settled, err(Stopped)":
    let s = scripted(sdCancelled)
    var ts = newTestStop()
    var presser: Thread[ptr Presser]
    var pr = Presser(stop: addr ts, looked: awaiting(mkLook))
    createThread(presser, pressInRefusedWait, addr pr)
    let r = awaitOrStop(s, ts.sig)
    joinThread(presser)
    check pr.looked.seen.load() == 1
    check r.isErr
    check s.log == @["cancel", "settle"]
    check not s.isPending

  test "the same through an endpoint's record, whose wake the OS refuses":
    let e = newManualEndpoint()
    let io = e.newIo().get
    discard e.rawStart(io, ioRead, 0, 512, nil)
    io.setWake(Waitable(nil))
    var ts = newTestStop()
    var presser: Thread[ptr Presser]
    var pr = Presser(stop: addr ts, looked: awaiting(mkLook))
    createThread(presser, pressInRefusedWait, addr pr)
    let r = awaitOrStop((Endpoint(e), io), ts.sig)
    joinThread(presser)
    check pr.looked.seen.load() == 1
    check r.isErr
    check e.log[^2 .. ^1] == @["cancel", "finish"]
    check io.state == ioSettled

  test "a signal with no wake settles plainly, even with its flag up":
    for ts in [newTestStop(withWake = false), nil]:
      let s = scripted()
      if ts != nil: ts.trigger()
      check awaitOrStop(s, if ts != nil: ts.sig else: noStop()).isOk
      check s.log == @["settle"]
      check not s.isPending

  test "a refused wait with a stop whose own wake is refused settles plainly":
    var flag: Atomic[bool]
    let closed = createEventW(nil, 1, 0, nil)
    discard closeHandle(closed)
    let s = scripted()
    check awaitOrStop(s, initStop(addr flag, waitable(closed))).isOk
    check s.log == @["settle"]

suite "awaitOrStop guarantee 3: err(Stopped) is a stop that won over a settled operation":
  test "what the stop's cancel settled as decides the answer":
    for (settled, stopped) in [(sdOk, true), (sdCancelled, true), (sdFailed, false)]:
      let s = scripted(settled, wakeOn = unsignalled())
      let ts = newTestStop()
      ts.trigger()
      check awaitOrStop(s, ts.sig).isErr == stopped
      check s.log == @["cancel", "settle"]

  test "with no stop every settled answer is ok, for the caller's finish to read":
    for settled in Settled:
      let s = scripted(settled, wakeOn = waitable(createEventW(nil, 1, 1, nil)))
      let ts = newTestStop()
      check awaitOrStop(s, ts.sig).isOk
      check s.log == @["settle"]

  test "a real read cancelled by the stop is err(Stopped), and settled":
    var p: Pending
    check p.open(r"\\.\pipe\windd-s29a-stopwait-1")
    let ts = newTestStop()
    ts.trigger()
    check pending((p.server, addr p.ov))
    check awaitOrStop((p.server, addr p.ov), ts.sig).isErr
    check not pending((p.server, addr p.ov))
    p.close()

  test "a real 995 nobody asked for is ok: it is no stop":
    var p: Pending
    check p.open(r"\\.\pipe\windd-s29a-stopwait-2")
    discard cancelIoEx(p.server, addr p.ov)
    let ts = newTestStop()
    check awaitOrStop((p.server, addr p.ov), ts.sig).isOk
    check settle((p.server, addr p.ov)) == sdCancelled
    p.close()

suite "settling guarantee 4: the kernel never writes to memory a Defect has unwound":
  proc raisedThrough(s: Scripted; cancels: bool): bool =
    try:
      settling(s, cancels, true):
        raise newException(AssertionDefect, "test defect")
    except AssertionDefect:
      result = true

  test "a Defect between the issue and the settle still settles":
    let s = scripted()
    check s.raisedThrough(true)
    check s.log == @["cancel", "settle"]
    check not s.isPending

  test "what is never cancelled is settled uncancelled":
    let s = scripted()
    check s.raisedThrough(false)
    check s.log == @["settle"]

  test "an operation the OS never held is not asked anything":
    # A call refused before the kernel took it can leave its status word saying
    # pending; a settle would then wait for ever.
    let s = scripted()
    var ran = false
    settling(s, true, false):
      ran = true
    check not ran
    check s.log.len == 0

  test "an operation that settled normally is not settled twice":
    let s = scripted()
    settling(s, true, true):
      discard settle(s)
    check s.log == @["settle"]

  test "a Defect over a real pending read leaves it settled, aborted":
    var p: Pending
    check p.open(r"\\.\pipe\windd-s29a-stopwait-3")
    let op = (p.server, addr p.ov)
    var raised = false
    try:
      settling(op, true, true):
        raise newException(AssertionDefect, "test defect")
    except AssertionDefect:
      raised = true
    check raised
    check not pending(op)
    check settle(op) == sdCancelled
    p.close()
