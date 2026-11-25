## s11 gate: the GNU summary through the real exe, on a redirected stderr.
##
## The console path (WriteConsoleW) cannot be observed here: a container test
## has no console, so every byte below went through the UTF-8 WriteFile path.
## The console path is exercised through a pseudo console in t_status.nim.

import std/[os, re, sequtils, strutils, unittest]
import ../support/[scratch, spawn]

let exe = getEnv("WINDD_EXE")

proc scratch(name: string): string = scratchPath("s11", name)

proc run(args: openArray[string]): ChildRun = runWindd(exe, args)

proc bytesOf(n: int): string =
  result = newString(n)
  for i in 0 ..< n: result[i] = char(i mod 251)

proc errLines(r: ChildRun): seq[string] =
  r.err.strip(leading = false, trailing = true, chars = {'\n', '\r'}).splitLines

const timeAndRate = r"[0-9.e+-]+ s, (Infinity B/s|[0-9.]+ [kMGTPEZY]?B/s)"

suite "summary through windd.exe":
  test "3*512+17 bytes: 3+1 in, 3+1 out, bytes field exact":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, bytesOf(3 * 512 + 17))
    let r = run(@["if=" & sp, "of=" & dp])
    check r.code == 0
    check r.err.endsWith("\n")
    let l = r.errLines
    check l.len == 3
    if l.len == 3:
      check l[0] == "3+1 records in"
      check l[1] == "3+1 records out"
      check l[2].match(re(r"^1553 bytes \(1\.6 kB, 1\.5 KiB\) copied, " & timeAndRate & "$"))
    check r.outp == ""
    check readFile(dp) == bytesOf(3 * 512 + 17)
    removeFile(sp)
    removeFile(dp)

  test "ibs=512 obs=4096 over 9000 bytes: 17+1 in, 2+1 out":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, bytesOf(9000))
    let r = run(@["if=" & sp, "of=" & dp, "ibs=512", "obs=4096"])
    check r.code == 0
    let l = r.errLines
    check l.len == 3
    if l.len == 3:
      check l[0] == "17+1 records in"
      check l[1] == "2+1 records out"
      check l[2].match(re(r"^9000 bytes \(9\.0 kB, 8\.8 KiB\) copied, " & timeAndRate & "$"))
    removeFile(sp)
    removeFile(dp)

  test "status=noxfer prints the two record lines only":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, bytesOf(3 * 512 + 17))
    let r = run(@["if=" & sp, "of=" & dp, "status=noxfer"])
    check r.code == 0
    check r.errLines == @["3+1 records in", "3+1 records out"]
    removeFile(sp)
    removeFile(dp)

  test "status=none leaves stderr empty":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, bytesOf(3 * 512 + 17))
    let r = run(@["if=" & sp, "of=" & dp, "status=none"])
    check r.code == 0
    check r.err == ""
    check readFile(dp) == bytesOf(3 * 512 + 17)
    removeFile(sp)
    removeFile(dp)

  test "no summary after an open failure or a usage error":
    let dp = scratch("dst.bin")
    let open = run(@["if=" & scratch("absent.bin"), "of=" & dp])
    check open.code == 2
    check "records" notin open.err
    let usage = run(@["bogus=1"])
    check usage.code == 1
    check "records" notin usage.err

  test "unknown operand: the error and the synopsis both arrive":
    let r = run(@["bogus=1"])
    check r.code == 1
    check r.err.startsWith("windd: ")
    check "usage: windd" in r.err

  test "a Unicode file name in an error survives as UTF-8":
    let name = "тест.bin"
    let r = run(@["if=" & scratch(name), "of=" & scratch("dst.bin")])
    check r.code == 2
    # Compare bytes: stderr must hold the UTF-8 encoding of the name.
    check name in r.err

# ---- RFC-0003 s18: endings at depth, reported ---------------------------------
#
# The seam build's ".midfail." makes every transfer past offset 0 fail (87), so
# at --queue-depth=2 window 0 lands, window 1's write is the latched error and
# the later windows' failures arrive after it. A device target cannot be driven
# from a container (no disk, no write session), so the device-like arm of the
# indeterminate-windows notice is proved by the pure render (t_summary_render,
# `indeterminate = true`); here a notrunc file stands for it, and a truncating
# file shows the notice absent. A console close cannot be sent through a pseudo
# console either (GenerateConsoleCtrlEvent sends only Ctrl+C and Ctrl+Break),
# so that notice is covered by the pure render too.

let seamExe = getEnv("WINDD_SEAM_EXE")

proc runSeam(args: openArray[string]): ChildRun =
  let traceFile = scratch("trace.txt")
  result = runWindd(seamExe, args, env = {"WINDD_TRACE": traceFile})
  result.trace = readTrace(traceFile)

proc drainedCount(r: ChildRun): int =
  ## N of "windd: N more error(s) arrived after ...", 0 when there is no such line.
  for l in r.errLines:
    var m: array[2, string]
    if l.match(re"^windd: ([0-9]+) more errors? arrived after the copy's ending was decided; the first: (.*)$", m):
      return parseInt(m[0])

const pastRe = r"^windd: [0-9]+ windows? past the reported output may have been written to the target; (its|their) content is indeterminate$"

