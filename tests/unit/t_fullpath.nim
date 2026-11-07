## The resolution of a path spelling: GetFullPathNameW is a string function
## but a Win32 call, so these vectors are not in the pure t_spelling.

import std/[os, strutils, unittest]
import vendor/results
import windd/[errors, openinfo, refusal, spelling, wide, win32file]

proc path(s: string): string =
  let r = resolveOperand(s, rDst)
  doAssert r.isOk, s & ": " & (if r.isErr: render(r.error, spelled("", s)) else: "")
  r.get.path

suite "resolve":
  test "device namespace paths are kept verbatim":
    for s in ["\\\\.\\C:", "\\\\.\\PhysicalDrive0", "\\\\?\\Volume{abc}",
              "\\\\.\\GLOBALROOT\\Device\\HarddiskVolume1"]:
      check path(s) == s
      check resolveOperand(s, rDst).get.spec.kind == esPath

  test "forward-slash device paths are normalised by GetFullPathNameW":
    check path("//./PhysicalDrive0") == "\\\\.\\PhysicalDrive0"

  test "a drive path gets the extended prefix":
    check path("C:\\temp\\x.bin") == "\\\\?\\C:\\temp\\x.bin"

  test "a relative path becomes absolute with the prefix":
    let p = path("x.bin")
    check p.startsWith("\\\\?\\")
    check p.endsWith("\\x.bin")

  test "a UNC path gets the UNC prefix":
    check path("\\\\server\\share\\f") == "\\\\?\\UNC\\server\\share\\f"

  test "reserved names are ordinary files under the prefix, except nul":
    check path("con.img").startsWith("\\\\?\\")
    check path("com1.img").startsWith("\\\\?\\")

  test "bare legacy device names are files in the current directory (F26)":
    # GetFullPathNameW alone maps these to \\.\NAME; the RFC promises files.
    for s in ["com1", "COM9", "con", "lpt1", "prn", "aux"]:
      let p = path(s)
      check p.startsWith("\\\\?\\")
      check p.toLowerAscii.endsWith("\\" & s.toLowerAscii)
      check not isDeviceEndpoint(resolveOperand(s, rDst).get)
    # An explicit device spelling is still the device.
    check path("\\\\.\\com1").toLowerAscii == "\\\\.\\com1"

  test "a reserved leaf keeps its directory part (F67)":
    check path("C:\\x\\com1") == "\\\\?\\C:\\x\\com1"
    check path("C:\\x\\com1.img") == "\\\\?\\C:\\x\\com1.img"

  test "every spelling of nul is the null device":
    for s in ["nul", "NUL", "Nul", "C:\\nul", "c:\\NUL"]:
      check path(s).toLowerAscii == "\\\\.\\nul"

  test "a path GetFullPathNameW refuses is refused with its code":
    let r = resolveOperand(repeat('x', 33000), rDst)
    check r.isErr
    check render(r.error, spelled("", repeat('x', 33000))) == repeat('x', 33000) & ": not a valid path: " &
      "The filename or extension is too long (error 206)"

  test "a malformed disk spelling is refused without a path call":
    check resolveOperand("disk:abc", rDst).isErr

  test "device spellings resolve to their device paths":
    check path("disk:3") == "\\\\.\\PhysicalDrive3"
    check path("vol:c") == "\\\\.\\C:"

suite "where a path lives (RFC-0002 s3b)":
  const dev = "\\Device\\"
  proc isDevice(p: Place): bool =
    p.kind == spFile and p.device.startsWith(dev) and p.device.len > dev.len and
      p.device.find('\\', dev.len) < 0

  test "a directory and a file in it live on the same volume device":
    let d = getTempDir()
    let f = d / ("windd_place_" & $getCurrentProcessId() & ".txt")
    writeFile(f, "x")
    defer: removeFile(f)
    let pd = placeOfPath(d)
    check isDevice(pd)
    check placeOfPath(f) == pd
  test "the current directory and windd's image are on a volume device":
    check isDevice(currentDirectoryPlace())
    check isDevice(imagePlace())
    check currentDirectoryPlace() == placeOfPath(getCurrentDir())
    check imagePlace() == placeOfPath(getAppFilename())
  test "a path that cannot be opened, or is empty, is unread":
    check placeOfPath("").kind == spUnread
    check placeOfPath(getTempDir() / "windd_no_such_dir_xyz" / "f").kind == spUnread
