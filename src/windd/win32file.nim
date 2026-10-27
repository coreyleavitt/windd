## The Win32 file endpoint: unbuffered, sector-aligned, positional I/O.
## The I/O itself is win32io's.

import std/[options, strutils]
import alignedbuf, endpoint, nobuf, probe, trace, wide, win32, win32io

type
  TargetDisposition* = enum
    tdAlways      ## OPEN_ALWAYS: the default and conv=notrunc
    tdCreateNew   ## conv=excl: CREATE_NEW, an existing target fails
    tdExisting    ## conv=nocreat: OPEN_EXISTING, an absent target fails

  Win32File* = ref object of Endpoint
    fh: OsHandle
    spelling*: string    # the path as the caller gave it
    mode*: uint32        # raw FileModeInformation, read back from the kernel
    attrs*: uint32       # FileBasicInfo.FileAttributes
    buffered*: bool      # opened without FILE_FLAG_NO_BUFFERING (s19)
    bufferedWhy*: string # the refusal that caused it

when defined(winddNobufSeam):
  # Test-build seam (RFC-0001 s19): the release exe is not built with it. A
  # marker in the spelling makes this filesystem "refuse" unbuffered I/O the
  # way a redirector does, with ERROR_INVALID_PARAMETER: ".nobuf." refuses the
  # open, ".probefail." the probe, ".ioref." (s23) every I/O on an unbuffered
  # handle after a successful open, ".midfail." a transfer past offset 0,
  # ".flushfail." (s27) the final flush of a target.
  proc marked(spelling, marker: string): bool = marker in spelling

