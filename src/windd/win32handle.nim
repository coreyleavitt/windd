## What the kernel says about an open handle: the questions the file adapter,
## the device adapter and the classifier all ask. One place for the
## FileModeInformation readback (and its error text), the basic-info
## attributes, the size, and the identity.

import std/[options, strutils]
import vendor/results
import endpoint, wide, win32, win32error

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

proc settled(h: Handle; iosb: var IoStatusBlock; status: int32): int32 =
  ## An Nt query on an overlapped handle may answer STATUS_PENDING: the
  ## request completes later and signals the file object. Wait for it, then
  ## read the status the kernel left in the IOSB. A synchronous handle never
  ## answers pending, so this is the identity there.
  if status != STATUS_PENDING: return status
  discard waitForSingleObject(h, INFINITE)
  cast[int32](cast[uint](iosb.status) and 0xFFFFFFFF'u)

proc ntQueryFile*(h: Handle; iosb: var IoStatusBlock; info: pointer; length: uint32;
                  cls: int32): int32 =
  ## NtQueryInformationFile that is safe on an overlapped handle.
  settled(h, iosb, ntQueryInformationFile(h, addr iosb, info, length, cls))

proc ntQueryVolume*(h: Handle; iosb: var IoStatusBlock; info: pointer; length: uint32;
                    cls: int32): int32 =
  ## NtQueryVolumeInformationFile that is safe on an overlapped handle.
  settled(h, iosb, ntQueryVolumeInformationFile(h, addr iosb, info, length, cls))

proc queryIdentity*(h: Handle): Option[FileIdentity] =
  ## FileIdInfo, else the 64-bit file index of GetFileInformationByHandle, plus
  ## the stream the handle was opened on; none when neither query answers.
  var stream = ""
  var iosb: IoStatusBlock
  var buf: array[2052, byte]
  if ntOk(ntQueryFile(h, iosb, addr buf[0], uint32(buf.len),
                                 FileNameInformationClass)):
    let chars = min(int(cast[ptr uint32](addr buf[0])[]) div 2, (buf.len - 4) div 2)
    if chars > 0:
      stream = streamOf(fromWide(
        cast[ptr UncheckedArray[uint16]](addr buf[4]).toOpenArray(0, chars - 1)))
  var info: FileIdInfo
  if getFileInformationByHandleEx(h, FileIdInfoClass, addr info, DWORD(sizeof info)) != 0:
    return some(FileIdentity(volume: info.volumeSerialNumber, fileId: info.fileId,
                             stream: stream, source: idFileId))
  var bh: ByHandleFileInformation
  if getFileInformationByHandle(h, addr bh) == 0:
    return none(FileIdentity)
  some(indexIdentity(bh.volumeSerialNumber, bh.fileIndexLow, bh.fileIndexHigh, stream))

proc queryHandleInfo*(h: Handle; role: Role; spelling: string;
                      kind: HandleKind): Result[HandleInfo, WinddError] =
  ## Everything an adapter wants from a fresh handle, each asked once. A
  ## failure is an open failure (exit 2).
  var r: HandleInfo
  var iosb: IoStatusBlock
  let status = ntQueryFile(h, iosb, addr r.mode, uint32(sizeof r.mode),
                                      FileModeInformationClass)
  if status < 0:
    return err(WinddError(op: opOpen, role: role, endpoint: spelling, code: uint32(status),
                          msg: "NtQueryInformationFile failed (NTSTATUS 0x" &
                               toHex(uint32(status)) & ")"))
  var basic: FileBasicInfo
  let basicOk = getFileInformationByHandleEx(h, FileBasicInfoClass, addr basic,
                                             DWORD(sizeof basic)) != 0
  if basicOk:
    r.attrs = basic.fileAttributes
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
    let id = queryIdentity(h)
    r.identity = if id.isSome: known(id.get) else: unverifiable()
  ok(r)
