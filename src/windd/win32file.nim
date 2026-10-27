## The Win32 file endpoint: unbuffered, sector-aligned, positional I/O.
## The I/O itself is win32io's.

import std/options
when defined(winddNobufSeam):
  import std/strutils
import alignedbuf, devdesc, endpoint, nobuf, probe, wide, win32, win32error,
       win32handle, win32io

type
  TargetDisposition* = enum
    tdAlways      ## OPEN_ALWAYS: the default and conv=notrunc
    tdCreateNew   ## conv=excl: CREATE_NEW, an existing target fails
    tdExisting    ## conv=nocreat: OPEN_EXISTING, an absent target fails

  Win32File* = ref object of Endpoint
    fh: OsHandle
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
  # ".flushfail." (s27) the final flush of a target, ".unitfail." the
  # FileStorageInfo query (a redirector rejecting the class: 87), ".unitzero."
  # a reported logical sector size of 0.
  proc marked(spelling, marker: string): bool = marker in spelling

const bufferedUnit = 512
  ## The unit of a buffered handle whose filesystem gave no usable one. A
  ## buffered handle has no alignment requirement (RFC-0001 Endpoints, "Files":
  ## the unit is the handle's logical sector size, which only unbuffered I/O
  ## makes load-bearing), so the value is a convention, and 512 is the one that
  ## keeps bs= / --transfer-size= multiples, the merge arithmetic and the
  ## `unit=` trace field the same as for every other endpoint: the smallest
  ## logical sector any device reports, and a power of two.

proc fileUnit(h: Handle; role: Role; spelling: string): Result[int, WinddError] =
  ## FileStorageInfo.LogicalBytesPerSector, validated like a device's unit
  ## (`isUnit`: a power of two from 512 to 64 KiB). A filesystem that rejects
  ## the query class, or reports a size no I/O could be aligned to, has given
  ## no usable unit; the error carries a code `fallsBack` accepts, since that
  ## is a refusal of the unbuffered path and not a windd bug.
  var storage: FileStorageInfo
  var code = 0'u32
  when defined(winddNobufSeam):
    if marked(spelling, ".unitfail."): code = errorInvalidParameter
  if code == 0 and getFileInformationByHandleEx(h, FileStorageInfoClass, addr storage,
                                                DWORD(sizeof storage)) == 0:
    code = getLastError()
  if code != 0:
    return err(win32Error(opOpen, role, 0, code, spelling, "querying the sector size"))
  when defined(winddNobufSeam):
    if marked(spelling, ".unitzero."): storage.logicalBytesPerSector = 0
  if not isUnit(storage.logicalBytesPerSector):
    return err(WinddError(op: opOpen, role: role, endpoint: spelling,
                          code: errorInvalidParameter,
                          msg: "the file system reported an unusable sector size (" &
                               $storage.logicalBytesPerSector & ")"))
  ok(int(storage.logicalBytesPerSector))

type
  OpenFailure = object
    ## A failed open step: the error, and the phase it happened in, which is
    ## what `fallsBack` needs to tell a filesystem's refusal of unbuffered I/O
    ## from a failure the buffered reopen would meet again.
    err: WinddError
    phase: OpenPhase

  OpenStep[T] = Result[T, OpenFailure]

proc refusal(e: WinddError; phase: OpenPhase): OpenFailure =
  OpenFailure(err: e, phase: phase)

proc fatal(e: WinddError): OpenFailure =
  ## Not a refusal of unbuffered I/O: phTransfer is never absorbed.
  OpenFailure(err: e, phase: phTransfer)

