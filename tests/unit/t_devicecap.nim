## The device transfer cap: min(MaximumTransferLength, MaximumPhysicalPages *
## page size), 0 and 0xFFFFFFFF meaning unbounded, the DWORD bound, and the
## unit. Pure arithmetic, so it runs in the container (RFC-0001 s8).

import std/unittest
import windd/win32device

const unbounded = 0xFFFFFFFF'u32

suite "deviceMaxTransfer":
  test "the smaller of the two terms wins":
    check deviceMaxTransfer(262144, 33, 4096, 512) == 33 * 4096
    check deviceMaxTransfer(65536, 257, 4096, 512) == 65536
  test "0 and 0xFFFFFFFF are unbounded on either term":
    check deviceMaxTransfer(0, 17, 4096, 512) == 17 * 4096
    check deviceMaxTransfer(unbounded, 17, 4096, 512) == 17 * 4096
    check deviceMaxTransfer(65536, 0, 4096, 512) == 65536
    check deviceMaxTransfer(65536, unbounded, 4096, 512) == 65536
  test "both unbounded leaves the DWORD bound, rounded down to the unit":
    check deviceMaxTransfer(0, 0, 4096, 512) == 4294966784
    check deviceMaxTransfer(unbounded, unbounded, 4096, 4096) == 4294963200
  test "the cap is rounded down to a multiple of the unit":
    check deviceMaxTransfer(65535, 0, 4096, 512) == 65024
    check deviceMaxTransfer(0, 3, 4096, 4096) == 12288
  test "CD-ROM style device types":
    check isCdromType(0x02)
    check isCdromType(0x33)
    check not isCdromType(0x07)

suite "deviceKind":
  test "a spelling's hint wins over everything":
    for answered in [false, true]:
      for cdrom in [false, true]:
        check deviceKind(dkDisk, cdrom, answered) == dkDisk
        check deviceKind(dkVolume, cdrom, answered) == dkVolume
  test "without a hint a CD-ROM is a CD-ROM, even if the extents ioctl answers":
    check deviceKind(dkUnknown, true, false) == dkCdrom
    check deviceKind(dkUnknown, true, true) == dkCdrom
  test "without a hint, a handle the volume stack answers is a volume":
    check deviceKind(dkUnknown, false, true) == dkVolume
  test "without a hint, a handle that refuses the extents ioctl is a disk":
    check deviceKind(dkUnknown, false, false) == dkDisk