suite "endings at depth, reported (RFC-0003 s18)":
  const T = 64 * 1024

  proc failedAtWindowOne(dstArgs: seq[string]; dst: string): ChildRun =
    let sp = scratch("src.bin")
    writeFile(sp, bytesOf(4 * T))
    result = runSeam(@["if=" & sp, "of=" & dst, "--transfer-size=64K", "--queue-depth=2"] & dstArgs)
    removeFile(sp)

  test "a write fault at window 1 at depth 2 on a growing notrunc file: the notice, the summary, finalEof":
    let dp = scratch("d.midfail.out")
    writeFile(dp, bytesOf(4 * 1024))             # shorter than the confirmed prefix: grows
    let r = failedAtWindowOne(@["conv=notrunc"], dp)
    check r.code == 3
    check getFileSize(dp) == T                   # max(old length, dstOff + bytesOut)
    check readFile(dp) == bytesOf(4 * T)[0 ..< T]
    let l = r.errLines
    check l.len >= 5
    # The three summary lines are last and unchanged.
    check l[^2] == "128+0 records out"
    check l[^3].match(re"^[0-9]+\+0 records in$")
    check l[^1].match(re(r"^65536 bytes \(66 kB, 64 KiB\) copied, " & timeAndRate & "$"))
    check l.anyIt(it.match(re(pastRe)))
    # One trace line per drained error, and the notice counts them.
    let drained = r.linesOf("drained ")
    check r.drainedCount == drained.len
    for d in drained:
      check field(d, "op") == "write"
      check field(d, "role") == "dst"
      check parseInt(field(d, "at")) >= 2 * T
      check field(d, "why").len > 0
    check r.linesOf("done ").len == 1
    check field(r.linesOf("done ")[0], "bytesOut") == $T
    removeFile(dp)

  test "the same fault on a truncating file: cut to the prefix, no indeterminate notice":
    let dp = scratch("d.midfail.out")
    let r = failedAtWindowOne(@[], dp)
    check r.code == 3
    check getFileSize(dp) == T
    check not r.errLines.anyIt(it.match(re(pastRe)))
    check r.drainedCount == r.linesOf("drained ").len
    removeFile(dp)

  test "status=none still prints the safety notices, and no summary":
    let dp = scratch("d.midfail.out")
    writeFile(dp, bytesOf(4 * 1024))
    let r = failedAtWindowOne(@["conv=notrunc", "status=none"], dp)
    check r.code == 3
    check r.errLines.anyIt(it.match(re(pastRe)))
    check "records" notin r.err
    removeFile(dp)

  test "a clean copy at depth 2 prints no ending notice":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, bytesOf(4 * T))
    let r = runSeam(@["if=" & sp, "of=" & dp, "--transfer-size=64K", "--queue-depth=2", "conv=notrunc"])
    check r.code == 0
    check r.errLines.len == 3
    check r.linesOf("drained ").len == 0
    removeFile(sp)
    removeFile(dp)

  test "a ring cut by the budget is noticed on a file copy":
    let sp = scratch("src.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, bytesOf(17 * 1024 * 1024))
    let r = runSeam(@["if=" & sp, "of=" & dp, "--transfer-size=16M", "--queue-depth=64"])
    check r.code == 0
    check r.errLines.anyIt(it.startsWith("windd: queue depth reduced from 64 reads and 64 writes to ") or
                           it.startsWith("windd: buffer ring reduced from "))
    check readFile(dp) == bytesOf(17 * 1024 * 1024)
    removeFile(sp)
    removeFile(dp)

  test "read faults at depth 2: the later failures are drained, noticed once and traced one by one":
    let sp = scratch("s.midfail.bin")
    let dp = scratch("dst.bin")
    writeFile(sp, bytesOf(4 * T))
    let r = runSeam(@["if=" & sp, "of=" & dp, "--transfer-size=64K", "--queue-depth=2"])
    check r.code == 3
    check getFileSize(dp) == T
    let drained = r.linesOf("drained ")
    check drained.len >= 1
    check r.drainedCount == drained.len
    for d in drained:
      check field(d, "op") == "read"
      check field(d, "role") == "src"
    # The first drained error is the one the notice renders.
    check r.errLines.anyIt(it.contains("more error") and it.contains("reading source " & sp))
    removeFile(sp)
    removeFile(dp)

# ---- R2-8: the summary's elapsed is the copy plus the flush -------------------

proc secondsOf(summary: string): float =
  ## The "X s" of the transfer line ("%g": six significant digits).
  var m: array[1, string]
  doAssert summary.find(re"copied, ([0-9.e+-]+) s,", m) >= 0, "no transfer line in: " & summary
  parseFloat(m[0])

suite "summary elapsed through windd.exe (R2-8)":
  test "conv=fsync: the summary's seconds equal the trace's done ns plus flush ns":
    let sp = scratch("el-src.bin")
    let dp = scratch("el-dst.bin")
    let traceFile = scratch("el-trace.txt")
    writeFile(sp, bytesOf(8 * 64 * 1024 + 5))
    let r = runWindd(exe, @["if=" & sp, "of=" & dp, "bs=64K", "conv=fsync"],
                     env = {"WINDD_TRACE": traceFile})
    let trace = readTrace(traceFile)
    check r.code == 0
    let d = trace.filterIt(it.startsWith("done "))
    let f = trace.filterIt(it.startsWith("flush "))
    check d.len == 1
    check f.len == 1
    if d.len == 1 and f.len == 1:
      let copyS = parseBiggestInt(field(d[0], "ns")).float / 1e9
      let total = (parseBiggestInt(field(d[0], "ns")) + parseBiggestInt(field(f[0], "ns"))).float / 1e9
      let shown = secondsOf(r.err)
      # "%g" keeps six significant digits: half a unit of the last one, with slack.
      check abs(shown - total) <= total * 1e-5 + 1e-9
      check shown >= copyS - 1e-9
    removeFile(sp)
    removeFile(dp)
