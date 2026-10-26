## s11 gate: the GNU summary through the real exe, on a redirected stderr.
##
## The console path (WriteConsoleW) cannot be observed here: a container test
## has no console, so every byte below went through the UTF-8 WriteFile path.
## The console path is exercised through a pseudo console in t_status.nim.

import std/[os, osproc, re, streams, strutils, unittest]

let exe = getEnv("WINDD_EXE")

type Run = object
  code: int
  err, outp: string

var counter = 0

proc scratch(name: string): string =
  inc counter
  getTempDir() / ("windd_s11_" & $getCurrentProcessId() & "_" & $counter & "_" & name)

proc run(args: openArray[string]): Run =
  let p = startProcess(exe, args = @args, options = {})
  result.err = p.errorStream.readAll()
  result.outp = p.outputStream.readAll()
  result.code = p.waitForExit()
  p.close()

proc bytesOf(n: int): string =
  result = newString(n)
  for i in 0 ..< n: result[i] = char(i mod 251)

proc errLines(r: Run): seq[string] =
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
