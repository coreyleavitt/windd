## A `Confirmed` for the tests of what is built from one. It is minted the only
## way the code mints one: `guard` (or `guardTarget`, for a volume target), then
## `answer` with --yes.

import std/options
import vendor/results
import windd/[guard, inventory, openinfo, printable, probetypes, refusal, sysfacts, win32types]
from windd/devdesc import fileDeviceDisk
import guarddisk

const
  devA = "\\Device\\HarddiskVolume5"
  devB = "\\Device\\HarddiskVolume6"
  secondVolume* = "\\\\?\\Volume{b}\\"
    ## The second volume (F:) of `confirmedDisk(n, second = true)`.
  devX ="\\Device\\HarddiskVolume9"
  confirmedPin* = DiskPin(identity: DiskIdentity(kind: dikRaw), serial: "SN", size: 64 * 1024 * 1024)
    ## The pin of the disk `confirmedDisk` confirms: what a fake write handle must read back.
  confirmedVolume* = "\\\\?\\Volume{a}\\"
    ## The one volume of that disk, mounted as E:.
  confirmedExtent* = VolumePin(disk: 3, off: 1024 * 1024, len: 63 * 1024 * 1024)
    ## That volume's extent, for `confirmedVolumeTarget(3)`: what a fake write
    ## handle must read back for a volume target.
  pin = confirmedPin

proc theDisk(number: int; second = false): DiskInfo =
  let size = 64'i64 * 1024 * 1024
  var vols = @[VolumeInfo(guidPath: confirmedVolume, device: devA,
                          mountPoints: @[lit("E:\\")],
                          extents: @[(disk: number, off: confirmedExtent.off,
                                      len: confirmedExtent.len)])]
  if second:
    vols.add VolumeInfo(guidPath: secondVolume, device: devB, mountPoints: @[lit("F:\\")],
                        extents: @[(disk: number, off: 0'i64, len: confirmedExtent.off)])
  DiskInfo(number: number, bus: btUsb, serial: printable("SN"), size: size,
           vendor: lit("ACME"), product: lit("Stick"),
           volumes: vols,
           pin: some(pin), attrs: some(DiskAttrs()), writable: some(true), pool: some(pkNone))

let facts = SystemFacts(system: some(devX), boot: some(devX), pagefiles: some(@[devX]),
                        dump: some(none(string)), host: some(newSeq[string]()))
let nowhere = Place(kind: spNone)
let places: SourcePlace = [whSource: nowhere, whTrace: nowhere, whCwd: nowhere, whImage: nowhere]

proc confirmedDisk*(number: int; second = false): Confirmed =
  ## The whole disk `number`, cleared and confirmed with --yes; `second` adds
  ## a second volume, F:.
  let cleared = guardDisk(theDisk(number, second), [], some(pin), places, facts, GuardFlags())
  doAssert cleared.isOk
  let c = answer(cleared.get, true, none(string))
  doAssert c.isOk
  c.get

proc confirmedVolumeTarget*(number: int): Confirmed =
  ## The one volume (E:) of disk `number` as the target (RFC-0002 s13a): the
  ## probe read its partition number, its extent and its disk's pin.
  let probed = Probed(kind: obStorageDevice, deviceType: fileDeviceDisk,
                      deviceNumber: some(DeviceNumber(deviceType: fileDeviceDisk,
                                                      deviceNumber: uint32(number),
                                                      partitionNumber: 2)),
                      pin: some(pin),
                      extent: some(ProbedExtent(kind: peOne,
                        pin: VolumePin(disk: number, off: confirmedExtent.off,
                                       len: confirmedExtent.len))))
  let cleared = guardTarget(probed, [theDisk(number)], [], places, facts, GuardFlags(), tkVolume)
  doAssert cleared.isOk, (if cleared.isErr: render(cleared.error, spelled("", "vol:E")) else: "")
  let c = answer(cleared.get, true, none(string))
  doAssert c.isOk
  c.get
