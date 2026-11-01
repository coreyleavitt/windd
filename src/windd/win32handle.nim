## What the kernel says about an open handle: the questions the file adapter,
## the device adapter and the classifier all ask. One place for the
## FileModeInformation readback (and its error text), the basic-info
## attributes, the size, and the identity.

import std/[options, strutils]
import vendor/results
import endpoint, errors, stop, stopwait, wide, win32, win32error

type
  HandleKind* = enum
    hkFileObject     ## a file: size, attributes and identity must all answer
    hkDeviceObject   ## a device: its length comes from an ioctl; attributes are optional

  HandleInfo* = object
    mode*: uint32           ## raw FileModeInformation, read back from the kernel
    attrs*: uint32          ## FileBasicInfo.FileAttributes; 0 where a device does not answer
    size*: Option[int64]    ## GetFileSizeEx; files only
    identity*: Identity     ## files only; idNotApplicable for a device

proc ntOk*(status: int32): bool =
  ## Success, or the warning that a long name was truncated into the buffer.
  status >= 0 or status == STATUS_BUFFER_OVERFLOW

proc ntCode*(status: int32): uint32 =
  ## The code an error carries for a failed Nt query: the Win32 code for a
  ## cancelled request (so `cancelledByStop` can see it), else the NTSTATUS.
  if status == STATUS_CANCELLED: 995'u32 else: uint32(status)

# The stop-aware wait's adapter for an Nt request on an overlapped handle: the
# file object is what signals, and the IOSB is what answers.

type NtRequest = (Handle, ptr IoStatusBlock)

