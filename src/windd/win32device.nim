## The Win32 device endpoint: a physical disk, volume or CD-ROM read as a
## source. Unbuffered, sector-aligned, positional I/O on a handle opened
## FILE_SHARE_READ | FILE_SHARE_WRITE (RFC-0001 Endpoints, Devices).
##
## Length, sector size and the per-call transfer cap are all asked of the
## device. It is opened for write only by a plan from a `Confirmed` (RFC-0002).

include "warnings.inc"

import std/options
from openplan import DevicePlan, devicePlan, plan, openFlags
import devdesc, devquery, elevation, endpoint, setback, spelling, stop, wide, win32, win32handle, win32io, win32own

{.push raises: [].}

export openinfo.Evidence

type
  DeviceKind* = enum
    ## What the device turned out to be. spelling.SpecKind is what the operand
    ## claimed (esPath claims nothing); the two differ in meaning, so the
    ## spelling's claim is never converted into a kind.
    dkDisk, dkVolume, dkCdrom

  DeviceClass* = object
    kind*: DeviceKind
    evidence*: Evidence

  Win32Device* = ref object of OverlappedEndpoint
    ## A device on an overlapped handle. Everything it is (kind, evidence,
    ## mode, attrs) lives in `facts`.

proc deviceKind*(spec: SpecKind; isCdrom, extentsAnswered,
                 wholeDiskLayout: bool): DeviceClass =
  ## What a device is, and which signal decided it. A disk only on positive
  ## evidence, because the mistakes cost differently: a disk taken for a
  ## volume costs one FSCTL that fails harmlessly; a volume taken for a disk
  ## loses its trailing sectors (exit 3). So: the spelling's claim wins; else a
  ## CD-ROM; else a handle the volume stack answers
  ## (IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS) is a volume; else a whole-disk
  ## partition layout is a disk; else, with neither signal (a container's
  ## overlay C:), a volume.
  if spec == esDisk: DeviceClass(kind: dkDisk, evidence: evHint)
  elif spec == esVolume: DeviceClass(kind: dkVolume, evidence: evHint)
  elif isCdrom: DeviceClass(kind: dkCdrom, evidence: evCdrom)
  elif extentsAnswered: DeviceClass(kind: dkVolume, evidence: evExtents)
  elif wholeDiskLayout: DeviceClass(kind: dkDisk, evidence: evLayout)
  else: DeviceClass(kind: dkVolume, evidence: evNone)

const ioctlPartitionInfo = Ioctl[void, ReplyBytes](IOCTL_DISK_GET_PARTITION_INFO_EX)

proc isWholeDiskLayout(h: WinFileHandle; length: int64; stop: StopSignal): Answer[bool] =
  ## Positive evidence of a disk: partition-zero info starts at offset 0 and
  ## spans the length. A refused query is "no"; a stopped one is the stop.
  var p: array[256, byte]
  let r = ?callBytes(h, ioctlPartitionInfo, p, stop)
  if r.isErr: return ok(false)
  let span = parsePartitionInfo(p, r.get)
  ok(span.isSome and span.get.off == 0 and span.get.len == length)

proc volumeExtentsAnswered(h: WinFileHandle; stop: StopSignal): Answer[bool] =
  ## The volume stack answers the extents ioctl; a disk refuses it
  ## (ERROR_INVALID_FUNCTION). A spanned volume has more extents than the
  ## one-extent buffer holds and answers ERROR_MORE_DATA: still a volume. A
  ## stopped query is the stop.
  var buf: array[8 + 24, byte]
  let r = ?callBytes(h, ioctlVolumeDiskExtents, buf, stop)
  ok(r.isOk or r.error.isWin32(errMoreData))

proc queryFailure(c: Cause; role: Role; spelling, context: string): WinddError =
  ## A device query that failed during the open, as the open's error: the
  ## spelling stamped on, in the open's words.
  WinddError(op: opOpen, role: role, endpoint: spelling, context: context, cause: c)

const
  ioctlDiskLength = Ioctl[void, int64](IOCTL_DISK_GET_LENGTH_INFO)
  ioctlAllowDasd = Ioctl[void, void](FSCTL_ALLOW_EXTENDED_DASD_IO)