proc openHandle(path, spelling: string; role: Role; disposition: TargetDisposition;
                writeThrough, buffered: bool): OpenStep[Handle] =
  ## Step 1: CreateFileW. A target is opened with `disposition` (OPEN_ALWAYS by
  ## default) and never truncated, with write-through when asked. A failure is
  ## phOpen: the only step whose failure the filesystem's refusal can be.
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
  if h != invalidHandleValue:
    return ok(h)
  let code = if seamCode != 0: seamCode else: getLastError()
  if role == rDst and code == ERROR_ACCESS_DENIED:
    # Say what is wrong rather than "access denied", which suggests elevation.
    let attrs = getFileAttributesW(addr w[0])
    if attrs != 0xFFFFFFFF'u32 and (attrs and FILE_ATTRIBUTE_READONLY) != 0:
      return err(refusal(WinddError(op: opOpen, role: role, endpoint: spelling,
                                    code: code, msg: "the file is read-only"), phOpen))
  err(refusal(openFailure(role, spelling, code, deviceEndpoint = false), phOpen))

proc verifyIsFile(h: Handle; role: Role): OpenStep[void] =
  ## Step 2, targets: the handle about to be trusted with a write is classified
  ## again, and must still be a file.
  let now = reclassify(h)
  if now.isErr:
    var e = now.error
    e.role = role
    return err(fatal(e))
  if now.get.kind != okFile:
    return err(fatal(WinddError(kind: ekTargetChanged, op: opOpen, role: role)))
  ok()

proc readInfo(h: Handle; role: Role; spelling: string): OpenStep[HandleInfo] =
  ## Step 3: size, attributes, mode and identity, each asked once. They do not
  ## depend on how the handle buffers, so a failure is a plain open failure the
  ## buffered reopen would meet again.
  let info = queryHandleInfo(h, role, spelling, hkFileObject)
  if info.isErr: return err(fatal(info.error))
  ok(info.get)

proc verifyProbedFile(hi: HandleInfo; role: Role;
                      probedId: Option[FileIdentity]): OpenStep[void] =
  ## Step 4, targets: "the very file the probe saw": sameFile, not exact
  ## equality. The probe and the handle are two opens of one path, but a
  ## provider may answer the identity query differently for them (FileIdInfo
  ## for one, the 64-bit index for the other); sameFile is exact for ids of one
  ## source and compares only what both sources can say across sources, and it
  ## includes the stream.
  if probedId.isSome and
     (hi.identity.kind != idKnown or not sameFile(hi.identity.file, probedId.get)):
    return err(fatal(WinddError(kind: ekTargetChanged, op: opOpen, role: role)))
  ok()

proc chooseUnit(h: Handle; role: Role; spelling: string;
                buffered: bool): OpenStep[int] =
  ## Step 5: the handle's unit. No usable one means the unbuffered path cannot
  ## be established on this filesystem: the same class of refusal as a failed
  ## open or probe, so the buffered reopen may absorb it (the file exists now;
  ## phProbe reopens it as it is). A buffered handle needs no alignment, so it
  ## does not depend on the query that failed, and bufferedUnit stands.
  let q = fileUnit(h, role, spelling)
  if q.isOk: return ok(q.get)
  if buffered: return ok(bufferedUnit)
  err(refusal(q.error, phProbe))

proc probeUnbuffered(h: Handle; role: Role; spelling: string; size: int64;
                     unit: int): OpenStep[void] =
  ## Step 6: one unit, aligned, at offset 0. Alignment is right by construction
  ## here, so a failure is the filesystem's refusal and not a windd bug.
  ##  - size > 0 (a source, or a target with data): read the unit back. A
  ##    file shorter than a unit gives a short read at EOF, which is the
  ##    answer, not a failure. Reading writes nothing.
  ##  - size == 0, target only (new or empty; a source of size 0 is never
  ##    read, so it needs no probe): write one unit of zeros at offset 0,
  ##    then setEof(0) on the same handle. The target was empty and is empty
  ##    again, and this happens before planning and before any truncate the
  ##    plan asks for, so nothing the user wanted is lost (its modification
  ##    time may change). If setEof(0) fails the target may be left non-empty,
  ##    which is an open failure (exit 2) and never a silent success.
  let pbr = newAlignedBuf(unit)    # VirtualAlloc: zeroed
  if pbr.isErr:
    return err(fatal(win32Error(opOpen, role, 0, pbr.error, spelling,
                                "allocating the probe buffer")))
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
    return err(refusal(win32Error(if probeWrite: opWrite else: opRead, role, 0, code,
                                  spelling), phProbe))
  if probeWrite:
    var eof = FileEndOfFileInfo(endOfFile: 0)
    if setFileInformationByHandle(h, FileEndOfFileInfoClass, addr eof,
                                  DWORD(sizeof eof)) == 0:
      return err(fatal(win32Error(opOpen, role, 0, getLastError(), spelling,
                                  "could not restore the empty target after the write probe")))
  ok()

