## s6 gate: endpoints are classified by probing the opened object, never by
## spelling. Everything here uses objects a container has: \\.\C: opens (and
## answers a length query) but cannot be read, and no physical disk exists.
## The probe line must precede any open line, so a refused target is proven
## never to have reached an open with write access.
##
## Helpers return bool; unittest's `check` inside a helper does not fail the
## calling test.

import std/[os, sequtils, strutils, unittest]
import windd/[win32, wide]
import ../support/[scratch, spawn]

const K = 1024

let exe = getEnv("WINDD_EXE")

proc createSymbolicLinkW(link, target: pointer; flags: uint32): uint8
  {.importc: "CreateSymbolicLinkW", stdcall, dynlib: "kernel32".}
proc queryDosDeviceW(name, buf: pointer; ch: uint32): uint32
  {.importc: "QueryDosDeviceW", stdcall, dynlib: "kernel32".}
proc getVolumeNameForVolumeMountPointW(mountPoint, buf: pointer; ch: uint32): int32
  {.importc: "GetVolumeNameForVolumeMountPointW", stdcall, dynlib: "kernel32".}
proc createMailslotW(name: pointer; maxMessage, readTimeout: uint32; sec: pointer): WinFileHandle
  {.importc: "CreateMailslotW", stdcall, dynlib: "kernel32".}
proc createNamedPipeW(name: pointer; openMode, pipeMode, maxInstances, outBuf,
                      inBuf, timeout: uint32; sec: pointer): WinFileHandle
  {.importc: "CreateNamedPipeW", stdcall, dynlib: "kernel32".}

