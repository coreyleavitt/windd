## s6: the pure spelling layer. No handle is opened here; GetFullPathNameW is
## a string function, so it is allowed.

import std/[strutils, unittest]
import vendor/results
import windd/[errors, spelling]

proc path(s: string): string =
  let r = classify(s)
  doAssert r.isOk, s & ": " & (if r.isErr: r.error.msg else: "")
  r.get.path

proc refusal(s: string): string =
  let r = classify(s)
  doAssert r.isErr, s & " was accepted as " & r.get.path
  r.error.msg

suite "device spellings":
  test "disk:N maps to PhysicalDriveN with a disk hint":
    let r = classify("disk:3")
    check r.isOk
    check r.get.path == "\\\\.\\PhysicalDrive3"
    check r.get.hint == hkDisk

  test "leading zeros in disk:N are dropped from the device name":
    check classify("disk:007").get.path == "\\\\.\\PhysicalDrive7"
    check classify("disk:0").get.path == "\\\\.\\PhysicalDrive0"
    check classify("disk:000").get.path == "\\\\.\\PhysicalDrive0"
    check classify("disk:007").get.hint == hkDisk

  test "vol:X and vol:X: map to the drive device with a volume hint":
    for s in ["vol:C", "vol:C:", "vol:c"]:
      let r = classify(s)
      check r.isOk
      check r.get.path == "\\\\.\\" & s[4].toUpperAscii & ":"
      check r.get.hint == hkVolume

  test "vol:{GUID} maps to the Volume path":
    let g = "{01234567-89ab-cdef-0123-456789abcdef}"
    let r = classify("vol:" & g)
    check r.isOk
    check r.get.path == "\\\\?\\Volume" & g
    check r.get.hint == hkVolume

  test "malformed disk: and vol: are refused":
    for s in ["disk:", "disk:x", "disk:-1", "vol:", "vol:CD", "vol:1", "vol:{nope}"]:
      check classify(s).isErr

suite "refused spellings":
  test "bare X: is drive-relative and suggests vol:X":
    for s in ["C:", "c:", "Z:"]:
      let m = refusal(s)
      check ("vol:" & s[0].toUpperAscii) in m or ("vol:" & s[0]) in m

  test "- names RFC-0006":
    check "RFC-0006" in refusal("-")

suite "paths":
  test "device namespace paths are kept verbatim":
    for s in ["\\\\.\\C:", "\\\\.\\PhysicalDrive0", "\\\\?\\Volume{abc}",
              "\\\\.\\GLOBALROOT\\Device\\HarddiskVolume1"]:
      check path(s) == s
      check classify(s).get.hint == hkPath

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
      check not classify(s).get.isDeviceEndpoint
    # An explicit device spelling is still the device.
    check path("\\\\.\\com1").toLowerAscii == "\\\\.\\com1"

  test "a reserved leaf keeps its directory part (F67)":
    # On OS builds that map directory-qualified legacy names, GetFullPathNameW
    # turns C:\x\com1 into \\.\com1; the rebuilt name is the directory's full
    # path plus the leaf, never ".\" in front of the whole spelling.
    check splitLeaf("com1") == (".\\", "com1")
    check splitLeaf("C:\\x\\com1") == ("C:\\x\\", "com1")
    check splitLeaf("x/aux") == ("x/", "aux")
    check splitLeaf("C:con") == ("C:", "con")
    check splitLeaf("com1:s") == (".\\", "com1:s")        # a stream is not a directory
    check path("C:\\x\\com1") == "\\\\?\\C:\\x\\com1"
    check path("C:\\x\\com1.img") == "\\\\?\\C:\\x\\com1.img"

  test "every spelling of nul is the null device":
    # Older Windows also mapped nul.txt; this build's GetFullPathNameW does
    # not, and the layer follows whatever GetFullPathNameW yields.
    for s in ["nul", "NUL", "Nul", "C:\\nul", "c:\\NUL"]:
      check path(s).toLowerAscii == "\\\\.\\nul"

suite "isDeviceEndpoint":
  proc dev(s: string): bool =
    let r = classify(s)
    doAssert r.isOk, s
    isDeviceEndpoint(r.get)

  test "disk and vol spellings are devices":
    for s in ["disk:0", "vol:E", "vol:E:", "vol:{01234567-89ab-cdef-0123-456789abcdef}"]:
      check dev(s)

  test "raw device-namespace paths are devices":
    for s in ["\\\\.\\E:", "\\\\.\\PhysicalDrive3", "\\\\?\\Volume{abc}",
              "\\\\?\\GLOBALROOT\\Device\\HarddiskVolume1",
              "\\\\.\\GLOBALROOT\\Device\\HarddiskVolume1"]:
      check dev(s)

  test "a bare \\\\?\\X: is the volume, not a file":
    for s in ["\\\\?\\C:", "\\\\?\\c:"]:
      check dev(s)

  test "file paths are not devices":
    for s in ["x.bin", "C:\\temp\\x.bin", "\\\\?\\C:\\x", "\\\\?\\c:\\x",
              "\\\\server\\share\\f", "\\\\?\\UNC\\server\\share\\f"]:
      check not dev(s)
