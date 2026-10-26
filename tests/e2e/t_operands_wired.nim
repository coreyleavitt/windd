## s10: operands that act on the open and the end, proven through the real
## exe. Each is read back from the filesystem or the trace, decoding the mode
## DWORD here rather than trusting a string windd wrote.

import std/[os, osproc, sequtils, streams, strtabs, strutils, unittest]

const
  fileWriteThrough = 0x2          # FILE_WRITE_THROUGH in FileModeInformation
  fileNoIntermediateBuffering = 0x8
  K = 1024
  M = 1024 * 1024

let exe = getEnv("WINDD_EXE")

proc pattern(n: int; seed = 0): string =
  result = newString(n)
  for i in 0 ..< n:
    result[i] = char(((uint64(i + seed) + 1) * 2654435761'u64 shr 7) mod 255 + 1)

type Run = object
  code: int
  output: string
  trace: seq[string]

var counter = 0

proc scratch(name: string): string =
  inc counter
  getTempDir() / ("windd_s10_" & $getCurrentProcessId() & "_" & $counter & "_" & name)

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

proc linesOf(r: Run; prefix: string): seq[string] =
  r.trace.filterIt(it.startsWith(prefix))

proc dstMode(r: Run): int =
  let l = r.linesOf("open role=dst")
  doAssert l.len == 1, "no dst open line"
  parseHexInt(field(l[0], "mode"))

suite "open dispositions":
  test "conv=excl onto an existing target exits 2 and leaves it unchanged":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(4 * K))
    writeFile(dp, pattern(3000, 9))
    let r = run(@["if=" & sp, "of=" & dp, "conv=excl"])
    check r.code == 2
    check readFile(dp) == pattern(3000, 9)
    removeFile(sp)
    removeFile(dp)

  test "conv=excl onto an absent target creates it":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(4 * K))
    check run(@["if=" & sp, "of=" & dp, "conv=excl"]).code == 0
    check readFile(dp) == pattern(4 * K)
    removeFile(sp)
    removeFile(dp)

  test "conv=nocreat onto an absent target exits 2 and creates nothing":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(4 * K))
    let r = run(@["if=" & sp, "of=" & dp, "conv=nocreat"])
    check r.code == 2
    check not fileExists(dp)
    removeFile(sp)

  test "conv=nocreat onto an existing target copies":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(4 * K))
    writeFile(dp, pattern(100, 9))
    check run(@["if=" & sp, "of=" & dp, "conv=nocreat"]).code == 0
    check readFile(dp) == pattern(4 * K)
    removeFile(sp)
    removeFile(dp)

suite "flags and flush":
  test "oflag=sync and oflag=dsync set FILE_WRITE_THROUGH on the target only":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(4 * K))
    for flag in ["oflag=sync", "oflag=dsync"]:
      let r = run(@["if=" & sp, "of=" & dp, flag])
      check r.code == 0
      check (r.dstMode and fileWriteThrough) != 0
      check (r.dstMode and fileNoIntermediateBuffering) != 0
      let src = r.linesOf("open role=src")
      check (parseHexInt(field(src[0], "mode")) and fileWriteThrough) == 0
      check readFile(dp) == pattern(4 * K)
    let plain = run(@["if=" & sp, "of=" & dp])
    check (plain.dstMode and fileWriteThrough) == 0
    removeFile(sp)
    removeFile(dp)

  test "conv=fsync and conv=fdatasync flush the target once":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(4 * K))
    for conv in ["conv=fsync", "conv=fdatasync", "conv=fsync,fdatasync"]:
      let r = run(@["if=" & sp, "of=" & dp, conv])
      check r.code == 0
      check r.linesOf("flush") == @["flush role=dst"]
    check run(@["if=" & sp, "of=" & dp]).linesOf("flush").len == 0
    removeFile(sp)
    removeFile(dp)

  test "conv=fsync onto nul is a successful no-op flush":
    let sp = scratch("src.bin")
    writeFile(sp, pattern(4 * K))
    let r = run(@["if=" & sp, "of=nul", "conv=fsync"])
    check r.code == 0
    check r.linesOf("flush") == @["flush role=dst"]
    removeFile(sp)

  test "accepted no-ops change nothing":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(8 * K))
    for args in [@["iflag=direct"], @["oflag=direct"], @["iflag=fullblock"],
                 @["iflag=nocache"], @["oflag=nocache"], @["status=none"],
                 @["status=noxfer"], @["status=progress"]]:
      let r = run(@["if=" & sp, "of=" & dp] & args)
      check r.code == 0
      check readFile(dp) == pattern(8 * K)
      check (r.dstMode and fileNoIntermediateBuffering) != 0
    removeFile(sp)
    removeFile(dp)

suite "block sizes and the synopsis":
  test "bs=4M on a 9 MiB file plans 4 MiB transfers":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(9 * M))
    let r = run(@["if=" & sp, "of=" & dp, "bs=4M"])
    check r.code == 0
    check r.linesOf("xfer") == @["xfer size=4194304"]
    check readFile(dp) == pattern(9 * M)
    removeFile(sp)
    removeFile(dp)

  test "ibs and obs: the larger sizes the transfer, units follow each":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(64 * K))
    writeFile(dp, pattern(64 * K, 9))
    let r = run(@["if=" & sp, "of=" & dp, "ibs=1K", "obs=2M", "skip=2", "seek=1",
                  "count=3"])
    check r.code == 0
    check r.linesOf("xfer") == @["xfer size=2097152"]
    let got = readFile(dp)
    check got.len == 2 * M + 3 * K
    check got[2 * M ..< 2 * M + 3 * K] == pattern(64 * K)[2 * K ..< 5 * K]
    removeFile(sp)
    removeFile(dp)

  test "bare windd exits 1 with the synopsis on stderr":
    let r = run(newSeq[string]())
    check r.code == 1
    check "usage: windd" in r.output

  test "--help prints the synopsis on stdout and exits 0":
    let p = startProcess(exe, args = ["--help"])
    let o = p.outputStream.readAll()
    let e = p.errorStream.readAll()
    check p.waitForExit() == 0
    p.close()
    check "usage: windd" in o
    check e.len == 0

  test "a refusal exits 1 naming the RFC":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, pattern(4 * K))
    let r = run(@["if=" & sp, "of=" & dp, "conv=noerror"])
    check r.code == 1
    check "RFC-0005" in r.output
    check not fileExists(dp)
    removeFile(sp)
