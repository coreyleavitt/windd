## The Win32 file endpoint: unbuffered, sector-aligned, positional I/O.
## The I/O itself is win32io's.

import std/[options, strutils]
import endpoint, probe, wide, win32, win32io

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

proc openFile*(path, spelling: string; role: Role;
               probedId = none(ObjectId);
               disposition = tdAlways; writeThrough = false): Result[Win32File, WinddError] =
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
  let h = createFileW(addr w[0], access, share, nil, createDisp,
                      FILE_ATTRIBUTE_NORMAL or FILE_FLAG_NO_BUFFERING or
                      (if writeThrough: FILE_FLAG_WRITE_THROUGH else: 0'u32), nil)
  if h == invalidHandleValue:
    let code = getLastError()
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
  let f =Win32File(fh: OsHandle(h: h), spelling: spelling, role: role)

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
      return err(WinddError(op: opOpen, role: role, msg: targetChangedMsg))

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
  var iosb: IoStatusBlock
  var mode: uint32
  let status = ntQueryInformationFile(h, addr iosb, addr mode, uint32(sizeof mode),
                                      FileModeInformationClass)
  if status < 0:
    return err(WinddError(op: opOpen, role: role, endpoint: spelling, code: uint32(status),
                          msg: "NtQueryInformationFile failed (NTSTATUS 0x" &
                               toHex(uint32(status)) & ")"))

  let unit = int(storage.logicalBytesPerSector)
  # ReadFile and WriteFile take the length as a DWORD, so one call can move
  # at most 0xFFFFFFFF bytes; the largest multiple of the unit within that.
  f.geo = Geometry(length: some(size), unit: unit,
                   maxTransfer: int(0xFFFFFFFF'u32 div uint32(unit)) * unit)
  let id = fileId(h)
  if id.isSome:
    f.geo.identity = some(FileIdentity(volume: id.get.info.volumeSerialNumber,
                                       fileId: id.get.info.fileId,
                                       stream: streamName(h), source: id.get.source))
  f.caps = if role == rSrc: {cRead} else: {cRead, cWrite, cResize}
  f.mode = mode
  f.attrs = basic.fileAttributes
  ok(f)

method newIo*(e: Win32File; kind: IoKind; off: int64; len: int;
              buf: ptr UncheckedArray[byte]): Io =
  newWin32Io(kind, off, len, buf)

method start*(e: Win32File; io: Io) =
  startWin32Io(e.fh.h, io)

method finish*(e: Win32File; io: Io): Result[int, WinddError] =
  finishWin32Io(e.fh.h, e.role, e.spelling, io)

method setEof*(e: Win32File; n: int64): Result[void, WinddError] =
  var info = FileEndOfFileInfo(endOfFile: n)
  if setFileInformationByHandle(e.fh.h, FileEndOfFileInfoClass, addr info,
                                DWORD(sizeof info)) == 0:
    return VoidResult.err(win32Error(opSetEof, e.role, n, getLastError(), e.spelling))
  VoidResult.ok()

method flush*(e: Win32File): Result[void, WinddError] =
  if flushFileBuffers(e.fh.h) == 0:
    return VoidResult.err(win32Error(opFlush, e.role, 0, getLastError(), e.spelling))
  VoidResult.ok()
