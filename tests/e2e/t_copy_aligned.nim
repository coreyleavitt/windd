## s3 gate: file-to-file copies of unit-multiple sizes through the real exe.
## Every I/O is unbuffered, proven from the kernel's own report of each
## handle's mode (FileModeInformation), which the test decodes itself.

import std/[os, osproc, sequtils, streams, strtabs, strutils, unittest]

const
  fileNoIntermediateBuffering = 0x08
  K = 1024
  M = 1024 * 1024

let exe = getEnv("WINDD_EXE")

proc pattern(n: int; seed = 0): string =
  ## Non-repeating bytes: each index hashed, so a shifted copy cannot match.
  result = newString(n)
  for i in 0 ..< n:
    result[i] = char(((uint64(i + seed) + 1) * 2654435761'u64 shr 7) and 0xFF)

type Run = object
  code: int
  output: string     # stdout and stderr together
  trace: seq[string]

var counter = 0

proc scratch(name: string): string =
  inc counter
  getTempDir() / ("windd_s3_" & $getCurrentProcessId() & "_" & $counter & "_" & name)

proc run(args: openArray[string]): Run =
  let traceFile = scratch("trace.txt")
  var env = newStringTable(modeCaseInsensitive)
  for k, v in envPairs(): env[k] = v
  env["WINDD_TRACE"] = traceFile
  let p = startProcess(exe, args = @args, env = env, options = {poStdErrToStdOut})
  result.output = p.outputStream.readAll()
  result.code = p.waitForExit()
  p.close()
  if fileExists(traceFile):
    result.trace = readFile(traceFile).splitLines.filterIt(it.len > 0)
    removeFile(traceFile)

proc field(line, key: string): string =
  for part in line.splitWhitespace:
    if part.startsWith(key & "="): return part[key.len + 1 .. ^1]

proc hexField(line, key: string): int =
  let v = field(line, key)
  doAssert v.startsWith("0x"), "no hex field " & key & " in: " & line
  parseHexInt(v)

proc linesOf(r: Run; prefix: string): seq[string] =
  r.trace.filterIt(it.startsWith(prefix))

proc copyFiles(src, dst: string; extra: openArray[string] = []): Run =
  run(@["if=" & src, "of=" & dst] & @extra)

proc sourceUnit(): int =
  ## The unit the trace reports for a source on the scratch disk.
  let src = scratch("probe_src")
  let dst = scratch("probe_dst")
  writeFile(src, pattern(4 * K))
  defer:
    removeFile(src)
    removeFile(dst)
  let r = copyFiles(src, dst)
  doAssert r.code == 0, r.output
  parseInt(field(r.linesOf("open role=src")[0], "unit"))

suite "windd file copy, aligned":
  test "WINDD_EXE names a built exe":
    check exe.len > 0
    check fileExists(exe)

  test "the scratch disk reports a unit of 512 or 4096":
    let u = sourceUnit()
    echo "scratch disk unit: ", u
    check u in [512, 4096]

  test "unit-multiple sizes copy byte-exact with exit 0":
    let u = sourceUnit()
    for size in [u, 64 * K, 3 * 64 * K]:
      let src = scratch("src.bin")
      let dst = scratch("dst.bin")
      let data = pattern(size)
      writeFile(src, data)
      let r = copyFiles(src, dst, ["--transfer-size=64K"])
      check r.code == 0
      check readFile(dst) == data
      removeFile(src)
      removeFile(dst)

  test "the kernel reports no intermediate buffering on both handles":
    let src = scratch("src.bin")
    let dst = scratch("dst.bin")
    writeFile(src, pattern(3 * 64 * K))
    let r = copyFiles(src, dst, ["--transfer-size=64K"])
    check r.code == 0
    let srcOpens = r.linesOf("open role=src")
    let dstOpens = r.linesOf("open role=dst")
    check srcOpens.len == 1
    check dstOpens.len == 1
    # s19: nothing fell back to a buffered open, and nothing says so.
    check "opened buffered" notin r.output
    for line in srcOpens & dstOpens:
      check (hexField(line, "mode") and fileNoIntermediateBuffering) != 0
      check field(line, "buffered") == "0"
      check field(line, "kind") == "file"
      check parseInt(field(line, "unit")) in [512, 4096]
      check hexField(line, "attrs") != 0
    check field(srcOpens[0], "endpoint") == src
    check field(dstOpens[0], "endpoint") == dst
    check r.linesOf("xfer") == @["xfer size=65536"]
    removeFile(src)
    removeFile(dst)

  test "without --transfer-size a 3 MiB file plans 1 MiB transfers":
    let src = scratch("src.bin")
    let dst = scratch("dst.bin")
    let data = pattern(3 * M)
    writeFile(src, data)
    let r = copyFiles(src, dst)
    check r.code == 0
    check r.linesOf("xfer") == @["xfer size=1048576"]
    check readFile(dst) == data
    removeFile(src)
    removeFile(dst)

  test "--transfer-size takes K, M and G suffixes and plain integers":
    let src = scratch("src.bin")
    let dst = scratch("dst.bin")
    writeFile(src, pattern(128 * K))
    for (flag, want) in [("--transfer-size=131072", "131072"),
                         ("--transfer-size=64k", "65536"),
                         ("--transfer-size=1M", "1048576")]:
      let r = copyFiles(src, dst, [flag])
      check r.code == 0
      check r.linesOf("xfer") == @["xfer size=" & want]
    removeFile(src)
    removeFile(dst)

  test "an existing longer target ends up exactly the source":
    let src = scratch("src.bin")
    let dst = scratch("dst.bin")
    let data = pattern(64 * K)
    writeFile(src, data)
    writeFile(dst, pattern(256 * K, seed = 99))
    let r = copyFiles(src, dst, ["--transfer-size=64K"])
    check r.code == 0
    check readFile(dst) == data
    removeFile(src)
    removeFile(dst)

suite "windd interim argv and interlock":
  test "device-spelled targets exit 1 naming RFC-0002 and open nothing":
    let src = scratch("src.bin")
    writeFile(src, pattern(64 * K))
    for target in ["disk:0", "vol:C"]:
      let r = run(@["if=" & src, "of=" & target])
      check r.code == 1
      check "RFC-0002" in r.output
      check r.trace.filterIt(it.startsWith("open")).len == 0
    removeFile(src)

  test "a bare drive letter exits 1 and suggests vol:X (s6: was RFC-0002)":
    let src = scratch("src.bin")
    writeFile(src, pattern(64 * K))
    for target in ["C:", "c:"]:
      let r = run(@["if=" & src, "of=" & target])
      check r.code == 1
      check "vol:C" in r.output
      check r.trace.len == 0
    removeFile(src)

  test "device-namespace paths that do not exist exit 2 and never open the target (s6: was exit 1)":
    # The container has no PhysicalDrive0 or Harddisk0: the probe finds them
    # absent and the open fails. Existing devices are refused in t_endpoints.
    let src = scratch("src.bin")
    writeFile(src, pattern(64 * K))
    for target in ["\\\\.\\PhysicalDrive0", "//./PhysicalDrive0",
                   "\\\\?\\GLOBALROOT\\Device\\Harddisk0\\DR0",
                   "\\\\.\\physicaldrive0", "//?/globalroot/device/harddisk0/dr0"]:
      let r = run(@["if=" & src, "of=" & target])
      check r.code == 2
      check r.linesOf("open role=dst").len == 0   # the source line survives (s25)
    removeFile(src)

  test "an unknown operand exits 1 with a usage line":
    let src = scratch("src.bin")
    let dst = scratch("dst.bin")
    writeFile(src, pattern(64 * K))
    let r = run(@["if=" & src, "of=" & dst, "frob=4M"])
    check r.code == 1
    check "usage" in r.output.toLowerAscii
    check not fileExists(dst)
    removeFile(src)

  test "a missing if= or of= exits 1":
    let src = scratch("src.bin")
    let dst = scratch("dst.bin")
    writeFile(src, pattern(64 * K))
    check run(@["of=" & dst]).code == 1
    check run(@["if=" & src]).code == 1
    check run(newSeq[string]()).code == 1
    check not fileExists(dst)
    removeFile(src)

  test "a malformed transfer size exits 1":
    let src = scratch("src.bin")
    let dst = scratch("dst.bin")
    writeFile(src, pattern(64 * K))
    for bad in ["--transfer-size=", "--transfer-size=abc", "--transfer-size=4X",
                "--transfer-size=-1", "--transfer-size=0"]:
      check copyFiles(src, dst, [bad]).code == 1
    check not fileExists(dst)
    removeFile(src)

suite "windd open and plan failures":
  test "a nonexistent source exits 2":
    let dst = scratch("dst.bin")
    let r = copyFiles(scratch("absent.bin"), dst)
    check r.code == 2
    check not fileExists(dst)

  test "a source that is not a unit multiple copies byte-exact (edges arrive with s4)":
    let src = scratch("src.bin")
    let dst = scratch("dst.bin")
    let data = pattern(64 * K + 100)
    writeFile(src, data)
    writeFile(dst, pattern(256 * K, seed = 7))
    let r = copyFiles(src, dst)
    check r.code == 0
    check readFile(dst) == data
    removeFile(src)
    removeFile(dst)

suite "windd transfer size against the DWORD length":
  test "--transfer-size=8G on a small file clamps below 4 GiB and copies correctly":
    let src = scratch("src.bin")
    let dst = scratch("dst.bin")
    let data = pattern(3 * 64 * K)
    writeFile(src, data)
    let r = copyFiles(src, dst, ["--transfer-size=8G"])
    check r.code == 0
    check readFile(dst) == data
    let xfers = r.linesOf("xfer")
    check xfers.len == 1
    let size = parseBiggestInt(field(xfers[0], "size"))
    check size > 0
    check size <= 0xFFFFFFFF'i64
    removeFile(src)
    removeFile(dst)