proc iosbStatus(p: NtRequest): int32 =
  cast[int32](cast[uint](p[1].status) and 0xFFFFFFFF'u)

proc pending(p: NtRequest): bool =
  ## The zero-timeout wait makes a handle the OS refuses to wait on not pending:
  ## nothing could ever say it finished, so a stop-aware poll would have no end.
  iosbStatus(p) == STATUS_PENDING and waitForSingleObject(p[0], 0) == WAIT_TIMEOUT

proc wake(p: NtRequest): Waitable = Waitable(p[0])

proc cancel(p: NtRequest) = discard cancelIoEx(p[0], nil)

proc answer(p: NtRequest): int32 =
  ## The rule of F71 and F101: a pending status is never read as the answer. An
  ## IOSB still pending once the wait is over means the wait was refused.
  let status = iosbStatus(p)
  if status == STATUS_PENDING: STATUS_INVALID_HANDLE else: status

proc settle(p: NtRequest): Settled =
  if iosbStatus(p) == STATUS_PENDING:
    discard waitForSingleObject(p[0], INFINITE)
  let status = answer(p)
  if status == STATUS_CANCELLED: sdCancelled
  elif ntOk(status): sdOk
  else: sdFailed

proc settled*(h: Handle; iosb: var IoStatusBlock; status: int32;
              stop: StopSignal): int32 =
  ## An Nt query on an overlapped handle may answer STATUS_PENDING: the
  ## request completes later and signals the file object. Wait for it, then
  ## read the status the kernel left in the IOSB. A synchronous handle never
  ## answers pending, so this is the identity there. The IOSB must not be read,
  ## nor its owner return, while the request is pending, so a stop cancels the
  ## request and still waits for it. The caller decides what a cancelled status
  ## means, so the wait's own answer is not consulted.
  if status != STATUS_PENDING: return status
  let request = (h, addr iosb)
  settling(request, true, true):
    discard awaitOrStop(request, stop)
  answer(request)

proc ntQueryFile*(h: Handle; iosb: var IoStatusBlock; info: pointer; length: uint32;
                  cls: int32; stop: StopSignal): int32 =
  ## NtQueryInformationFile that is safe on an overlapped handle.
  settled(h, iosb, ntQueryInformationFile(h, addr iosb, info, length, cls), stop)

proc ntQueryVolume*(h: Handle; iosb: var IoStatusBlock; info: pointer; length: uint32;
                    cls: int32; stop: StopSignal): int32 =
  ## NtQueryVolumeInformationFile that is safe on an overlapped handle.
  settled(h, iosb, ntQueryVolumeInformationFile(h, addr iosb, info, length, cls), stop)

proc queryIdentity*(h: Handle; role: Role; stop: StopSignal
                   ): Result[Option[FileIdentity], WinddError] =
  ## FileIdInfo, else the 64-bit file index of GetFileInformationByHandle, plus
  ## the stream the handle was opened on; none when neither query answers. A
  ## query the stop aborted is the stop, not "none".
  type R = Result[Option[FileIdentity], WinddError]
  var stream = ""
  var iosb: IoStatusBlock
  # The stream is the end of the name, so a name cut to the buffer would lose
  # it: STATUS_BUFFER_OVERFLOW reports the full length, and the query is asked
  # again with room for it.
  var buf = newSeq[byte](2052)
  var nameStatus = ntQueryFile(h, iosb, addr buf[0], uint32(buf.len),
                               FileNameInformationClass, stop)
  if nameStatus == STATUS_BUFFER_OVERFLOW:
    let need = int(cast[ptr uint32](addr buf[0])[]) + 4
    if need > buf.len:
      buf = newSeq[byte](need)
      nameStatus = ntQueryFile(h, iosb, addr buf[0], uint32(buf.len),
                               FileNameInformationClass, stop)
  if stop.cancelledByStop(ntCode(nameStatus)): return R.err(stoppedAt(role))
  if ntOk(nameStatus):
    let chars = min(int(cast[ptr uint32](addr buf[0])[]) div 2, (buf.len - 4) div 2)
    if chars > 0:
      stream = streamOf(fromWide(
        cast[ptr UncheckedArray[uint16]](addr buf[4]).toOpenArray(0, chars - 1)))
  var info: FileIdInfo
  if getFileInformationByHandleEx(h, FileIdInfoClass, addr info, DWORD(sizeof info)) != 0:
    return R.ok(some(FileIdentity(volume: info.volumeSerialNumber, fileId: info.fileId,
                                  stream: stream, source: idFileId)))
  # A query the stop cancelled is the stop; it is not "FileIdInfo unsupported",
  # which would fall through to the weaker index identity.
  if stop.cancelledByStop(getLastError()): return R.err(stoppedAt(role))
  var bh: ByHandleFileInformation
  if getFileInformationByHandle(h, addr bh) == 0:
    if stop.cancelledByStop(getLastError()): return R.err(stoppedAt(role))
    return R.ok(none(FileIdentity))
  R.ok(some(indexIdentity(bh.volumeSerialNumber, bh.fileIndexLow, bh.fileIndexHigh, stream)))

proc queryHandleInfo*(h: Handle; role: Role; spelling: string;
                      kind: HandleKind; stop: StopSignal): Result[HandleInfo, WinddError] =
  ## Everything an adapter wants from a fresh handle, each asked once. A
  ## failure is an open failure (exit 2); a query the stop aborted is the stop.
  var r: HandleInfo
  var iosb: IoStatusBlock
  let status = ntQueryFile(h, iosb, addr r.mode, uint32(sizeof r.mode),
                                      FileModeInformationClass, stop)
  if status < 0:
    if stop.cancelledByStop(ntCode(status)): return err(stoppedAt(role, spelling))
    return err(WinddError(op: opOpen, role: role, endpoint: spelling, code: ntCode(status),
                          msg: "NtQueryInformationFile failed (NTSTATUS 0x" &
                               toHex(uint32(status)) & ")"))
  var basic: FileBasicInfo
  let basicOk = getFileInformationByHandleEx(h, FileBasicInfoClass, addr basic,
                                             DWORD(sizeof basic)) != 0
  if basicOk:
    r.attrs = basic.fileAttributes
  elif stop.cancelledByStop(getLastError()):
    return err(stoppedAt(role, spelling))
  case kind
  of hkDeviceObject:
    discard
  of hkFileObject:
    if not basicOk:
      return err(win32Error(opOpen, role, 0, getLastError(), spelling))
    var size: int64
    if getFileSizeEx(h, addr size) == 0:
      return err(win32Error(opOpen, role, 0, getLastError(), spelling))
    r.size = some(size)
    let id = queryIdentity(h, role, stop)
    if id.isErr: return err(id.error)
    r.identity = if id.get.isSome: known(id.get.get) else: unverifiable()
  ok(r)
