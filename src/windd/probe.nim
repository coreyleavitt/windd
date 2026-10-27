## Classify an opened object, never its spelling (RFC-0001 Endpoints;
## docs/research/0001-endpoint-classification.md). The probe opens with zero
## access, so it cannot write; the two steps then read the kernel's answers.

import std/[options, strutils]
import vendor/results
import devdesc, endpoint, errors, stop, wide, win32, win32handle

type
  Probed* = object
    kind*: ObjectKind
    deviceType*: uint32          ## FileFsDeviceInformation; 0 for okAbsent
    id*: Option[FileIdentity]    ## probe() on okFile only; none when neither query
                                 ## answers. reclassify leaves it none: the caller
                                 ## has the handle's identity from queryHandleInfo.
    attrs*: uint32               ## FileBasicInfo.FileAttributes of the probe handle,
                                 ## on okFile only; 0 where the query does not answer

proc ntError(what: string; status: int32): WinddError =
  WinddError(op: opOpen, code: ntCode(status),
             msg: what & " failed (NTSTATUS 0x" &
                  toHex(uint32(status)) & ")")

proc filesystemObject(h: Handle; useFsAttr: bool; stop: StopSignal): Option[bool] =
  ## Step 2: some(isDirectory) when the handle names a filesystem object, none
  ## for a raw disk, volume or partition (no file name; these queries fail).
  var iosb: IoStatusBlock
  if useFsAttr:
    var attr: array[512, byte]
    if not ntOk(ntQueryVolume(h, iosb, addr attr[0],
                                             uint32(attr.len), FileFsAttributeInformationClass, stop)):
      return none(bool)
  var std: FileStandardInfo
  if not ntOk(ntQueryFile(h, iosb, addr std, uint32(sizeof std),
                                     FileStandardInformationClass, stop)):
    return none(bool)
  var name: array[2048, byte]
  if not ntOk(ntQueryFile(h, iosb, addr name[0], uint32(name.len),
                                     FileNameInformationClass, stop)):
    return none(bool)
  if cast[ptr uint32](addr name[0])[] == 0:
    return none(bool)
  some(std.directory != 0)

proc classifyHandle(h: Handle; useFsAttr: bool; stop: StopSignal): Result[Probed, WinddError] =
  var iosb: IoStatusBlock
  var dev: FileFsDeviceInfo
  let s = ntQueryVolume(h, iosb, addr dev, uint32(sizeof dev),
                                       FileFsDeviceInformationClass, stop)
  if s < 0:
    return err(ntError("NtQueryVolumeInformationFile", s))
  let t = dev.deviceType
  case deviceTypeClass(t)
  of dtPipe: return ok(Probed(kind: okPipe, deviceType: t))
  of dtNull: return ok(Probed(kind: okNull, deviceType: t))
  of dtChar: return ok(Probed(kind: okCharDevice, deviceType: t))
  of dtCdrom, dtStorage: discard
  let fs = filesystemObject(h, useFsAttr, stop)
  if fs.isNone: return ok(Probed(kind: okStorageDevice, deviceType: t))
  if fs.get: return ok(Probed(kind: okDirectory, deviceType: t))
  ok(Probed(kind: okFile, deviceType: t))

proc reclassify*(h: Handle; stop = noStop()): Result[Probed, WinddError] =
  ## Step 2 on a handle that is already open, for a write handle about to be
  ## trusted. A write open of a volume is a filesystem DASD open, so the
  ## attribute query may now succeed; the name and standard queries still fail.
  classifyHandle(h, useFsAttr = false, stop = stop)

proc probe*(path: string; role: Role; stop = noStop()): Result[Probed, WinddError] =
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
    return err(WinddError(op: opOpen, role: role, code: code, msg: messageFor(code)))
  defer: discard closeHandle(h)
  var r = classifyHandle(h, useFsAttr = true, stop = stop)
  if r.isErr:
    var e = r.error
    e.role = role
    return err(e)
  var p = r.get
  if p.kind == okFile:
    p.id = queryIdentity(h, stop)    # the one identity query of the probe handle
    var basic: FileBasicInfo
    if getFileInformationByHandleEx(h, FileBasicInfoClass, addr basic,
                                    DWORD(sizeof basic)) != 0:
      p.attrs = basic.fileAttributes
  ok(p)
