## Win32 errors, shared by every adapter that talks to the kernel: the error
## value built from a Win32 code and the calling thread's last error. Whether the
## process is elevated is elevation.nim's, which needs the handle owner, and the
## owner needs this.

include "warnings.inc"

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

proc failedCode*(c: Cause): Win32Code =
  ## The code of what `lastCause` read: a Win32 cause, by its making.
  case c.origin
  of oWin32: c.code
  of oOwn, oNt: Win32Code(0)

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