proc openOnce(path, spelling: string; role: Role; probedId: Option[FileIdentity];
              disposition: TargetDisposition; writeThrough, buffered: bool):
             OpenStep[Win32File] =
  ## The steps above, in order. The handle is owned by the endpoint from the
  ## moment it exists, so any step's failure closes it.
  let h = ?openHandle(path, spelling, role, disposition, writeThrough, buffered)
  let f = Win32File(fh: OsHandle(h: h), spelling: spelling, role: role,
                    buffered: buffered)
  if role == rDst: ? verifyIsFile(h, role)
  let hi = ?readInfo(h, role, spelling)
  if role == rDst: ? verifyProbedFile(hi, role, probedId)
  let size = hi.size.get
  let unit = ?chooseUnit(h, role, spelling, buffered)
  if not buffered and (size > 0 or role == rDst):
    ? probeUnbuffered(h, role, spelling, size, unit)
  # ReadFile and WriteFile take the length as a DWORD, so one call can move
  # at most 0xFFFFFFFF bytes; the largest multiple of the unit within that.
  f.geo = Geometry(length: some(size), unit: unit,
                   maxTransfer: int(0xFFFFFFFF'u32 div uint32(unit)) * unit)
  f.identity = hi.identity
  f.caps = if role == rSrc: {cRead} else: {cRead, cWrite, cResize}
  f.mode = hi.mode
  f.attrs = hi.attrs
  ok(f)

proc openFile*(path, spelling: string; role: Role;
               probedId = none(FileIdentity);
               disposition = tdAlways; writeThrough = false;
               allowFallback = true): Result[Win32File, WinddError] =
  ## Unbuffered first. Only a refusal at the open or at the open-time probe,
  ## with the codes `fallsBack` accepts, reopens the same file buffered; any
  ## other failure is the caller's.
  let first = openOnce(path, spelling, role, probedId, disposition, writeThrough, false)
  if first.isOk: return ok(first.get)
  let refused = first.error
  if not fallsBack(refused.err.code, refused.phase):
    return err(refused.err)
  if not allowFallback:
    # iflag=direct / oflag=direct: the refusal is the answer (GNU fails an
    # O_DIRECT open the filesystem refuses). Nothing was written.
    var e = refused.err
    e.op = opOpen
    e.endpoint = spelling
    e.msg = directRefusal(role, e.msg)
    return err(e)
  # The probe failed after the open created or found the file: reopen it as
  # it now is, whatever disposition asked for.
  let again = if refused.phase == phProbe: tdExisting else: disposition
  let second = openOnce(path, spelling, role, probedId, again, writeThrough, true)
  if second.isErr: return err(second.error.err)
  let f = second.get
  f.bufferedWhy = refused.err.msg
  ok(f)

method describe*(e: Win32File): OpenInfo =
  result = baseInfo(e, ekFile)
  result.mode = e.mode
  result.attrs = e.attrs
  result.buffered = e.buffered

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
    # cannot commit its cache, ERROR_IO_DEVICE (1117).
    if e.role == rDst and marked(e.spelling, ".flushfail."):
      return VoidResult.err(win32Error(opFlush, e.role, 0, 1117'u32, e.spelling))
  if flushFileBuffers(e.fh.h) == 0:
    return VoidResult.err(win32Error(opFlush, e.role, 0, getLastError(), e.spelling))
  VoidResult.ok()
