## RFC-0003 s3: the completion port's kernel behavior, driven through win32port
## on overlapped files and named pipes in the container. The cases RFC-0003's
## D-port-lifetime and D-inline-status rest on: which calls post a packet in each
## completion mode, and what an inline error or warning does.

import std/[os, strutils, unittest]
import vendor/results
import windd/[errors, wide, win32, win32error, win32own, win32port, wincodes]

const deleteOnClose = OpenFlags(0x04000000'u32)   # FILE_FLAG_DELETE_ON_CLOSE

var serial = 0

type
  Rig = object
    port: Owned[PortHandle]
    h: Owned[WinFileHandle]       # the associated handle: file, or a pipe's server end
    peer: Owned[WinFileHandle]    # a pipe's client end
    path: string
    mode: CompletionMode

proc packets(r: Rig; ms: DWORD = 0): int =
  ## Packets dequeued in one batch within `ms`.
  var es: array[8, OverlappedEntry]
  let n = reap(borrow(r.port), es, ms)
  check n.isOk
  if n.isOk: n.get else: -1

proc fileRig(want: ModeRequest): Rig =
  ## A buffered overlapped file holding 4096 bytes, associated after the data is
  ## written, so the write posts nothing.
  inc serial
  result.path = getTempDir() / ("windd-s3-file-" & $serial & ".bin")
  let w = toWide(result.path)
  var h = adopt(createFile(unsafeAddr w[0], GENERIC_READ or GENERIC_WRITE, NO_SHARE,
                           CREATE_NEW, FILE_ATTRIBUTE_NORMAL or FILE_FLAG_OVERLAPPED or deleteOnClose))
  require h.isOk
  result.h = move(h.get)
  var data: array[4096, byte]
  var ov = Overlapped(hEvent: createEventW(nil, 1, 0, nil))
  var n: DWORD
  if writeFile(borrow(result.h), addr data[0], 4096, nil, addr ov) == 0:
    check lastError() == errIoPending
  check getOverlappedResult(borrow(result.h), addr ov, addr n, 1) != 0
  discard closeHandle(ov.hEvent)
  var p = newPort()
  require p.isOk
  result.port = move(p.get)
  let m = associate(borrow(result.port), borrow(result.h), 7, want)
  require m.isOk
  result.mode = m.get

proc pipeRig(want: ModeRequest; message = false): Rig =
  inc serial
  result.path = r"\\.\pipe\windd-s3-" & $serial
  let w = toWide(result.path)
  let kind = if message: PIPE_TYPE_MESSAGE or PIPE_READMODE_MESSAGE else: PIPE_TYPE_BYTE
  var s = adopt(createNamedPipeW(unsafeAddr w[0], PIPE_ACCESS_INBOUND or DWORD(FILE_FLAG_OVERLAPPED),
                                 kind or PIPE_WAIT, 1, 512, 512, 0, nil))
  require s.isOk
  result.h = move(s.get)
  var c = adopt(createFile(unsafeAddr w[0], GENERIC_WRITE, NO_SHARE, OPEN_EXISTING, NO_FLAGS))
  require c.isOk
  result.peer = move(c.get)
  var p = newPort()
  require p.isOk
  result.port = move(p.get)
  let m = associate(borrow(result.port), borrow(result.h), 7, want)
  require m.isOk
  result.mode = m.get

proc send(r: Rig; n: int) =
  var buf: array[512, byte]
  var wrote: DWORD
  check writeFile(borrow(r.peer), addr buf[0], DWORD(n), addr wrote, nil) != 0

type Outcome = object
  ret: int32
  code: Win32Code
  internal: uint
  packets: int
  timedOut: bool        # a pended read whose packet did not arrive within the bound

const settleMs = 10_000'u32

proc issue(r: Rig; off: int64; len: int; row: string; feed = 0; waitMs = settleMs): Outcome =
  ## One overlapped read, and the packets it left. Whether the call completes at
  ## issue is the kernel's choice and no contract of ReadFile (cached data may
  ## still pend: a filter driver, a container's storage layer). A read that
  ## pended posts exactly one packet, in either mode, and that packet is the only
  ## signal: the handle is on the port and the OVERLAPPED has no event, so
  ## waiting on the handle or with GetOverlappedResult(bWait) is not a wait for
  ## this I/O. It is dequeued here once, within `waitMs`, while its buffer and
  ## OVERLAPPED are alive; `feed` bytes are written to a pipe's peer after the
  ## issue to let a forced-pending pipe read complete. On a timeout the I/O is
  ## cancelled; the buffer and OVERLAPPED are freed only once a packet is seen,
  ## otherwise they are leaked rather than left for the kernel to write.
  let buf = alloc0(512)
  let ov = cast[ptr Overlapped](alloc0(sizeof(Overlapped)))
  ov.offset = uint32(off and 0xFFFFFFFF'i64)
  ov.offsetHigh = uint32(off shr 32)
  checkpoint(row)
  stderr.writeLine "  issue: " & row
  result.ret = readFile(borrow(r.h), buf, DWORD(len), nil, ov)
  result.code = if result.ret == 0: lastError() else: errSuccess
  result.internal = ov.internal
  var es: array[8, OverlappedEntry]
  if result.ret == 0 and result.code == errIoPending:
    if feed > 0: r.send(feed)
    let n = reap(borrow(r.port), es, waitMs)
    check n.isOk
    var got = if n.isOk: n.get else: -1
    if got == 0:
      result.timedOut = true
      stderr.writeLine "  TIMEOUT: no packet for the pended read in row: " & row
      discard cancelIoEx(borrow(r.h), ov)
      let c = reap(borrow(r.port), es, 2000)
      if c.isOk and c.get >= 1: got = c.get
    if got >= 1:
      dealloc(buf)
      dealloc(ov)
    result.packets = max(got, 0) + r.packets(50)
  else:
    result.packets = r.packets(50)
    dealloc(buf)
    dealloc(ov)

proc readOnFile(r: Rig; off: int64; len: int; row: string): Outcome = r.issue(off, len, row)

proc readOnPipe(r: Rig; len: int; row: string): Outcome = r.issue(0, len, row)

func inline(o: Outcome): bool =
  ## The call returned with the transfer already complete: TRUE, or a refusal
  ## that is not ERROR_IO_PENDING.
  o.ret != 0 or o.code != errIoPending

proc settledPending(o: Outcome) =
  ## A read the kernel chose to pend: a pending transfer posts its packet in
  ## either mode, so the inline-completion property has nothing to say about it.
  check not o.timedOut
  check o.ret == 0 and o.code == errIoPending
  check o.packets == 1

suite "the port bindings":
  test "an OVERLAPPED_ENTRY is the SDK's 32 bytes (asserted at compile time)":
    check sizeof(OverlappedEntry) == 32

  test "a posted packet is reaped under its key, and an empty port times out":
    var np = newPort()
    let rig = Rig(port: move(np.get))
    check rig.packets(0) == 0
    check post(borrow(rig.port), 0xABCD'u, nil).isOk
    var es: array[4, OverlappedEntry]
    check reap(borrow(rig.port), es, 50).get == 1
    check es[0].key == 0xABCD'u
    check es[0].ov == nil
    check reap(borrow(rig.port), es, 50).get == 0

  test "reaping into an empty batch is a no-op, not a call":
    var np = newPort()
    let rig = Rig(port: move(np.get))
    var none: array[0, OverlappedEntry]
    check reap(borrow(rig.port), none, 0).get == 0

suite "inline success and the completion mode":
  # A named pipe whose data is already written completes ReadFile at issue: the
  # pipe filesystem has the bytes and nothing to wait for. That is the source
  # that makes the inline branch certain; the file rows below hold the same
  # property for a file when the kernel chooses inline, and say so when it did
  # not (a buffered file read may pend on any storage stack).
  test "skip mode: an inline read of a pipe with buffered data posts no packet":
    let r = pipeRig(mrAuto)
    check r.mode == cmSkip
    r.send(512)
    let o = r.readOnPipe(512, "pipe inline " & $r.mode)
    check o.ret != 0                  # the precondition: it did complete inline
    check o.packets == 0

  test "always-dequeue mode: the same inline read posts one packet":
    let r = pipeRig(mrAlwaysDequeue)
    check r.mode == cmAlwaysDequeue
    r.send(512)
    let o = r.readOnPipe(512, "pipe inline " & $r.mode)
    check o.ret != 0
    check o.packets == 1

  test "skip mode: a read on a buffered file posts no packet when it completes inline":
    let r = fileRig(mrAuto)
    check r.mode == cmSkip
    let o = r.readOnFile(0, 512, "file read at 0 " & $r.mode)
    if o.inline:
      check o.ret != 0
      check o.packets == 0
    else:
      o.settledPending()
      skip()                          # the inline branch was not taken on this storage stack

  test "always-dequeue mode: a read on a buffered file posts one packet, inline or pending":
    let r = fileRig(mrAlwaysDequeue)
    check r.mode == cmAlwaysDequeue
    let o = r.readOnFile(0, 512, "file read at 0 " & $r.mode)
    check o.ret != 0 or o.code == errIoPending
    check o.packets == 1

suite "pending reads and the foreign-call tag":
  for want in [mrAuto, mrAlwaysDequeue]:
    test "a pipe read forced pending posts one packet (" & $want & ")":
      let r = pipeRig(want)
      var buf: array[512, byte]
      var ov: Overlapped
      check readFile(borrow(r.h), addr buf[0], 512, nil, addr ov) == 0
      check lastError() == errIoPending
      check r.packets() == 0
      r.send(1)
      var es: array[4, OverlappedEntry]
      check reap(borrow(r.port), es, 5000).get == 1
      check es[0].key == 7
      check es[0].ov == addr ov
      check es[0].transferred == 1

  for want in [mrAuto, mrAlwaysDequeue]:
    test "a call whose hEvent carries the low bit posts none (" & $want & ")":
      let r = pipeRig(want)
      let ev = createEventW(nil, 1, 0, nil)
      var buf: array[512, byte]
      var ov = Overlapped(hEvent: EventHandle(cast[pointer](cast[uint](ev) or 1'u)))
      check readFile(borrow(r.h), addr buf[0], 512, nil, addr ov) == 0
      check lastError() == errIoPending
      r.send(1)
      check waitForSingleObject(waitable(ev), 5000) == 0     # the event still signals
      check r.packets(50) == 0
      discard closeHandle(ev)

suite "the pending branch of issue, forced on a pipe (what a runner that pends file reads runs)":
  # A pipe with no data pends the read for certain; feeding it after the issue
  # runs the same settle path the file rows take when the kernel pends them.
  for want in [mrAuto, mrAlwaysDequeue]:
    test "a forced-pending read is settled by exactly one dequeued packet (" & $want & ")":
      let r = pipeRig(want)
      let o = r.issue(0, 512, "forced pending " & $want, feed = 1)
      check not o.inline
      o.settledPending()

    test "a pended read that never completes is bounded, cancelled and reported (" & $want & ")":
      let r = pipeRig(want)
      let o = r.issue(0, 512, "never fed " & $want, waitMs = 200)
      check o.timedOut

# Progress is visible when the runner kills a hung test: stdout is a pipe there,
# so the default console formatter's lines sit in a buffer; stderr is not buffered.
type ProgressFormatter = ref object of OutputFormatter
method testStarted(f: ProgressFormatter; testName: string) =
  stderr.writeLine "[RUN ] " & testName
method testEnded(f: ProgressFormatter; r: TestResult) =
  stderr.writeLine "[" & $r.status & "] " & r.testName
  stdout.flushFile
method failureOccurred(f: ProgressFormatter; checkpoints: seq[string]; stackTrace: string) = discard
method suiteStarted(f: ProgressFormatter; suiteName: string) =
  stderr.writeLine "== " & suiteName
method suiteEnded(f: ProgressFormatter) = discard
addOutputFormatter(ProgressFormatter())

suite "association":
  test "a handle already on one port is refused by another":
    let r = pipeRig(mrAuto)
    var np = newPort()
    let other = move(np.get)
    let again = associate(borrow(other), borrow(r.h), 9)
    check again.isErr
    if again.isErr: check failedCode(again.error) == errInvalidParameter

  test "the same port again is refused too (kernel behavior; attach idempotency is the record table's)":
    let r = pipeRig(mrAuto)
    let again = associate(borrow(r.port), borrow(r.h), 7)
    check again.isErr
    if again.isErr: check failedCode(again.error) == errInvalidParameter

suite "characterization of inline statuses (D-inline-status)":
  # A characterization of kernel behavior on this container image, not a design
  # claim: the values below are what the kernel did when s3 was written, and a
  # change on a newer image is information for D-inline-status, not a bug here.

  test "an inline ERROR_HANDLE_EOF read posts no packet, in either mode":
    for want in [mrAuto, mrAlwaysDequeue]:
      let r = fileRig(want)
      let o = r.readOnFile(8192, 512, "file read at EOF " & $want)
      if o.inline:
        check o.ret == 0
        check o.code == errHandleEof
        check o.internal == uint(uint32(STATUS_PENDING))   # the IOSB was never written
        check o.packets == 0
      else:
        o.settledPending()            # the kernel pended it: a packet, as for any pending read
        skip()                        # the inline branch was not taken on this storage stack

  test "a message-mode pipe read with a short buffer is reported as pending, already completed with STATUS_BUFFER_OVERFLOW, and posts one packet in either mode":
    # Not ERROR_MORE_DATA at issue: the call returns FALSE with ERROR_IO_PENDING,
    # so it is the pend path, and skip-on-success does not apply to a warning.
    for want in [mrAuto, mrAlwaysDequeue]:
      let r = pipeRig(want, message = true)
      r.send(100)
      let o = r.readOnPipe(10, "message pipe short buffer " & $want)
      check o.ret == 0
      check o.code == errIoPending
      check o.internal == uint(uint32(STATUS_BUFFER_OVERFLOW))
      check o.packets == 1

# RFC-0003 s10 (D-waker): the stop wakes a real port's reap, and a wake is never
# mistaken for a stop.

import std/atomics
import windd/[endpoint, seam, stop, win32io]
import ../support/teststop

proc newQueue(ts: TestStop): Win32Completions =
  ## Bound to the test's stop at creation, as the product's is: no arm to forget.
  let q = newWin32Completions(ts.sig)
  require q.isOk
  q.get

type Reaper = object
  q: pointer
  done: EventHandle
  got: Atomic[int]        # the count reap returned, +1; 0 while it blocks
  thread: Thread[ptr Reaper]

proc reaperMain(r: ptr Reaper) {.thread.} =
  let q = cast[Win32Completions](r.q)
  GC_ref(q)               # the scope's release below balances this
  var into: array[4, Io]
  r.got.store(q.reap(into) + 1)
  discard setEvent(r.done)

proc startReaper(q: Win32Completions; r: var Reaper) =
  r.q = cast[pointer](q)
  r.done = createEventW(nil, 1, 0, nil)
  createThread(r.thread, reaperMain, addr r)

proc finish(ts: TestStop; r: var Reaper; ms = 5000'u32): bool =
  ## Whether the reaper came out within `ms`. A stuck one is unblocked by hand so
  ## it can be joined.
  result = waitForSingleObject(waitable(r.done), ms) == WAIT_OBJECT_0
  if not result: ts.staleWake()
  joinThread(r.thread)
  discard closeHandle(r.done)

suite "the stop's waker on a real port (D-waker)":
  test "a thread blocked in reap wakes on TestStop.trigger and reap returns 0":
    let ts = newTestStop()
    let q = newQueue(ts)
    var r: Reaper
    startReaper(q, r)
    sleep(100)
    check r.got.load() == 0                       # blocked
    ts.trigger()
    check finish(ts, r)
    check r.got.load() == 1                       # reap returned 0
    check ts.sig.stopped
    q.close()

  test "a wake under shielded(stop, quiet) is discarded: the quiet signal sees no stop":
    let ts = newTestStop()
    let q = newQueue(ts)
    ts.sig.shielded(quiet):
      var r: Reaper
      startReaper(q, r)
      sleep(100)
      ts.trigger()
      check finish(ts, r)
      check r.got.load() == 1
      check not quiet.stopped
      check quiet.kind == skNone
    q.close()

  test "a stale wake (no stop set) makes reap return 0 and nothing else":
    let ts = newTestStop()
    let q = newQueue(ts)
    ts.staleWake()
    var r: Reaper
    startReaper(q, r)
    check finish(ts, r)
    check r.got.load() == 1
    check not ts.sig.stopped
    check ts.sig.kind == skNone
    q.close()

  test "repeated wakes keep one packet queued until it is reaped":
    var p = newPort()
    require p.isOk
    let port = borrow(p.get)
    let cell = newWakeCell(port)
    for i in 1 .. 5: wakePost(wakeEnv(cell))
    var es: array[8, OverlappedEntry]
    check reap(port, es, 0).get == 1
    check es[0].key == keyWake
    check reap(port, es, 0).get == 0              # nothing else was queued
    for i in 1 .. 3: wakePost(wakeEnv(cell))
    check reap(port, es, 0).get == 0              # not reaped as a wake yet: still flagged
    wakeReaped(cell)
    for i in 1 .. 3: wakePost(wakeEnv(cell))
    check reap(port, es, 0).get == 1
    freeWakeCell(cell)

  test "a queue the product's seam builds wakes a blocked reap with no arm call":
    let ts = newTestStop()
    let made = newQueue("out.bin", ts.sig)
    require made.isOk
    let q = made.get
    var r: Reaper
    startReaper(q, r)
    sleep(100)
    check r.got.load() == 0                       # blocked
    ts.trigger()
    check finish(ts, r)
    check r.got.load() == 1
    check ts.sig.stopped
    q.close()

  test "close clears the waker under the lock: a stop after close wakes nothing, and a second close is a no-op":
    let ts = newTestStop()
    let q = newQueue(ts)
    q.close()
    ts.trigger()                                  # the region's waker is gone: no post to a freed cell
    q.close()
    check q.closed

  test "a signal carries one queue's waker: a second queue on it is a Defect":
    let ts = newTestStop()
    let q = newQueue(ts)
    expect AssertionDefect:
      discard newWin32Completions(ts.sig)
    q.close()
