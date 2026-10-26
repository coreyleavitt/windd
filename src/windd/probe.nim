## Classify an opened object, never its spelling (RFC-0001 Endpoints;
## docs/research/0001-endpoint-classification.md). The probe opens with zero
## access, so it cannot write; the two steps then read the kernel's answers.

import std/[options, strutils]
import vendor/results
import endpoint, errors, wide, win32

type
  ObjectKind* = enum
    okFile, okDirectory
    okStorageDevice   ## disk, volume, partition, CD or DVD
    okNull, okPipe, okCharDevice
    okAbsent          ## OPEN_EXISTING failed with file or path not found

  ObjectId* = object
    info*: FileIdInfo
    source*: IdSource

  Probed* = object
    kind*: ObjectKind
    deviceType*: uint32          ## FileFsDeviceInformation; 0 for okAbsent
    id*: Option[ObjectId]        ## okFile only; none when neither query answers

const
  devNull = 0x15'u32
  devPipe = 0x11'u32
  # The research rule's set: the types a disk, volume, partition, CD or DVD,
  # or a filesystem can report. Anything else is a character device.
  storageTypes = [0x07'u32, 0x02, 0x33, 0x24, 0x1F, 0x2D, 0x08, 0x03, 0x09, 0x14]

proc ntOk(status: int32): bool =
  ## Success, or the warning that a long name was truncated into the buffer.
  status >= 0 or status == STATUS_BUFFER_OVERFLOW

proc ntError(path: string; what: string; status: int32): WinddError =
  WinddError(op: opOpen, code: uint32(status),
             msg: path & ": " & what & " failed (NTSTATUS 0x" &
                  toHex(uint32(status)) & ")")

proc fileId*(h: Handle): Option[ObjectId] =
  ## FileIdInfo, else the 64-bit file index of GetFileInformationByHandle (FAT
  ## and exFAT have no FileIdInfo), zero-extended into the 128-bit id.
  var info: FileIdInfo
  if getFileInformationByHandleEx(h, FileIdInfoClass, addr info, DWORD(sizeof info)) != 0:
    return some(ObjectId(info: info, source: idFileId))
  var bh: ByHandleFileInformation
  if getFileInformationByHandle(h, addr bh) == 0:
    return none(ObjectId)
  info.volumeSerialNumber = uint64(bh.volumeSerialNumber)
  for i in 0 ..< 4:
    info.fileId[i] = uint8(bh.fileIndexLow shr (8 * i))
    info.fileId[4 + i] = uint8(bh.fileIndexHigh shr (8 * i))
  some(ObjectId(info: info, source: idIndex))

proc streamName*(h: Handle): string =
  ## The alternate data stream a handle was opened on, lowercase; empty for
  ## the default stream. FileNameInformation spells it `\dir\f:s:$DATA`, and
  ## no filesystem path component can contain a colon.
  var iosb: IoStatusBlock
  var buf: array[2052, byte]
  if not ntOk(ntQueryInformationFile(h, addr iosb, addr buf[0], uint32(buf.len),
                                     FileNameInformationClass)):
    return ""
  let chars = min(int(cast[ptr uint32](addr buf[0])[]) div 2, (buf.len - 4) div 2)
  if chars <= 0: return ""
  let name = fromWide(cast[ptr UncheckedArray[uint16]](addr buf[4]).toOpenArray(0, chars - 1))
  let colon = name.find(':')
  if colon < 0: return ""
  result = name[colon + 1 .. ^1]
  if result.endsWith(":$DATA"): result.setLen(result.len - 6)
  result = result.toLowerAscii

proc filesystemObject(h: Handle; useFsAttr: bool): Option[bool] =
  ## Step 2: some(isDirectory) when the handle names a filesystem object, none
  ## for a raw disk, volume or partition (no file name; these queries fail).
  var iosb: IoStatusBlock
  if useFsAttr:
    var attr: array[512, byte]
    if not ntOk(ntQueryVolumeInformationFile(h, addr iosb, addr attr[0],
                                             uint32(attr.len), FileFsAttributeInformationClass)):
      return none(bool)
  var std: FileStandardInfo
  if not ntOk(ntQueryInformationFile(h, addr iosb, addr std, uint32(sizeof std),
                                     FileStandardInformationClass)):
    return none(bool)
  var name: array[2048, byte]
  if not ntOk(ntQueryInformationFile(h, addr iosb, addr name[0], uint32(name.len),
                                     FileNameInformationClass)):
    return none(bool)
  if cast[ptr uint32](addr name[0])[] == 0:
    return none(bool)
  some(std.directory != 0)

proc classifyHandle(h: Handle; path: string; useFsAttr: bool): Result[Probed, WinddError] =
  var iosb: IoStatusBlock
  var dev: FileFsDeviceInfo
  let s = ntQueryVolumeInformationFile(h, addr iosb, addr dev, uint32(sizeof dev),
                                       FileFsDeviceInformationClass)
  if s < 0:
    return err(ntError(path, "NtQueryVolumeInformationFile", s))
  let t = dev.deviceType
  if t == devPipe: return ok(Probed(kind: okPipe, deviceType: t))
  if t == devNull: return ok(Probed(kind: okNull, deviceType: t))
  if t notin storageTypes: return ok(Probed(kind: okCharDevice, deviceType: t))
  let fs = filesystemObject(h, useFsAttr)
  if fs.isNone: return ok(Probed(kind: okStorageDevice, deviceType: t))
  if fs.get: return ok(Probed(kind: okDirectory, deviceType: t))
  ok(Probed(kind: okFile, deviceType: t, id: fileId(h)))

proc reclassify*(h: Handle; path = ""): Result[Probed, WinddError] =
  ## Step 2 on a handle that is already open, for a write handle about to be
  ## trusted. A write open of a volume is a filesystem DASD open, so the
  ## attribute query may now succeed; the name and standard queries still fail.
  classifyHandle(h, path, useFsAttr = false)

proc probe*(path: string; role: Role): Result[Probed, WinddError] =
  ## Zero access, OPEN_EXISTING, backup semantics (so directories open), shared
  ## with everyone, and reparse points followed: the probe sees what a write
  ## open of the same path would reach.
  let w = toWide(path)
  let h = createFileW(addr w[0], 0, FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE,
                      nil, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, nil)
  if h == invalidHandleValue:
    let code = getLastError()
    if code == ERROR_FILE_NOT_FOUND or code == ERROR_PATH_NOT_FOUND:
      return ok(Probed(kind: okAbsent))
    return err(WinddError(op: opOpen, role: role, code: code,
                          msg: path & ": " & messageFor(code)))
  defer: discard closeHandle(h)
  var r = classifyHandle(h, path, useFsAttr = true)
  if r.isErr:
    var e = r.error
    e.role = role
    return err(e)
  r