proc devicePlace(h: WinFileHandle; stop: StopSignal): Answer[Place] =
  ## Where a device source lives: the disk it is, or sits on (IOCTL_STORAGE_GET_DEVICE_NUMBER).
  ## A device that is not a disk (a CD-ROM) is on none; an unanswered query is unread.
  let q = ?call(h, ioctlDeviceNumber, stop)
  if q.isErr: return ok(Place(kind: spUnread))
  let dn = q.get
  if isDiskType(dn.deviceType): ok(Place(kind: spDisk, disk: int(dn.deviceNumber)))
  else: ok(Place(kind: spNone))

func deviceCaps*(p: DevicePlan): set[Cap] =
  ## What the endpoint can do follows from how the plan opens it: a write plan
  ## reads and writes, and no device has cResize (a device cannot grow).
  if (DWORD(p.plan.access) and DWORD(GENERIC_WRITE)) != 0: {cRead, cWrite}
  else: {cRead}

proc openSteps(path, spelling: string; spec: SpecKind; deviceType: uint32;
               stop: StopSignal; dplan: DevicePlan): Asked[Win32Device] =
  let w = toWide(path)
  let plan = dplan.plan
  var made = adopt(createFile(addr w[0], plan.access, plan.share, plan.createDisposition,
                              openFlags(plan, buffered = false)))
  if made.isErr:
    # openDevice is only ever reached for device endpoints.
    return failed(deviceOpenFailure(plan.role, spelling, made.error))
  var owned = move(made.get)   # closed by any failure below; the endpoint is made at the end
  let h = borrow(owned)

  let lenQuery = ?call(h, ioctlDiskLength, stop)
  if lenQuery.isErr:
    return failed(queryFailure(lenQuery.error, plan.role, spelling, "reading the device length"))
  let length = lenQuery.get

  let probing = spec == esPath and not isCdromType(deviceType)
  var extents = false
  var wholeDisk = false
  if probing:
    extents = ?volumeExtentsAnswered(h, stop)
    if not extents:
      wholeDisk = ?isWholeDiskLayout(h, length, stop)
  let cls = deviceKind(spec, isCdromType(deviceType), extents, wholeDisk)

  if cls.kind == dkVolume:
    # Without this, reads stop at the file system's idea of the volume's end
    # and the trailing sectors are unreadable. Refusal is harmless: the
    # length above already covers the partition (a stopped call is not a refusal).
    discard ?call(h, ioctlAllowDasd, stop)

  let unitOpt = ?sectorSize(h, stop)
  if unitOpt.isNone:
    return failed(WinddError(op: opOpen, role: plan.role, endpoint: spelling,
                             cause: ownCause("cannot determine the sector size")))
  let unit = unitOpt.get

  # The adapter's limits; where it does not answer, only the DWORD bound.
  let maxXfer = ?adapterMaxTransfer(h, unit, stop)

  let place = ?devicePlace(h, stop)

  let infoQuery = ?queryHandleInfo(h, plan.role, spelling, hkDeviceObject, stop)
  # The NT form of an access denial (STATUS_ACCESS_DENIED) has no producer on a
  # host: an unelevated open is refused at CreateFileW with Win32 code 5, and
  # no host vector has made this query on an open handle answer a denial. Only
  # t_low2_win32's funnel test reaches the NT arm (RFC-0007 w10).
  if infoQuery.isErr: return failed(hintedOnDevice(infoQuery.error))
  let info = infoQuery.get

  let dev = Win32Device()
  dev.adoptHandle(move owned)
  dev.init(OpenInfo(
    role: plan.role, spelling: spelling,
    kind: case cls.kind
          of dkDisk: ekDisk
          of dkVolume: ekVolume
          of dkCdrom: ekCdrom,
    geo: Geometry(length: knownExtent(length), unit: unit, maxTransfer: boundedBytes(maxXfer)),
    caps: deviceCaps(dplan), mode: info.mode, attrs: info.attrs,
    evidence: some(cls.evidence),
    place: place))
  answered(dev)

proc openDevice*(path, spelling: string; stop: StopSignal; spec = esPath;
                 deviceType = 0'u32;
                 dplan = devicePlan()): Result[Win32Device, Setback] =
  ## `path` is the spelling layer's output. `spec` is what the spelling said
  ## (disk:N, vol:X); `deviceType` is the probe's. A path that is neither is
  ## told apart by its handle. The queries are stop-aware (a refused query is an
  ## answer, a stopped one is not). This is the adapter's exit, where a stop, or
  ## the open's own call the stop cancelled, becomes the setback.
  setback(openSteps(path, spelling, spec, deviceType, stop, dplan), stop)
