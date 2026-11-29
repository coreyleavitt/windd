## The admission table: role x spelling kind x probed kind, every cell.

import std/[options, strutils, unittest]
import vendor/results
import windd/[admit, endpoint, errors, guard, identity, probetypes, refusal, role, spelling, uac, wide, win32error, win32types, wincodes]

const
  streams = "pipes and character devices are not supported (planned: RFC-0006, streams and images): X"

proc admitted(k: ObjectKind; spec = esPath): Result[DstRoute, Refusal] =
  admitTarget(Probed(kind: k), spec, tdAlways)

proc srcRouteOf(k: ObjectKind): SrcRoute =
  let r = admitSource(k)
  doAssert r.isOk, "refused: " & (if r.isErr: render(r.error, spelled("X", "X")) else: "")
  r.get

proc label(r: DstRoute): string =
  case r.kind
  of dsStream:
    case r.stream.kind
    of skNull: "null"
    of skFile: "file"
  of dsDevice:
    case r.target
    of tkDisk: "disk"
    of tkVolume: "volume"

proc pinOf(r: Result[DstRoute, Refusal]): TargetPin =
  ## The file route's pin; anything else is a test mistake.
  let route = r.get
  doAssert route.kind == dsStream
  let s = route.stream
  doAssert s.kind == skFile
  s.pin

proc dstRouteOf(k: ObjectKind; spec = esPath): string =
  let r = admitted(k, spec)
  doAssert r.isOk, "refused: " & (if r.isErr: render(r.error, spelled("X", "X")) else: "")
  label(r.get)

proc srcRefusalOf(k: ObjectKind): string =
  let r = admitSource(k)
  doAssert r.isErr, "admitted as " & $r.get
  render(r.error, spelled("X", "X"))

proc dstRefusalOf(k: ObjectKind; spec = esPath): string =
  let r = admitted(k, spec)
  doAssert r.isErr, "admitted as " & label(r.get)
  render(r.error, spelled("X", "X"))

proc device(partition: uint32; deviceType = FILE_DEVICE_DISK): Probed =
  Probed(kind: obStorageDevice,
         deviceNumber: some(DeviceNumber(deviceType: deviceType, deviceNumber: 2,
                                         partitionNumber: partition)))

suite "source admission":
  test "the probe decides a source's route":
    check srcRouteOf(obFile) == srFile
    check srcRouteOf(obAbsent) == srFile   # fails to open, exit 2
    check srcRouteOf(obStorageDevice) == srDevice
    check srcRefusalOf(obNull) == "nul is not a source: X"
    check srcRefusalOf(obDirectory) == "source is a directory: X"
    check srcRefusalOf(obPipe) == streams
    check srcRefusalOf(obCharDevice) == streams

