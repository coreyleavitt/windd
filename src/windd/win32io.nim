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
## CancelIoEx. The wait is stopwait's, over the records' wakes.
##
## A record must not be destroyed while its transfer is pending: the kernel
## holds pointers into it and into the caller's buffer until the completion.

include "warnings.inc"

import endpoint, stopwait, win32, win32error, win32own

{.push raises: [].}

type
  Win32Io* = ref object of Io
    ov: Overlapped
    ev: Owned[EventHandle]   # the record's own manual-reset event; ov.hEvent aliases it

proc newWin32Io*(role: Role; spelling: string): Result[Io, WinddError] =
  ## A record with its event. The event failing to exist is an allocation
  ## failure (exit 2), before any I/O.
  var made = adopt(createEventW(nil, 1, 0, nil))
  if made.isErr:
    return Result[Io, WinddError].err(
      inContext(made.error, opAlloc, role, 0, spelling, "creating the transfer event"))
  let w = Win32Io(ev: move(made.get))
  w.ov.hEvent = borrow(w.ev)
  w.setWake(waitable(borrow(w.ev)))
  Result[Io, WinddError].ok(Io(w))

func readsToEnd*(kind: IoKind; code: Win32Code): bool =
  ## ERROR_HANDLE_EOF is a read past the end of the file: a 0-byte success. A
  ## write has no end to reach, so the same code on one is the failure it says.
  kind == ioRead and code == errHandleEof

proc dwordLen*(len: int): DWORD =
  ## The length ReadFile and WriteFile take. A transfer is at most `dwordBound`
  ## bytes (the file and device adapters' maxTransfer), which fits a DWORD; a
  ## length outside it is the caller's broken invariant, a Defect here and not
  ## a silent truncation.
  doAssert len >= 0 and int64(len) <= int64(high(uint32)),
    "a transfer length does not fit a DWORD: " & $len
  DWORD(len)

proc startWin32Io*(h: WinFileHandle; role: Role; spelling: string; io: Io;
                   rq: Xfer): Started =
  ## Re-arm the record (new offset, length, buffer and kind; the kernel's
  ## status words cleared; the event kept) and issue the transfer.
  let w = Win32Io(io)
  io.arm(rq)
  w.ov.internal = 0
  w.ov.internalHigh = 0
  w.ov.offset = uint32(rq.off and 0xFFFFFFFF'i64)
  w.ov.offsetHigh = uint32(rq.off shr 32)
  let done =
    if rq.kind == ioRead: readFile(h, rq.buf, dwordLen(rq.len), nil, addr w.ov)
    else: writeFile(h, rq.buf, dwordLen(rq.len), nil, addr w.ov)
  if done != 0:
    return stDone                    # completed at issue; finish reads the count
  let code = lastError()
  if code == errIoPending:
    return stPending
  # Refused at issue: settled now, so finish has nothing to wait for.
  if readsToEnd(rq.kind, code):
    io.settle(IoResult.ok(0))
  else:
    io.settle(IoResult.err(inContext(code, if rq.kind == ioRead: opRead else: opWrite,
                                     role, rq.off, spelling)))
  stDone

proc pollWin32Io*(io: Io): bool =
  ## The kernel marks the status word before it signals the event.
  io.state != ioPending or Win32Io(io).ov.internal != uint(uint32(STATUS_PENDING))

proc finishWin32Io*(h: WinFileHandle; role: Role; spelling: string; io: Io): Result[int, WinddError] =
  if io.state == ioSettled: return io.res
  let w = Win32Io(io)
  var n: DWORD
  var code = Win32Code(0)
  if getOverlappedResult(h, addr w.ov, addr n, 1) == 0:
    code = lastError()
  if readsToEnd(io.kind, code):
    return io.settle(IoResult.ok(0))
  if code != Win32Code(0):
    return io.settle(IoResult.err(inContext(code, if io.kind == ioRead: opRead else: opWrite,
                                            role, io.off, spelling)))
  io.settle(IoResult.ok(int(n)))

proc cancelWin32Io*(h: WinFileHandle; io: Io) =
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

# The stop-aware wait's adapter for a caller with a handle and no executor: the
# device queries, and the file open's probe through `overlappedOp`. Asked only
# of an operation the OS holds (`settling`): a call refused before the kernel
# took it can leave `internal` saying pending for good.

proc overlappedOp*(h: WinFileHandle; io: Io): (WinFileHandle, ptr Overlapped) =
  ## A record's transfer on `h`, as the wait sees it.
  (h, addr Win32Io(io).ov)

proc pending*(p: (WinFileHandle, ptr Overlapped)): bool =
  p[1].internal == uint(uint32(STATUS_PENDING))

proc wake*(p: (WinFileHandle, ptr Overlapped)): Waitable = waitable(p[1].hEvent)

proc cancel*(p: (WinFileHandle, ptr Overlapped)) = discard cancelIoEx(p[0], p[1])

proc settle*(p: (WinFileHandle, ptr Overlapped)): Settled =
  var n: DWORD
  if getOverlappedResult(p[0], p[1], addr n, 1) != 0: sdOk
  elif lastError() == errOperationAborted: sdCancelled
  else: sdFailed

type
  OverlappedEndpoint* = ref object of Endpoint
    ## An endpoint that is one overlapped Win32 handle: it owns the handle and
    ## implements the transfer methods once, over the procs above. Win32File
    ## and Win32Device inherit it and add only what they are.
    fh*: Owned[WinFileHandle]

method newIo*(e: OverlappedEndpoint): Result[Io, WinddError] =
  newWin32Io(e.role, e.spelling)

method start*(e: OverlappedEndpoint; io: Io; rq: Xfer): Started =
  startWin32Io(borrow(e.fh), e.role, e.spelling, io, rq)

method poll*(e: OverlappedEndpoint; io: Io): bool =
  pollWin32Io(io)

method finish*(e: OverlappedEndpoint; io: Io): Result[int, WinddError] =
  finishWin32Io(borrow(e.fh), e.role, e.spelling, io)

method cancel*(e: OverlappedEndpoint; io: Io) =
  cancelWin32Io(borrow(e.fh), io)
