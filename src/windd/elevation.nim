## The elevation question and the open failure that carries it: whether this
## process is elevated, the hint for an access-denied device open, and the
## failure of a device endpoint's open that combines them.

include "warnings.inc"

import std/options
import vendor/results
import errors, uac, win32, win32error, win32own

{.push raises: [].}

const
  stdInputHandle = 0xFFFFFFF6'u32     # STD_INPUT_HANDLE, (DWORD)-10
  stdErrorHandle = 0xFFFFFFF4'u32     # STD_ERROR_HANDLE, (DWORD)-12

proc openQueryToken(): TokenHandle =
  ## This process's token, or NULL if it cannot be opened: OpenProcessToken
  ## reports failure by its BOOL, and the out value is not trusted then.
  var tok: TokenHandle
  if openProcessToken(getCurrentProcess(), TOKEN_QUERY, addr tok) == 0:
    return TokenHandle(nil)
  tok

proc processTokenState*(): TokenState =
  ## TokenElevation of this process's token. A token that cannot be opened or
  ## queried is tkUnknown: the hint is advice for a state we have proven, and a
  ## wrong "run elevated" on an unknown token would mislead.
  var made = adopt(openQueryToken())
  if made.isErr:
    return tkUnknown
  let token = move(made.get)    # closes the token on every way out
  var elevation: uint32
  var n: DWORD
  if getTokenInformation(token.borrow, TokenElevationClass, addr elevation,
                         DWORD(sizeof elevation), addr n) == 0:
    return tkUnknown
  if elevation != 0: tkElevated else: tkLimited

proc isConsole(which: DWORD): bool =
  ## GetConsoleMode succeeds only on a console handle: never GetFileType, which
  ## calls NUL a character device.
  var mode: DWORD
  getConsoleMode(getStdHandle(which), addr mode) != 0

proc windowStationVisible(): bool =
  ## WSF_VISIBLE of this process's window station; a failed query is not visible.
  var flags: UserObjectFlags
  var needed: DWORD
  getUserObjectInformationW(getProcessWindowStation(), UOI_FLAGS, addr flags,
                            DWORD(sizeof flags), addr needed) != 0 and
    (flags.flags and WSF_VISIBLE) != 0

proc standing*(): Standing =
  ## What this host answers about the run, for the verdict.
  var sessionId: DWORD
  if processIdToSessionId(currentProcessId(), addr sessionId) == 0:
    sessionId = 0     # unknown: not a desktop session
  let stdinCon = isConsole(stdInputHandle)
  Standing(token: processTokenState(),
           session: sessionOf(stdinCon, isConsole(stdErrorHandle), sessionId,
                              windowStationVisible()),
           stdinConsole: stdinCon)

proc processIsElevated*(): bool =
  ## The bool the list, inventory and device-write consumers take.
  elevatedOf(processTokenState())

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

proc deviceOpenFailure*(role: Role; spelling: string; cause: Cause): WinddError =
  ## CreateFileW refused a device endpoint.
  var e = inContext(cause, opOpen, role, 0, spelling)
  e.createRefused = true
  hintedOnDevice(e)

proc withWriteHint*(e: WinddError; deviceTarget, nothingWritten: bool;
                    elevated: Elevated = processIsElevated): WinddError =
  ## A failure of a device target's write, with the hint `writeFailureHint` gives
  ## it, unless it already carries one (the elevation hint of a refused open
  ## stays). The token is asked only for an access denial, the one row that
  ## depends on it.
  result = e
  if e.hint.len > 0: return
  let asked = e.cause.isWin32(errAccessDenied) and e.op == opOpen
  let hint = writeFailureHint(e, deviceTarget, asked and elevated(), nothingWritten)
  if hint.isSome: result.hint = hint.get
