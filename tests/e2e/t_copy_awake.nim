## RFC-0003 s26 gate: a copy holds a power request, through the real entry point.
## The trace's awake line is written once, after `xfer` and before `done` (the
## request is made just before the copy and released just after it), and nothing
## about it reaches the user's output or the exit code: a machine that refuses
## the request (a Windows container answers ERROR_NOT_SUPPORTED to PowerSetRequest)
## still copies. `awake ok` is required where the host grants one: set
## WINDD_EXPECT_AWAKE=1 (the host half, tests/host/awake_e2e.ps1, also checks that
## powercfg lists the request during a copy).

import std/[os, strutils, unittest]
import ../support/[scratch, spawn]

let exe = getEnv("WINDD_EXE")

proc indexOfPrefix(lines: seq[string]; prefix: string): int =
  for i, l in lines:
    if l.startsWith(prefix): return i
  -1

suite "the copy's power request":
  test "a file copy traces one awake line, between xfer and done":
    let src = scratchPath("s26", "src.bin")
    let dst = scratchPath("s26", "dst.bin")
    let traceFile = scratchPath("s26", "trace.txt")
    writeFile(src, newString(64 * 1024))
    var r = runWindd(exe, @["if=" & src, "of=" & dst],
                     env = {"WINDD_TRACE": traceFile}, merge = true)
    r.trace = readTrace(traceFile)
    check r.code == 0
    check readFile(dst).len == 64 * 1024
    let awake = r.linesOf("awake ")
    check awake.len == 1
    if awake.len == 1:
      let line = awake[0]
      if getEnv("WINDD_EXPECT_AWAKE") == "1":
        check line == "awake ok"
      else:
        check line == "awake ok" or
              (line.startsWith("awake err=") and
               field(line, "step") in ["create", "system", "execution"] and
               field(line, "err").parseInt > 0)
    let x = indexOfPrefix(r.trace, "xfer ")
    let a = indexOfPrefix(r.trace, "awake ")
    let d = indexOfPrefix(r.trace, "done ")
    check x >= 0 and a > x and d > a
    # Nothing about the request reaches the user.
    check "awake" notin r.outp
    removeFile(src)
    removeFile(dst)
