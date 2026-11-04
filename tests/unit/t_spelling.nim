## The pure spelling layer: classify reads the text, qualify builds the open
## path from a resolved full path. No Win32 call is made here; the
## GetFullPathNameW vectors are t_fullpath's.

import std/[strutils, unittest]
import vendor/results
import windd/[errors, refusal, spelling]

proc spec(s: string): EndpointSpec =
  let r = classify(s)
  doAssert r.isOk, s & ": " & (if r.isErr: render(aboutSide(r.error, rSrc), spelled(s, "")) else: "")
  r.get

proc refusal(s: string): string =
  let r = classify(s)
  doAssert r.isErr, s & " was accepted"
  render(aboutSide(r.error, rSrc), spelled(s, ""))

suite "device spellings":
  test "disk:N is a disk spec and opens PhysicalDriveN":
    let s = spec("disk:3")
    check s.kind == esDisk
    check s.disk == 3
    check s.spelling == "disk:3"
    check qualify(s).path == "\\\\.\\PhysicalDrive3"
    check s.kind == esDisk

  test "leading zeros in disk:N are dropped from the device name":
    check qualify(spec("disk:007")).path == "\\\\.\\PhysicalDrive7"
    check qualify(spec("disk:0")).path == "\\\\.\\PhysicalDrive0"
    check qualify(spec("disk:000")).path == "\\\\.\\PhysicalDrive0"
    check spec("disk:007").disk == 7
    check spec("disk:9999").disk == 9999

  test "vol:X and vol:X: are a lettered volume and open the drive device":
    for s in ["vol:C", "vol:C:", "vol:c"]:
      let sp = spec(s)
      check sp.kind == esVolume
      check sp.vol.form == vfLetter
      check sp.vol.letter == s[4].toUpperAscii
      check qualify(sp).path == "\\\\.\\" & s[4].toUpperAscii & ":"
      check sp.kind == esVolume

  test "vol:{GUID} is a GUID volume and opens the Volume path":
    let g = "{01234567-89ab-cdef-0123-456789abcdef}"
    let sp = spec("vol:" & g)
    check sp.kind == esVolume
    check sp.vol.form == vfGuid
    check sp.vol.guid == g
    check qualify(sp).path == "\\\\?\\Volume" & g
    check sp.kind == esVolume

  test "malformed disk: and vol: are refused":
    for s in ["disk:", "disk:x", "disk:-1", "disk:10000", "vol:", "vol:CD", "vol:1",
              "vol:{nope}"]:
      check classify(s).isErr

suite "refused spellings":
  test "bare X: is drive-relative and suggests vol:X":
    for s in ["C:", "c:", "Z:"]:
      let m = refusal(s)
      check ("vol:" & s[0].toUpperAscii) in m or ("vol:" & s[0]) in m

  test "- names RFC-0006":
    check "RFC-0006" in refusal("-")

suite "paths":
  test "anything else is a path spec, kept as typed, with no path call":
    for s in ["x.bin", "C:\\temp\\x.bin", "\\\\.\\C:", "//./PhysicalDrive0", "nul"]:
      let sp = spec(s)
      check sp.kind == esPath
      check sp.spelling == s

  test "qualify keeps a device-namespace full path verbatim":
    for s in ["\\\\.\\C:", "\\\\.\\PhysicalDrive0", "\\\\?\\Volume{abc}",
              "\\\\.\\GLOBALROOT\\Device\\HarddiskVolume1", "\\\\.\\nul"]:
      check qualify(spec(s), s).path == s

  test "qualify gives a drive path the extended prefix":
    check qualify(spec("x.bin"), "C:\\temp\\x.bin").path == "\\\\?\\C:\\temp\\x.bin"

  test "qualify gives a UNC path the UNC prefix":
    check qualify(spec("s"), "\\\\server\\share\\f").path == "\\\\?\\UNC\\server\\share\\f"

  test "qualify carries the spelling and the spec":
    let o = qualify(spec("x.bin"), "C:\\x.bin")
    check o.spelling == "x.bin"
    check o.spec.kind == esPath

  test "a reserved leaf keeps its directory part (F67)":
    check splitLeaf("com1") == (".\\", "com1")
    check splitLeaf("C:\\x\\com1") == ("C:\\x\\", "com1")
    check splitLeaf("x/aux") == ("x/", "aux")
    check splitLeaf("C:con") == ("C:", "con")
    check splitLeaf("com1:s") == (".\\", "com1:s")        # a stream is not a directory

suite "isDeviceEndpoint":
  proc dev(s: string; full = ""): bool =
    isDeviceEndpoint(qualify(spec(s), full))

  test "disk and vol spellings are devices":
    for s in ["disk:0", "vol:E", "vol:E:", "vol:{01234567-89ab-cdef-0123-456789abcdef}"]:
      check dev(s)

  test "raw device-namespace paths are devices":
    for s in ["\\\\.\\E:", "\\\\.\\PhysicalDrive3", "\\\\?\\Volume{abc}",
              "\\\\?\\GLOBALROOT\\Device\\HarddiskVolume1",
              "\\\\.\\GLOBALROOT\\Device\\HarddiskVolume1"]:
      check dev(s, s)

  test "a bare \\\\?\\X: is the volume, not a file":
    for s in ["\\\\?\\C:", "\\\\?\\c:"]:
      check dev(s, s)

  test "file paths are not devices":
    for s in ["C:\\temp\\x.bin", "\\\\?\\C:\\x", "\\\\?\\c:\\x",
              "\\\\server\\share\\f", "\\\\?\\UNC\\server\\share\\f"]:
      check not dev(s, s)

  test "the NT-namespace prefix \\??\\ reads as \\\\?\\ does":
    proc raw(p: string): bool =
      isDeviceEndpoint(OpenSpec(spelling: p, path: p, spec: spec(p)))
    for s in ["\\??\\PhysicalDrive0", "\\??\\C:", "\\??\\Volume{abc}",
              "\\??\\GLOBALROOT\\Device\\HarddiskVolume1"]:
      check raw(s)
    for s in ["\\??\\C:\\x", "\\??\\c:\\x\\trace.txt", "\\??\\UNC\\server\\share\\f"]:
      check not raw(s)

  test "a legacy device name resolved to a file path is not a device":
    check not dev("com1", "C:\\work\\com1")
