## RFC-0007 s11b: a Win32 code and an NTSTATUS are different types, the NTSTATUS
## success test reads the high bit, and the last error is read before anything can
## replace it.

import std/unittest
import windd/[errors, win32, win32error, wincodes]

proc setLastError(code: uint32) {.importc: "SetLastError", stdcall.}

proc takesWin32(c: Win32Code) = discard

proc signTest(raw: uint32): bool =
  ## What `ntOk` was while an NTSTATUS was an int32.
  let s = cast[int32](raw)
  s >= 0 or s == cast[int32](0x80000005'u32)

suite "ntOk reads the high bit":
  test "the boundary values, as the contract states them":
    check ntOk(NtStatus(0))                  # STATUS_SUCCESS
    check ntOk(NtStatus(0x7FFFFFFF'u32))     # the largest success
    check not ntOk(NtStatus(0x80000000'u32)) # the smallest warning that is not the name overflow
    check not ntOk(NtStatus(0xFFFFFFFF'u32))
    check ntOk(STATUS_BUFFER_OVERFLOW)       # the one warning that is an answer
    check ntOk(STATUS_PENDING)               # 0x103, a success-class status

  test "it agrees with the old sign test on those values and on the named statuses":
    for raw in [0'u32, 0x7FFFFFFF'u32, 0x80000000'u32, 0xFFFFFFFF'u32, 0x80000005'u32,
                0x103'u32, 0xC0000022'u32, 0xC0000120'u32, 0xC0000008'u32, 0x80000006'u32]:
      check ntOk(NtStatus(raw)) == signTest(raw)

suite "the two codes are different types":
  test "a Win32Code and an NtStatus do not compare":
    check not compiles(Win32Code(5) == NtStatus(5))
    check compiles(Win32Code(5) == Win32Code(5))
    check compiles(NtStatus(5) == NtStatus(5))

  test "neither converts from the other, or from a plain integer, without being said":
    check not compiles(takesWin32(NtStatus(5)))
    check not compiles(takesWin32(5'u32))

suite "the last error":
  test "lastError is the calling thread's code":
    setLastError(5)
    check lastError() == errAccessDenied

  test "lastCause keeps the code it read, with the system's text for it":
    setLastError(5)
    let c = lastCause()
    check c.origin == oWin32
    check c.code == errAccessDenied
    check c.text == "Access is denied"

  test "a code the system has no text for is still the code that was read":
    # FormatMessageW fails for it and sets the last error itself: the code in
    # the Cause is the one read before the lookup.
    setLastError(99999)
    let c = lastCause()
    check c.code == Win32Code(99999)
    check c.text == ""

suite "a fixed-size query refuses the truncation warning":
  test "only a structure that ends in a name may be cut to its buffer":
    check ntAnswers(STATUS_BUFFER_OVERFLOW, mayTruncate = true)
    check not ntAnswers(STATUS_BUFFER_OVERFLOW, mayTruncate = false)

  test "every other status is read as ntOk reads it, whichever the structure":
    for raw in [0'u32, 0x7FFFFFFF'u32, 0x103'u32, 0x80000000'u32, 0xFFFFFFFF'u32,
                0xC0000022'u32, 0xC0000120'u32]:
      for truncating in [true, false]:
        check ntAnswers(NtStatus(raw), truncating) == ntOk(NtStatus(raw))

suite "an Nt wrapper answers an NtStatus":
  test "its result is read through ntFailed, and a bare sign test no longer compiles":
    var iosb: IoStatusBlock
    var info: array[64, byte]
    let h = WinFileHandle(nil)
    check compiles(ntFailed(ntQueryInformationFile(h, addr iosb, addr info[0], 64, FileNameInformationClass)))
    check not compiles(ntQueryInformationFile(h, addr iosb, addr info[0], 64, FileNameInformationClass) < 0)
    check compiles(ntFailed(ntQueryVolumeInformationFile(h, addr iosb, addr info[0], 64, FileFsDeviceInformationClass)))
    check not compiles(ntQueryVolumeInformationFile(h, addr iosb, addr info[0], 64, FileFsDeviceInformationClass) < 0)
    var lh: LinkHandle
    var oa: ObjectAttributes
    check not compiles(ntOpenSymbolicLinkObject(addr lh, 0'u32, addr oa) < 0)
    check compiles(ntFailed(ntOpenSymbolicLinkObject(addr lh, 0'u32, addr oa)))

  test "the lift keeps the bits: an invalid handle answers STATUS_INVALID_HANDLE":
    var iosb: IoStatusBlock
    var info: array[64, byte]
    let s = ntQueryInformationFile(WinFileHandle(nil), addr iosb, addr info[0], 64, FileNameInformationClass)
    check ntFailed(s)
    check s == STATUS_INVALID_HANDLE
