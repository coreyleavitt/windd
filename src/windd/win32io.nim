## Positional I/O on an overlapped Win32 handle, shared by the file and device
## endpoints.
##
## Every data handle is opened FILE_FLAG_OVERLAPPED. Each transfer record owns
## a manual-reset event, set in its OVERLAPPED's hEvent: the event outlives the
## transfer so the record can be re-armed, it is manual-reset so a multi-wait
## cannot consume it ahead of GetOverlappedResult, and an owner closes it when
## the record goes. `start` never blocks on the handle; `finish` waits for the
## completion and reads the byte count from GetOverlappedResult.

import endpoint, win32, win32error

type
  OsHandle* = object
    h*: Handle

  Win32Io* = ref object of Io
    ov: Overlapped
    ev: OsHandle         # the record's own manual-reset event; ov.hEvent aliases it
    startCode: DWORD     # 0, or the Win32 error ReadFile/WriteFile (or the
                         # event's creation) failed with

proc `=destroy`(f: OsHandle) =
  if f.h != nil and f.h != invalidHandleValue:
    discard closeHandle(f.h)

proc `=copy`(dst: var OsHandle; src: OsHandle) {.error.}

proc newWin32Io*(kind: IoKind; off: int64; len: int;
                 buf: ptr UncheckedArray[byte]): Io =
  let w = Win32Io(off: off, len: len, buf: buf, kind: kind,
                  ov: Overlapped(offset: uint32(off and 0xFFFFFFFF'i64),
                                 offsetHigh: uint32(off shr 32)))
  let ev = createEventW(nil, 1, 0, nil)
  if ev == nil:
    w.startCode = getLastError()     # reported by finish; nothing is issued
  else:
    w.ev = OsHandle(h: ev)
    w.ov.hEvent = ev
  w

proc startWin32Io*(h: Handle; io: Io) =
  let w = Win32Io(io)
  if w.startCode != 0: return
  let done =
    if io.kind == ioRead:
      readFile(h, io.buf, DWORD(io.len), nil, addr w.ov)
    else:
      writeFile(h, io.buf, DWORD(io.len), nil, addr w.ov)
  if done == 0:
    let code = getLastError()
    if code != ERROR_IO_PENDING:
      w.startCode = code

proc finishWin32Io*(h: Handle; role: Role; spelling: string; io: Io): Result[int, WinddError] =
  let w = Win32Io(io)
  var code = w.startCode
  var n: DWORD
  if code == 0:
    if getOverlappedResult(h, addr w.ov, addr n, 1) == 0:
      code = getLastError()
  if code == ERROR_HANDLE_EOF:
    return IoResult.ok(0)
  if code != 0:
    let op = if io.kind == ioRead: opRead else: opWrite
    return IoResult.err(win32Error(op, role, io.off, code, spelling))
  IoResult.ok(int(n))
