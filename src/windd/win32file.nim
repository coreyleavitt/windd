## The Win32 file endpoint: unbuffered, sector-aligned, positional I/O.
## The I/O itself is win32io's.

import std/options
import alignedbuf, devdesc, endpoint, interrupt, nobuf, probe, stop, wide, win32, win32error,
       win32handle, win32io

type
  TargetDisposition* = enum
    tdAlways      ## OPEN_ALWAYS: the default and conv=notrunc
    tdCreateNew   ## conv=excl: CREATE_NEW, an existing target fails
    tdExisting    ## conv=nocreat: OPEN_EXISTING, an absent target fails

  Win32File* = ref object of OverlappedEndpoint
    mode*: uint32        # raw FileModeInformation, read back from the kernel
    attrs*: uint32       # FileBasicInfo.FileAttributes
    buffered*: bool      # opened without FILE_FLAG_NO_BUFFERING (s19)
    bufferedWhy*: string # the refusal that caused it

  OpenHooks* = object
    ## The three places where the filesystem can answer an open in a way the
    ## real calls cannot be made to in a test (a redirector that refuses
    ## FILE_FLAG_NO_BUFFERING, one that rejects the sector-size class). Each
    ## returns 0 to let the real call proceed, or the Win32 error code the
    ## filesystem "gave". `realHooks` is the only production value; the test
    ## build's faults.nim builds the others. Faults that happen after the open
    ## are not here: they decorate the finished endpoint.
    refuseOpen*: proc (spelling: string): uint32
      ## Before an unbuffered CreateFileW (a buffered open is never refused).
    refuseProbe*: proc (spelling: string): uint32
      ## Before the unbuffered probe's I/O, which happens before the endpoint
      ## exists and so cannot be a decorated I/O.
    storage*: proc (spelling: string; h: Handle; storage: var FileStorageInfo): uint32
      ## The FileStorageInfo query and the size it reports.
    beforeOpen*: proc (spelling: string; role: Role)
      ## Called immediately before each CreateFileW of a data handle: the
      ## window between the probe and the open, so a test can make the
      ## filesystem change in it deterministically.

proc realHooks*(): OpenHooks =
  OpenHooks(
    refuseOpen: proc (spelling: string): uint32 = 0,
    refuseProbe: proc (spelling: string): uint32 = 0,
    storage: proc (spelling: string; h: Handle; storage: var FileStorageInfo): uint32 =
      if getFileInformationByHandleEx(h, FileStorageInfoClass, addr storage,
                                      DWORD(sizeof storage)) == 0:
        getLastError()
      else: 0'u32,
    beforeOpen: proc (spelling: string; role: Role) = discard)

const bufferedUnit = 512
  ## The unit of a buffered handle whose filesystem gave no usable one. A
  ## buffered handle has no alignment requirement (RFC-0001 Endpoints, "Files":
  ## the unit is the handle's logical sector size, which only unbuffered I/O
  ## makes load-bearing), so the value is a convention, and 512 is the one that
  ## keeps bs= / --transfer-size= multiples, the merge arithmetic and the
  ## `unit=` trace field the same as for every other endpoint: the smallest
  ## logical sector any device reports, and a power of two.

proc fileUnit(h: Handle; role: Role; spelling: string;
              hooks: OpenHooks): Result[int, WinddError] =
  ## FileStorageInfo.LogicalBytesPerSector, validated like a device's unit
  ## (`isUnit`: a power of two from 512 to 64 KiB). A filesystem that rejects
  ## the query class, or reports a size no I/O could be aligned to, has given
  ## no usable unit; the error carries a code `fallsBack` accepts, since that
  ## is a refusal of the unbuffered path and not a windd bug.
  var storage: FileStorageInfo
  let code = hooks.storage(spelling, h, storage)
  if code != 0:
    return err(win32Error(opOpen, role, 0, code, spelling, "querying the sector size"))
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
    opened: Probed
      ## What the handle that failed was, once it had been read: the pin for a
      ## reopen of what this run created (kind okFile; id none while unread).

  OpenStep[T] = Result[T, OpenFailure]

