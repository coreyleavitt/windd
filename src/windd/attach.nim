## The child's half of the relaunch (RFC-0009 s3c-child): the elevated copy
## attaches to its unelevated parent. Windows I/O only; the wire (`Relaunch`),
## the steps and the end codes (`attachExit`) are relaunchwire.nim's, so what
## is decided is pure and what is done is here.
##
## The order is B5's, with fact w's measured amendment to its first step:
##
##   1. SetConsoleCtrlHandler(nil, TRUE): ignore Ctrl+C. It survives the
##      console switch; a handler registered before FreeConsole does not.
##   2. open the parent and check it (pid, creation time, image identity).
##   3. FreeConsole, AttachConsole.
##   4. register the minimal CTRL_BREAK handler at once: only a handler
##      registered after AttachConsole is called. A Break between the
##      AttachConsole and this ends the child with 0xC000013A (the parent maps
##      that to ceKilled); the window is accepted (fact w).
##   5. the std handles: CONIN$/CONOUT$ reopened for each sdConsole stream
##      (the handles right after AttachConsole are stale), the parent's value
##      duplicated for each sdParent, SetStdHandle(nil) for each sdAbsent.
##   6. SetCurrentDirectoryW.
##
## The child writes nothing on a failure: the caller exits with `attachExit`
## and the parent reports. The stop event (`Relaunch.stop`) is duplicated into the
## `Attached` (SYNCHRONIZE only) for `watchStops`.

include "warnings.inc"

import std/options
import vendor/results
import elevation, holders, identity, relaunchwire, stop, uac, wide, win32, win32handle,
       win32own, wincodes

{.push raises: [].}

const
  SYNCHRONIZE = 0x00100000'u32
  errNotFound = 1168'u32   # ERROR_NOT_FOUND: no identity could be read

type Attached* {.requiresInit.} = object
  ## What the attach holds: the parent process handle and the duplicated
  ## parent stop event (empty when the wire carried none). It owns handles, so
  ## it is not copyable: it is moved (`sink`) to its consumer (`watchStops`).
  ## The fields are private; an `Attached` is made by `attachToParent` and, in a
  ## unit test, by `mintAttached`. Declared on its own line, as rules.list's
  ## init row reads it.
  parent: Owned[OpenedProcess]
  stop: Owned[EventHandle]   ## SYNCHRONIZE only: the child waits on it, never sets it
  pid: uint32           ## the parent's pid, as the wire named it and the check confirmed
  match: UserMatch      ## the parent's account against this one's (advisory)
  account: string       ## this process's account name, read only when `match` is other

type Provenance* = object
  ## Where a run came from and the evidence: one variant, so the origin and
  ## its evidence cannot disagree.
  case origin*: RunOrigin
  of orUser: discard
  of orRelaunched:
    attached*: Attached      ## moved to the watcher (`watchStops`) once the run starts
    parentPid*: uint32       ## the parent's pid, kept for the trace line after the move
    userMatch*: UserMatch    ## kept likewise: the trace line's `user=`

