## R2b (F52): the overlapped wait behind devquery.ioctl is stop-aware.
## `awaitOverlapped` is the wait itself, extracted so it can be driven with an
## operation the test controls: a read on an overlapped named pipe stays
## pending until the client writes. The wait is the same code for any
## overlapped operation; a real pending DeviceIoControl (an oplock request, via
## `devquery.ioctl`) is driven in t_stop_device. Everything is signalled before
## the wait but the flag-only case, which completes its operation from a thread.

import std/[os, unittest]
import vendor/results
import windd/[devquery, endpoint, errors, stop, wide, win32]
import ../support/teststop

const cancelled = ERROR_OPERATION_ABORTED

type Pending = object
  server, client, ev: Handle
  ov: Overlapped
  buf: array[16, byte]
  got: DWORD

proc open(p: var Pending; name: string): bool =
  let wname = toWide(name)
  p.server = createNamedPipeW(unsafeAddr wname[0], PIPE_ACCESS_INBOUND or FILE_FLAG_OVERLAPPED,
                              PIPE_TYPE_BYTE or PIPE_WAIT, 1, 512, 512, 0, nil)
  if p.server == invalidHandleValue: return false
  p.client = createFileW(unsafeAddr wname[0], GENERIC_WRITE, 0, nil, OPEN_EXISTING, 0, nil)
  if p.client == invalidHandleValue: return false
  p.ev = createEventW(nil, 1, 0, nil)
  p.ov = Overlapped(hEvent: p.ev)
  readFile(p.server, addr p.buf[0], 16, nil, addr p.ov) == 0 and
    getLastError() == ERROR_IO_PENDING

proc poke(p: Pending) =
  var one = [byte 9]
  var n: DWORD
  discard writeFile(p.client, addr one[0], 1, addr n, nil)

proc close(p: Pending) =
  for h in [p.server, p.client, p.ev]: discard closeHandle(h)

suite "awaitOverlapped":
  test "a stop cancels the pending operation and reports 995 once it has settled":
    var p: Pending
    check p.open(r"\\.\pipe\windd-r2b-stopwait-1")
    let ts = newTestStop()
    ts.trigger()
    let r = awaitOverlapped(p.server, addr p.ov, ts.sig, addr p.got)
    check r.isErr
    if r.isErr:
      check r.error.kind == ekStopped        # recorded where the wait cancelled it
      check r.error.op == opOpen
    discard getOverlappedResult(p.server, addr p.ov, addr p.got, 0)
    check getLastError() == cancelled      # settled as aborted, not still pending
    p.close()

  test "a 995 nobody asked for is an ordinary error, not a stop":
    var p: Pending
    check p.open(r"\\.\pipe\windd-r3b-stopwait-5")
    discard cancelIoEx(p.server, addr p.ov)            # cancelled by someone else
    let ts = newTestStop()                             # a stop exists but is not set
    let r = awaitOverlapped(p.server, addr p.ov, ts.sig, addr p.got)
    check r.isErr
    if r.isErr:
      check r.error.kind == ekIo
      check r.error.code == cancelled
    p.close()

  test "a completion beats a stop that is also signalled":
    var p: Pending
    check p.open(r"\\.\pipe\windd-r2b-stopwait-2")
    p.poke()
    let ts = newTestStop()
    ts.trigger()
    let r = awaitOverlapped(p.server, addr p.ov, ts.sig, addr p.got)
    check r.isOk
    if r.isOk: check r.get == 1
    p.close()

  test "without a stop it waits for the operation":
    var p: Pending
    check p.open(r"\\.\pipe\windd-r2b-stopwait-3")
    p.poke()
    let r = awaitOverlapped(p.server, addr p.ov, noStop(), addr p.got)
    check r.isOk
    if r.isOk: check r.get == 1
    p.close()

  test "a flag with no wake is not waited on: the pending operation is waited for, not cancelled":
    # The operation is still pending when the wait starts and the flag is
    # already up; it completes later, from another thread. A wait that took
    # the flag for a stop would cancel it and report an error.
    var p: Pending
    check p.open(r"\\.\pipe\windd-r2b-stopwait-4")
    let ts = newTestStop(withWake = false)
    ts.trigger()
    var poker: Thread[ptr Pending]
    createThread(poker, proc (pp: ptr Pending) {.thread.} =
      sleep(150)
      pp[].poke(), addr p)
    let r = awaitOverlapped(p.server, addr p.ov, ts.sig, addr p.got)
    joinThread(poker)
    check r.isOk
    if r.isOk: check r.get == 1
    p.close()
