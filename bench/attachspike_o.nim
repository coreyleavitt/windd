## Included by attachspike.nim: the child of RFC-0009 s1-probe-o (facts o, p, k).
## `--probe-o <parent pid> <parent sid> <log> <dup handle> [<unc>]`
##   o  its own TokenUser and elevation, the parent's token before and after
##      SeDebugPrivilege is enabled (OpenProcessToken on the parent: denied or
##      not), OpenProcess on the parent for DUP_HANDLE|QUERY_LIMITED|SYNCHRONIZE
##      before and after, AttachConsole, DuplicateHandle of the parent's <dup handle>.
##   p  the same lines under Administrator protection, plus windd's own sudoState.
##   k  with <unc>: access to the UNC path as this (elevated) account, the account
##      WNetGetUserNameW names for it, whoami and `net use` as this logon session sees them.
## Every line goes to <log>; the console the child attaches to is the parent's.
## Never part of windd.

import std/osproc
from ../src/windd/elevation import sudoState

{.push stdcall, dynlib: "advapi32".}
proc LookupPrivilegeValueW(sys: pointer, name: WideCString, luid: ptr int64): int32 {.importc.}
proc AdjustTokenPrivileges(tok: Handle, disableAll: int32, newState: pointer, n: uint32,
                           prev: pointer, ret: pointer): int32 {.importc.}
{.pop.}
{.push stdcall, dynlib: "kernel32".}
proc LoadLibraryW(name: WideCString): Handle {.importc.}
proc GetProcAddress(m: Handle, name: cstring): pointer {.importc.}
{.pop.}

## mpr.dll is loaded when asked: a static import made the exe fail to start in the
## Windows container ("could not import: WNetGetUserNameW"), which its --version gate runs.
type WNetGetUserNameFn = proc (name: WideCString, user: ptr Utf16Char, len: ptr uint32): uint32 {.stdcall.}

proc wnetUserName(unc: string): string =
  let m = LoadLibraryW(newWideCString("mpr.dll"))
  if m == 0: return "mpr.dll not loadable err " & $GetLastError()
  let p = GetProcAddress(m, "WNetGetUserNameW")
  if p == nil: return "WNetGetUserNameW not found"
  var ub: array[512, Utf16Char]
  var ulen = ub.len.uint32
  let r = cast[WNetGetUserNameFn](p)(newWideCString(unc), addr ub[0], addr ulen)
  if r == 0: "[" & wstr(addr ub[0]) & "]" else: "err " & $r

type TokenPriv {.packed.} = object
  count: uint32
  luid: int64
  attrs: uint32

const
  oParentAccess = 0x40'u32 or 0x1000'u32 or 0x100000'u32  # DUP_HANDLE, QUERY_LIMITED, SYNCHRONIZE
  seEnabled = 2'u32
  backupSemantics = 0x02000000'u32

proc enableDebugPrivilege(): string =
  var tok: Handle
  if OpenProcessToken(GetCurrentProcess(), 0x28, addr tok) == 0:
    return "open-own-token-failed err=" & $GetLastError()
  var luid: int64
  if LookupPrivilegeValueW(nil, newWideCString("SeDebugPrivilege"), addr luid) == 0:
    discard CloseHandle(tok)
    return "lookup-failed err=" & $GetLastError()
  var tp = TokenPriv(count: 1, luid: luid, attrs: seEnabled)
  let r = AdjustTokenPrivileges(tok, 0, addr tp, 0, nil, nil)
  let e = GetLastError()
  discard CloseHandle(tok)
  "adjust=" & $r & " err=" & $e & " (err 0 = enabled, 1300 = the token does not hold it)"