proc refusal(e: WinddError; phase: OpenPhase): OpenFailure =
  OpenFailure(err: e, phase: phase)

proc fatal(e: WinddError): OpenFailure =
  ## Not a refusal of unbuffered I/O: phTransfer is never absorbed.
  OpenFailure(err: e, phase: phTransfer)

proc changed(role: Role; why = ""): OpenFailure =
  ## The target is not what the probe saw: a refusal, nothing was written.
  fatal(WinddError(kind: ekTargetChanged, op: opOpen, role: role, msg: why))

proc openHandle(path, spelling: string; role: Role; probed: Probed;
                disposition: TargetDisposition;
                writeThrough, buffered: bool; hooks: OpenHooks): OpenStep[Handle] =
  ## Step 1: CreateFileW. A target is never truncated, with write-through when
  ## asked, and is opened as the probe saw it: a target the probe found absent
  ## is created (CREATE_NEW, so anything that has appeared since is refused,
  ## not adopted or written through), and one it found as a file is opened as
  ## it is (OPEN_EXISTING, so a deletion since is refused, not undone).
  ## `disposition` only adds conv=excl and conv=nocreat to that. A failure is
  ## phOpen: the only step whose failure the filesystem's refusal can be.
  let w = toWide(path)
  let probedAbsent = probed.kind == okAbsent
  let (access, share, createDisp) =
    if role == rSrc:
      (GENERIC_READ, FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE, OPEN_EXISTING)
    else:
      (GENERIC_READ or GENERIC_WRITE, FILE_SHARE_READ,
       case disposition
       of tdAlways: (if probedAbsent: CREATE_NEW else: OPEN_EXISTING)
       of tdCreateNew: CREATE_NEW
       of tdExisting: OPEN_EXISTING)
  # A creating open must not follow a reparse point at the leaf: CREATE_NEW
  # through a dangling symlink would create its target. With the flag the name
  # itself collides, which is the answer (the probe saw nothing there).
  let createOnly = role == rDst and createDisp == CREATE_NEW
  let flags = FILE_ATTRIBUTE_NORMAL or FILE_FLAG_OVERLAPPED or
              (if createOnly: FILE_FLAG_OPEN_REPARSE_POINT else: 0'u32) or
              (if buffered: 0'u32 else: FILE_FLAG_NO_BUFFERING) or
              (if writeThrough: FILE_FLAG_WRITE_THROUGH else: 0'u32)
  var h = invalidHandleValue
  hooks.beforeOpen(spelling, role)
  let refused = if buffered: 0'u32 else: hooks.refuseOpen(spelling)
  if refused == 0:
    h = createFileW(addr w[0], access, share, nil, createDisp, flags, nil)
  if h != invalidHandleValue:
    return ok(h)
  let code = if refused != 0: refused else: getLastError()
  if role == rDst and refused == 0:
    # Whatever code a leaf that was absent at the probe and is not now gives
    # (a directory or junction refuses a create with access denied, a file or
    # a symlink with "exists"), its being there is the answer.
    if probedAbsent and (code in [ERROR_FILE_EXISTS, ERROR_ALREADY_EXISTS] or
                         getFileAttributesW(addr w[0]) != 0xFFFFFFFF'u32):
      return err(changed(role))
    if not probedAbsent and code in [ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND]:
      return err(changed(role))
  if role == rDst and code == ERROR_ACCESS_DENIED:
    # Say what is wrong rather than "access denied", which suggests elevation.
    let attrs = getFileAttributesW(addr w[0])
    if attrs != 0xFFFFFFFF'u32 and (attrs and FILE_ATTRIBUTE_READONLY) != 0:
      return err(refusal(WinddError(op: opOpen, role: role, endpoint: spelling,
                                    code: code, msg: "the file is read-only"), phOpen))
  err(refusal(openFailure(role, spelling, code, deviceEndpoint = false), phOpen))

proc verifyIsFile(h: Handle; role: Role; stop: StopSignal): OpenStep[void] =
  ## Step 2, targets: the handle about to be trusted with a write is classified
  ## again, and must still be a file.
  let now = reclassify(h, role, stop)
  if now.isErr: return err(fatal(now.error))
  if now.get.kind != okFile:
    return err(changed(role))
  ok()

proc readInfo(h: Handle; role: Role; spelling: string;
              stop: StopSignal): OpenStep[HandleInfo] =
  ## Step 3: size, attributes, mode and identity, each asked once. They do not
  ## depend on how the handle buffers, so a failure is a plain open failure the
  ## buffered reopen would meet again.
  let info = queryHandleInfo(h, role, spelling, hkFileObject, stop)
  if info.isErr: return err(fatal(info.error))
  ok(info.get)

proc verifyProbedFile(hi: HandleInfo; role: Role; probed: Probed): OpenStep[void] =
  ## Step 4, targets that existed: "the very file the probe saw": sameFile, not
  ## exact equality. The probe and the handle are two opens of one path, but a
  ## provider may answer the identity query differently for them (FileIdInfo
  ## for one, the 64-bit index for the other); sameFile is exact for ids of one
  ## source and compares only what both sources can say across sources, and it
  ## includes the stream. A probe that saw a file but could not identify it
  ## pins nothing, so the target is refused rather than trusted. The leaf must
  ## also not have become a reparse point the probe did not see.
  if probed.id.isNone:
    return err(changed(role, "the probe could not read the file's identity, " &
                             "so it cannot be checked to be the file the probe saw"))
  if hi.identity.kind != idKnown or not sameFile(hi.identity.file, probed.id.get):
    return err(changed(role))
  if (hi.attrs and FILE_ATTRIBUTE_REPARSE_POINT) != 0 and
     (probed.attrs and FILE_ATTRIBUTE_REPARSE_POINT) == 0:
    return err(changed(role, "the file is now a reparse point"))
  ok()

proc chooseUnit(h: Handle; role: Role; spelling: string;
                buffered: bool; hooks: OpenHooks): OpenStep[int] =
  ## Step 5: the handle's unit. No usable one means the unbuffered path cannot
  ## be established on this filesystem: the same class of refusal as a failed
  ## open or probe, so the buffered reopen may absorb it (the file exists now;
  ## phProbe reopens it as it is). A buffered handle needs no alignment, so it
  ## does not depend on the query that failed, and bufferedUnit stands.
  let q = fileUnit(h, role, spelling, hooks)
  if q.isOk: return ok(q.get)
  if buffered: return ok(bufferedUnit)
  err(refusal(q.error, phProbe))

proc probeUnbuffered(h: Handle; role: Role; spelling: string; size: int64;
                     unit: int; hooks: OpenHooks): OpenStep[void] =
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
  # The unit of zeros and its restoring set-end are one step: a stop must not
  # cut the restore short and leave the target non-empty (the cancel is held
  # off for as long as this scope lasts).
  if probeWrite: enterNonCancellable()
  defer:
    if probeWrite: leaveNonCancellable()
  let iop = newWin32Io(role, spelling)
  if iop.isErr: return err(fatal(iop.error))
  let io = iop.get
  # Decided before any I/O, so a refused write probe leaves nothing behind.
  var code = hooks.refuseProbe(spelling)
  if code == 0:
    discard startWin32Io(h, role, spelling, io, if probeWrite: ioWrite else: ioRead,
                         0, unit, pb.data)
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

proc openOnce(path, spelling: string; role: Role; probed: Probed;
              disposition: TargetDisposition; writeThrough, buffered: bool;
              hooks: OpenHooks; stop: StopSignal): OpenStep[Win32File] =
  ## The steps above, in order. The handle is owned by the endpoint from the
  ## moment it exists, so any step's failure closes it.
  let h = ?openHandle(path, spelling, role, probed, disposition, writeThrough,
                      buffered, hooks)
  let f = Win32File(fh: OsHandle(h: h), spelling: spelling, role: role,
                    buffered: buffered)
  if role == rDst: ? verifyIsFile(h, role, stop)
  let hi = ?readInfo(h, role, spelling, stop)
  if role == rDst:
    if probed.kind == okAbsent:
      # Only a CREATE_NEW handle is this run's own; OPEN_EXISTING of a target
      # the probe found absent opened something that has appeared since.
      if disposition == tdExisting: return err(changed(role))
    else:
      ? verifyProbedFile(hi, role, probed)
  # From here the handle is known, so a refusal carries what it was: the pin
  # for the buffered reopen of what this run opened or created.
  let opened = Probed(kind: okFile, deviceType: probed.deviceType,
                      id: (if hi.identity.kind == idKnown: some(hi.identity.file)
                           else: none(FileIdentity)),
                      attrs: hi.attrs)
  let size = hi.size.get
  let uq = chooseUnit(h, role, spelling, buffered, hooks)
  if uq.isErr:
    var e = uq.error
    e.opened = opened
    return err(e)
  let unit = uq.get
  if not buffered and (size > 0 or role == rDst):
    let pr = probeUnbuffered(h, role, spelling, size, unit, hooks)
    if pr.isErr:
      var e = pr.error
      e.opened = opened
      return err(e)
  # ReadFile and WriteFile take the length as a DWORD, so one call can move
  # at most 0xFFFFFFFF bytes; the largest multiple of the unit within that.
  f.geo = Geometry(length: some(size), unit: unit,
                   maxTransfer: int(0xFFFFFFFF'u32 div uint32(unit)) * unit)
  f.identity = hi.identity
  f.caps = if role == rSrc: {cRead} else: {cRead, cWrite, cResize}
  f.mode = hi.mode
  f.attrs = hi.attrs
  ok(f)

proc openSteps(path, spelling: string; role: Role; probed: Probed;
               disposition: TargetDisposition; writeThrough, allowFallback: bool;
               hooks: OpenHooks; stop: StopSignal): Result[Win32File, WinddError] =
  ## Unbuffered first. Only a refusal at the open or at the open-time probe,
  ## with the codes `fallsBack` accepts, reopens the same file buffered; any
  ## other failure is the caller's.
  let first = openOnce(path, spelling, role, probed,disposition, writeThrough,
                       false, hooks, stop)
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
  # it now is, whatever disposition asked for, and pinned to the identity of
  # the handle this run opened, so a swap between the two opens is still a
  # changed target. (An open that was itself refused made nothing: it repeats
  # as it was.)
  var again = disposition
  var pin = probed
  if refused.phase == phProbe:
    again = tdExisting
    if role == rDst:
      pin = refused.opened
      if pin.id.isNone:
        return err(WinddError(kind: ekTargetChanged, op: opOpen, role: role,
                              msg: "the file's identity could not be read, so " &
                                   "it cannot be checked on the buffered reopen"))
  let second = openOnce(path, spelling, role, pin, again, writeThrough, true, hooks, stop)
  if second.isErr: return err(second.error.err)
  let f = second.get
  f.bufferedWhy = refused.err.msg
  ok(f)

proc openFile*(path, spelling: string; role: Role;
               probed = Probed();
               disposition = tdAlways; writeThrough = false;
               allowFallback = true,
               hooks = realHooks();
               stop: StopSignal): Result[Win32File, WinddError] =
  ## The open steps, with a call the stop cancelled coming back as an
  ## ekStopped error (`observed`, the pre-copy region's one conversion).
  let r = openSteps(path, spelling, role, probed, disposition, writeThrough,
                    allowFallback, hooks, stop)
  if r.isOk: return r
  err(stop.observed(r.error))

method describe*(e: Win32File): OpenInfo =
  result = baseInfo(e, ekFile)
  result.mode = e.mode
  result.attrs = e.attrs
  result.buffered = e.buffered
  result.bufferedWhy = e.bufferedWhy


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
