## The admission decision: which opener runs for an operand, or why none does.
## Pure: it reads what the spelling says (spelling.nim's SpecKind) and what the
## probe found (probetypes.nim's ObjectKind), and returns the role's route or the one
## canonical Refusal. The CLI opens, prints and exits; it decides nothing here.

include "warnings.inc"
include "strict.inc"

import std/options
import vendor/results
import devdesc, errors, probetypes, refusal, spelling, uac

{.push raises: [], tags: [], noSideEffect.}

type
  SrcRoute* = enum
    srFile      ## openFile: a file, present or yet to be created
    srDevice    ## openDevice: a disk or volume, read-only
  StreamKind* = enum
    skNull      ## the null endpoint
    skFile      ## openFile: a file, present or yet to be created
  StreamRoute* = object
    ## A target the CLI opens itself: nul or a file.
    case kind*: StreamKind
    of skNull: discard
    of skFile:
      pin*: TargetPin   ## what the probe saw, which the open is held to
  DstKind* = enum
    dsStream    ## nul or a file: opened by the CLI
    dsDevice    ## the device write session (RFC-0002): a disk, by the probe's
                ## device number and pin, or one volume of it (s13a), by device
                ## number, extent and its disk's pin; the guard judges either as
                ## the disk's, by the target kind the probe classified
  DstRoute* = object
    case kind*: DstKind
    of dsStream:
      stream*: StreamRoute
    of dsDevice:
      target*: TargetKind

func streamsRefusal(role: Role): Refusal =
  aboutSide(Why(kind: wFeature, feature: fPipe), role)

func admitSource*(probed: ObjectKind): Result[SrcRoute, Refusal] =
  ## A refusal is about the source, which `render` names by the spelling the user
  ## typed. The spelling does not matter to a source: the probe decides.
  case probed
  of obFile, obAbsent: ok(srFile)   # an absent source fails to open, exit 2
  of obStorageDevice: ok(srDevice)
  of obNull: err(aboutSide(Why(kind: wNulSource), rSrc))
  of obDirectory: err(aboutSide(Why(kind: wSourceDirectory), rSrc))
  of obPipe, obCharDevice: err(streamsRefusal(rSrc))

func admitTarget*(probed: Probed; spec: SpecKind; disposition: TargetDisposition
                 ): Result[DstRoute, Refusal] =
  ## The decision on a target, by what its probe found and, for a storage device,
  ## what the spelling claimed. A disk (disk:N, or a path whose device number is
  ## a whole disk's, or one with no device number at all, which the guard then
  ## refuses as unread) takes the disk route; a volume (vol:X, or a path whose
  ## device number names a partition) takes the volume route (RFC-0002 s13a),
  ## where the guard judges its disk. An absent device spelling never reaches
  ## here: its probe fails (exit 2). conv=excl on a device is refused here, as
  ## GNU dd's EEXIST is: a device exists and cannot be created. (conv=nocreat,
  ## conv=notrunc and oflag=direct have no effect on a device: it exists, it
  ## cannot be truncated, and it is always unbuffered.)
  case probed.kind
  of obFile: ok(DstRoute(kind: dsStream, stream: StreamRoute(kind: skFile, pin: targetPin(probed.id))))
  of obAbsent:
    ok(DstRoute(kind: dsStream, stream: StreamRoute(kind: skFile, pin: TargetPin(seen: pkAbsent))))
  of obNull: ok(DstRoute(kind: dsStream, stream: StreamRoute(kind: skNull)))
  of obStorageDevice:
    if disposition == tdCreateNew: return err(aboutSide(Why(kind: wDeviceExists), rDst))
    case spec
    of esVolume: ok(DstRoute(kind: dsDevice, target: tkVolume))
    of esDisk: ok(DstRoute(kind: dsDevice, target: tkDisk))
    of esPath:
      if probed.deviceNumber.isSome and isVolumeNumber(probed.deviceNumber.get):
        ok(DstRoute(kind: dsDevice, target: tkVolume))
      else: ok(DstRoute(kind: dsDevice, target: tkDisk))
  of obDirectory: err(aboutSide(Why(kind: wTargetDirectory), rDst))
  of obPipe, obCharDevice: err(streamsRefusal(rDst))

type
  SideAdmitKind* = enum
    saAdmitted
    saDenied
  SideAdmit* = object
    ## One operand's admission, by its probe. `saDenied` exists only for a probe
    ## that failed with access denied on a device spelling (`deniedProbe`): the
    ## one failure an elevated run may not have. It carries the probe's error,
    ## which the cli's report wraps into a Setback as it does any probe failure.
    case kind*: SideAdmitKind
    of saAdmitted: probed*: Probed
    of saDenied: error*: WinddError

func admitted*(probed: Probed): SideAdmit =
  SideAdmit(kind: saAdmitted, probed: probed)

func denied*(error: WinddError): SideAdmit =
  SideAdmit(kind: saDenied, error: error)

func deviceSide*(spec: OpenSpec): bool =
  ## Whether the operand is a device, by its spelling: `isDeviceEndpoint`, except
  ## that a drive-letter or UNC tail names a file under every prefix, `\\.\` too,
  ## so `\\.\C:\dir\f` is a file here and an ACL-denied file never raises a prompt.
  let p = spec.path
  if spec.spec.kind == esPath and p.len >= 4 and p[0 .. 3] == "\\\\.\\" and
     tailIsFile(p[4 .. ^1]):
    return false
  isDeviceEndpoint(spec)

func deniedProbe*(e: WinddError; spec: OpenSpec): bool =
  ## Whether a failed probe is a denial: access denied on a device spelling.
  elevationHintApplies(e.cause, deviceSide(spec))

func admitDeniedTarget*(disposition: TargetDisposition): Result[void, Refusal] =
  ## A target whose probe was denied is a device by its spelling, and a device
  ## exists: conv=excl is refused here as `admitTarget` refuses it, with no probe
  ## to say so.
  if disposition == tdCreateNew: err(aboutSide(Why(kind: wDeviceExists), rDst))
  else: ok()

func sideNeed*(admit: SideAdmit; opens: bool): SideNeed =
  ## What `uac.needs` takes of one side. A denied probe is a device by
  ## construction; an admitted side is one when the probe found a storage device.
  case admit.kind
  of saDenied: SideNeed(device: true, probeDenied: true, opens: opens)
  of saAdmitted:
    SideNeed(device: admit.probed.kind == obStorageDevice, probeDenied: false, opens: opens)