when defined(winddUnitHooks):
  proc mintAttached*(pid = 0'u32; match = umSame; account = ""): Attached =
    ## Exists only with -d:winddUnitHooks: an `Attached` holding no handle, for
    ## a test whose fake attacher stands for the real one.
    Attached(parent: default(Owned[OpenedProcess]), stop: default(Owned[EventHandle]),
             pid: pid, match: match, account: account)

  proc mintAttachedHandles*(parent: OpenedProcess; stop: EventHandle; pid = 0'u32): Attached =
    ## Exists only with -d:winddUnitHooks: an `Attached` that owns the two raw
    ## handles given (any waitable handle stands for either), so a test drives
    ## the watcher with handles it controls.
    var p = adopt(parent)
    var s = adopt(stop)
    doAssert p.isOk and s.isOk, "mintAttachedHandles: a handle is nil"
    Attached(parent: move(p.get), stop: move(s.get), pid: pid, match: umSame, account: "")

func parentPid*(a: Attached): uint32 = a.pid
func userMatch*(a: Attached): UserMatch = a.match
func account*(a: Attached): string = a.account
  ## The name the note shows: set only when `userMatch` is `umOther`.

proc intoHandles*(a: sink Attached): tuple[parent: Owned[OpenedProcess], stop: Owned[EventHandle]] =
  ## The attach's handles, moved out to the watcher that owns them from here.
  (move(a.parent), move(a.stop))

func stdIdOf(s: StdStream): DWORD =
  case s
  of ssIn: STD_INPUT_HANDLE
  of ssOut: STD_OUTPUT_HANDLE
  of ssErr: STD_ERROR_HANDLE

proc fail(step: AttachStep; code: uint32): Result[Attached, AttachFailure] =
  err(AttachFailure(step: step, err: code))

proc breakHandler(ctrlType: DWORD): int32 {.stdcall.} =
  ## Minimal: the child takes CTRL_BREAK as handled until the real stop
  ## channel (s4a) is installed; every other event is the next handler's.
  if ctrlType == CTRL_BREAK_EVENT: 1 else: 0

proc ownParentPid(): Result[uint32, uint32] =
  ## The parent pid the system records for this process. An NTSTATUS is
  ## converted to its Win32 error before it is encoded.
  var pbi: ProcessBasicInformation
  let st = ntQueryInformationProcess(cast[OpenedProcess](getCurrentProcess()),
                                     processBasicInformationClass, addr pbi,
                                     uint32(sizeof pbi), nil)
  if not ntOk(st): return err(uint32(rtlNtStatusToDosError(st)))
  ok(uint32(pbi.inheritedFromUniqueProcessId))

proc createdOf(p: OpenedProcess): Result[uint64, uint32] =
  var created, ignored: FileTime
  if getProcessTimes(p, addr created, addr ignored, addr ignored, addr ignored) == 0:
    return err(getLastErrorRaw())
  ok((uint64(created.high) shl 32) or uint64(created.low))

proc imagePathOf(p: OpenedProcess): Result[string, uint32] =
  var buf = newSeq[uint16](1024)
  var size = DWORD(buf.len)
  if queryFullProcessImageNameW(p, 0, addr buf[0], addr size) == 0:
    return err(getLastErrorRaw())
  ok(fromWide(buf.toOpenArray(0, int(size) - 1)))

proc identityOfPath(path: string): Result[FileIdentity, uint32] =
  ## The file's identity by an open handle: none answers as an error, so a
  ## file that cannot be identified is never taken as the child's own.
  let w = toWide(path)
  let raw = createFile(addr w[0], FILE_READ_ATTRIBUTES,
                       FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE,
                       OPEN_EXISTING, NO_FLAGS)
  var opened = adopt(raw)
  if opened.isErr: return err(getLastErrorRaw())
  let id = queryIdentity(borrow(opened.get), noStop())
  if id.isErr or id.get.isNone: return err(errNotFound)
  ok(id.get.get)

proc imageMatches(parent: OpenedProcess): Result[bool, uint32] =
  let theirs = imagePathOf(parent)
  if theirs.isErr: return err(theirs.error)
  let ours = imagePathOf(cast[OpenedProcess](getCurrentProcess()))
  if ours.isErr: return err(ours.error)
  let a = identityOfPath(theirs.get)
  if a.isErr: return err(a.error)
  let b = identityOfPath(ours.get)
  if b.isErr: return err(b.error)
  ok(sameFile(a.get, b.get))

proc install(stream: StdStream; o: var Owned[WinFileHandle]): uint32 =
  ## Makes the handle the process's std handle, for the life of the process:
  ## the owner lets go of it. 0 is success; on a failure the owner still holds
  ## the handle and closes it.
  if setStdHandle(stdIdOf(stream), pointer(borrow(o))) == 0: return getLastErrorRaw()
  discard surrender(move(o))
  0

proc reopenConsole(stream: StdStream): uint32 =
  ## CONIN$ for stdin, CONOUT$ for the others, set as the std handle. 0 is
  ## success.
  let name = toWide(if stream == ssIn: "CONIN$" else: "CONOUT$")
  var made = adopt(createFile(addr name[0], GENERIC_READ or GENERIC_WRITE,
                              FILE_SHARE_READ or FILE_SHARE_WRITE, OPEN_EXISTING, NO_FLAGS))
  if made.isErr: return getLastErrorRaw()
  install(stream, made.get)

proc duplicateStd(parent: OpenedProcess; stream: StdStream; value: uint): uint32 =
  ## The parent's handle `value`, duplicated into this process and set as the
  ## std handle. 0 is success.
  var dup: WinFileHandle
  if duplicateForeignHandle(parent, value, addr dup, 0, DUPLICATE_SAME_ACCESS) == 0:
    return getLastErrorRaw()
  var made = adopt(dup)
  if made.isErr: return getLastErrorRaw()
  install(stream, made.get)

proc attachToParent*(r: Relaunch): Result[Attached, AttachFailure] =
  ## The attach, in the order of the module comment. A failure names the step
  ## and its Win32 error (an NTSTATUS already converted).
  if setConsoleCtrlHandler(nil, 1) == 0: return fail(asIgnoreCtrlC, getLastErrorRaw())
  # SeDebugPrivilege before the parent open: across accounts the open may need it
  # (fact o, unmeasured), and the child never opens the parent's token.
  let privileged = enableDebugPrivilege()
  var opened = adopt(openProcess(PROCESS_DUP_HANDLE or PROCESS_QUERY_LIMITED_INFORMATION or
                                 SYNCHRONIZE, 0, DWORD(r.parent.pid)))
  if opened.isErr:
    # a refusal without the privilege is its own step, so the parent's words name it
    let e = getLastErrorRaw()
    return fail(if privileged: asOpenParent else: asOpenParentNoDebug, e)
  let ppid = ownParentPid()
  if ppid.isErr: return fail(asCheckParentPid, ppid.error)
  if ppid.get != r.parent.pid: return fail(asCheckParentPid, 0)
  let created = createdOf(borrow(opened.get))
  if created.isErr: return fail(asCheckCreated, created.error)
  if created.get != r.parent.created: return fail(asCheckCreated, 0)
  let same = imageMatches(borrow(opened.get))
  if same.isErr: return fail(asCheckImage, same.error)
  if not same.get: return fail(asCheckImage, 0)
  if freeConsole() == 0: return fail(asFreeConsole, getLastErrorRaw())
  if attachConsole(DWORD(r.parent.pid)) == 0: return fail(asAttachConsole, getLastErrorRaw())
  if setConsoleCtrlHandler(breakHandler, 1) == 0: return fail(asIgnoreCtrlC, getLastErrorRaw())
  for stream in StdStream:
    let src = r.std[stream]
    case src.kind
    of sdConsole:
      let e = reopenConsole(stream)
      if e != 0: return fail(asReopenConsole, e)
    of sdParent:
      let e = duplicateStd(borrow(opened.get), stream, uint(src.value))
      if e != 0: return fail(asDuplicate, e)
    of sdAbsent:
      # the parent had no such stream: a value left over from before the
      # console switch must not stand for one
      if setStdHandle(stdIdOf(stream), nil) == 0: return fail(asDuplicate, getLastErrorRaw())
  # The parent's stop event (B4): SYNCHRONIZE alone, because the watcher only
  # waits on it (the child raises its own event, never the parent's), so a stray
  # SetEvent or ResetEvent on the duplicate fails instead of touching the
  # parent's. A relaunch always carries one; none (a hand-made header) leaves the
  # watcher with the parent's death alone, and a console value is no event.
  var stopOwned = default(Owned[EventHandle])
  case r.stop.kind
  of sdParent:
    var dup: EventHandle
    if duplicateForeignEvent(borrow(opened.get), uint(r.stop.value), addr dup, SYNCHRONIZE) == 0:
      return fail(asDuplicate, getLastErrorRaw())
    var made = adopt(dup)
    if made.isErr: return fail(asDuplicate, getLastErrorRaw())
    stopOwned = move(made.get)
  of sdAbsent: discard
  of sdConsole: return fail(asDuplicate, uint32(errInvalidParameter))
  let w = toWide(r.cwd)
  if setCurrentDirectoryW(addr w[0]) == 0: return fail(asSetCwd, getLastErrorRaw())
  # The compare is advisory and read last, so no failure of it can end the attach:
  # an own SID that cannot be read leaves the match unknown.
  let own = ownUserSid()
  let match = userMatch(r.parentSid, if own.isSome: own.get else: "")
  let account = if match == umOther: ownAccountName(own.get) else: ""
  ok(Attached(parent: move(opened.get), stop: move(stopOwned), pid: r.parent.pid,
              match: match, account: account))