suite "target admission":
  test "a target follows the probe":
    check dstRouteOf(obFile) == "file"
    check dstRouteOf(obAbsent) == "file"
    check dstRouteOf(obNull) == "null"
    check dstRefusalOf(obDirectory) == "target is a directory: X"
    check dstRefusalOf(obPipe) == streams
    check dstRefusalOf(obCharDevice) == streams

  test "a file route carries the pin of what the probe saw":
    check pinOf(admitted(obAbsent)).seen == pkAbsent
    check pinOf(admitted(obFile)).seen == pkUnidentified
    let id = FileIdentity(volume: 7, source: idFileId)
    let pin = pinOf(admitTarget(Probed(kind: obFile, id: some(id)), esPath, tdAlways))
    check pin.seen == pkIdentified
    check pin.id.volume == 7

  test "a disk: spelling takes the disk route, whatever the probe read of it (RFC-0002 s9c)":
    check dstRouteOf(obStorageDevice, esDisk) == "disk"
    check admitTarget(device(0), esDisk, tdAlways).get.label == "disk"
    # The guard, not admission, refuses a probe with no number or pin.
    check admitTarget(Probed(kind: obStorageDevice), esDisk, tdAlways).get.label == "disk"

  test "a vol: spelling takes the volume route, whatever the probe read (RFC-0002 s13a)":
    check dstRouteOf(obStorageDevice, esVolume) == "volume"
    check admitTarget(device(0), esVolume, tdAlways).get.label == "volume"
    check admitTarget(device(3), esVolume, tdAlways).get.label == "volume"

  test "a path spelling is told apart by the device number: a whole disk is a disk":
    check admitTarget(device(0), esPath, tdAlways).get.label == "disk"

  test "a path spelling whose device number names a partition is a volume":
    for part in [1'u32, 7, 0xFFFFFFFF'u32]:
      check admitTarget(device(part), esPath, tdAlways).get.label == "volume"

  test "a path spelling with no device number, or not a disk's, is the disk route (the guard refuses it as unread)":
    check dstRouteOf(obStorageDevice, esPath) == "disk"
    check admitTarget(device(0, deviceType = 0x02), esPath, tdAlways).get.label == "disk"   # a CD-ROM

  test "refusals name the spelling the caller gave":
    let r = admitTarget(Probed(kind: obDirectory), esPath, tdAlways)
    check render(r.error, spelled("", "C:\\some dir")).endsWith(": C:\\some dir")
    let v = admitTarget(Probed(kind: obPipe), esVolume, tdAlways)
    check render(v.error, spelled("", "vol:C")).endsWith(": vol:C")

  test "conv=excl on a device is refused at admission, by every spelling, with the words the CLI always gave":
    for spec in [esDisk, esVolume, esPath]:
      let r = admitTarget(device(0), spec, tdCreateNew)
      check r.isErr
      check render(r.error, spelled("S", "disk:2")) ==
        "conv=excl: the target exists (a device cannot be created): disk:2"
    # conv=excl on a file or an absent leaf is the open's decision, not admission's.
    check admitTarget(Probed(kind: obAbsent), esPath, tdCreateNew).isOk
    check admitTarget(Probed(kind: obFile), esPath, tdCreateNew).isOk

proc pathSpec(p: string): OpenSpec =
  OpenSpec(spelling: p, path: p, spec: EndpointSpec(spelling: p, kind: esPath))

proc devSpec(spelling: string): OpenSpec =
  ## disk:N and vol:X, qualified.
  qualify(classify(spelling).get)

proc denial(): WinddError =
  inContext(systemCause(errAccessDenied), opOpen, rSrc, 0, "x")

suite "per-side admission":
  test "deviceSide is isDeviceEndpoint with a file tail a file under every prefix":
    check deviceSide(devSpec("disk:2"))
    check deviceSide(devSpec("vol:C"))
    check deviceSide(pathSpec("\\\\.\\PhysicalDrive2"))
    check deviceSide(pathSpec("\\\\.\\C:"))
    check deviceSide(pathSpec("\\\\?\\Volume{1}"))
    check not deviceSide(pathSpec("\\\\.\\C:\\dir\\f"))
    check not deviceSide(pathSpec("\\\\?\\C:\\dir\\f"))
    check not deviceSide(pathSpec("\\??\\C:\\dir\\f"))
    check not deviceSide(pathSpec("C:\\dir\\f"))
    check not deviceSide(pathSpec("plain.bin"))

  test "a probe is denied only for access denied on a device spelling":
    check deniedProbe(denial(), devSpec("disk:2"))
    check not deniedProbe(denial(), pathSpec("\\\\.\\C:\\dir\\f"))
    check not deniedProbe(denial(), pathSpec("plain.bin"))
    check not deniedProbe(inContext(systemCause(errFileNotFound), opOpen, rSrc, 0, "x"),
                          devSpec("disk:2"))

  test "a denied target is a device: conv=excl is refused from the spelling":
    check admitDeniedTarget(tdAlways).isOk
    check admitDeniedTarget(tdCreateNew).isErr
    check render(admitDeniedTarget(tdCreateNew).error, spelled("S", "disk:2")) ==
      "conv=excl: the target exists (a device cannot be created): disk:2"

  test "sideNeed: a denied side is a device whose probe was denied; an admitted one is a device by its probe":
    check sideNeed(denied(denial()), false) ==
      SideNeed(device: true, probeDenied: true, opens: false)
    check sideNeed(admitted(device(0)), true) ==
      SideNeed(device: true, probeDenied: false, opens: true)
    check sideNeed(admitted(Probed(kind: obFile)), true) ==
      SideNeed(device: false, probeDenied: false, opens: true)
    check sideNeed(admitted(Probed(kind: obAbsent)), false) ==
      SideNeed(device: false, probeDenied: false, opens: false)
