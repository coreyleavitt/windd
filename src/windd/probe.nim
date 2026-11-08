## Classify an opened object, never its spelling (RFC-0001 Endpoints;
## docs/research/0001-endpoint-classification.md). The probe opens with zero
## access, so it cannot write; the two steps then read the kernel's answers.

include "warnings.inc"

import std/options
import vendor/results
from openplan import probePlan, openFlags
from spelling import SpecKind
import devdesc, devquery, diskpin, endpoint, errors, probetypes, setback, stop, wide, win32, win32error, win32handle, win32own

{.push raises: [].}

export probetypes

type FsKind = enum
  fsFile
  fsDirectory
  fsNotFilesystem   ## a raw disk, volume or partition

proc filesystemObject(h: WinFileHandle; useFsAttr: bool; stop: StopSignal): Answer[FsKind] =
  ## Step 2: what the handle names; a raw disk, volume or partition has no file
  ## name, and these queries fail. A query the stop cancelled is the stop, not
  ## "no file name".
  if useFsAttr:
    let attr = ?ntQueryInfo[FileFsAttributeInfo](h, stop)
    if attr.isErr: return ok(fsNotFilesystem)
  let std = ?ntQueryInfo[FileStandardInfo](h, stop)
  if std.isErr: return ok(fsNotFilesystem)
  var iosb: IoStatusBlock
  var name: array[2048, byte]
  let ns = ?ntQueryFile(h, iosb, addr name[0], uint32(name.len),
                        FileNameInformationClass, stop)
  if not ntOk(ns): return ok(fsNotFilesystem)
  if fileNameLength(name) == 0:
    return ok(fsNotFilesystem)
  ok(if std.get.directory != 0: fsDirectory else: fsFile)

proc classifyHandle(h: WinFileHandle; useFsAttr: bool; stop: StopSignal): Asked[Probed] =
  let dev = ?ntQueryInfo[FileFsDeviceInfo](h, stop)
  if dev.isErr:
    return failed(WinddError(op: opOpen, cause: dev.error))
  let t = dev.get.deviceType
  case deviceTypeClass(t)
  of dtPipe: return answered(Probed(kind: obPipe, deviceType: t))
  of dtNull: return answered(Probed(kind: obNull, deviceType: t))
  of dtChar: return answered(Probed(kind: obCharDevice, deviceType: t))
  of dtCdrom, dtStorage: discard
  case ?filesystemObject(h, useFsAttr, stop)
  of fsNotFilesystem: answered(Probed(kind: obStorageDevice, deviceType: t))
  of fsDirectory: answered(Probed(kind: obDirectory, deviceType: t))
  of fsFile: answered(Probed(kind: obFile, deviceType: t))

proc reclassify*(h: WinFileHandle; role: Role; stop: StopSignal): Asked[Probed] =
  ## Step 2 on a handle that is already open, for a write handle about to be
  ## trusted. A write open of a volume is a filesystem DASD open, so the
  ## attribute query may now succeed; the name and standard queries still fail.
  let r = ?classifyHandle(h, useFsAttr = false, stop = stop)
  if r.isOk: return answered(r.get)
  var e = r.error
  e.role = role
  failed(e)

proc diskPinThroughDisk(disk: int; stop: StopSignal): Answer[Option[DiskPin]] =
  ## The pin of `\\.\PhysicalDrive<disk>` through its own zero-access open: what
  ## a volume target's probe reads for its disk. None when the open or any part
  ## of the read failed (the guard refuses an unread pin); a stop is the stop.
  let w = toWide("\\\\.\\PhysicalDrive" & $disk)
  let plan = probePlan(rDst)
  var made = adopt(createFile(addr w[0], plan.access, plan.share, plan.createDisposition,
                              openFlags(plan, buffered = true)))
  if made.isErr: return ok(none(DiskPin))
  let owner = move(made.get)
  let pin = ?readDiskPin(borrow(owner), stop)
  ok(if pin.isOk: some(pin.get) else: none(DiskPin))

proc probeSteps*(path: string; role: Role; stop: StopSignal; spec = esPath): Asked[Probed] =
  ## The probe short of its exit: what an open calls when it probes again, so
  ## that the open's own exit stays the one conversion. `spec` is what the
  ## spelling claimed: a path that is not there is `obAbsent` (a file target is
  ## created), but a disk:N or vol:X spelling names a device that must exist, so
  ## for it not-found is the open failure it is (exit 2), here at the probe.
  let w = toWide(path)
  let plan = probePlan(role)
  var made = adopt(createFile(addr w[0], plan.access, plan.share, plan.createDisposition,
                              openFlags(plan, buffered = true)))
  if made.isErr:
    let why = made.error
    if spec == esPath and (why.isWin32(errFileNotFound) or why.isWin32(errPathNotFound)):
      return answered(Probed(kind: obAbsent))
    return failed(inContext(why, opOpen, role, 0))
  let owner = move(made.get)    # closes the probe handle on every way out
  let h = borrow(owner)
  let r = ?classifyHandle(h, useFsAttr = true, stop = stop)
  if r.isErr:
    var e = r.error
    e.role = role
    return failed(e)
  var p = r.get
  if p.kind == obFile:
    p.id = ?queryIdentity(h, stop)    # the one identity query of the probe handle
  if p.kind == obStorageDevice:
    # Zero-access reads (caAny): a failed one is none, never a refusal here; the
    # guard refuses a disk whose number or pin is unread.
    let dn = ?call(h, ioctlDeviceNumber, stop)
    if dn.isOk:
      p.deviceNumber = some(dn.get)
      if isWholeDisk(dn.get):
        let pin = ?readDiskPin(h, stop)
        if pin.isOk: p.pin = some(pin.get)
      elif isVolumeNumber(dn.get):
        # A volume (RFC-0002 s13a): its own extent on this handle, and its disk's
        # pin through the disk itself, since the layout ioctl of the pin fails on
        # a volume handle. The write session reads both back the same two ways.
        let ex = ?readVolumePin(h, stop)
        if ex.isOk: p.extent = some(ex.get)
        p.pin = ?diskPinThroughDisk(int(dn.get.deviceNumber), stop)
  answered(p)

proc probe*(path: string; role: Role; stop: StopSignal; spec = esPath): Result[Probed, Setback] =
  ## Zero access, OPEN_EXISTING, backup semantics (so directories open), shared
  ## with everyone, and reparse points followed: the probe sees what a write
  ## open of the same path would reach. This is the adapter's exit, where a call
  ## the stop cancelled becomes the setback. `spec`: see `probeSteps`.
  setback(probeSteps(path, role, stop, spec), stop)
