## The elevation question and the open failure that carries it: whether this
## process is elevated, the hint for an access-denied device open, and the
## failure of a device endpoint's open that combines them.

include "warnings.inc"

import std/options
import vendor/results
import errors, openplan, probetypes, spelling, sudoadvice, uac, wide, win32, win32error, win32own, wincodes

{.push raises: [].}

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
  let stdinCon = isConsole(STD_INPUT_HANDLE)
  let stderrCon = isConsole(STD_ERROR_HANDLE)
  Standing(token: processTokenState(),
           session: sessionOf(stdinCon, stderrCon, sessionId,
                              windowStationVisible()),
           stdinConsole: stdinCon,
           stderrConsole: stderrCon)

proc processIsElevated*(): bool =
  ## The bool the list, inventory and device-write consumers take.
  elevatedOf(processTokenState())

proc ownUserSid*(): Option[string] =
  ## This process's TokenUser as a SID string (ConvertSidToStringSidW), or none
  ## when any step fails: the compare it feeds is advisory, so a failure is
  ## `unknown`, never an error. The TOKEN_USER and its SID share one buffer; a
  ## SID is at most 68 bytes (8 + 15 x 4), so 128 bytes hold both, and the
  ## words are 8-aligned for the pointer field.
  var made = adopt(openQueryToken())
  if made.isErr: return none(string)
  let token = move(made.get)
  var buf: array[16, uint64]
  var n: DWORD
  if getTokenInformation(token.borrow, TokenUserClass, addr buf[0],
                         DWORD(sizeof buf), addr n) == 0:
    return none(string)
  let user = cast[ptr TokenUser](addr buf[0])
  var str: pointer
  if convertSidToStringSidW(user.sid, addr str) == 0 or str == nil: return none(string)
  # copied out, then freed: the string is LocalAlloc'd by the call
  let units = cast[ptr UncheckedArray[uint16]](str)
  var len = 0
  while len < 512 and units[len] != 0: inc len
  let text = fromWide(units.toOpenArray(0, len - 1))
  discard localFree(str)
  if len == 0 or len >= 512: none(string) else: some(text)

proc ownAccountName*(fallback: string): string =
  ## This process's account as DOMAIN\user (GetUserNameExW, NameSamCompatible),
  ## or `fallback` (the SID string) when the call fails or answers nothing. One
  ## attempt with a buffer past the longest name (UNLEN 256 and a 15-character
  ## domain, with the separator and NUL); no lookup of the SID, no wait.
  var buf: array[512, uint16]
  var size = uint32(buf.len)
  if getUserNameExW(NameSamCompatible, addr buf[0], addr size) == 0 or size == 0 or
     int(size) >= buf.len:
    return fallback
  fromWide(buf.toOpenArray(0, int(size) - 1))
proc sourceOpens*(spec: OpenSpec; probed: Probed): bool =
  ## Whether this token can open the source for read: one GENERIC_READ open and
  ## close through the device open plan, false only on access denied. A
  ## measurement, never an access: nothing is read, and any other failure is
  ## the real open's to report. Only a storage device is measured; any other
  ## kind has nothing to be denied and is not opened.
  if probed.kind != obStorageDevice: return true
  let w = toWide(spec.path)
  let plan = devicePlan().plan
  var made = adopt(createFile(addr w[0], plan.access, plan.share, plan.createDisposition,
                              openFlags(plan, buffered = false)))
  if made.isErr:
    return not made.error.isWin32(errAccessDenied)
  let h = move(made.get)    # closed on the way out
  h.held

proc regDword(subKey, name: string): RegRead =
  ## The DWORD `name` under HKLM\`subKey`: absent when the key or value is not
  ## there, failed for any other outcome (an error, or a value of another type).
  let key = toWide(subKey)
  let val = toWide(name)
  var data: uint32
  var size = DWORD(sizeof data)
  let r = regGetValueW(cast[pointer](HKEY_LOCAL_MACHINE), addr key[0], addr val[0],
                       RRF_RT_REG_DWORD, nil, addr data, addr size)
  if r == 0: rrValue(data)
  elif r == int32(errFileNotFound) or r == int32(errPathNotFound): rrAbsent
  else: rrFailed

proc sudoExePresent(): bool =
  ## sudo.exe under the system directory.
  var buf = newSeq[uint16](260)
  let n = int(getSystemDirectoryW(addr buf[0], uint32(buf.len)))
  if n == 0 or n >= buf.len: return false
  let path = toWide(fromWide(buf.toOpenArray(0, n - 1)) & "\\sudo.exe")
  getFileAttributesW(addr path[0]) != INVALID_FILE_ATTRIBUTES

proc sudoState*(): SudoState =
  ## The state of sudo for Windows on this host: the setting, the policy that
  ## caps it, and whether sudo.exe is there.
  sudoStateOf(sudoExePresent(),
              regDword("SOFTWARE\\Policies\\Microsoft\\Windows\\Sudo", "Enabled"),
              regDword("SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Sudo", "Enabled"))

proc tokenIsStandardUser(): bool =
  ## TokenElevationType of this process's token is Default: a standard user. A
  ## split-token administrator is Limited and an elevated token is Full; a token
  ## that cannot be opened or queried is not known to be standard.
  var made = adopt(openQueryToken())
  if made.isErr: return false
  let token = move(made.get)    # closes the token on every way out
  var kind: uint32
  var n: DWORD
  if getTokenInformation(token.borrow, TokenElevationTypeClass, addr kind,
                         DWORD(sizeof kind), addr n) == 0:
    return false
  kind == TokenElevationTypeDefault

proc consentAutoDenies*(): bool =
  ## Whether policy refuses this standard user's elevation requests without a
  ## prompt: ConsentPromptBehaviorUser is the DWORD 0 and the token is a standard
  ## user's. An absent or unreadable value, or any other value, is false.
  let v = regDword("SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Policies\\System",
                   "ConsentPromptBehaviorUser")
  v.kind == rkValue and v.v == 0 and tokenIsStandardUser()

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
