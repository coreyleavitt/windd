## `call` on a typed control code, on handles the container can make: a plain
## file answers a few FSCTLs and refuses the device ones, and an FSCTL that
## replies with fewer bytes than the structure asked for is a real short reply
## (FSCTL_GET_COMPRESSION answers a USHORT). The device ioctls that answer in
## full need a disk and are left to the host gates (tests/host/*.ps1).

import std/[atomics, os, unittest]
import vendor/results
import windd/[devquery, errors, stop, wide, win32]
import ../support/scratch

const
  fsctlGetCompression = Ioctl[void, uint16](ctlCode(dtFileSystem, 15, imBuffered, caAny))
  fsctlGetCompressionAsDword = Ioctl[void, uint32](ctlCode(dtFileSystem, 15, imBuffered, caAny))
  fsctlSetSparse = Ioctl[void, void](ctlCode(dtFileSystem, 0x31, imBuffered, caAny))
  ioctlDiskLength = Ioctl[void, int64](IOCTL_DISK_GET_LENGTH_INFO)

proc openFile(name: string; access: Access): WinFileHandle =
  let path = scratchDir("windd-s14c-call", name) / "f.bin"
  writeFile(path, newString(4096))
  let w = toWide(path)
  createFile(unsafeAddr w[0], access,
             FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE,
             OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL)

suite "call on a typed control code":
  test "a reply of the structure's size is the structure":
    let h = openFile("full", GENERIC_READ)
    doAssert pointer(h) != invalidHandleValue
    defer: discard closeHandle(h)
    let r = call(h, fsctlGetCompression, noStop())
    check r.isOk
    check r.get.isOk
    check call(h, fsctlGetCompression).isOk       # windd list's form: no stop to see

  test "a shorter reply than the structure is the reply truncated, in windd's words":
    let h = openFile("short", GENERIC_READ)
    doAssert pointer(h) != invalidHandleValue
    defer: discard closeHandle(h)
    let r = call(h, fsctlGetCompressionAsDword, noStop())
    check r.isOk
    check r.get.isErr
    if r.get.isErr:
      check r.get.error.origin == oOwn
      check r.get.error.text == "the reply was truncated"
    check call(h, fsctlGetCompressionAsDword).error.text == "the reply was truncated"

  test "a control code with no reply is a success without one":
    let h = openFile("void", GENERIC_WRITE)
    doAssert pointer(h) != invalidHandleValue
    defer: discard closeHandle(h)
    let r = call(h, fsctlSetSparse, noStop())
    check r.isOk
    check r.get.isOk

  test "a refused code is the Cause read at the call":
    let h = openFile("refused", GENERIC_READ)
    doAssert pointer(h) != invalidHandleValue
    defer: discard closeHandle(h)
    let r = call(h, ioctlDiskLength, noStop())
    check r.isOk
    check r.get.isErr
    if r.get.isErr: check r.get.error.origin == oWin32

  test "a stop already set is the stop, not a failure":
    let h = openFile("stopped", GENERIC_READ)
    doAssert pointer(h) != invalidHandleValue
    defer: discard closeHandle(h)
    var flag: Atomic[bool]
    flag.store(true)
    check call(h, ioctlDiskLength, initStop(addr flag)).isErr
