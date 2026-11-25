## s19: the pure fallback rule and the wording of its notice.

import std/[os, strutils, unittest]
import vendor/results
import windd/[alignedbuf, endpoint, errors, faults, nobuf, stop, win32file, win32io]
import ../support/[hookcodes, rawoff, scratch, teststop]

suite "fallback rule":
  test "open and probe fall back on 87 and 50 only":
    for phase in [phOpen, phProbe]:
      check fallsBack(win32Cause(Win32Code(87)), phase)
      check fallsBack(win32Cause(Win32Code(50)), phase)
      for code in [0'u32, 2, 3, 5, 32, 38, 112, 1117, 1784]:
        check not fallsBack(win32Cause(Win32Code(code)), phase)
      # Only a Win32 code is one of the two: an NTSTATUS of the same number is not,
      # and neither are windd's own words.
      check not fallsBack(Cause(origin: oNt, status: NtStatus(87)), phase)
      check not fallsBack(ownCause("87"), phase)

  test "a failure during the transfer never falls back":
    for code in [87'u32, 50, 5, 0, 1117]:
      check not fallsBack(win32Cause(Win32Code(code)), phTransfer)

suite "direct refusal":
  test "names the operand of the role and keeps the system reason":
    check directRefusal(rSrc, "The parameter is incorrect") ==
      "the filesystem refused unbuffered I/O, which iflag=direct requires: " &
      "The parameter is incorrect"
    check directRefusal(rDst, "x").startsWith(
      "the filesystem refused unbuffered I/O, which oflag=direct requires")
    check directRefusal(rDst, "") ==
      "the filesystem refused unbuffered I/O, which oflag=direct requires"

suite "notice":
  test "names the role, the spelling and the reason":
    check bufferedLine(rDst, r"D:\x.img", "The parameter is incorrect") ==
      r"windd: target D:\x.img was opened buffered (the filesystem refused " &
      "unbuffered I/O: The parameter is incorrect)"
    check bufferedLine(rSrc, "s.bin", "The request is not supported").startsWith(
      "windd: source s.bin was opened buffered")

suite "the endpoint describes its own buffered fallback (F59)":
  proc bufferedFile(spelling: string): Win32File =
    let dir = getTempDir() / "windd-f59"
    createDir(dir)
    let path = dir / spelling
    writeFile(path, newString(4096))
    var hooks = realHooks()
    hooks.refuseOpen = proc (s: string): Result[void, Cause] = refusal(87)
    openSourceFile(path, path, hooks = hooks, stop = noStop()).get

  test "the facts carry the fact and the reason, and the notice is built from it":
    let f = bufferedFile("plain.bin")
    let i = f.facts
    check i.buffered
    check i.bufferedWhy.len > 0
    check bufferedNotice(i) ==
      bufferedLine(rSrc, f.spelling, i.bufferedWhy) & "\n"

  test "an unbuffered endpoint has no notice":
    check bufferedNotice(OpenInfo(role: rDst, spelling: "x")) == ""

suite "an injected transfer error settles the record (F61)":
  test "finish is idempotent: the injected error is the record's result":
    let dir = getTempDir() / "windd-f61"
    createDir(dir)
    let path = dir / "mid.midfail.bin"
    writeFile(path, newString(4096 * 4))
    let f = openSourceFile(path, path, stop = noStop()).get
    let d = withFaults(f)
    check d != Endpoint(f)
    let unit = int(f.geo.unit)
    let qr = quietQueue()
    require qr.isOk
    let q = qr.get
    let io = d.newIo(q).get
    let buf = newAlignedBuf(unit).get
    if d.rawStart(io, ioRead, (int64(unit)), unit, buf.data) == stPending:
      var batch: array[1, Io]
      check q.reap(batch) == 1
    let first = d.finish(io)
    check first.isErr
    check first.error.cause.code == errInvalidParameter
    check io.state == ioSettled
    check io.res.isErr
    let second = d.finish(io)
    check second.isErr
    check second.error.cause.code == errInvalidParameter
    q.close()

suite "a decorator shares the endpoint's one facts value (F61, F81)":
  test "the wrapper's facts are the wrapped endpoint's, whatever they hold":
    let dir = getTempDir() / "windd-f61"
    createDir(dir)
    let path = dir / "carry.midfail.bin"
    writeFile(path, newString(4096 * 2))
    let f = openSourceFile(path, path, stop = noStop()).get
    let d = withFaults(f)
    check d != Endpoint(f)
    check $d.facts == $f.facts      # the value, every field of it, with nothing listed here

# The scratch directories do not outlive the run.
removeTree(getTempDir() / "windd-f59")
removeTree(getTempDir() / "windd-f61")
