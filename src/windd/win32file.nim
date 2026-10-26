## The Win32 file endpoint: unbuffered, sector-aligned, positional I/O.
##
## Handles are synchronous; the OVERLAPPED passed to ReadFile/WriteFile only
## carries the offset. It lives in Win32Io so the same adapter can serve an
## overlapped executor later.

import std/[options, strutils]
import endpoint, probe, wide, win32

type
  FileHandle = object
    h: Handle

  Win32File* = ref object of Endpoint
    fh: FileHandle
    spelling*: string    # the path as the caller gave it
    mode*: uint32        # raw FileModeInformation, read back from the kernel
    attrs*: uint32       # FileBasicInfo.FileAttributes

  Win32Io = ref object of Io
    ov: Overlapped
    startCode: DWORD     # 0, or the Win32 error ReadFile/WriteFile failed with

proc `=destroy`(f: FileHandle) =
  if f.h != nil and f.h != invalidHandleValue:
    discard closeHandle(f.h)

proc `=copy`(dst: var FileHandle; src: FileHandle) {.error.}

proc win32Error(op: IoOp; role: Role; offset: int64; code: DWORD;
                context = ""): WinddError =
  let text = messageFor(code)
  WinddError(op: op, role: role, offset: offset, code: code,
             msg: if context.len > 0: context & ": " & text else: text)

proc openFile*(path, spelling: string; role: Role;
               probedId = none(FileIdInfo)): Result[Win32File, WinddError] =
  ## `path` is the spelling layer's output. A target is opened OPEN_ALWAYS and
  ## never truncated; before it is trusted with a write, the handle is
  ## classified again, and must be the very file the probe saw.
  let w = toWide(path)
  let (access, share, disposition) =
    if role == rSrc:
      (GENERIC_READ, FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE, OPEN_EXISTING)
    else:
      (GENERIC_READ or GENERIC_WRITE, FILE_SHARE_READ, OPEN_ALWAYS)
  let h = createFileW(addr w[0], access, share, nil, disposition,
                      FILE_ATTRIBUTE_NORMAL or FILE_FLAG_NO_BUFFERING, nil)
  if h == invalidHandleValue:
    return err(win32Error(opOpen, role, 0, getLastError(), spelling))
  let f = Win32File(fh: FileHandle(h: h), spelling: spelling, role: role)

  if role == rDst:
    let now = reclassify(h, spelling)
    if now.isErr:
      var e = now.error
      e.role = role
      return err(e)
    var changed = now.get.kind != okFile
    if not changed and probedId.isSome:
      let id = now.get.id
      changed = id.isNone or id.get.volumeSerialNumber != probedId.get.volumeSerialNumber or
                id.get.fileId != probedId.get.fileId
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
    return err(WinddError(op: opOpen, role: role, code: uint32(status),
                          msg: spelling & ": NtQueryInformationFile failed (NTSTATUS 0x" &
                               toHex(uint32(status)) & ")"))

  let unit = int(storage.logicalBytesPerSector)
  # ReadFile and WriteFile take the length as a DWORD, so one call can move
  # at most 0xFFFFFFFF bytes; the largest multiple of the unit within that.
  f.geo = Geometry(length: some(size), unit: unit,
                   maxTransfer: int(0xFFFFFFFF'u32 div uint32(unit)) * unit)
  f.caps = if role == rSrc: {cRead} else: {cRead, cWrite, cResize}
  f.mode = mode
  f.attrs = basic.fileAttributes
  ok(f)

method newIo*(e: Win32File; kind: IoKind; off: int64; len: int;
              buf: ptr UncheckedArray[byte]): Io =
  Win32Io(off: off, len: len, buf: buf, kind: kind,
          ov: Overlapped(offset: uint32(off and 0xFFFFFFFF'i64),
                         offsetHigh: uint32(off shr 32)))

method start*(e: Win32File; io: Io) =
  let w = Win32Io(io)
  let done =
    if io.kind == ioRead:
      readFile(e.fh.h, io.buf, DWORD(io.len), nil, addr w.ov)
    else:
      writeFile(e.fh.h, io.buf, DWORD(io.len), nil, addr w.ov)
  if done == 0:
    let code = getLastError()
    if code != ERROR_IO_PENDING:
      w.startCode = code

method finish*(e: Win32File; io: Io): Result[int, WinddError] =
  let w = Win32Io(io)
  var code = w.startCode
  var n: DWORD
  if code == 0:
    if getOverlappedResult(e.fh.h, addr w.ov, addr n, 1) == 0:
      code = getLastError()
  if code == ERROR_HANDLE_EOF:
    return IoResult.ok(0)
  if code != 0:
    let op = if io.kind == ioRead: opRead else: opWrite
    return IoResult.err(win32Error(op, e.role, io.off, code))
  IoResult.ok(int(n))

method setEof*(e: Win32File; n: int64): Result[void, WinddError] =
  var info = FileEndOfFileInfo(endOfFile: n)
  if setFileInformationByHandle(e.fh.h, FileEndOfFileInfoClass, addr info,
                                DWORD(sizeof info)) == 0:
    return VoidResult.err(win32Error(opSetEof, e.role, n, getLastError()))
  VoidResult.ok()
