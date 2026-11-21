## `call` on a typed control code, on handles the container can make: a plain
## file answers a few FSCTLs and refuses the device ones, and an FSCTL that
## replies with fewer bytes than the structure asked for is a real short reply
## (FSCTL_GET_COMPRESSION answers a USHORT). The device ioctls that answer in
## full need a disk and are left to the host gates (tests/host/*.ps1).

import std/[atomics, os, unittest]
import vendor/results
import windd/[devquery, errors, stop, stopwait, wide, win32, win32error, win32io, win32own, win32port, wincodes]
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

suite "a foreign call on a handle attached to a completion port":
  # Always-dequeue is the mode where an untagged OVERLAPPED posts a packet even
  # for an inline completion, so it is the mode that tells the tag from its
  # absence.
  proc attachedFile(port: PortHandle; name: string): Owned[WinFileHandle] =
    let path = scratchDir("windd-s8-call", name) / "f.bin"
    writeFile(path, newString(4096))
    let w = toWide(path)
    var h = adopt(createFile(unsafeAddr w[0], GENERIC_READ or GENERIC_WRITE,
                             FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE,
                             OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL or FILE_FLAG_OVERLAPPED))
    require h.isOk
    require associate(port, borrow(h.get), 1'u, mrAlwaysDequeue).isOk
    move(h.get)

  proc madePort(): Owned[PortHandle] =
    var p = newPort()
    require p.isOk
    move(p.get)

  proc packets(port: PortHandle): int =
    var es: array[4, OverlappedEntry]
    reap(port, es, 200).get

  test "the ioctl completes and the next reap sees no packet":
    var port = madePort()
    var h = attachedFile(borrow(port), "attached")
    let r = call(borrow(h), fsctlGetCompression, noStop())
    check r.isOk
    check r.get.isOk
    check packets(borrow(port)) == 0

  test "control: an ioctl on an untagged OVERLAPPED does post a packet":
    var port = madePort()
    var h = attachedFile(borrow(port), "control")
    var ov = Overlapped(hEvent: createEventW(nil, 1, 0, nil))
    var returned: DWORD
    var reply: uint16
    check deviceIoControl(borrow(h), uint32(fsctlGetCompression), nil, 0, addr reply, 2,
                          addr returned, addr ov) != 0
    discard closeHandle(ov.hEvent)
    check packets(borrow(port)) == 1

suite "a foreign OVERLAPPED":
  test "its hEvent is tagged and the wait is on the unmasked event":
    var made = foreignCall()
    require made.isOk
    var fc = move(made.get)
    let ov = fc.overlapped
    check (cast[uint](ov.hEvent) and 1'u) == 1'u
    check untagged(ov.hEvent).pointer == fc.event.pointer
    check wake((WinFileHandle(nil), ov)).pointer == fc.event.pointer

  test "a pending transfer on a tagged OVERLAPPED is waited for and read back":
    let name = toWide(r"\\.\pipe\windd-s8-foreign")
    var s = adopt(createNamedPipeW(unsafeAddr name[0], PIPE_ACCESS_INBOUND or DWORD(FILE_FLAG_OVERLAPPED),
                                   PIPE_TYPE_BYTE or PIPE_WAIT, 1, 512, 512, 0, nil))
    require s.isOk
    var c = adopt(createFile(unsafeAddr name[0], GENERIC_WRITE, NO_SHARE, OPEN_EXISTING, NO_FLAGS))
    require c.isOk
    var made = foreignCall()
    require made.isOk
    var fc = move(made.get)
    var buf: array[16, byte]
    var got: DWORD
    check readFile(borrow(s.get), addr buf[0], 16, nil, fc.overlapped) == 0
    check lastError() == errIoPending
    var wrote: DWORD
    check writeFile(borrow(c.get), addr buf[0], 5, addr wrote, nil) != 0
    let r = awaitOverlapped(borrow(s.get), fc.overlapped, noStop(), addr got)
    check r.isOk
    check r.get.isOk and r.get.get == 5
