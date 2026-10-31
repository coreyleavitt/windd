## Win32 errors and the elevation question, shared by every adapter that
## talks to the kernel: the error value built from a Win32 code, whether this
## process is elevated, and the open failure that combines them.

import errors, wide, win32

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

proc deviceOpenFailure*(role: Role; spelling: string; code: DWORD): WinddError =
  ## CreateFileW refused a device endpoint. Access denied under a token that
  ## is not elevated carries the elevation hint (a file endpoint's open never
  ## does, so it uses win32Error directly).
  result = win32Error(opOpen, role, 0, code, spelling)
  if wantsElevationHint(code, true, processIsElevated):
    result.hint = elevationHint
