## A `Confirmed` for the tests of what is built from one. It is minted the only
## way the code mints one: `guard`, then `answer` with --yes.

import std/options
import vendor/results
import windd/[guard, inventory, openinfo, operands, refusal, sysfacts]

const
  devA = "\\Device\\HarddiskVolume5"
  devX = "\\Device\\HarddiskVolume9"
  pin = DiskPin(identity: DiskIdentity(kind: dikRaw), serial: "SN", size: 64 * 1024 * 1024)

proc confirmedDisk*(number: int): Confirmed =
  let size = 64'i64 * 1024 * 1024
  let d = DiskInfo(number: number, bus: btUsb, serial: "SN", size: size,
                   vendor: "ACME", product: "Stick",
                   volumes: @[VolumeInfo(guidPath: "\\\\?\\Volume{a}\\", device: devA,
                                         mountPoints: @["E:\\"],
                                         extents: @[(disk: number, off: 0'i64, len: size)])],
                   pin: some(pin), attrs: some(DiskAttrs()), pool: some(pkNone))
  let facts = SystemFacts(system: some(devX), boot: some(devX), pagefiles: some(@[devX]),
                          dump: some(none(string)), host: some(none(string)))
  let nowhere = Place(kind: spNone)
  let cleared = guard(d, [], pin, [whSource: nowhere, whTrace: nowhere, whCwd: nowhere,
                                   whImage: nowhere], facts, GuardFlags())
  doAssert cleared.isOk
  let c = answer(cleared.get, true, none(string))
  doAssert c.isOk
  c.get
