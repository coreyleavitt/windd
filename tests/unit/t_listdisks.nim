## `windd list`'s GUARD column: one word per disk, the verdict with default
## flags, in the inventory's order. Pure; nothing is read from the system.

import std/[options, unittest]
import windd/[guard, inventory, printable, sysfacts]

const
  devOk = r"\Device\HarddiskVolume5"
  devSys = r"\Device\HarddiskVolume6"
  devOther = r"\Device\HarddiskVolume9"

proc disk(n: int; bus: BusType; volDevice: string; pin = true): DiskInfo =
  DiskInfo(number: n, bus: bus, removable: false,
           volumes: @[VolumeInfo(guidPath: r"\\?\Volume{v" & $n & r"}\", device: volDevice,
                                 extents: @[(disk: n, off: 0'i64, len: 10'i64)],
                                 problem: printable(""))],
           pin: (if pin: some(DiskPin(identity: DiskIdentity(kind: dikRaw), serial: "SN" & $n, size: 100))
                 else: none(DiskPin)),
           attrs: some(DiskAttrs()), writable: some(true), pool: some(pkNone))

proc facts(): SystemFacts =
  SystemFacts(system: some(devSys), boot: some(devOther),
              pagefiles: some(@[devOther]),
              dump: some(none(string)), host: some(newSeq[string]()))

suite "the GUARD column":
  test "no disks, no words":
    check guardWords(Inventory().disks, Inventory().unmapped, facts()).len == 0
  test "one word per disk, in the inventory's order, each the verdict's with default flags":
    let inv = Inventory(disks: @[disk(1, btUsb, devOk),       # passes
                                 disk(2, btUsb, devSys),      # hosts the Windows volume
                                 disk(3, btSata, devOk),      # fixed, no --allow-fixed
                                 disk(4, btUsb, devOk, pin = false)])   # no pin: unread
    check guardWords(inv.disks, inv.unmapped, facts()) == @["ok", "system", "fixed", "unread"]
