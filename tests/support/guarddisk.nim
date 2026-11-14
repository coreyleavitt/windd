## `guard` is private to guard.nim: its one caller is `guardTarget`. A test that
## holds a disk row and the pin its probe read reaches the guard the way the
## code does, through a whole-disk probe of that row.

import std/options
import vendor/results
import windd/[guard, inventory, openinfo, probetypes, refusal, sysfacts, win32types]

const diskDevice = 0x07'u32  # FILE_DEVICE_DISK

proc guardDisk*(row: DiskInfo; unmapped: openArray[VolumeInfo]; pin: Option[DiskPin];
                src: SourcePlace; sys: SystemFacts; flags: GuardFlags): Result[Clearance, Refusal] =
  ## The guard over `row` as a whole-disk target whose probe read `pin`.
  let probed = Probed(kind: obStorageDevice, deviceType: diskDevice,
                      deviceNumber: some(DeviceNumber(deviceType: diskDevice,
                                                      deviceNumber: uint32(row.number),
                                                      partitionNumber: 0)),
                      pin: pin)
  guardTarget(probed, [row], unmapped, src, sys, flags, tkDisk)
