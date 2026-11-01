## Classify an opened object, never its spelling (RFC-0001 Endpoints;
## docs/research/0001-endpoint-classification.md). The probe opens with zero
## access, so it cannot write; the two steps then read the kernel's answers.

include "warnings.inc"

import std/[options, strutils]
import vendor/results
import devdesc, endpoint, errors, probetypes, setback, stop, wide, win32, win32handle

{.push raises: [].}

export probetypes

proc ntError(what: string; status: int32): WinddError =
  WinddError(op: opOpen, code: uint32(status),
             msg: what & " failed (NTSTATUS 0x" &
                  toHex(uint32(status)) & ")")

proc filesystemObject(h: Handle; useFsAttr: bool; stop: StopSignal): Answer[Option[bool]] =
  ## Step 2: some(isDirectory) when the handle names a filesystem object, none
  ## for a raw disk, volume or partition (no file name; these queries fail). A
  ## query the stop cancelled is the stop, not "no file name".
  var iosb: IoStatusBlock
  if useFsAttr:
    var attr: array[512, byte]
    let s = ?ntQueryVolume(h, iosb, addr attr[0], uint32(attr.len),
                           FileFsAttributeInformationClass, stop)
    if not ntOk(s): return ok(none(bool))
  var std: FileStandardInfo
  let ss = ?ntQueryFile(h, iosb, addr std, uint32(sizeof std),
                        FileStandardInformationClass, stop)
  if not ntOk(ss): return ok(none(bool))
  var name: array[2048, byte]
  let ns = ?ntQueryFile(h, iosb, addr name[0], uint32(name.len),
                        FileNameInformationClass, stop)
  if not ntOk(ns): return ok(none(bool))
  if cast[ptr uint32](addr name[0])[] == 0:
    return ok(none(bool))
  ok(some(std.directory != 0))

proc classifyHandle(h: Handle; useFsAttr: bool; stop: StopSignal): Asked[Probed] =
  var iosb: IoStatusBlock
  var dev: FileFsDeviceInfo
  let s = ?ntQueryVolume(h, iosb, addr dev, uint32(sizeof dev),
                         FileFsDeviceInformationClass, stop)
  if s < 0:
    return failed(ntError("NtQueryVolumeInformationFile", s))
  let t = dev.deviceType
  case deviceTypeClass(t)
  of dtPipe: return answered(Probed(kind: okPipe, deviceType: t))
  of dtNull: return answered(Probed(kind: okNull, deviceType: t))
  of dtChar: return answered(Probed(kind: okCharDevice, deviceType: t))
  of dtCdrom, dtStorage: discard
  let fs = ?filesystemObject(h, useFsAttr, stop)
  if fs.isNone: return answered(Probed(kind: okStorageDevice, deviceType: t))
  if fs.get: return answered(Probed(kind: okDirectory, deviceType: t))
  answered(Probed(kind: okFile, deviceType: t))

proc reclassify*(h: Handle; role: Role; stop: StopSignal): Asked[Probed] =
  ## Step 2 on a handle that is already open, for a write handle about to be
  ## trusted. A write open of a volume is a filesystem DASD open, so the
  ## attribute query may now succeed; the name and standard queries still fail.
  let r = ?classifyHandle(h, useFsAttr = false, stop = stop)
  if r.isOk: return answered(r.get)
  var e = r.error
  e.role = role
  failed(e)

proc probeSteps*(path: string; role: Role; stop: StopSignal): Asked[Probed] =
  ## The probe short of its exit: what an open calls when it probes again, so
  ## that the open's own exit stays the one conversion.
  let w = toWide(path)
  let h = createFileW(addr w[0], 0, FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE,
                      nil, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, nil)
  if h == invalidHandleValue:
    let code = getLastError()
    if code == ERROR_FILE_NOT_FOUND or code == ERROR_PATH_NOT_FOUND:
      return answered(Probed(kind: okAbsent))
    return failed(WinddError(op: opOpen, role: role, code: code, msg: messageFor(code)))
  defer: discard closeHandle(h)
  let r = ?classifyHandle(h, useFsAttr = true, stop = stop)
  if r.isErr:
    var e = r.error
    e.role = role
    return failed(e)
  var p = r.get
  if p.kind == okFile:
    p.id = ?queryIdentity(h, stop)    # the one identity query of the probe handle
  answered(p)

proc probe*(path: string; role: Role; stop: StopSignal): Result[Probed, Setback] =
  ## Zero access, OPEN_EXISTING, backup semantics (so directories open), shared
  ## with everyone, and reparse points followed: the probe sees what a write
  ## open of the same path would reach. This is the adapter's exit, where a call
  ## the stop cancelled becomes the setback.
  setback(probeSteps(path, role, stop), stop)
