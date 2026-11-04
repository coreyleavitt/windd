## R2a (F51, F56): the real Win32 cancel path. A read on an overlapped named
## pipe with a connected, silent client stays pending until the test writes, so
## CancelIoEx has something to abort. Also: cancel and waitAny are total on a
## bad handle (they report through finish and a failure value, never raise).

import std/unittest
import vendor/results
import windd/[endpoint, stopwait, wide, win32, win32io, win32own, wincodes]
import ../support/rawoff

const
  cancelled = errOperationAborted
  timeoutMs = 5000'u32

type Pipe = object
  server, client: Owned[WinFileHandle]
  io: Io
  buf: array[512, byte]

proc openPipe(p: var Pipe; name: string): bool =
  let wname = toWide(name)
  var s = adopt(createNamedPipeW(unsafeAddr wname[0], PIPE_ACCESS_INBOUND or DWORD(FILE_FLAG_OVERLAPPED),
                                 PIPE_TYPE_BYTE or PIPE_WAIT, 1, 512, 512, 0, nil))
  if s.isErr: return false
  p.server = move(s.get)
  var c = adopt(createFile(unsafeAddr wname[0], GENERIC_WRITE, NO_SHARE, OPEN_EXISTING, NO_FLAGS))
  if c.isErr: return false
  p.client = move(c.get)
  p.io = newWin32Io(rSrc, name).get
  true

proc startRead(p: var Pipe): Started =
  startWin32Io(borrow(p.server), rSrc, "pipe", p.io,
               rawXfer(ioRead, 0, 512, cast[ptr UncheckedArray[byte]](addr p.buf[0])))

proc poke(p: Pipe) =
  ## Complete a pending read by writing a byte from the client.
  var one = [byte 7]
  var n: DWORD
  discard writeFile(borrow(p.client), addr one[0], 1, addr n, nil)

suite "the real Win32 cancel":
  test "cancel aborts a pending read with 995, and the record is reusable":
    var p: Pipe
    check p.openPipe(r"\\.\pipe\windd-r2a-cancel")
    check p.startRead() == stPending
    check not pollWin32Io(p.io)
    cancelWin32Io(borrow(p.server), p.io)
    let woke = waitAny([p.io.wake], timeoutMs)
    if woke != 0: p.poke()              # a no-op cancel: unblock so the test fails, not hangs
    let r = finishWin32Io(borrow(p.server), rSrc, "pipe", p.io)
    check woke == 0
    check r.isErr
    if r.isErr: check r.error.cause.code == cancelled
    # The same record starts again and completes normally.
    check p.startRead() == stPending
    p.poke()
    let again = finishWin32Io(borrow(p.server), rSrc, "pipe", p.io)
    check again.isOk
    if again.isOk: check again.get == 1
    check p.buf[0] == 7

suite "cancel and waitAny are total":
  test "cancel on a handle CancelIoEx rejects returns without raising":
    let io = newWin32Io(rSrc, "bad").get
    io.arm(rawXfer(ioRead, 0, 512, nil))         # pending, as far as the record knows
    cancelWin32Io(WinFileHandle(invalidHandleValue), io)
    check io.state == ioPending         # cancel never settles; finish does

  test "a refused cancel leaves a real transfer running; finish then settles it":
    var p: Pipe
    check p.openPipe(r"\\.\pipe\windd-l5-refusedcancel")
    check p.startRead() == stPending
    cancelWin32Io(WinFileHandle(invalidHandleValue), p.io)       # CancelIoEx rejects the handle
    check p.io.state == ioPending                 # the cancel settled nothing
    check not pollWin32Io(p.io)                   # and aborted nothing
    p.poke()
    let r = finishWin32Io(borrow(p.server), rSrc, "pipe", p.io)
    check r.isOk
    if r.isOk: check r.get == 1
    check p.io.state == ioSettled

  test "waitAny reports a failed wait as a value":
    check waitAny([Waitable(nil)], 0) == waitFailed
