## Win32 errors and the elevation question, shared by every adapter that
## talks to the kernel: the error value built from a Win32 code, whether this
## process is elevated, and the open failure that combines them.

include "warnings.inc"

import std/options
import errors, wide, win32

{.push raises: [].}

proc systemCause*(code: DWORD): Cause =
  ## A Win32 code with the system's text, resolved here and read from the Cause
  ## from then on.
  win32Cause(code, messageFor(code))

proc inContext*(code: DWORD; op: IoOp; role: Role; off: int64; spelling = "";
                context = ""): WinddError =
  ## The lift of a failed call's code into the error of what it was part of.
  ## `context` qualifies the reason (what was being done when it failed).
  WinddError(op: op, role: role, endpoint: spelling, at: off, context: context,
             cause: systemCause(code))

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

proc deviceOpenFailure*(role: Role; spelling: string; code: DWORD): WinddError =
  ## CreateFileW refused a device endpoint.
  hintedOnDevice(inContext(code, opOpen, role, 0, spelling))