proc pattern(n: int; seed = 0): string =
  result = newString(n)
  for i in 0 ..< n:
    result[i] = char(((uint64(i + seed) + 1) * 2654435761'u64 shr 7) and 0xFF)

proc scratch(name: string): string = scratchPath("s6", name)

proc run(args: openArray[string]): ChildRun =
  let traceFile = scratch("trace.txt")
  let c = runWindd(exe, args, env = {"WINDD_TRACE": traceFile}, merge = true)
  result = c
  result.trace = readTrace(traceFile)

proc probeKind(r: ChildRun; role: string): string =
  let l = r.linesOf("probe role=" & role)
  if l.len == 1: field(l[0], "kind") else: "<" & $l.len & " probe lines>"

proc neverOpenedDst(r: ChildRun): bool =
  r.linesOf("open role=dst").len == 0

proc wideBuf(w: seq[uint16]): string =
  var n = 0
  while n < w.len and w[n] != 0: inc n
  fromWide(w.toOpenArray(0, n - 1))

proc cVolumeGuidPath(): string =
  ## \\?\Volume{GUID} for C:, without the trailing backslash.
  let mp = toWide("C:\\")
  var buf = newSeq[uint16](100)
  if getVolumeNameForVolumeMountPointW(addr mp[0], addr buf[0], 100) == 0: return ""
  result = wideBuf(buf)
  result.removeSuffix('\\')

proc cDevicePath(): string =
  ## \Device\... that C: is a DOS name for.
  let n = toWide("C:")
  var buf = newSeq[uint16](1024)
  if queryDosDeviceW(addr n[0], addr buf[0], 1024) == 0: return ""
  wideBuf(buf)

proc expectDeviceRefusal(r: ChildRun; role = "dst"): bool =
  ## A volume device target goes to the guard (RFC-0002 s13a), which judges
  ## its disk. The container's C: is the system volume, so it is refused as
  ## `system` when the inventory holds its disk, else as `unread`: its disk is
  ## not in the inventory, its device number was not read (devnum=none, seen on
  ## the GitHub windows-2025 container), or its disk's pin or its extent was
  ## not. Either way: exit 1, the guard's words, a device probe, and no open
  ## role=dst.
  result = r.code == 1 and "refused" in r.output and
           r.probeKind(role) == "device" and r.neverOpenedDst()
  if not result:
    echo "expected a device refusal, got code ", r.code, ": ", r.output.strip,
         " | trace: ", r.trace

suite "device targets are judged by the probe":
  test "WINDD_EXE names a built exe":
    check exe.len > 0
    check fileExists(exe)

  test "the container exposes the objects these tests need":
    check cVolumeGuidPath().startsWith("\\\\?\\Volume{")
    check cDevicePath().startsWith("\\Device\\")
    echo "C: guid path: ", cVolumeGuidPath(), "  device: ", cDevicePath()

  test "of=\\\\.\\C: is a device":
    let src = scratch("src.bin")
    writeFile(src, pattern(64 * K))
    let r = run(@["if=" & src, "of=\\\\.\\C:"])
    check expectDeviceRefusal(r)
    check "devtype=0x" in r.linesOf("probe")[0]
    # RFC-0002 s9b: the device probe line carries devnum= after devtype=, with the
    # disk number when the query answered and `none` when it did not (a
    # container's volume may refuse it). The pin is not on the line.
    let pl = r.linesOf("probe role=dst")[0]
    check pl.contains(" devtype=0x") and pl.contains(" devnum=")
    check pl.find(" devnum=") > pl.find(" devtype=0x")
    let dn = field(pl, "devnum")
    check dn == "none" or dn.allCharsInSet({'0'..'9'})
    check "pin" notin pl
    echo "\\\\.\\C: -> ", r.linesOf("probe")
    removeFile(src)

  test "the probe of a disk that is not there is kind=absent: exit 2, no devnum":
    # RFC-0002 s9b: the container has no physical disk, so the number and pin
    # reads are reached only on a host (device_e2e.ps1's Test-Refused).
    let src = scratch("src.bin")
    writeFile(src, pattern(64 * K))
    let r = run(@["if=" & src, "of=\\\\.\\PhysicalDrive999"])
    echo "PhysicalDrive999 -> code ", r.code, ": ", r.output.strip, " | ", r.trace
    check r.code == 2
    check r.linesOf("probe role=dst") == @["probe role=dst kind=absent devtype=0x00"]
    check "devnum" notin r.output
    removeFile(src)

  test "of=\\\\?\\Volume{GUID} without the trailing backslash is a device":
    let src = scratch("src.bin")
    writeFile(src, pattern(64 * K))
    let g = cVolumeGuidPath()
    check g.len > 0
    let r = run(@["if=" & src, "of=" & g])
    check expectDeviceRefusal(r)
    echo g, " -> ", r.linesOf("probe")
    removeFile(src)

  test "of=\\\\.\\GLOBALROOT\\Device\\... is a device":
    let src = scratch("src.bin")
    writeFile(src, pattern(64 * K))
    let d = cDevicePath()
    check d.len > 0
    let r = run(@["if=" & src, "of=\\\\.\\GLOBALROOT" & d])
    check expectDeviceRefusal(r)
    echo "GLOBALROOT" & d, " -> ", r.linesOf("probe")
    removeFile(src)

  test "a file symlink to a device is a device":
    let src = scratch("src.bin")
    writeFile(src, pattern(64 * K))
    var refused = false
    for target in ["\\\\.\\C:", "\\??\\C:"]:
      let link = scratch("link.bin")
      let l = toWide(link)
      let t = toWide(target)
      if createSymbolicLinkW(addr l[0], addr t[0], 0) == 0:
        echo "CreateSymbolicLinkW(", target, ") failed: ", getLastErrorRaw()
        continue
      let r = run(@["if=" & src, "of=" & link])
      echo "symlink -> ", target, ": code ", r.code, " ", r.linesOf("probe")
      if expectDeviceRefusal(r): refused = true
      removeFile(link)
      if refused: break
    check refused
    removeFile(src)

  test "vol:C and vol:{GUID} targets go to the guard, which refuses the system volume's disk; never opened":
    # RFC-0002 s13a: the spelling says volume, so the target takes the volume
    # route whatever the probe read, and the guard judges its disk: the
    # container's C: is the system volume (or its disk is unread here), so it
    # is refused before anything is opened for write.
    let src = scratch("src.bin")
    writeFile(src, pattern(64 * K))
    let g = cVolumeGuidPath()
    check g.len > 0
    for target in ["vol:C", "vol:C:", "vol:" & g[10 .. ^1]]:   # g is \\?\Volume{GUID}
      let r = run(@["if=" & src, "of=" & target])
      echo target, " -> code ", r.code, ": ", r.output.strip
      check r.code == 1
      # The guard's words: the place refusal when the source sits on C: (as the
      # scratch file does here), else the verdict (`refused (system)`, or
      # `refused (unread)` where the disk is not in the inventory).
      check "refused" in r.output
      check r.linesOf("probe role=dst").len == 1
      check r.linesOf("lock").len == 0
      check r.neverOpenedDst()
    # A vol:{GUID} that names no volume fails its probe, like disk:999: the
    # spelling says it must exist, so not-found is the open failure (exit 2).
    let gone = run(@["if=" & src, "of=vol:{01234567-89ab-cdef-0123-456789abcdef}"])
    check gone.code == 2
    check "opening target" in gone.output
    check gone.linesOf("open").len == 0
    removeFile(src)

  test "of=disk:0 and of=disk:999 exit 2 at the probe: the container has no disk":
    # RFC-0002 s9c: a disk: target is probed like any other; a disk that is not
    # there fails the probe (exit 2, the open failure it is), so nothing is
    # opened and the guard is never reached. The guard through the exe is
    # s12's host test.
    let src = scratch("src.bin")
    writeFile(src, pattern(64 * K))
    for target in ["disk:0", "disk:999"]:
      let r = run(@["if=" & src, "of=" & target])
      echo target, " -> code ", r.code, ": ", r.output.strip, " | ", r.trace
      check r.code == 2
      check "opening target" in r.output
      check target in r.output
      check r.linesOf("open role=dst").len == 0
      check r.linesOf("probe role=dst").len == 0   # the probe failed: no result to trace
    removeFile(src)

  test "the target's verdict comes before the source is opened (F82, s9c)":
    # Ordering contract: both operands are probed, then the target is admitted
    # or refused, and only then is the source opened. A missing source is exit
    # 2 at its open, which a refused target (exit 1) or a target whose probe
    # failed (exit 2, naming the target) is reported ahead of.
    let missing = scratch("no-such-source.bin")
    removeFile(missing)
    # A vol:C target is admitted (RFC-0002 s13a); its guard needs the source's
    # place, so the source is opened first and a missing one is exit 2 there,
    # with the target still never opened.
    let v = run(@["if=" & missing, "of=vol:C"])
    check v.code == 2
    check "opening source" in v.output
    check v.linesOf("probe role=src").len == 1
    check v.linesOf("probe role=dst").len == 1
    check v.linesOf("open").len == 0
    let d = run(@["if=" & missing, "of=disk:0"])
    check d.code == 2
    check "opening target" in d.output
    check d.linesOf("open").len == 0

suite "other refusals":
  test "a bare drive letter is refused and suggests vol:X":
    let src = scratch("src.bin")
    writeFile(src, pattern(64 * K))
    for (t, hint) in [("C:", "vol:C"), ("c:", "vol:C")]:
      let r = run(@["if=" & src, "of=" & t])
      check r.code == 1
      check hint in r.output
      check r.trace.len == 0
    removeFile(src)

  test "- names RFC-0006":
    let src = scratch("src.bin")
    writeFile(src, pattern(64 * K))
    for r in [run(@["if=" & src, "of=-"]), run(@["if=-", "of=" & scratch("d.bin")])]:
      check r.code == 1
      check "RFC-0006" in r.output
      check r.trace.len == 0
    removeFile(src)

  test "a refused same-file or overlapping copy leaves the target's bytes identical":
    # RFC-0001 Opening: a refusal leaves the target's contents untouched.
    let f = scratch("same.bin")
    let content = pattern(64 * K, 7)
    writeFile(f, content)
    let same = run(@["if=" & f, "of=" & f])
    check same.code == 1
    check "same file" in same.output
    check readFile(f) == content
    # The target ahead of the source under notrunc: refused as an overlap.
    let overlap = run(@["if=" & f, "of=" & f, "bs=512", "seek=1", "conv=notrunc"])
    check overlap.code == 1
    check "overlap" in overlap.output
    check readFile(f) == content
    removeFile(f)

  test "a directory target is refused as a directory":
    let src = scratch("src.bin")
    let dir = scratch("dir")
    writeFile(src, pattern(64 * K))
    createDir(dir)
    let r = run(@["if=" & src, "of=" & dir])
    check r.code == 1
    check "is a directory" in r.output
    check r.probeKind("dst") == "directory"
    check r.neverOpenedDst()
    removeDir(dir)
    removeFile(src)

  test "a directory source is refused as a directory":
    let dir = scratch("dir")
    createDir(dir)
    let r = run(@["if=" & dir, "of=" & scratch("d.bin")])
    check r.code == 1
    check "is a directory" in r.output
    removeDir(dir)

  test "a named pipe target is refused, naming RFC-0006":
    let name = "\\\\.\\pipe\\windd-test-" & $getCurrentProcessId()
    let w = toWide(name)
    let pipe = createNamedPipeW(addr w[0], 3, 0, 1, 4096, 4096, 0, nil)
    check pointer(pipe) != invalidHandleValue
    let src = scratch("src.bin")
    writeFile(src, pattern(64 * K))
    let r = run(@["if=" & src, "of=" & name])
    check r.code == 1
    check "RFC-0006" in r.output
    check r.probeKind("dst") == "pipe"
    check r.neverOpenedDst()
    discard closeHandle(pipe)
    removeFile(src)

  test "a character device is refused as source and as target, naming RFC-0006 (F26)":
    # A mailslot is a character device (FILE_DEVICE_MAIL_SLOT) the container
    # can create; nul, the one character device windd accepts, is its own kind.
    let name = "\\\\.\\mailslot\\windd-test-" & $getCurrentProcessId()
    let w = toWide(name)
    let slot = createMailslotW(addr w[0], 0, 0, nil)
    require pointer(slot) != invalidHandleValue
    let src = scratch("src.bin")
    writeFile(src, pattern(64 * K))
    let asDst = run(@["if=" & src, "of=" & name])
    check asDst.code == 1
    check "pipes and character devices are not supported" in asDst.output
    check "RFC-0006" in asDst.output
    check name in asDst.output
    check asDst.probeKind("dst") == "char"
    check asDst.neverOpenedDst()
    let asSrc = run(@["if=" & name, "of=" & scratch("d.bin")])
    check asSrc.code == 1
    check "RFC-0006" in asSrc.output
    check asSrc.probeKind("src") == "char"
    check asSrc.linesOf("open role=src").len == 0
    discard closeHandle(slot)
    removeFile(src)

  test "a nul source is refused":
    let r = run(@["if=nul", "of=" & scratch("d.bin")])
    check r.code == 1
    check r.probeKind("src") == "null"

  test "device sources open as volumes; a container's C: then fails its first read":
    ## \\.\C: opens and answers its length here, but ReadFile fails with 50.
    ## That is an I/O failure mid-copy (exit 3), not a refusal.
    ## vol:C says what it is (hint); \\.\C: is told apart by its handle.
    ## Whether the container's volume stack answers the extents ioctl depends
    ## on the container host (extents on a local Docker Desktop host, none on
    ## the windows-2025 runner, both measured); either way it is a volume, and
    ## no layout evidence may make it a disk. The pinned evidence vectors are
    ## the host ones in tests/host/device_e2e.ps1.
    for (source, evidence) in [("vol:C", @["hint"]), ("\\\\.\\C:", @["extents", "none"])]:
      let r = run(@["if=" & source, "of=" & scratch("d.bin")])
      echo source, " -> code ", r.code, ": ", r.output.strip, " | ", r.trace
      check r.code == 3
      check ("reading source " & source & " at offset 0") in r.output
      check "(error 50)" in r.output
      check r.probeKind("src") == "device"
      let o = r.linesOf("open role=src")
      check o.len == 1
      if o.len == 1:
        check field(o[0], "kind") == "volume"
        check field(o[0], "evidence") in evidence
        check (parseHexInt(field(o[0], "mode")) and 0x8) == 0x8
        check parseInt(field(o[0], "maxxfer")) > 0
        check field(o[0], "buffered") == "0"

suite "nul target":
  test "of=nul, NUL and C:\\nul copy and exit 0, with kind=null":
    let src = scratch("src.bin")
    writeFile(src, pattern(3 * 64 * K + 100))
    for target in ["nul", "NUL", "C:\\nul"]:
      let r = run(@["if=" & src, "of=" & target])
      check r.code == 0
      check r.probeKind("dst") == "null"
      let o = r.linesOf("open role=dst")
      check o.len == 1
      if o.len == 1:
        check field(o[0], "kind") == "null"
        check parseInt(field(o[0], "unit")) in [512, 4096]
    removeFile(src)

suite "regular targets":
  test "a new target and an existing target copy byte-exact":
    let src = scratch("src.bin")
    let dst = scratch("dst.bin")
    let data = pattern(3 * 64 * K)
    writeFile(src, data)
    var r = run(@["if=" & src, "of=" & dst])
    check r.code == 0
    check r.probeKind("dst") == "absent"
    check readFile(dst) == data
    writeFile(dst, pattern(256 * K, seed = 5))
    r = run(@["if=" & src, "of=" & dst])
    check r.code == 0
    check r.probeKind("dst") == "file"
    check r.probeKind("src") == "file"
    check readFile(dst) == data
    check r.trace.mapIt(it.split(' ')[0]) == @["probe", "probe", "open", "open", "xfer", "awake", "done"]  # awake: RFC-0003 s26
    removeFile(src)
    removeFile(dst)

  test "a symlink to a regular file is followed":
    let src = scratch("src.bin")
    let real = scratch("real.bin")
    let link = scratch("link.bin")
    let data = pattern(64 * K)
    writeFile(src, data)
    writeFile(real, pattern(128 * K, seed = 3))
    let l = toWide(link)
    let t = toWide(real)
    # Creating the link is the precondition of this vector; the container token
    # is elevated, so it must succeed. Failing here, not skipping, is what keeps
    # the vector from passing without having run (F21).
    let made = createSymbolicLinkW(addr l[0], addr t[0], 0) != 0
    if not made: echo "CreateSymbolicLinkW failed, error ", getLastErrorRaw()
    require made
    let r = run(@["if=" & src, "of=" & link])
    check r.code == 0
    check readFile(real) == data
    removeFile(link)
    removeFile(src)
    removeFile(real)

proc extended(p: string): string =
  ## The \\?\ form of an absolute path: the only form in which the test itself
  ## can reach a file named like a device or deeper than MAX_PATH.
  "\\\\?\\" & p

proc makeDirs(p: string) =
  ## Create `p` and its parents through the \\?\ form (no MAX_PATH limit).
  var at = ""
  for part in p.split('\\'):
    at = if at.len == 0: part else: at & "\\" & part
    if at.len > 3 and not dirExists(extended(at)):
      createDir(extended(at))

suite "reserved device names and long paths (F26)":
  ## RFC-0001 Endpoints: paths are made absolute with GetFullPathNameW and
  ## always given the \\?\ prefix, so behaviour does not depend on path length
  ## and con.img or com1 are ordinary files.
  test "con.img, com1 and friends are ordinary files, relative or absolute":
    let dir = getTempDir() / ("windd_s6_names_" & $getCurrentProcessId())
    makeDirs(dir)
    let srcPath = dir / "src.bin"
    let data = pattern(3 * 64 * K + 100)
    writeFile(extended(srcPath), data)
    for name in ["con.img", "com1", "con", "aux.txt", "lpt1", "prn"]:
      # Relative: GetFullPathNameW is what resolves the name against the cwd.
      let rel = runWindd(exe, ["if=src.bin", "of=" & name], workingDir = dir, merge = true)
      if rel.code != 0: echo "name ", name, " -> code ", rel.code, ": ", rel.output.strip   # the failing name
      check rel.code == 0
      check fileExists(extended(dir / name))
      if fileExists(extended(dir / name)):
        check readFile(extended(dir / name)) == data
        removeFile(extended(dir / name))
      # Absolute, as a source too.
      writeFile(extended(dir / name), data)
      let abs = runWindd(exe, ["if=" & dir / name, "of=" & dir / "out.bin"], merge = true)
      check abs.code == 0
      check readFile(extended(dir / "out.bin")) == data
      removeFile(extended(dir / name))
      removeFile(extended(dir / "out.bin"))
    removeFile(extended(srcPath))
    removeDir(extended(dir))

  test "paths longer than MAX_PATH copy, as source and as target":
    let root = getTempDir() / ("windd_s6_long_" & $getCurrentProcessId())
    var dir = root
    for i in 1 .. 6: dir = dir / ("segment" & $i & "_" & 'x'.repeat(40))
    check dir.len > 260
    makeDirs(dir)
    let srcPath = dir / "source.bin"
    let dstPath = dir / "target.bin"
    check srcPath.len > 260
    let data = pattern(3 * 64 * K + 100)
    writeFile(extended(srcPath), data)
    # The plain absolute spelling, not the \\?\ one: windd must add the prefix.
    let r = runWindd(exe, ["if=" & srcPath, "of=" & dstPath], merge = true)
    check r.code == 0
    check readFile(extended(dstPath)) == data
    # And the \\?\ spelling is taken as written.
    let r2 = runWindd(exe, ["if=" & extended(srcPath), "of=" & extended(dir / "again.bin")],
                      merge = true)
    check r2.code == 0
    check readFile(extended(dir / "again.bin")) == data
    removeDir(extended(root))
