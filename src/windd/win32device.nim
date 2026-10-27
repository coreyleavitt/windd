## The Win32 device endpoint: a physical disk, volume or CD-ROM read as a
## source. Unbuffered, sector-aligned, positional I/O on a handle opened
## FILE_SHARE_READ | FILE_SHARE_WRITE (RFC-0001 Endpoints, Devices).
##
## Length, sector size and the per-call transfer cap are all asked of the
## device. A device is never opened for write here (RFC-0002).

import std/[options, strutils]
import devdesc, devquery, endpoint, spelling, wide, win32, win32io

type
  DeviceKind* = enum
    ## What the device turned out to be. spelling.Hint is what the operand
    ## claimed (hkPath claims nothing); the two differ in meaning, so the
    ## spelling's claim is never converted into a kind.
    dkDisk, dkVolume, dkCdrom

  Evidence* = enum
    ## The signal that decided a device's kind; the `evidence=` word on the
    ## device open line (RFC-0001 Trace).
    evHint = "hint"        ## the spelling said (disk:N, vol:X)
    evCdrom = "cdrom"      ## the probe's device type
    evExtents = "extents"  ## the volume stack answered the extents ioctl
    evLayout = "layout"    ## partition-zero info spans the whole device
    evNone = "none"        ## neither signal: a volume by default

  DeviceClass* = object
    kind*: DeviceKind
    evidence*: Evidence

  Win32Device* = ref object of Endpoint
    fh: OsHandle
    spelling*: string
    kind*: DeviceKind    ## dkDisk, dkVolume or dkCdrom once opened
    evidence*: Evidence  ## what decided kind
    mode*: uint32        ## raw FileModeInformation, read back from the kernel
    attrs*: uint32       ## 0 where the device does not answer FileBasicInfo

proc kindName*(k: DeviceKind): string =
  case k
  of dkDisk: "disk"
  of dkVolume: "volume"
  of dkCdrom: "cdrom"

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

proc isWholeDiskLayout(h: Handle; length: int64): bool =
  ## Positive evidence of a disk: partition-zero info starts at offset 0 and
  ## spans the length.
  var p: array[256, byte]
  let r = ioctl(h, IOCTL_DISK_GET_PARTITION_INFO_EX, nil, 0, addr p[0], p.len)
  if r.isErr: return false
  let span = parsePartitionInfo(p, r.get)
  span.isSome and span.get.off == 0 and span.get.len == length

proc volumeExtentsAnswered(h: Handle): bool =
  ## The volume stack answers the extents ioctl; a disk refuses it
  ## (ERROR_INVALID_FUNCTION). A spanned volume has more extents than the
  ## one-extent buffer holds and answers ERROR_MORE_DATA: still a volume.
  var buf: array[8 + 24, byte]
  let r = ioctl(h, IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS, nil, 0, addr buf[0], buf.len)
  r.isOk or r.error == ERROR_MORE_DATA

proc openDevice*(path, spelling: string; hint = hkPath;
                 deviceType = 0'u32): Result[Win32Device, WinddError] =
  ## `path` is the spelling layer's output. `hint` is what the spelling said
  ## (disk:N, vol:X); `deviceType` is the probe's. A path that is neither is
  ## told apart by its handle.
  let w = toWide(path)
  let h = createFileW(addr w[0], GENERIC_READ, FILE_SHARE_READ or FILE_SHARE_WRITE,
                      nil, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL or FILE_FLAG_NO_BUFFERING, nil)
  if h == invalidHandleValue:
    let code = getLastError()
    var e = win32Error(opOpen, rSrc, 0, code, spelling)
    # openDevice is only ever reached for device endpoints.
    if wantsElevationHint(code, true, processIsElevated):
      e.hint = elevationHint
    return err(e)
  let d = Win32Device(fh: OsHandle(h: h), spelling: spelling, role: rSrc)

  var length: int64
  let lenQuery = ioctl(h, IOCTL_DISK_GET_LENGTH_INFO, nil, 0, addr length, sizeof length)
  if lenQuery.isErr:
    return err(win32Error(opOpen, rSrc, 0, lenQuery.error, spelling,
                          "reading the device length"))
  if lenQuery.get < sizeof length:
    return err(WinddError(op: opOpen, role: rSrc, endpoint: spelling,
                          msg: "reading the device length: the reply was truncated"))

  let probing = hint == hkPath and not isCdromType(deviceType)
  let answered = probing and volumeExtentsAnswered(h)
  let cls = deviceKind(hint, isCdromType(deviceType), answered,
                       probing and not answered and isWholeDiskLayout(h, length))
  d.kind = cls.kind
  d.evidence = cls.evidence

  if d.kind == dkVolume:
    # Without this, reads stop at the file system's idea of the volume's end
    # and the trailing sectors are unreadable. Refusal is harmless: the
    # length above already covers the partition.
    discard ioctl(h, FSCTL_ALLOW_EXTENDED_DASD_IO, nil, 0, nil, 0)

  let unitOpt = sectorSize(h)
  if unitOpt.isNone:
    return err(WinddError(op: opOpen, role: rSrc, endpoint: spelling,
                          msg: "cannot determine the sector size"))
  let unit = unitOpt.get

  # The adapter's limits; where it does not answer, only the DWORD bound.
  let maxXfer = adapterMaxTransfer(h, unit)

  var iosb: IoStatusBlock
  var mode: uint32
  let status = ntQueryInformationFile(h, addr iosb, addr mode, uint32(sizeof mode),
                                      FileModeInformationClass)
  if status < 0:
    return err(WinddError(op: opOpen, role: rSrc, endpoint: spelling, code: uint32(status),
                          msg: "NtQueryInformationFile failed (NTSTATUS 0x" &
                               toHex(uint32(status)) & ")"))
  var basic: FileBasicInfo
  if getFileInformationByHandleEx(h, FileBasicInfoClass, addr basic,
                                  DWORD(sizeof basic)) != 0:
    d.attrs = basic.fileAttributes

  d.geo = Geometry(length: some(length), unit: unit, maxTransfer: maxXfer)
  d.caps = {cRead}
  d.mode = mode
  ok(d)

method newIo*(e: Win32Device; kind: IoKind; off: int64; len: int;
              buf: ptr UncheckedArray[byte]): Io =
  newWin32Io(kind, off, len, buf)

method start*(e: Win32Device; io: Io) =
  startWin32Io(e.fh.h, io)

method finish*(e: Win32Device; io: Io): Result[int, WinddError] =
  finishWin32Io(e.fh.h, e.role, e.spelling, io)
