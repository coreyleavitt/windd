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
  ## Each row asserts the kind and the signal that decided it (the `evidence=`
  ## word on the device open line, RFC-0001 s28).
  test "a spelling's hint wins over everything":
    for answered in [false, true]:
      for cdrom in [false, true]:
        for layout in [false, true]:
          let d = deviceKind(dkDisk, cdrom, answered, layout)
          check d.kind == dkDisk
          check d.evidence == evHint
          let v = deviceKind(dkVolume, cdrom, answered, layout)
          check v.kind == dkVolume
          check v.evidence == evHint
  test "without a hint a CD-ROM is a CD-ROM, whatever the other signals say":
    for answered in [false, true]:
      for layout in [false, true]:
        let d = deviceKind(dkUnknown, true, answered, layout)
        check d.kind == dkCdrom
        check d.evidence == evCdrom
  test "a handle the volume stack answers is a volume, superfloppy included":
    let plain = deviceKind(dkUnknown, false, true, false)
    check plain.kind == dkVolume
    check plain.evidence == evExtents
    let superfloppy = deviceKind(dkUnknown, false, true, true)
    check superfloppy.kind == dkVolume
    check superfloppy.evidence == evExtents
  test "a disk needs positive evidence: refused extents and a whole-disk layout":
    let d = deviceKind(dkUnknown, false, false, true)
    check d.kind == dkDisk
    check d.evidence == evLayout
  test "neither signal (a container's overlay C:) is a volume, on no evidence":
    let d = deviceKind(dkUnknown, false, false, false)
    check d.kind == dkVolume
    check d.evidence == evNone
  test "evidence words are the trace contract":
    check $evHint == "hint"
    check $evCdrom == "cdrom"
    check $evExtents == "extents"
    check $evLayout == "layout"
    check $evNone == "none"
