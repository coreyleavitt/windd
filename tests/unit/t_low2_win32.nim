## RFC-0001 review, batch L2: the small Win32 edges (F30/F72, F35/F70, F71/F101).

import std/[options, os, strutils, unittest]
import vendor/results
import windd/[devquery, elevation, endpoint, errors, holders, relaunchwire, probe, refusal, setback, stop, uac, wide, win32, win32error, win32own,
              win32handle, win32inventory, wincodes]
import ../support/teststop

proc createDirectoryW(name: pointer; sa: pointer): int32
  {.importc: "CreateDirectoryW", stdcall, dynlib: "kernel32.dll".}

suite "openZero carries the error code of its own failure (F30, F72)":
  test "a missing path comes back as the failure, with the Win32 code":
    let z = openZero("\\\\.\\C:\\windd-no-such-dir-f30\\nope")
    check z.isErr
    check z.error.isWin32(errFileNotFound) or z.error.isWin32(errPathNotFound)

  test "an open that succeeded holds the handle":
    let z = openZero("\\\\.\\C:")
    check z.isOk
    check held(z.get)

suite "an Nt failure as its own origin (F31)":
  # A nil handle is the one failure every Nt query answers the same way: both
  # real producers, through their public doors.
  test "the handle query renders the NTSTATUS, with no Win32 code after it":
    let r = queryHandleInfo(WinFileHandle(nil), rSrc, "in", hkDeviceObject, noStop())
    check r.isOk and r.get.isErr
    check $r.get.error == "opening source in: NtQueryInformationFile failed (NTSTATUS 0xC0000008)"

  test "the classifier renders the NTSTATUS, with no Win32 code after it":
    let r = reclassify(WinFileHandle(nil), rDst, noStop())
    check r.isOk and r.get.isErr
    check $r.get.error == "opening target: NtQueryVolumeInformationFile failed (NTSTATUS 0xC0000008)"

  test "a cancelled status is the stop's only when the stop is up":
    var iosb: IoStatusBlock
    check settled(WinFileHandle(nil), iosb, STATUS_CANCELLED, noStop()).get == STATUS_CANCELLED
    let ts = newTestStop()
    check settled(WinFileHandle(nil), iosb, STATUS_CANCELLED, ts.sig).get == STATUS_CANCELLED
    ts.trigger()
    check settled(WinFileHandle(nil), iosb, STATUS_CANCELLED, ts.sig).isErr

  test "the adapter's exit reads an Nt cancel like a Win32 one":
    let cancelled = WinddError(op: opOpen, role: rSrc,
                               cause: ntCause("NtQueryInformationFile", STATUS_CANCELLED))
    let failedCall = Asked[int].ok(Result[int, WinddError].err(cancelled))
    let quiet = setback(failedCall, noStop())
    check quiet.error.kind == sbFailed
    check render(quiet.error, spelled("S", "D")) == "opening source: NtQueryInformationFile failed (NTSTATUS 0xC0000120)"
    let ts = newTestStop()
    ts.trigger()
    check setback(failedCall, ts.sig).error.kind == sbStopped

suite "the elevation hint on a device, through the funnel (F31)":
  # No seam reaches an Nt denial in the real open, the container's token is
  # elevated, and on a host an unelevated device open is refused at CreateFileW
  # with Win32 code 5, so the NT arm has no producer outside this test (RFC-0007
  # w10). The funnel every device failure passes is asked directly, with the
  # token's answer supplied.
  proc notElevated(): bool {.raises: [].} = false
  proc isElevated(): bool {.raises: [].} = true
  proc neverAsked(): bool {.raises: [].} =
    doAssert false, "the token is asked only once the predicate holds"
    false

  let denied = WinddError(op: opOpen, role: rSrc, endpoint: "\\\\.\\PhysicalDrive3",
                          cause: ntCause("NtQueryInformationFile", STATUS_ACCESS_DENIED))

  test "an NT denial carries the hint under a token that is not elevated":
    check $hintedOnDevice(denied, notElevated) ==
      "opening source \\\\.\\PhysicalDrive3: NtQueryInformationFile failed " &
      "(NTSTATUS 0xC0000022); run from an elevated prompt"

  test "a Win32 denial still does":
    var e = denied
    e.cause = win32Cause(Win32Code(5), "Access is denied")
    check hintedOnDevice(e, notElevated).hint == elevationHint

  test "an elevated token gets no hint":
    check hintedOnDevice(denied, isElevated).hint == ""

  test "any other failure gets no hint, and the token is not asked":
    var e = denied
    e.cause = ntCause("NtQueryInformationFile", STATUS_CANCELLED)
    check hintedOnDevice(e, neverAsked).hint == ""
    e.cause = win32Cause(Win32Code(87), "x")
    check hintedOnDevice(e, neverAsked).hint == ""

  test "the probe's report asks the same predicate, on a file endpoint no":
    check elevationHintFor(denied.cause, true, notElevated).isSome
    check elevationHintFor(denied.cause, false, neverAsked).isNone

  test "deviceOpenFailure stamps the refusal of the open's own CreateFile; other failures are not stamped":
    let refused = deviceOpenFailure(rDst, "\\\\.\\PhysicalDrive3", win32Cause(Win32Code(87), "x"))
    check refused.createRefused
    check refused.op == opOpen and refused.role == rDst
    check not hintedOnDevice(denied, isElevated).createRefused

