## RFC-0001 review, batch L2: the small Win32 edges (F30/F72, F35/F70, F71/F101,
## F84).

import std/[atomics, options, os, strutils, unittest]
import vendor/results
import windd/[alignedbuf, endpoint, errors, faults, identity, stop, wide, win32,
              win32handle, win32inventory, win32io]
import ../support/teststop

proc createDirectoryW(name: pointer; sa: pointer): int32
  {.importc: "CreateDirectoryW", stdcall, dynlib: "kernel32.dll".}

suite "openZero carries the error code of its own failure (F30, F72)":
  test "a missing path comes back as an invalid handle with the Win32 code":
    let z = openZero("\\\\.\\C:\\windd-no-such-dir-f30\\nope")
    check z.oh.h == invalidHandleValue
    check z.code in [ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND]

  test "an open that succeeded carries no code":
    let z = openZero("\\\\.\\C:")
    check z.oh.h != invalidHandleValue
    check z.code == 0

suite "settled never reads a pending status as the answer (F71, F101)":
  proc pendingIosb(): IoStatusBlock =
    IoStatusBlock(status: cast[pointer](uint(STATUS_PENDING)))

  test "a wait the OS refuses on a request still pending is a failure":
    var iosb = pendingIosb()
    let st = settled(nil, iosb, STATUS_PENDING, noStop())
    check st == STATUS_INVALID_HANDLE
    check st < 0

  test "the same with a stop that can wake the wait":
    var iosb = pendingIosb()
    let ts = newTestStop()
    let st = settled(nil, iosb, STATUS_PENDING, ts.sig)
    check st == STATUS_INVALID_HANDLE

  test "a refused wait on a request that did complete reads its status":
    var iosb = IoStatusBlock(status: cast[pointer](0'u))
    check settled(nil, iosb, STATUS_PENDING, noStop()) == 0

suite "queryIdentity keeps the stream of a very long name (F35, F70)":
  proc longDir(): string =
    ## Under the extended prefix, well past the 1022 characters the old buffer held.
    var p = "\\\\?\\" & getTempDir().replace('/', '\\') & "windd-low2-f35-" & $getCurrentProcessId()
    for i in 0 ..< 6:
      p = p & "\\" & repeat(chr(ord('a') + i), 200)
    p

  test "f:s on a path of over 1200 characters is still stream s":
    let dir = longDir()
    var at = 0
    while true:                                  # each level in turn: createDir is not prefix-aware
      at = dir.find({'\\'}, at + 1)
      let part = if at < 0: dir else: dir[0 ..< at]
      if part.len > 12:
        let pw = toWide(part)
        discard createDirectoryW(addr pw[0], nil)
      if at < 0: break
    let file = dir & "\\f.bin"
    let w = toWide(file & ":Str")
    let h = createFileW(addr w[0], GENERIC_READ or GENERIC_WRITE, 0, nil, CREATE_NEW,
                        FILE_ATTRIBUTE_NORMAL, nil)
    doAssert h != invalidHandleValue, "could not create the stream (error " & $getLastError() & ")"
    doAssert (file.len - 4) > 1100
    let id = queryIdentity(h, rSrc, noStop())
    discard closeHandle(h)
    check id.isOk
    check id.get.isSome
    check id.get.get.stream == "str"

suite "finishWin32Io waits for a transfer it could not ask about (F84)":
  var cancelled: Atomic[bool]
  var victim: Handle

  proc canceller() {.thread.} =
    sleep(300)
    cancelled.store(true)
    discard cancelIoEx(victim, nil)

  test "GetOverlappedResult failing on a bad handle does not settle a record in flight":
    victim = hungReadHandle()
    doAssert victim != invalidHandleValue
    cancelled.store(false)
    let io = newWin32Io(rSrc, "x").get
    let buf = newAlignedBuf(512).get
    check startWin32Io(victim, rSrc, "x", io, ioRead, 0, 512, buf.data) == stPending
    var t: Thread[void]
    createThread(t, canceller)
    let r = finishWin32Io(nil, rSrc, "x", io)       # a handle that cannot be waited on
    check cancelled.load()                          # it returned only once the read was released
    check r.isErr
    joinThread(t)
    discard closeHandle(victim)
