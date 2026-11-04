## F48: the device queries' fallbacks, on a handle the container can make.
## A plain file handle is not a device: the alignment and geometry ioctls and
## the adapter query are all refused on it, so `sectorSize` must fall to the
## file system's logical sector size, and `adapterMaxTransfer` must treat the
## refused query as an unknown limit (the DWORD bound, rounded to the unit).
## The geometry arm that *answers*, the alignment arm that answers, and the
## CD-ROM source need a real disk or drive and are left to the host gates
## (tests/host/*.ps1, run on GitHub); `deviceKind`'s CD-ROM row is a pure
## truth table in t_devicecap.nim.

import std/[options, os, unittest]
import vendor/results
import windd/[devquery, endpoint, stop, units, wide, win32]
import ../support/scratch

const
  fileUnitsAccepted = [512, 1024, 2048, 4096, 8192, 16384, 32768, 65536]
  dwordBound = 4294966784   # 0xFFFFFFFF rounded down to a multiple of 512

proc openPlain(name: string): WinFileHandle =
  let path = scratchDir("windd-l5-devquery", name) / "f.bin"
  writeFile(path, newString(4096))
  let w = toWide(path)
  createFile(unsafeAddr w[0], GENERIC_READ,
             FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE,
             OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL)

suite "sectorSize and adapterMaxTransfer fall back when the device does not answer":
  test "a handle that answers neither device query gets the file system's sector size":
    let h = openPlain("sector")
    doAssert pointer(h) != invalidHandleValue
    defer: discard closeHandle(h)
    var buf: array[64, byte]
    # The premise: the first query really is refused on this handle.
    check queryProperty(h, spAccessAlignment, buf, noStop()).get.isErr
    let s = sectorSize(h, noStop())
    check s.isOk
    check s.get.isSome
    check int(s.get.get) in fileUnitsAccepted
    check sectorSize(h) == s.get           # windd list's form: no stop to see

  test "a refused adapter query is an unknown limit: the DWORD bound":
    let h = openPlain("adapter")
    doAssert pointer(h) != invalidHandleValue
    defer: discard closeHandle(h)
    var buf: array[64, byte]
    check queryProperty(h, spAdapter, buf, noStop()).get.isErr
    let m = adapterMaxTransfer(h, Unit(512), noStop())
    check m.isOk
    check m.get == dwordBound
    check adapterMaxTransfer(h, Unit(512)) == dwordBound

  test "the stop-less ioctl and property query report the refusal as themselves":
    let h = openPlain("stopless")
    doAssert pointer(h) != invalidHandleValue
    defer: discard closeHandle(h)
    var buf: array[64, byte]
    check queryProperty(h, spAdapter, buf).isErr
    check callBytes(h, Ioctl[void, ReplyBytes](IOCTL_DISK_GET_LENGTH_INFO), buf).isErr

suite "an empty reply buffer (L14)":
  test "is a driver refusal, not an index Defect, on both forms":
    let h = openPlain("emptybuf")
    doAssert pointer(h) != invalidHandleValue
    defer: discard closeHandle(h)
    var empty: seq[byte]
    check callBytes(h, Ioctl[void, ReplyBytes](IOCTL_DISK_GET_LENGTH_INFO), empty).isErr
    check callBytes(h, Ioctl[StoragePropertyQuery, ReplyBytes](IOCTL_STORAGE_QUERY_PROPERTY),
                    StoragePropertyQuery(propertyId: uint32(spAdapter)), empty, noStop()).get.isErr