suite "settled never reads a pending status as the answer (F71, F101)":
  proc pendingIosb(): IoStatusBlock =
    IoStatusBlock(status: cast[pointer](uint(uint32(STATUS_PENDING))))

  test "a wait the OS refuses on a request still pending is a failure":
    var iosb = pendingIosb()
    let st = settled(WinFileHandle(nil), iosb, STATUS_PENDING, noStop())
    check st.get == STATUS_INVALID_HANDLE
    check ntFailed(st.get)

  test "the same with a stop that can wake the wait":
    var iosb = pendingIosb()
    let ts = newTestStop()
    let st = settled(WinFileHandle(nil), iosb, STATUS_PENDING, ts.sig)
    check st.get == STATUS_INVALID_HANDLE

  test "a refused wait on a request that did complete reads its status":
    var iosb = IoStatusBlock(status: cast[pointer](0'u))
    check settled(WinFileHandle(nil), iosb, STATUS_PENDING, noStop()).get == NtStatus(0)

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
    let h = createFile(addr w[0], GENERIC_READ or GENERIC_WRITE, NO_SHARE, CREATE_NEW,
                       FILE_ATTRIBUTE_NORMAL)
    doAssert pointer(h) != invalidHandleValue, "could not create the stream (error " & $lastError() & ")"
    doAssert (file.len - 4) > 1100
    let id = queryIdentity(h, noStop())
    discard closeHandle(h)
    check id.isOk
    check id.get.isSome
    check id.get.get.stream == "str"

suite "the name retry is sized by a capped length (L11)":
  test "a name within the NT path limit gets its length plus the header":
    check retryNameBuffer(2000).get == 2000 + offsetOf(FileNameInfo, fileName)
    check retryNameBuffer(uint32(maxNameBytes)).isSome
    check maxNameBytes == 2 * 32767

  test "a length above the limit is not sized for, however large":
    check retryNameBuffer(uint32(maxNameBytes) + 1).isNone
    check retryNameBuffer(0xFFFFFFFF'u32).isNone

suite "setInfoEx sets a structure by its own class, beside getInfoEx":
  proc scratch(): string =
    getTempDir().replace('/', '\\') & "windd-setinfo-" & $getCurrentProcessId()

  test "the end of file moves, and the handle reads it back":
    let path = scratch()
    let w = toWide(path)
    let h = createFile(addr w[0], GENERIC_READ or GENERIC_WRITE, NO_SHARE, CREATE_NEW,
                       FILE_ATTRIBUTE_NORMAL)
    doAssert pointer(h) != invalidHandleValue, "could not create the file (error " & $lastError() & ")"
    let set = setInfoEx(h, FileEndOfFileInfo(endOfFile: 4096))
    var size: int64
    let got = getFileSizeEx(h, addr size)
    discard closeHandle(h)
    removeFile(path)
    check set.isOk
    check got != 0
    check size == 4096

  test "a refusal is the Cause of the call, read where it failed":
    let r = setInfoEx(WinFileHandle(nil), FileEndOfFileInfo(endOfFile: 0))
    check r.isErr
    check r.error.isWin32(errInvalidHandle)

suite "the hand-laid headers are read by name":
  test "FILE_NAME_INFORMATION's length is its first DWORD, and a short buffer has none":
    check fileNameLength([6'u8, 0, 0, 0, 0x61, 0, 0x62, 0, 0x63, 0]) == 6'u32
    check fileNameLength([6'u8, 0, 0]) == 0'u32
    check fileNameLength(newSeq[byte]()) == 0'u32

  test "the page size is the SYSTEM_INFO member, a power of two of at least 4096":
    let p = pageSize()
    check p >= 4096
    check (p and (p - 1)) == 0

proc askedYes(): bool {.nimcall, raises: [].} = true
proc askedNo(): bool {.nimcall, raises: [].} = false
proc askedNever(): bool {.nimcall, raises: [].} = raise newException(Defect, "token asked")

suite "withWriteHint (s9d)":
  let denied = win32Cause(errAccessDenied, "Access is denied")
  let open = WinddError(op: opOpen, role: rDst, cause: denied)

  test "an elevated refused open gains the policy hint; a non-elevated one is left to the elevation hint":
    check withWriteHint(open, true, true, askedYes).hint == removableWritePolicyHint
    check withWriteHint(open, true, true, askedNo).hint == ""

  test "an existing hint is kept":
    var h = open
    h.hint = elevationHint
    check withWriteHint(h, true, true, askedYes).hint == elevationHint

  test "the token is asked only for an access-denied open":
    let w = WinddError(op: opWrite, role: rDst, cause: denied)
    check withWriteHint(w, true, true, askedNever).hint == controlledFolderAccessHint
    let p = WinddError(op: opWrite, role: rDst, cause: win32Cause(errWriteProtect))
    check withWriteHint(p, true, false, askedNever).hint == writeProtectHint
    check withWriteHint(w, false, true, askedNever).hint == ""

suite "the token state and the standing from the host (RFC-0009 s1b-i-a)":
  test "the token query answers, and a failed query is tkUnknown rather than a failure":
    check processTokenState() in {tkElevated, tkLimited, tkUnknown}

  test "processIsElevated is elevatedOf the token state":
    check processIsElevated() == elevatedOf(processTokenState())

  test "the standing answers in the container, its token the token state":
    let s = standing()
    check s.token == processTokenState()
    check s.session in {seInteractive, seNoConsole, seNoDesktop}

suite "the relaunch declarations (RFC-0009 s3c-decl)":
  test "the structures are their x64 SDK sizes, and the fields read are at the SDK offsets":
    check sizeof(ShellExecuteInfo) == 112              # SHELLEXECUTEINFOW
    check offsetOf(ShellExecuteInfo, fMask) == 4
    check offsetOf(ShellExecuteInfo, hwnd) == 8
    check offsetOf(ShellExecuteInfo, verb) == 16
    check offsetOf(ShellExecuteInfo, file) == 24
    check offsetOf(ShellExecuteInfo, parameters) == 32
    check offsetOf(ShellExecuteInfo, directory) == 40
    check offsetOf(ShellExecuteInfo, nShow) == 48
    check offsetOf(ShellExecuteInfo, hInstApp) == 56
    check offsetOf(ShellExecuteInfo, hProcess) == 104
    check sizeof(ProcessBasicInformation) == 48        # PROCESS_BASIC_INFORMATION
    check offsetOf(ProcessBasicInformation, uniqueProcessId) == 32
    check offsetOf(ProcessBasicInformation, inheritedFromUniqueProcessId) == 40
    check sizeof(StartupInfo) == 104                   # STARTUPINFOW
    check offsetOf(StartupInfo, desktop) == 16
    check offsetOf(StartupInfo, dwFlags) == 60
    check offsetOf(StartupInfo, wShowWindow) == 64
    check offsetOf(StartupInfo, hStdInput) == 80
    check offsetOf(StartupInfo, hStdError) == 96
    check sizeof(ProcessInformation) == 24             # PROCESS_INFORMATION
    check offsetOf(ProcessInformation, hThread) == 8
    check offsetOf(ProcessInformation, dwProcessId) == 16

  test "GetProcessTimes on this process answers TRUE with a creation time":
    var created, exited, kernel, user: FileTime
    check getProcessTimes(getCurrentProcess(), addr created, addr exited, addr kernel, addr user) != 0
    check (created.low or created.high) != 0

  test "GetConsoleWindow returns, a window or NULL when there is no console":
    discard getConsoleWindow()

suite "the account's own identity (RFC-0009 s3e)":
  test "TOKEN_USER is its x64 SDK size, and its fields are at the SDK offsets":
    check sizeof(TokenUser) == 16
    check offsetOf(TokenUser, sid) == 0
    check offsetOf(TokenUser, attributes) == 8

  test "the own SID string is well formed and the same on every read":
    let a = ownUserSid()
    check a.isSome
    check isSidString(a.get)
    check ownUserSid() == a

  test "the account name is a DOMAIN-qualified name, or the fallback":
    let sid = ownUserSid().get
    let name = ownAccountName(sid)
    check name.len > 0
    check name == sid or name.contains({char(92)})

  test "the debug privilege answers a bool without raising, the same twice":
    let first = enableDebugPrivilege()
    check enableDebugPrivilege() == first
