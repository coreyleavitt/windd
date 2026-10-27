## The Win32 device endpoint: a physical disk, volume or CD-ROM read as a
## source. Unbuffered, sector-aligned, positional I/O on a handle opened
## FILE_SHARE_READ | FILE_SHARE_WRITE (RFC-0001 Endpoints, Devices).
##
## Length, sector size and the per-call transfer cap are all asked of the
## device. A device is never opened for write here (RFC-0002).

import std/options
import devdesc, devquery, endpoint, spelling, stop, wide, win32, win32error, win32handle, win32io

export endpoint.Evidence

type
  DeviceKind* = enum
    ## What the device turned out to be. spelling.Hint is what the operand
    ## claimed (hkPath claims nothing); the two differ in meaning, so the
    ## spelling's claim is never converted into a kind.
    dkDisk, dkVolume, dkCdrom

  DeviceClass* = object
    kind*: DeviceKind
    evidence*: Evidence

  Win32Device* = ref object of OverlappedEndpoint
    kind*: DeviceKind    ## dkDisk, dkVolume or dkCdrom once opened
    evidence*: Evidence  ## what decided kind
    mode*: uint32        ## raw FileModeInformation, read back from the kernel
    attrs*: uint32       ## 0 where the device does not answer FileBasicInfo

proc deviceKind*(hint: Hint; isCdrom, extentsAnswered,
                 wholeDiskLayout: bool): DeviceClass =
  ## What a device is, and which signal decided it. A disk only on positive
  ## evidence, because the mistakes cost differently: a disk taken for a
  ## volume costs one FSCTL that fails harmlessly; a volume taken for a disk
  ## loses its trailing sectors (exit 3). So: the spelling's hint wins; else a
  ## CD-ROM; else a handle the volume stack answers
  ## (IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS) is a volume; else a whole-disk
  ## partition layout is a disk; else, with neither signal (a container's
  ## overlay C:), a volume.
  if hint == hkDisk: DeviceClass(kind: dkDisk, evidence: evHint)
  elif hint == hkVolume: DeviceClass(kind: dkVolume, evidence: evHint)
  elif isCdrom: DeviceClass(kind: dkCdrom, evidence: evCdrom)
  elif extentsAnswered: DeviceClass(kind: dkVolume, evidence: evExtents)
  elif wholeDiskLayout: DeviceClass(kind: dkDisk, evidence: evLayout)
  else: DeviceClass(kind: dkVolume, evidence: evNone)

proc isWholeDiskLayout(h: Handle; length: int64; stop: StopSignal): Answer[bool] =
  ## Positive evidence of a disk: partition-zero info starts at offset 0 and
  ## spans the length. A refused query is "no"; a stopped one is the stop.
  var p: array[256, byte]
  let r = ioctl(h, IOCTL_DISK_GET_PARTITION_INFO_EX, nil, 0, addr p[0], p.len, stop)
  if r.isErr:
    return if r.error.kind == ekStopped: Answer[bool].err(r.error) else: Answer[bool].ok(false)
  let span = parsePartitionInfo(p, r.get)
  Answer[bool].ok(span.isSome and span.get.off == 0 and span.get.len == length)

proc volumeExtentsAnswered(h: Handle; stop: StopSignal): Answer[bool] =
  ## The volume stack answers the extents ioctl; a disk refuses it
  ## (ERROR_INVALID_FUNCTION). A spanned volume has more extents than the
  ## one-extent buffer holds and answers ERROR_MORE_DATA: still a volume. A
  ## stopped query is the stop.
  var buf: array[8 + 24, byte]
  let r = ioctl(h, IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS, nil, 0, addr buf[0], buf.len, stop)
  if r.isErr and r.error.kind == ekStopped: return Answer[bool].err(r.error)
  Answer[bool].ok(r.isOk or r.error.code == ERROR_MORE_DATA)

proc queryFailure(e: WinddError; spelling, context: string): WinddError =
  ## A device query that failed during the open, as the open's error: the
  ## spelling stamped on, and a stop kept a stop.
  result = e
  result.endpoint = spelling
  if e.kind == ekIo and context.len > 0:
    result.msg = if e.msg.len > 0: context & ": " & e.msg else: context

