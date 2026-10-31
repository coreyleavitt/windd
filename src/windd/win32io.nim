## Positional I/O on an overlapped Win32 handle, shared by the file and device
## endpoints.
##
## Every data handle is opened FILE_FLAG_OVERLAPPED. Each transfer record owns
## a manual-reset event, set in its OVERLAPPED's hEvent: the event outlives the
## transfer so the record can be re-armed, it is manual-reset so a multi-wait
## cannot consume it ahead of GetOverlappedResult, and the record closes it when
## it goes. `start` re-arms the record and never blocks on the handle; `poll`
## reads the kernel's status without blocking; `finish` waits for the
## completion and reads the byte count from GetOverlappedResult; `cancel` is
## CancelIoEx. The executor owns the wait: `waitAny` over the records' wakes.
##
## A record must not be destroyed while its transfer is pending: the kernel
## holds pointers into it and into the caller's buffer until the completion.

import endpoint, stop, win32, win32error

type
  OsHandle* = object
    h*: Handle

  Win32Io* = ref object of Io
    ov: Overlapped
    ev: OsHandle         # the record's own manual-reset event; ov.hEvent aliases it

proc `=destroy`(f: OsHandle) =
  if f.h != nil and f.h != invalidHandleValue:
    discard closeHandle(f.h)

proc `=copy`(dst: var OsHandle; src: OsHandle) {.error.}

proc newWin32Io*(role: Role; spelling: string): Result[Io, WinddError] =
  ## A record with its event. The event failing to exist is an allocation
  ## failure (exit 2), before any I/O.
  let ev = createEventW(nil, 1, 0, nil)
  if ev == nil:
    return Result[Io, WinddError].err(
      win32Error(opAlloc, role, 0, getLastError(), spelling, "creating the transfer event"))
  let w = Win32Io(ev: OsHandle(h: ev))
  w.ov.hEvent = ev
  w.wake = Waitable(ev)
  Result[Io, WinddError].ok(Io(w))

