## R2a (F51, F56): the real Win32 cancel path. A read on an overlapped named
## pipe with a connected, silent client stays pending until the test writes, so
## CancelIoEx has something to abort; the record belongs to a Win32 completion
## queue, whose packet is how the cancel is seen. Also: cancel and waitAny are
## total on a bad handle (they report through finish and a failure value, never
## raise).

import std/unittest
import vendor/results
import windd/[endpoint, stopwait, wide, win32, win32io, win32own, wincodes]
import ../support/[rawoff, teststop]

const
  cancelled = errOperationAborted

type Pipe = object
  q: Win32Completions
  e: OverlappedEndpoint
  client: Owned[WinFileHandle]
  io: Io
  buf: array[512, byte]

proc openPipe(p: var Pipe; name: string): bool =
  let wname = toWide(name)
  var s = adopt(createNamedPipeW(unsafeAddr wname[0], PIPE_ACCESS_INBOUND or DWORD(FILE_FLAG_OVERLAPPED),
                                 PIPE_TYPE_BYTE or PIPE_WAIT, 1, 512, 512, 0, nil))
  if s.isErr: return false
  p.e = OverlappedEndpoint()
  p.e.adoptHandle(move(s.get))
  p.e.init(OpenInfo(role: rSrc, spelling: name,
                    geo: Geometry(unit: Unit(512), maxTransfer: unlimited), caps: {cRead}))
  var c = adopt(createFile(unsafeAddr wname[0], GENERIC_WRITE, NO_SHARE, OPEN_EXISTING, NO_FLAGS))
  if c.isErr: return false
  p.client = move(c.get)
  let q = quietQueue()
  if q.isErr: return false
  p.q = q.get
  let io = p.e.newIo(p.q)
  if io.isErr: return false
  p.io = io.get
  true

proc startRead(p: var Pipe): Started =
  p.e.rawStart(p.io, ioRead, 0, 512, cast[ptr UncheckedArray[byte]](addr p.buf[0]))

proc reapOne(p: Pipe) =
  ## Blocks until the queue releases the record.
  var batch: array[1, Io]
  doAssert p.q.reap(batch) == 1

proc poke(p: Pipe) =
  ## Complete a pending read by writing a byte from the client.
  var one = [byte 7]
  var n: DWORD
  discard writeFile(borrow(p.client), addr one[0], 1, addr n, nil)

suite "the real Win32 cancel":
  test "cancel aborts a pending read with 995, and the record is reusable":
    var p: Pipe
    check p.openPipe(r"\\.\pipe\windd-r2a-cancel")
    check p.startRead().isPending
    check p.q.outstanding == 1
    p.e.cancel(p.io)
    p.reapOne()                         # the abort's packet releases the record
    check p.q.outstanding == 0
    let r = p.e.finish(p.io)
    check r.isErr
    if r.isErr: check r.error.cause.code == cancelled
    # The same record starts again and completes normally.
    check p.startRead().isPending
    p.poke()
    p.reapOne()
    let again = p.e.finish(p.io)
    check again.isOk
    if again.isOk: check again.get == 1
    check p.buf[0] == 7
    p.q.close()

suite "cancel and waitAny are total":
  test "cancel on a handle CancelIoEx rejects returns without raising":
    let q = quietQueue().get
    let io = newWin32Io(q, cmNone)
    io.arm(rawXfer(ioRead, 0, 512, nil))         # pending, as far as the record knows
    cancelWin32Io(WinFileHandle(invalidHandleValue), io)
    check io.state == ioPending         # cancel never settles; finish does
    q.close()

  test "a refused cancel leaves a real transfer running; finish then settles it":
    var p: Pipe
    check p.openPipe(r"\\.\pipe\windd-l5-refusedcancel")
    check p.startRead().isPending
    cancelWin32Io(WinFileHandle(invalidHandleValue), Win32Io(p.io))       # CancelIoEx rejects the handle
    check p.io.state == ioPending                 # the cancel settled nothing
    check p.q.outstanding == 1                    # and aborted nothing
    p.poke()
    p.reapOne()
    let r = p.e.finish(p.io)
    check r.isOk
    if r.isOk: check r.get == 1
    check p.io.state == ioSettled
    p.q.close()

  test "waitAny reports a failed wait as a value":
    check waitAny([Waitable(nil)], 0) == waitFailed
