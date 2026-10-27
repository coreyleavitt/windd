## Positional I/O on a synchronous Win32 handle, shared by the file and device
## endpoints.
##
## Handles are synchronous; the OVERLAPPED passed to ReadFile/WriteFile only
## carries the offset. It lives in Win32Io so the same adapter can serve an
## overlapped executor later.

import endpoint, wide, win32

type
  OsHandle* = object
    h*: Handle

  Win32Io* = ref object of Io
    ov: Overlapped
    startCode: DWORD     # 0, or the Win32 error ReadFile/WriteFile failed with

proc `=destroy`(f: OsHandle) =
  if f.h != nil and f.h != invalidHandleValue:
    discard closeHandle(f.h)

proc `=copy`(dst: var OsHandle; src: OsHandle) {.error.}

proc win32Error*(op: IoOp; role: Role; offset: int64; code: DWORD;
                 endpoint = "", context = ""): WinddError =
  ## `context` qualifies the reason (what was being done when it failed).
  let text = messageFor(code)
  WinddError(op: op, role: role, endpoint: endpoint, offset: offset, code: code,
             msg: if context.len > 0 and text.len > 0: context & ": " & text
                  elif context.len > 0: context else: text)

proc processIsElevated*(): bool =
  ## TokenElevation of this process's token. If the token cannot be opened or
  ## queried the answer is "elevated": the hint is advice for a state we have
  ## proven, and a wrong "run elevated" on an unknown token would mislead.
  var tok: Handle
  if openProcessToken(getCurrentProcess(), TOKEN_QUERY, addr tok) == 0:
    return true
  var elevation: uint32
  var n: DWORD
  let ok = getTokenInformation(tok, TokenElevationClass, addr elevation,
                               DWORD(sizeof elevation), addr n) != 0
  discard closeHandle(tok)
  not ok or elevation != 0

proc newWin32Io*(kind: IoKind; off: int64; len: int;
                 buf: ptr UncheckedArray[byte]): Io =
  Win32Io(off: off, len: len, buf: buf, kind: kind,
          ov: Overlapped(offset: uint32(off and 0xFFFFFFFF'i64),
                         offsetHigh: uint32(off shr 32)))

proc startWin32Io*(h: Handle; io: Io) =
  let w = Win32Io(io)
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