proc startWin32Io*(h: Handle; role: Role; spelling: string; io: Io; kind: IoKind;
                   off: int64; len: int; buf: ptr UncheckedArray[byte]): Started =
  ## Re-arm the record (new offset, length, buffer and kind; the kernel's
  ## status words cleared; the event kept) and issue the transfer.
  let w = Win32Io(io)
  io.arm(kind, off, len, buf)
  w.ov.internal = 0
  w.ov.internalHigh = 0
  w.ov.offset = uint32(off and 0xFFFFFFFF'i64)
  w.ov.offsetHigh = uint32(off shr 32)
  let done =
    if kind == ioRead: readFile(h, buf, DWORD(len), nil, addr w.ov)
    else: writeFile(h, buf, DWORD(len), nil, addr w.ov)
  if done != 0:
    return stDone                    # completed at issue; finish reads the count
  let code = getLastError()
  if code == ERROR_IO_PENDING:
    return stPending
  # Refused at issue: settled now, so finish has nothing to wait for.
  if code == ERROR_HANDLE_EOF:
    io.settle(IoResult.ok(0))
  else:
    io.settle(IoResult.err(win32Error(if kind == ioRead: opRead else: opWrite,
                                      role, off, code, spelling)))
  stDone

proc pollWin32Io*(io: Io): bool =
  ## The kernel marks the status word before it signals the event.
  io.state != ioPending or Win32Io(io).ov.internal != uint(STATUS_PENDING)

proc finishWin32Io*(h: Handle; role: Role; spelling: string; io: Io): Result[int, WinddError] =
  if io.state == ioSettled: return io.res
  let w = Win32Io(io)
  var n: DWORD
  var code = 0'u32
  if getOverlappedResult(h, addr w.ov, addr n, 1) == 0:
    code = getLastError()
    # A GetOverlappedResult that failed for its own reasons (a bad handle) did
    # not wait, and the transfer may still be in flight: the kernel holds the
    # record and the buffer until it completes, so wait on the record's event
    # before settling. A transfer that failed on its own has left the status
    # word, and needs no wait.
    if w.ov.internal == uint(STATUS_PENDING):
      discard waitForSingleObject(w.ev.h, INFINITE)
  if code == ERROR_HANDLE_EOF:
    return io.settle(IoResult.ok(0))
  if code != 0:
    return io.settle(IoResult.err(win32Error(if io.kind == ioRead: opRead else: opWrite,
                                             role, io.off, code, spelling)))
  io.settle(IoResult.ok(int(n)))

proc cancelWin32Io*(h: Handle; io: Io) =
  ## Ask the kernel to abandon the transfer; the record still needs its finish
  ## (which then reports ERROR_OPERATION_ABORTED, unless it had already
  ## completed). Total: it never raises. A CancelIoEx failure (ERROR_NOT_FOUND
  ## because the transfer completed first, or anything else) needs no record of
  ## its own: the transfer is simply not aborted, and `finish` waits for it and
  ## settles it as it would for any pending record. (A bad handle makes
  ## GetOverlappedResult fail at once, which finish reports.)
  if io.state != ioPending: return
  let w = Win32Io(io)
  discard cancelIoEx(h, addr w.ov)

const waitFailed* = -2   ## waitAny's value for a wait the OS refused (bad handle)

proc waitAny*(wakes: openArray[Waitable]; ms: DWORD): int =
  ## Block until one of the records' events is signalled or `ms` elapses
  ## (INFINITE waits forever). Returns the lowest signalled index, or -1 on
  ## timeout, or `waitFailed` when the OS refuses the wait (a closed or nil
  ## handle): a value, not a raise, so a drain can fall back to `finish`. At
  ## most MAXIMUM_WAIT_OBJECTS (64) wakes (a caller-contract assertion).
  doAssert wakes.len <= MAXIMUM_WAIT_OBJECTS, "waitAny: more than 64 wakes"
  if wakes.len == 0:
    return -1
  let r = waitForMultipleObjects(DWORD(wakes.len), cast[ptr Handle](unsafeAddr wakes[0]),
                                 0, ms)
  if r == WAIT_TIMEOUT:
    return -1
  if r >= DWORD(wakes.len):
    return waitFailed
  int(r - WAIT_OBJECT_0)

proc cancelOnStop*(h: Handle; ov: ptr Overlapped; stop: StopSignal) =
  ## Wait for the pending operation `ov` (its event is `ov.hEvent`) or for the
  ## stop, whichever comes first; a stop cancels the operation (CancelIoEx) and
  ## returns, leaving the caller to wait for it (GetOverlappedResult with wait),
  ## because the OVERLAPPED and the buffers must stay live until the kernel lets
  ## go. A signal that cannot wake a wait (`noStop`, a flag alone) is not waited
  ## on. The one stop-aware wait of a caller that has a handle and no executor:
  ## the device queries and the file open's read probe both use it.
  if stop.hasWake:
    let wakes = [Waitable(ov.hEvent), stop.waitable]
    if waitAny(wakes, INFINITE) == 1:
      discard cancelIoEx(h, ov)

proc finishWin32IoUnlessStopped*(h: Handle; role: Role; spelling: string; io: Io;
                                 stop: StopSignal): Result[int, WinddError] =
  ## `finishWin32Io` for a caller with no executor: a stop cancels the transfer
  ## first, so the finish returns promptly (ERROR_OPERATION_ABORTED, unless the
  ## transfer had completed) and the record is settled either way. A transfer
  ## that already polls complete is finished without waiting.
  if io.state == ioPending and not pollWin32Io(io):
    cancelOnStop(h, addr Win32Io(io).ov, stop)
  finishWin32Io(h, role, spelling, io)

type
  OverlappedEndpoint* = ref object of Endpoint
    ## An endpoint that is one overlapped Win32 handle: it owns the handle and
    ## implements the transfer methods once, over the procs above. Win32File
    ## and Win32Device inherit it and add only what they are.
    fh*: OsHandle

method newIo*(e: OverlappedEndpoint): Result[Io, WinddError] =
  newWin32Io(e.role, e.spelling)

method start*(e: OverlappedEndpoint; io: Io; kind: IoKind; off: int64; len: int;
              buf: ptr UncheckedArray[byte]): Started =
  startWin32Io(e.fh.h, e.role, e.spelling, io, kind, off, len, buf)

method poll*(e: OverlappedEndpoint; io: Io): bool =
  pollWin32Io(io)

method finish*(e: OverlappedEndpoint; io: Io): Result[int, WinddError] =
  finishWin32Io(e.fh.h, e.role, e.spelling, io)

method cancel*(e: OverlappedEndpoint; io: Io) =
  cancelWin32Io(e.fh.h, io)
