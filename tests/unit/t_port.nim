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

proc readOnFile(r: Rig; off: int64; len: int): Outcome =
  ## One overlapped read, and the packets it left.
  var buf: array[512, byte]
  var ov = Overlapped(offset: uint32(off and 0xFFFFFFFF'i64), offsetHigh: uint32(off shr 32))
  result.ret = readFile(borrow(r.h), addr buf[0], DWORD(len), nil, addr ov)
  result.code = if result.ret == 0: lastError() else: errSuccess
  result.internal = ov.internal
  result.packets = r.packets(50)

proc readOnPipe(r: Rig; len: int): Outcome =
  var buf: array[512, byte]
  var ov: Overlapped
  result.ret = readFile(borrow(r.h), addr buf[0], DWORD(len), nil, addr ov)
  result.code = if result.ret == 0: lastError() else: errSuccess
  result.internal = ov.internal
  result.packets = r.packets(50)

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
  test "skip mode: an inline read on a buffered file posts no packet":
    let r = fileRig(mrAuto)
    check r.mode == cmSkip
    let o = r.readOnFile(0, 512)
    check o.ret != 0                  # the precondition: it did complete inline
    check o.packets == 0

  test "always-dequeue mode: the same inline read posts one packet":
    let r = fileRig(mrAlwaysDequeue)
    check r.mode == cmAlwaysDequeue
    let o = r.readOnFile(0, 512)
    check o.ret != 0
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
      let o = r.readOnFile(8192, 512)
      check o.ret == 0
      check o.code == errHandleEof
      check o.internal == uint(uint32(STATUS_PENDING))   # the IOSB was never written
      check o.packets == 0

  test "a message-mode pipe read with a short buffer is reported as pending, already completed with STATUS_BUFFER_OVERFLOW, and posts one packet in either mode":
    # Not ERROR_MORE_DATA at issue: the call returns FALSE with ERROR_IO_PENDING,
    # so it is the pend path, and skip-on-success does not apply to a warning.
    for want in [mrAuto, mrAlwaysDequeue]:
      let r = pipeRig(want, message = true)
      r.send(100)
      let o = r.readOnPipe(10)
      check o.ret == 0
      check o.code == errIoPending
      check o.internal == uint(uint32(STATUS_BUFFER_OVERFLOW))
      check o.packets == 1