proc openOnce(path, spelling: string; role: Role; probedId: Option[ObjectId];
              disposition: TargetDisposition; writeThrough, buffered: bool;
              phase: var OpenPhase): Result[Win32File, WinddError] =
  ## `path` is the spelling layer's output. A target is opened with `disposition`
  ## (OPEN_ALWAYS by default) and never truncated, with write-through when
  ## asked; before it is trusted with a write, the handle is
  ## classified again, and must be the very file the probe saw.
  let w = toWide(path)
  let (access, share, createDisp) =
    if role == rSrc:
      (GENERIC_READ, FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE, OPEN_EXISTING)
    else:
      (GENERIC_READ or GENERIC_WRITE, FILE_SHARE_READ,
       case disposition
       of tdAlways: OPEN_ALWAYS
       of tdCreateNew: CREATE_NEW
       of tdExisting: OPEN_EXISTING)
  phase = phTransfer     # until a step below says it is a refusal we may absorb
  let flags = FILE_ATTRIBUTE_NORMAL or
              (if buffered: 0'u32 else: FILE_FLAG_NO_BUFFERING) or
              (if writeThrough: FILE_FLAG_WRITE_THROUGH else: 0'u32)
  var h = invalidHandleValue
  var seamCode = 0'u32
  when defined(winddNobufSeam):
    if not buffered and marked(spelling, ".nobuf."):
      seamCode = errorInvalidParameter
  if seamCode == 0:
    h = createFileW(addr w[0], access, share, nil, createDisp, flags, nil)
  if h == invalidHandleValue:
    let code = if seamCode != 0: seamCode else: getLastError()
    phase = phOpen
    if role == rDst and code == ERROR_ACCESS_DENIED:
      # Say what is wrong rather than "access denied", which suggests elevation.
      let attrs = getFileAttributesW(addr w[0])
      if attrs != 0xFFFFFFFF'u32 and (attrs and FILE_ATTRIBUTE_READONLY) != 0:
        return err(WinddError(op: opOpen, role: role, endpoint: spelling, code: code,
                              msg: "the file is read-only"))
    var e = win32Error(opOpen, role, 0, code, spelling)
    # A file endpoint never gets the elevation hint; the decision says so.
    if wantsElevationHint(code, false, processIsElevated):
      e.hint = elevationHint
    return err(e)
  let f = Win32File(fh: OsHandle(h: h), spelling: spelling, role: role, buffered: buffered)

  if role == rDst:
    let now = reclassify(h, spelling)
    if now.isErr:
      var e = now.error
      e.role = role
      return err(e)
    var changed = now.get.kind != okFile
    if not changed and probedId.isSome:
      let id = now.get.id
      changed = id.isNone or id.get.info.volumeSerialNumber != probedId.get.info.volumeSerialNumber or
                id.get.info.fileId != probedId.get.info.fileId
    if changed:
      return err(WinddError(kind: ekTargetChanged, op: opOpen, role: role))

  var storage: FileStorageInfo
  if getFileInformationByHandleEx(h, FileStorageInfoClass, addr storage,
                                  DWORD(sizeof storage)) == 0:
    return err(win32Error(opOpen, role, 0, getLastError(), spelling))
  var size: int64
  if getFileSizeEx(h, addr size) == 0:
    return err(win32Error(opOpen, role, 0, getLastError(), spelling))
  var basic: FileBasicInfo
  if getFileInformationByHandleEx(h, FileBasicInfoClass, addr basic,
                                  DWORD(sizeof basic)) == 0:
    return err(win32Error(opOpen, role, 0, getLastError(), spelling))
  let unit = int(storage.logicalBytesPerSector)
  if not buffered and (size > 0 or role == rDst):
    # The probe: one unit, aligned, at offset 0. Alignment is right by
    # construction here, so a failure is the filesystem's refusal and not a
    # windd bug.
    #  - size > 0 (a source, or a target with data): read the unit back. A
    #    file shorter than a unit gives a short read at EOF, which is the
    #    answer, not a failure. Reading writes nothing.
    #  - size == 0, target only (new or empty; a source of size 0 is never
    #    read, so it needs no probe): write one unit of zeros at offset 0,
    #    then setEof(0) on the same handle. The target was empty and is empty
    #    again, and this happens before planning and before any truncate the
    #    plan asks for, so nothing the user wanted is lost. If setEof(0)
    #    fails the target may be left non-empty, which is an open failure
    #    (exit 2) and never a silent success.
    let pbr = newAlignedBuf(unit)    # VirtualAlloc: zeroed
    if pbr.isErr:
      # phase stays phTransfer: not a refusal the buffered fallback may absorb.
      return err(win32Error(opOpen, role, 0, pbr.error, spelling,
                            "allocating the probe buffer"))
    let pb = pbr.get
    let probeWrite = size == 0
    let io = newWin32Io(if probeWrite: ioWrite else: ioRead, 0, unit, pb.data)
    var code = 0'u32
    when defined(winddNobufSeam):
      # Decided before any I/O, so a refused write probe leaves nothing behind.
      if marked(spelling, ".probefail.") or marked(spelling, ".ioref."):
        code = errorInvalidParameter
    if code == 0:
      startWin32Io(h, io)
      let r = finishWin32Io(h, role, spelling, io)
      if r.isErr: code = r.error.code
    if code != 0:
      phase = phProbe
      return err(win32Error(if probeWrite: opWrite else: opRead, role, 0, code, spelling))
    if probeWrite:
      var info = FileEndOfFileInfo(endOfFile: 0)
      if setFileInformationByHandle(h, FileEndOfFileInfoClass, addr info,
                                    DWORD(sizeof info)) == 0:
        return err(win32Error(opOpen, role, 0, getLastError(), spelling,
                              "could not restore the empty target after the write probe"))
  var iosb: IoStatusBlock
  var mode: uint32
  let status = ntQueryInformationFile(h, addr iosb, addr mode, uint32(sizeof mode),
                                      FileModeInformationClass)
  if status < 0:
    return err(WinddError(op: opOpen, role: role, endpoint: spelling, code: uint32(status),
                          msg: "NtQueryInformationFile failed (NTSTATUS 0x" &
                               toHex(uint32(status)) & ")"))

  # ReadFile and WriteFile take the length as a DWORD, so one call can move
  # at most 0xFFFFFFFF bytes; the largest multiple of the unit within that.
  f.geo = Geometry(length: some(size), unit: unit,
                   maxTransfer: int(0xFFFFFFFF'u32 div uint32(unit)) * unit)
  let id = fileId(h)
  f.identity = if id.isSome:
                 known(FileIdentity(volume: id.get.info.volumeSerialNumber,
                                    fileId: id.get.info.fileId,
                                    stream: streamName(h), source: id.get.source))
               else: unverifiable()
  f.caps = if role == rSrc: {cRead} else: {cRead, cWrite, cResize}
  f.mode = mode
  f.attrs = basic.fileAttributes
  ok(f)

proc openFile*(path, spelling: string; role: Role;
               probedId = none(ObjectId);
               disposition = tdAlways; writeThrough = false;
               allowFallback = true): Result[Win32File, WinddError] =
  ## Unbuffered first. Only a refusal at the open or at the open-time probe,
  ## with the codes `fallsBack` accepts, reopens the same file buffered; any
  ## other failure is the caller's.
  var phase: OpenPhase
  let first = openOnce(path, spelling, role, probedId, disposition, writeThrough,
                       false, phase)
  if first.isOk or not fallsBack(first.error.code, phase):
    return first
  if not allowFallback:
    # iflag=direct / oflag=direct: the refusal is the answer (GNU fails an
    # O_DIRECT open the filesystem refuses). Nothing was written.
    var e = first.error
    e.op = opOpen
    e.endpoint = spelling
    e.msg = directRefusal(role, e.msg)
    return err(e)
  # The probe failed after the open created or found the file: reopen it as
  # it now is, whatever disposition asked for.
  let again = if phase == phProbe: tdExisting else: disposition
  let second = openOnce(path, spelling, role, probedId, again, writeThrough, true, phase)
  if second.isErr: return second
  let f = second.get
  f.bufferedWhy = first.error.msg
  ok(f)

method newIo*(e: Win32File; kind: IoKind; off: int64; len: int;
              buf: ptr UncheckedArray[byte]): Io =
  newWin32Io(kind, off, len, buf)

method start*(e: Win32File; io: Io) =
  startWin32Io(e.fh.h, io)

method finish*(e: Win32File; io: Io): Result[int, WinddError] =
  when defined(winddNobufSeam):
    # A transfer (not the open or the probe) refused with 87 after the first
    # one: the shape of an alignment bug, which must stay exit 3.
    # A redirector that accepts the unbuffered open and refuses the I/O
    # (s23): the probe and every transfer on an unbuffered handle give 87.
    if not e.buffered and marked(e.spelling, ".ioref."):
      return IoResult.err(win32Error(if io.kind == ioRead: opRead else: opWrite,
                                     e.role, io.off, errorInvalidParameter, e.spelling))
    if io.off > 0 and marked(e.spelling, ".midfail."):
      return IoResult.err(win32Error(if io.kind == ioRead: opRead else: opWrite,
                                     e.role, io.off, errorInvalidParameter, e.spelling))
  finishWin32Io(e.fh.h, e.role, e.spelling, io)

method setEof*(e: Win32File; n: int64): Result[void, WinddError] =
  var info = FileEndOfFileInfo(endOfFile: n)
  if setFileInformationByHandle(e.fh.h, FileEndOfFileInfoClass, addr info,
                                DWORD(sizeof info)) == 0:
    return VoidResult.err(win32Error(opSetEof, e.role, n, getLastError(), e.spelling))
  VoidResult.ok()

method flush*(e: Win32File): Result[void, WinddError] =
  when defined(winddNobufSeam):
    # ".flushfail." (s27): FlushFileBuffers failing as it does on a device that
    # cannot commit its cache, ERROR_IO_DEVICE (1117). Nothing is traced.
    if e.role == rDst and marked(e.spelling, ".flushfail."):
      return VoidResult.err(win32Error(opFlush, e.role, 0, 1117'u32, e.spelling))
  if flushFileBuffers(e.fh.h) == 0:
    return VoidResult.err(win32Error(opFlush, e.role, 0, getLastError(), e.spelling))
  trace(flushLine(e.role))     # only after FlushFileBuffers succeeded
  VoidResult.ok()
