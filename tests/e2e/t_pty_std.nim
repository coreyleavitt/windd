## RFC-0009 s5a-i: ptyStart takes optional std handles for the child.
##
## A handle given for a stream crosses to the child as that stream (exactly the
## given handles are inherited, through the attribute list's handle list); a
## stream not given is the pseudo console's, as before. The children are
## windd.exe (an error on stderr) and findstr.exe (reads stdin), so no helper
## sits between the test and the process whose handles are the subject.

import std/[os, strutils, unittest]
import ../support/scratch
import conpty

let exe = getEnv("WINDD_EXE")

proc osHandle(f: File): pointer = cast[pointer](getOsFileHandle(f))

proc runChild(cmdline: string; stdIn: pointer = nil; stdErr: pointer = nil;
              stdOut: pointer = nil): Pty =
  var s = ptyStart(cmdline, 120, 25, 0, stdIn, stdOut, stdErr)
  doAssert s.ok, s.why
  try:
    doAssert ptyWait(s, 60000), "child still running after 60 s"
  finally:
    result = ptyFinish(s)

suite "ptyStart std handles":
  test "none given: the child's stderr is on the pty":
    let r = runChild("\"" & exe & "\" --no-such-switch")
    check r.ok
    check r.raw.len > 0

  test "stderr on a file: the error is there and not on the pty":
    let dir = scratchDir("windd-pty-std", "t" & $getCurrentProcessId())
    block:
      let p = dir / "err.txt"
      var f = open(p, fmWrite)
      let r = runChild("\"" & exe & "\" --no-such-switch", nil, osHandle(f))
      f.close()
      check r.ok
      let got = readFile(p)
      check got.len > 0
      check not r.raw.contains(got.strip.splitLines[0])

  # findstr has no console fallback: with stdout not given (the pseudo console's
  # is not a handle it can write) it exits 2 silently, so these rows give stdout
  # a file too, which also puts the stdOut slot under test.
  test "stdin from a file: the child reads the file":
    let dir = scratchDir("windd-pty-std", "t" & $getCurrentProcessId())
    block:
      writeFile(dir / "in.txt", "stdin-from-file-marker\r\n")
      var fi = open(dir / "in.txt", fmRead)
      var fo = open(dir / "out.txt", fmWrite)
      let r = runChild("findstr.exe /n \"^\"", osHandle(fi), nil, osHandle(fo))
      fi.close()
      fo.close()
      check r.ok
      check r.code == 0
      check readFile(dir / "out.txt").contains("1:stdin-from-file-marker")
      check not r.raw.contains("stdin-from-file-marker")

  test "the same handle for two streams is listed once":
    let dir = scratchDir("windd-pty-std", "t" & $getCurrentProcessId())
    block:
      writeFile(dir / "in.txt", "dup-marker\r\n")
      var fi = open(dir / "in.txt", fmRead)
      var fo = open(dir / "out.txt", fmWrite)
      let h = osHandle(fi)
      let r = runChild("findstr.exe /n \"^\"", h, h, osHandle(fo))
      fi.close()
      fo.close()
      check r.ok
      check r.code == 0
      check readFile(dir / "out.txt").contains("1:dup-marker")