proc openSteps(path, spelling: string; hint: Hint; deviceType: uint32;
               stop: StopSignal): Result[Win32Device, WinddError] =
  let w = toWide(path)
  let h = createFileW(addr w[0], GENERIC_READ, FILE_SHARE_READ or FILE_SHARE_WRITE,
                      nil, OPEN_EXISTING,
                      FILE_ATTRIBUTE_NORMAL or FILE_FLAG_OVERLAPPED or FILE_FLAG_NO_BUFFERING, nil)
  if h == invalidHandleValue:
    # openDevice is only ever reached for device endpoints.
    return err(openFailure(rSrc, spelling, getLastError(), deviceEndpoint = true))
  let d = Win32Device(fh: OsHandle(h: h), spelling: spelling, role: rSrc)

  var length: int64
  let lenQuery = ioctl(h, IOCTL_DISK_GET_LENGTH_INFO, nil, 0, addr length, sizeof length, stop)
  if lenQuery.isErr:
    return err(queryFailure(lenQuery.error, spelling, "reading the device length"))
  if lenQuery.get < sizeof length:
    return err(WinddError(op: opOpen, role: rSrc, endpoint: spelling,
                          msg: "reading the device length: the reply was truncated"))

  let probing = hint == hkPath and not isCdromType(deviceType)
  var answered = false
  var wholeDisk = false
  if probing:
    let ext = volumeExtentsAnswered(h, stop)
    if ext.isErr: return err(queryFailure(ext.error, spelling, ""))
    answered = ext.get
    if not answered:
      let layout = isWholeDiskLayout(h, length, stop)
      if layout.isErr: return err(queryFailure(layout.error, spelling, ""))
      wholeDisk = layout.get
  let cls = deviceKind(hint, isCdromType(deviceType), answered, wholeDisk)
  d.kind = cls.kind
  d.evidence = cls.evidence

  if d.kind == dkVolume:
    # Without this, reads stop at the file system's idea of the volume's end
    # and the trailing sectors are unreadable. Refusal is harmless: the
    # length above already covers the partition (a stopped call is not a refusal).
    let dasd = ioctl(h, FSCTL_ALLOW_EXTENDED_DASD_IO, nil, 0, nil, 0, stop)
    if dasd.isErr and dasd.error.kind == ekStopped:
      return err(queryFailure(dasd.error, spelling, ""))

  let unitQuery = sectorSize(h, stop)
  if unitQuery.isErr: return err(queryFailure(unitQuery.error, spelling, ""))
  let unitOpt = unitQuery.get
  if unitOpt.isNone:
    return err(WinddError(op: opOpen, role: rSrc, endpoint: spelling,
                          msg: "cannot determine the sector size"))
  let unit = unitOpt.get

  # The adapter's limits; where it does not answer, only the DWORD bound.
  let maxQuery = adapterMaxTransfer(h, unit, stop)
  if maxQuery.isErr: return err(queryFailure(maxQuery.error, spelling, ""))
  let maxXfer = maxQuery.get

  let info = queryHandleInfo(h, rSrc, spelling, hkDeviceObject, stop)
  if info.isErr: return err(info.error)

  d.geo = Geometry(length: some(length), unit: unit, maxTransfer: maxXfer)
  d.caps = {cRead}
  d.mode = info.get.mode
  d.attrs = info.get.attrs
  ok(d)

proc openDevice*(path, spelling: string; hint = hkPath; deviceType = 0'u32;
                 stop: StopSignal): Result[Win32Device, WinddError] =
  ## `path` is the spelling layer's output. `hint` is what the spelling said
  ## (disk:N, vol:X); `deviceType` is the probe's. A path that is neither is
  ## told apart by its handle. The queries are stop-aware: a stop that aborts
  ## one comes back as an ekStopped error (a refused query is an answer, a
  ## stopped one is not), and `observed` converts the open's own cancelled
  ## calls on the way out.
  let r = openSteps(path, spelling, hint, deviceType, stop)
  if r.isOk: return r
  err(stop.observed(r.error))

method describe*(e: Win32Device): OpenInfo =
  result = baseInfo(e, case e.kind
                       of dkDisk: ekDisk
                       of dkVolume: ekVolume
                       of dkCdrom: ekCdrom)
  result.mode = e.mode
  result.attrs = e.attrs
  result.evidence = some(e.evidence)
