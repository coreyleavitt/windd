## Where a handle, a path, the current directory and windd's own image live
## (RFC-0002 s3b): the calls. What an NT path means is openinfo's
## (`ntVolumeDevice`) and placepath's (a share that is this machine's own).

include "warnings.inc"

import std/options
import vendor/results
import openinfo, placepath, wide, win32, win32own

{.push raises: [].}

const maxGrows = 4

template readWide(initial: int; truncates: bool; call: untyped): Option[string] =
  ## The text a Win32 call that fills `wbuf` gives, the buffer grown and the call
  ## repeated while it did not fit. `call` is the call, taking `wbuf`, and
  ## returns the count in units: 0 is a failure; below the buffer's length is the
  ## text; otherwise it did not fit. Of what did not fit, the call reports the
  ## size needed with the NUL (GetFinalPathNameByHandleW, GetCurrentDirectoryW),
  ## or, when `truncates`, only that it cut the text (GetModuleFileNameW), so the
  ## buffer doubles.
  block:
    var wbuf {.inject.} = newSeq[uint16](initial)
    var found = none(string)
    for _ in 0 ..< maxGrows:
      let n = int(call)
      if n == 0: break
      if n < wbuf.len:
        found = some(fromWide(wbuf.toOpenArray(0, n - 1)))
        break
      wbuf = newSeq[uint16](max(if truncates: 0 else: n + 1, wbuf.len * 2))
    found

proc finalNtPath(h: WinFileHandle): Option[string] =
  ## GetFinalPathNameByHandleW with VOLUME_NAME_NT: `\Device\HarddiskVolumeN\...`,
  ## the path the handle resolves to after every link.
  readWide(512, false,
           getFinalPathNameByHandleW(h, addr wbuf[0], DWORD(wbuf.len),
                                     FILE_NAME_NORMALIZED or VOLUME_NAME_NT))

proc computerName(kind: DWORD): string =
  ## One of this machine's names (GetComputerNameExW), "" when the system does
  ## not give it: an empty name matches no server (`isLoopbackServer`).
  var wbuf = newSeq[uint16](256)
  for _ in 0 ..< maxGrows:
    var n = DWORD(wbuf.len)
    if getComputerNameExW(kind, addr wbuf[0], addr n) != 0:
      return fromWide(wbuf.toOpenArray(0, int(n) - 1))
    if int(n) <= wbuf.len: break          # a failure that is not "too short"
    wbuf = newSeq[uint16](int(n))
  ""

proc shareLocalPath(share: string): Option[string] =
  ## The local path a disk share of this machine exports (NetShareGetInfo level 2,
  ## which takes an administrator: any other answer is none).
  let name = toWide(share)
  var buf: pointer
  if netShareGetInfo(nil, addr name[0], 2, addr buf) != 0: return none(string)
  defer: discard netApiBufferFree(buf)
  let info = cast[ptr ShareInfo2](buf)
  if (info.kind and STYPE_MASK) != STYPE_DISKTREE or info.path == nil: return none(string)
  let units = cast[ptr UncheckedArray[uint16]](info.path)
  var n = 0
  while units[n] != 0: inc n
  if n == 0: return none(string)
  some(fromWide(units.toOpenArray(0, n - 1)))

proc placeOfPathIn(path: string; viaShare: bool): Place

proc placeOfNt(nt: string; viaShare: bool): Place =
  ## A file system object by its NT path. One through the redirector to this
  ## machine's own share is read from the local path the share exports (once:
  ## that path is a volume's, never another share's); a share it cannot resolve
  ## is unread, the guard refusing what it cannot place.
  let unc = uncOfNtPath(nt)
  if unc.isSome and viaShare and isLoopbackServer(unc.get.server, [computerName(ComputerNamePhysicalDnsHostname),
                                                 computerName(ComputerNamePhysicalNetBIOS)]):
    let local = shareLocalPath(unc.get.share)
    if local.isNone: return Place(kind: spUnread)
    return placeOfPathIn(localPathOf(local.get, unc.get.rest), false)
  let dev = ntVolumeDevice(nt)
  if dev.len == 0: Place(kind: spUnread) else: Place(kind: spFile, device: dev)

proc placeOfHandleIn(h: WinFileHandle; viaShare: bool): Place =
  let p = finalNtPath(h)
  if p.isNone: Place(kind: spUnread) else: placeOfNt(p.get, viaShare)

proc placeOfHandle*(h: WinFileHandle): Place =
  ## The volume device the open handle lives on; unread when the system does not
  ## say, or says a name with no device in it.
  placeOfHandleIn(h, true)

proc placeOfPathIn(path: string; viaShare: bool): Place =
  if path.len == 0: return Place(kind: spUnread)
  let w = toWide(path)
  var opened = adopt(createFile(addr w[0], NO_ACCESS,
                                FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE,
                                OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS))
  if opened.isErr: return Place(kind: spUnread)
  placeOfHandleIn(borrow(opened.get), viaShare)

proc placeOfPath*(path: string): Place =
  ## Where a path lives (a directory included): a zero-access open with backup
  ## semantics, then the handle's place. A failed open is unread.
  placeOfPathIn(path, true)

proc currentDirectoryPlace*(): Place =
  ## Where the process's current directory lives.
  let dir = readWide(260, false, getCurrentDirectoryW(DWORD(wbuf.len), addr wbuf[0]))
  if dir.isNone: Place(kind: spUnread) else: placeOfPath(dir.get)

proc imagePlace*(): Place =
  ## Where windd.exe's own image lives.
  let image = readWide(260, true, getModuleFileNameW(nil, addr wbuf[0], DWORD(wbuf.len)))
  if image.isNone: Place(kind: spUnread) else: placeOfPath(image.get)