proc openParentLine(ppid: uint32): string =
  ## OpenProcess with the three rights, then OpenProcessToken(TOKEN_QUERY) on a
  ## QUERY_LIMITED handle to the parent.
  let h = OpenProcess(oParentAccess, 0, ppid)
  result = "open=" & $(h != 0) & " err=" & $(if h == 0: GetLastError() else: 0'u32)
  if h != 0: discard CloseHandle(h)
  let q = OpenProcess(0x1000'u32, 0, ppid)
  if q == 0:
    result.add " | token: query-open-failed err=" & $GetLastError()
  else:
    result.add " | token: " & sidOf(q)
    discard CloseHandle(q)

proc oneLine(s: string): string =
  result = s.strip.replace("\r", "").replace("\n", " | ")

proc probeO(a: seq[string]): int =
  # a: --probe-o <ppid> <parent sid> <log> <dup handle> [<unc>]
  let ppid = parseUInt(a[1]).uint32
  var log = open(a[3], fmAppend)
  proc note(s: string) =
    log.writeLine s
    log.flushFile
  note "pid=" & $GetCurrentProcessId() & " ppid-arg=" & $ppid
  let own = sidOf(GetCurrentProcess())
  note "tokenuser=" & own
  note "parentsid-arg=" & a[2] & " equal-to-own=" & $(own.split(' ')[0] == a[2])
  try:
    note "whoami=" & oneLine(execProcess(getEnv("SystemRoot") / "System32" / "whoami.exe", args = ["/user", "/fo", "csv", "/nh"],
                                         options = {poUsePath, poStdErrToStdOut}))
  except CatchableError as e:
    note "whoami-failed " & e.msg
  note "sudostate=" & $sudoState() & " (windd's own sudoStateOf, as this process reads it)"
  if a.len > 5 and a[5].len > 0:
    let unc = a[5]
    let h = CreateFileW(newWideCString(unc), 0x80, 7, nil, openExisting, backupSemantics, 0)
    note "k: unc=" & unc & " open=" & $(h != invalid) & " err=" & $(if h == invalid: GetLastError() else: 0'u32)
    if h != invalid: discard CloseHandle(h)
    note "k: WNetGetUserName(" & unc & ")=" & wnetUserName(unc)
    try:
      note "k: net use (this logon session)=" & oneLine(execProcess(getEnv("SystemRoot") / "System32" / "net.exe", args = ["use"],
                                                                 options = {poUsePath, poStdErrToStdOut}))
    except CatchableError as e:
      note "k: net use failed " & e.msg
  note "parent-before-seDebug: " & openParentLine(ppid)
  note "seDebug: " & enableDebugPrivilege()
  note "parent-after-seDebug: " & openParentLine(ppid)
  note "free=" & $FreeConsole()
  let att = AttachConsole(ppid)
  note "attach=" & $att & " err=" & $(if att == 0: GetLastError() else: 0'u32)
  if att != 0:
    let co = CreateFileW(newWideCString("CONOUT$"), genericRW, shareRW, nil, openExisting, 0, 0)
    note "conout open=" & $(co != invalid) & " err=" & $(if co == invalid: GetLastError() else: 0'u32)
  let dupVal = parseBiggestInt(a[4])
  let parent = OpenProcess(processDupHandle, 0, ppid)
  if parent == 0:
    note "dup: openparent(DUP_HANDLE) failed err=" & $GetLastError()
  else:
    var h: Handle = invalid
    let ok = DuplicateHandle(parent, dupVal.Handle, GetCurrentProcess(), addr h, 0, 0, duplicateSameAccess)
    note "dup: DuplicateHandle(parent, " & $dupVal & ")=" & $ok & " err=" & $(if ok == 0: GetLastError() else: 0'u32)
    if ok != 0:
      let msg = "dup-ok-from-pid-" & $GetCurrentProcessId()
      var n: uint32
      let w = WriteFile(h, unsafeAddr msg[0], msg.len.uint32, addr n, nil)
      note "dup: WriteFile=" & $w & " wrote=" & $n & " err=" & $(if w == 0: GetLastError() else: 0'u32)
      discard CloseHandle(h)
    discard CloseHandle(parent)
  note "done"
  0
