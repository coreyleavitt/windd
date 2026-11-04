## What the kernel says about an open handle: the questions the file adapter,
## the device adapter and the classifier all ask. One place for the
## FileModeInformation readback (and its error text), the basic-info
## attributes, the size, and the identity.

include "warnings.inc"

import std/options
import vendor/results
import endpoint, errors, layout, stop, stopwait, wide, win32, win32error

{.push raises: [].}

type
  HandleKind* = enum
    hkFileObject     ## a file: size, attributes and identity must all answer
    hkDeviceObject   ## a device: its length comes from an ioctl; attributes are optional

  HandleInfo* = object
    mode*: uint32           ## raw FileModeInformation, read back from the kernel
    attrs*: uint32          ## FileBasicInfo.FileAttributes; 0 where a device does not answer
    size*: Option[int64]    ## GetFileSizeEx; files only
    identity*: Identity     ## files only; idNotApplicable for a device

# The stop-aware wait's adapter for an Nt request on an overlapped handle: the
# file object is what signals, and the IOSB is what answers.

type NtRequest = (WinFileHandle, ptr IoStatusBlock)

proc iosbStatus(p: NtRequest): NtStatus =
  NtStatus(uint32(cast[uint](p[1].status) and 0xFFFFFFFF'u))

proc pending(p: NtRequest): bool =
  ## The zero-timeout wait makes a handle the OS refuses to wait on not pending:
  ## nothing could ever say it finished, so a stop-aware poll would have no end.
  iosbStatus(p) == STATUS_PENDING and waitForSingleObject(Waitable(p[0]), 0) == WAIT_TIMEOUT

proc wake(p: NtRequest): Waitable = Waitable(p[0])

proc cancel(p: NtRequest) = discard cancelIoEx(p[0], nil)

proc answer(p: NtRequest): NtStatus =
  ## The rule of F71 and F101: a pending status is never read as the answer. An
  ## IOSB still pending once the wait is over means the wait was refused.
  let status = iosbStatus(p)
  if status == STATUS_PENDING: STATUS_INVALID_HANDLE else: status

proc settle(p: NtRequest): Settled =
  if iosbStatus(p) == STATUS_PENDING:
    discard waitForSingleObject(Waitable(p[0]), INFINITE)
  let status = answer(p)
  if status == STATUS_CANCELLED: sdCancelled
  elif ntOk(status): sdOk
  else: sdFailed

proc settled*(h: WinFileHandle; iosb: var IoStatusBlock; status: NtStatus;
              stop: StopSignal): Answer[NtStatus] =
  ## An Nt query on an overlapped handle may answer STATUS_PENDING: the
  ## request completes later and signals the file object. Wait for it, then
  ## read the status the kernel left in the IOSB. A synchronous handle never
  ## answers pending, but the stop's CancelSynchronousIo reaches it, so its
  ## status is read the same way. The IOSB must not be read, nor its owner
  ## return, while the request is pending, so a stop cancels the request and
  ## still waits for it. A request that completes despite the cancel is its
  ## status; only one the cancel aborted is the stop. A cancel with no stop up
  ## is a status like any other, for the caller.
  ##
  ## Precondition: this query is the only I/O in flight on `h`. An Nt query has
  ## no OVERLAPPED to name, so the cancel is CancelIoEx(h, nil), which cancels
  ## every I/O on the handle; the callers (the open and the classifier) hold a
  ## handle no transfer has been issued on.
  var waited = Answer[void].ok()
  var final = status
  if status == STATUS_PENDING:
    let request = (h, addr iosb)
    settling(request, true, true):
      waited = awaitOrStop(request, stop)
    final = answer(request)
  if not ntOk(final) and (waited.isErr or stop.aborted(Cause(origin: oNt, status: final))):
    return err(Stopped())
  ok(final)

proc ntQueryFile*(h: WinFileHandle; iosb: var IoStatusBlock; info: pointer; length: uint32;
                  cls: NtFileClass; stop: StopSignal): Answer[NtStatus] =
  ## NtQueryInformationFile that is safe on an overlapped handle. The raw form, for
  ## a variable-length answer (a name) whose buffer the caller sizes and whose
  ## STATUS_BUFFER_OVERFLOW it reads.
  settled(h, iosb, ntQueryInformationFile(h, addr iosb, info, length, cls), stop)

proc ntQueryVolume*(h: WinFileHandle; iosb: var IoStatusBlock; info: pointer; length: uint32;
                    cls: NtFsClass; stop: StopSignal): Answer[NtStatus] =
  ## NtQueryVolumeInformationFile that is safe on an overlapped handle.
  settled(h, iosb, ntQueryVolumeInformationFile(h, addr iosb, info, length, cls), stop)

proc getInfoEx*[T](h: WinFileHandle): Result[T, Cause] =
  ## GetFileInformationByHandleEx for the structure `T`, whose class and size are
  ## its own. A failure is the Cause read straight after the call, so nothing
  ## comes between the call and the code; a success builds none.
  when not compiles(cls(T)):
    {.error: "no info class registered for this type".}
  else:
    static: doAssert sizeof(T) <= 0xFFFF    # the DWORD conversion below cannot truncate
    var info: T
    if getFileInformationByHandleEx(h, cls(T), addr info, DWORD(sizeof T)) != 0:
      return ok(info)
    err(lastCause())

proc setInfoEx*[T](h: WinFileHandle; info: T): Result[void, Cause] =
  ## SetFileInformationByHandle for the structure `T`, whose class and size are
  ## its own; the set side of `getInfoEx`, with the same failure: the Cause read
  ## straight after the call.
  when not compiles(cls(T)):
    {.error: "no info class registered for this type".}
  else:
    static: doAssert sizeof(T) <= 0xFFFF    # the DWORD conversion below cannot truncate
    var arg = info
    if setFileInformationByHandle(h, cls(T), addr arg, DWORD(sizeof T)) != 0:
      return Result[void, Cause].ok()
    Result[void, Cause].err(lastCause())

proc fileNameLength*(buf: openArray[byte]): uint32 =
  ## The byte length FILE_NAME_INFORMATION reports at the head of `buf`; 0 for a
  ## buffer too short to hold it.
  if present(buf.len, FileNameInfo, fileNameLength): read(buf, FileNameInfo, fileNameLength)
  else: 0'u32

proc ntQueryInfo*[T](h: WinFileHandle; stop: StopSignal): Answer[Result[T, Cause]] =
  ## The Nt query for the fixed-size structure `T`, in the buffer `sizeof T`. An
  ## answer is any status `ntOk` admits; STATUS_BUFFER_OVERFLOW is one only for
  ## the structure whose trailing name the buffer may cut, and a refusal for the
  ## rest. Anything else is the Cause of the Nt function that was asked, which
  ## the class's family decides, with the status. A stop is the stop, as in
  ## `settled`.
  when not compiles(cls(T)):
    {.error: "no info class registered for this type".}
  else:
    static: doAssert sizeof(T) <= 0xFFFF    # the uint32 conversion below cannot truncate
    var iosb: IoStatusBlock
    var info: T
    when cls(T) is NtFileClass:
      const what = "NtQueryInformationFile"
      let s = ?ntQueryFile(h, iosb, addr info, uint32(sizeof T), cls(T), stop)
    else:
      const what = "NtQueryVolumeInformationFile"
      let s = ?ntQueryVolume(h, iosb, addr info, uint32(sizeof T), cls(T), stop)
    if ntAnswers(s, T is FileFsAttributeInfo): answered(info)
    else: failed(ntCause(what, s))

const maxNameBytes* = 65534
  ## An NT path is at most 32767 UTF-16 units. A FileNameLength above it is a
  ## redirector's claim, not a name, and is never sized for.

proc retryNameBuffer*(nameLength: uint32): Option[int] =
  ## The buffer size for asking the name query again after STATUS_BUFFER_OVERFLOW
  ## reported `nameLength` bytes of name: the name and its header; none above
  ## the NT path limit.
  if nameLength > uint32(maxNameBytes): none(int)
  else: some(int(nameLength) + offsetOf(FileNameInfo, fileName))

proc queryIdentity*(h: WinFileHandle; stop: StopSignal): Answer[Option[FileIdentity]] =
  ## FileIdInfo, else the 64-bit file index of GetFileInformationByHandle, plus
  ## the stream the handle was opened on; none when neither query answers. A
  ## query the stop aborted is the stop, not "none".
  var stream = ""
  var iosb: IoStatusBlock
  # The stream is the end of the name, so a name cut to the buffer would lose
  # it: STATUS_BUFFER_OVERFLOW reports the full length, and the query is asked
  # again with room for it.
  var buf = newSeq[byte](2052)
  var nameStatus = ?ntQueryFile(h, iosb, addr buf[0], uint32(buf.len),
                                FileNameInformationClass, stop)
  if nameStatus == STATUS_BUFFER_OVERFLOW:
    let sized = retryNameBuffer(fileNameLength(buf))
    # A name longer than any path is not retried for: the stream cannot be told,
    # so the identity is unverifiable rather than one that omits the stream.
    if sized.isNone: return ok(none(FileIdentity))
    let need = sized.get
    if need > buf.len:
      buf = newSeq[byte](need)
      nameStatus = ?ntQueryFile(h, iosb, addr buf[0], uint32(buf.len),
                                FileNameInformationClass, stop)
  if ntOk(nameStatus):
    const nameAt = offsetOf(FileNameInfo, fileName)
    let chars = min(int(fileNameLength(buf)) div 2, (buf.len - nameAt) div 2)
    if chars > 0:
      stream = streamOf(fromWide(
        cast[ptr UncheckedArray[uint16]](addr buf[nameAt]).toOpenArray(0, chars - 1)))
  let fileId = getInfoEx[FileIdInfo](h)
  if fileId.isOk:
    return ok(some(FileIdentity(volume: fileId.get.volumeSerialNumber, fileId: fileId.get.fileId,
                                stream: stream, source: idFileId)))
  # A query the stop cancelled is the stop; it is not "FileIdInfo unsupported",
  # which would fall through to the weaker index identity.
  if stop.aborted(fileId.error): return err(Stopped())
  var bh: ByHandleFileInformation
  if getFileInformationByHandle(h, addr bh) == 0:
    if stop.aborted(win32Cause(lastError())): return err(Stopped())
    return ok(none(FileIdentity))
  ok(some(indexIdentity(bh.volumeSerialNumber, bh.fileIndexLow, bh.fileIndexHigh, stream)))

proc queryHandleInfo*(h: WinFileHandle; role: Role; spelling: string;
                      kind: HandleKind; stop: StopSignal): Asked[HandleInfo] =
  ## Everything an adapter wants from a fresh handle, each asked once. A
  ## failure is an open failure (exit 2); a query the stop aborted is the stop.
  var r: HandleInfo
  let mode = ?ntQueryInfo[FileModeInfo](h, stop)
  if mode.isErr:
    return failed(WinddError(op: opOpen, role: role, endpoint: spelling, cause: mode.error))
  r.mode = mode.get.mode
  # The Cause is read inside the call's wrapper, straight after it fails, so the
  # stop's question and the file object's error both see the code of this call.
  let basic = getInfoEx[FileBasicInfo](h)
  if basic.isOk:
    r.attrs = basic.get.fileAttributes
  elif stop.aborted(basic.error):
    return err(Stopped())
  case kind
  of hkDeviceObject:
    discard
  of hkFileObject:
    if basic.isErr:
      return failed(inContext(basic.error, opOpen, role, 0, spelling))
    var size: int64
    if getFileSizeEx(h, addr size) == 0:
      return failed(inContext(lastError(), opOpen, role, 0, spelling))
    r.size = some(size)
    let id = ?queryIdentity(h, stop)
    r.identity = if id.isSome: known(id.get) else: unverifiable()
  answered(r)
