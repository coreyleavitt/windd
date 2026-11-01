## The device transfer cap: min(MaximumTransferLength, MaximumPhysicalPages *
## page size), 0 and 0xFFFFFFFF meaning unbounded, the DWORD bound, and the
## unit. Pure arithmetic, so it runs in the container (RFC-0001 s8).

import std/[options, unittest]
import windd/[devdesc, spelling, win32device]

proc cap(mtl, mpp: uint32; pageSize, unit: int): int =
  deviceMaxTransfer(AdapterLimits(maxTransferLength: some(mtl),
                                  maxPhysicalPages: some(mpp)), pageSize, unit)

const unbounded = 0xFFFFFFFF'u32

suite "deviceMaxTransfer":
  test "the smaller of the two terms wins":
    check cap(262144, 33, 4096, 512) == 33 * 4096
    check cap(65536, 257, 4096, 512) == 65536
  test "0 and 0xFFFFFFFF are unbounded on either term":
    check cap(0, 17, 4096, 512) == 17 * 4096
    check cap(unbounded, 17, 4096, 512) == 17 * 4096
    check cap(65536, 0, 4096, 512) == 65536
    check cap(65536, unbounded, 4096, 512) == 65536
  test "both unbounded leaves the DWORD bound, rounded down to the unit":
    check cap(0, 0, 4096, 512) == 4294966784
    check cap(unbounded, unbounded, 4096, 4096) == 4294963200
  test "the cap is rounded down to a multiple of the unit":
    check cap(65535, 0, 4096, 512) == 65024
    check cap(0, 3, 4096, 4096) == 12288
  test "an absent term is unknown, the same as a failed query":
    check deviceMaxTransfer(AdapterLimits(), 4096, 512) == 4294966784
    check deviceMaxTransfer(AdapterLimits(maxTransferLength: some(65536'u32)),
                            4096, 512) == 65536
    check deviceMaxTransfer(AdapterLimits(maxPhysicalPages: some(17'u32)),
                            4096, 512) == 17 * 4096
  test "CD-ROM style device types":
    check isCdromType(0x02)
    check isCdromType(0x03)
    check isCdromType(0x33)
    check not isCdromType(0x07)

suite "deviceTypeClass":
  test "the one table":
    check deviceTypeClass(0x11) == dtPipe
    check deviceTypeClass(0x15) == dtNull
    for t in [0x02'u32, 0x03, 0x33]: check deviceTypeClass(t) == dtCdrom
    for t in [0x07'u32, 0x24, 0x1F, 0x2D, 0x08, 0x09, 0x14]:
      check deviceTypeClass(t) == dtStorage
    for t in [0x00'u32, 0x01, 0x16, 0x32]: check deviceTypeClass(t) == dtChar

suite "deviceKind":
  ## Each row asserts the kind and the signal that decided it (the `evidence=`
  ## word on the device open line, RFC-0001 s28).
  test "a spelling's claim wins over everything":
    for answered in [false, true]:
      for cdrom in [false, true]:
        for layout in [false, true]:
          let d = deviceKind(esDisk, cdrom, answered, layout)
          check d.kind == dkDisk
          check d.evidence == evHint
          let v = deviceKind(esVolume, cdrom, answered, layout)
          check v.kind == dkVolume
          check v.evidence == evHint
  test "without a claim a CD-ROM is a CD-ROM, whatever the other signals say":
    for answered in [false, true]:
      for layout in [false, true]:
        let d = deviceKind(esPath, true, answered, layout)
        check d.kind == dkCdrom
        check d.evidence == evCdrom
  test "a handle the volume stack answers is a volume, superfloppy included":
    let plain = deviceKind(esPath, false, true, false)
    check plain.kind == dkVolume
    check plain.evidence == evExtents
    let superfloppy = deviceKind(esPath, false, true, true)
    check superfloppy.kind == dkVolume
    check superfloppy.evidence == evExtents
  test "a disk needs positive evidence: refused extents and a whole-disk layout":
    let d = deviceKind(esPath, false, false, true)
    check d.kind == dkDisk
    check d.evidence == evLayout
  test "neither signal (a container's overlay C:) is a volume, on no evidence":
    let d = deviceKind(esPath, false, false, false)
    check d.kind == dkVolume
    check d.evidence == evNone
  test "evidence words are the trace contract":
    check $evHint == "hint"
    check $evCdrom == "cdrom"
    check $evExtents == "extents"
    check $evLayout == "layout"
    check $evNone == "none"
