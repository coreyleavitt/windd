## Win32 errors and the elevation question, shared by every adapter that
## talks to the kernel: the error value built from a Win32 code, whether this
## process is elevated, and the open failure that combines them.

include "warnings.inc"

import std/options
import errors, wide, win32

{.push raises: [].}

proc systemCause*(code: Win32Code): Cause =
  ## A Win32 code with the system's text, resolved here and read from the Cause
  ## from then on.
  win32Cause(code, messageFor(code))

proc lastError*(): Win32Code =
  ## The calling thread's last error. Call it first after the failed call: every
  ## other call may overwrite it.
  Win32Code(getLastErrorRaw())

proc lastCause*(): Cause =
  ## The last error as a Cause, with the system's text. GetLastError is read
  ## before FormatMessageW runs (it is the argument of `systemCause`, evaluated
  ## before its body), so the lookup cannot change the code it reports.
  systemCause(lastError())

proc inContext*(cause: Cause; op: IoOp; role: Role; off: int64; spelling = "";
                context = ""): WinddError =
  ## The lift of a failure into the error of what it was part of. `context`
  ## qualifies the reason (what was being done when it failed).
  WinddError(op: op, role: role, endpoint: spelling, at: off, context: context,
             cause: cause)

proc inContext*(code: Win32Code; op: IoOp; role: Role; off: int64; spelling = "";
                context = ""): WinddError =
  ## The same lift for a failed call's code, which takes the system's text.
  inContext(systemCause(code), op, role, off, spelling, context)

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

type Elevated* = proc (): bool {.nimcall, raises: [].}
  ## Whether the token is elevated. A test answers false, because the container's
  ## is.

proc elevationHintFor*(c: Cause; deviceEndpoint: bool;
                       elevated: Elevated = processIsElevated): Option[string] =
  ## The elevation hint for a failed open: access denied on a device endpoint
  ## under a token that is not elevated. The token is asked only once the
  ## predicate holds.
  if elevationHintApplies(c, deviceEndpoint) and not elevated():
    some(elevationHint)
  else:
    none(string)

proc hintedOnDevice*(e: WinddError; elevated: Elevated = processIsElevated): WinddError =
  ## A failure opening a device endpoint, with the hint if it applies (a file
  ## endpoint's open never carries one).
  result = e
  let hint = elevationHintFor(e.cause, true, elevated)
  if hint.isSome: result.hint = hint.get

proc deviceOpenFailure*(role: Role; spelling: string; code: Win32Code): WinddError =
  ## CreateFileW refused a device endpoint.
  hintedOnDevice(inContext(code, opOpen, role, 0, spelling))
