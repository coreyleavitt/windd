## The device transfer cap: min(MaximumTransferLength, MaximumPhysicalPages *
## page size), 0 and 0xFFFFFFFF meaning unbounded, the DWORD bound, and the
## unit. Pure arithmetic, so it runs in the container (RFC-0001 s8).

import std/[options, unittest]
import windd/[devdesc, openinfo, openplan, spelling, units, win32device, win32types]
import ../support/[bigfile, confirmed, teststop]

proc cap(mtl, mpp: uint32; pageSize, unit: int): int =
  deviceMaxTransfer(AdapterLimits(maxTransferLength: some(mtl),
                                  maxPhysicalPages: some(mpp)), pageSize, Unit(unit))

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
    check deviceMaxTransfer(AdapterLimits(), 4096, Unit(512)) == 4294966784
    check deviceMaxTransfer(AdapterLimits(maxTransferLength: some(65536'u32)),
                            4096, Unit(512)) == 65536
    check deviceMaxTransfer(AdapterLimits(maxPhysicalPages: some(17'u32)),
                            4096, Unit(512)) == 17 * 4096
  test "CD-ROM style device types":
    check isCdromType(0x02)
    check isCdromType(0x03)
    check isCdromType(0x33)
    check not isCdromType(0x07)
  test "disk device type":
    check isDiskType(0x07)
    check not isDiskType(0x02)
    check not isDiskType(0x08)
    check not isDiskType(0x24)

suite "dwordBound":
  test "a file's transfer bound is the device bound with no adapter limit":
    check dwordBound(Unit(512)) == 4294966784
    for u in [512, 1024, 4096, 65536]:
      check dwordBound(Unit(u)) == deviceMaxTransfer(AdapterLimits(), 4096, Unit(u))
      check dwordBound(Unit(u)) mod u == 0
      check dwordBound(Unit(u)) <= 0xFFFFFFFF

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

# Each literal below is the value the code carried before ctlCode replaced it;
# none is computed from ctlCode, or the vector would prove nothing.
suite "ctlCode":
  test "every production control code equals the literal it replaced":
    check IOCTL_DISK_GET_DRIVE_GEOMETRY_EX == 0x000700A0'u32
    check IOCTL_DISK_GET_PARTITION_INFO_EX == 0x00070048'u32
    check IOCTL_DISK_GET_LENGTH_INFO == 0x0007405C'u32
    check IOCTL_STORAGE_QUERY_PROPERTY == 0x002D1400'u32
    check FSCTL_ALLOW_EXTENDED_DASD_IO == 0x00090083'u32
    check FSCTL_LOCK_VOLUME == 0x00090018'u32
    check FSCTL_UNLOCK_VOLUME == 0x0009001C'u32
    check FSCTL_DISMOUNT_VOLUME == 0x00090020'u32
    check IOCTL_DISK_UPDATE_PROPERTIES == 0x00070140'u32
    check IOCTL_STORAGE_GET_DEVICE_NUMBER == 0x002D1080'u32
    check IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS == 0x00560000'u32
    check IOCTL_DISK_GET_DRIVE_LAYOUT_EX == 0x00070050'u32
  test "the test-only control codes equal the literals they replaced":
    check FSCTL_REQUEST_OPLOCK == 0x00090240'u32
    check FSCTL_SET_SPARSE == 0x000900C4'u32
  test "the access bits sit above the function number, the device type above both":
    check ctlCode(dtDisk, 0x17, imBuffered, caRead) == 0x0007405C'u32
    check ctlCode(dtFileSystem, 0x20, imNeither, caAny) == 0x00090083'u32
    check ctlCode(dtVolume, 0, imBuffered, caAny) == 0x00560000'u32

suite "deviceCaps":
  ## The role and caps win32device gives the endpoint come from the plan. The
  ## real open of a physical disk is host-only (the container sees none), so
  ## this is the container's reach of the plan-to-endpoint path.
  test "a device read is {cRead}, a source":
    check deviceCaps(devicePlan()) == {cRead}
    check devicePlan().plan.role == rSrc
  test "a device write is {cRead, cWrite}, a destination, and never cResize":
    let w = deviceWritePlan(confirmedDisk(3))
    check deviceCaps(w.device) == {cRead, cWrite}
    check w.plan.role == rDst
    # plan.nim sizes a write by `cResize in dst.caps`: without it the target
    # must already hold the write and the plan is eofKeep (t_plan_edges).
    check cResize notin deviceCaps(w.device)
