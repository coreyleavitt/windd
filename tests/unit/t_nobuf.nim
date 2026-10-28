## s19: the pure fallback rule and the wording of its notice.

import std/[os, strutils, unittest]
import vendor/results
import windd/[alignedbuf, endpoint, faults, nobuf, stop, win32file]

suite "fallback rule":
  test "open and probe fall back on 87 and 50 only":
    for phase in [phOpen, phProbe]:
      check fallsBack(87'u32, phase)
      check fallsBack(50'u32, phase)
      for code in [0'u32, 2, 3, 5, 32, 38, 112, 1117, 1784]:
        check not fallsBack(code, phase)

  test "a failure during the transfer never falls back":
    for code in [87'u32, 50, 5, 0, 1117]:
      check not fallsBack(code, phTransfer)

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
    check bufferedNotice(rDst, r"D:\x.img", "The parameter is incorrect") ==
      r"windd: target D:\x.img was opened buffered (the filesystem refused " &
      "unbuffered I/O: The parameter is incorrect)"
    check bufferedNotice(rSrc, "s.bin", "The request is not supported").startsWith(
      "windd: source s.bin was opened buffered")

suite "the endpoint describes its own buffered fallback (F59)":
  proc bufferedFile(spelling: string): Win32File =
    let dir = getTempDir() / "windd-f59"
    createDir(dir)
    let path = dir / spelling
    writeFile(path, newString(4096))
    var hooks = realHooks()
    hooks.refuseOpen = proc (s: string): uint32 = 87'u32
    openSourceFile(path, path, hooks = hooks, stop = noStop()).get

  test "OpenInfo carries the fact and the reason, and the notice is built from it":
    let f = bufferedFile("plain.bin")
    let i = f.describe()
    check i.buffered
    check i.bufferedWhy.len > 0
    check bufferedNotice(i) ==
      bufferedNotice(rSrc, f.spelling, i.bufferedWhy) & "\n"

  test "a decorated endpoint still yields the notice":
    let f = bufferedFile("deco.ioref.bin")
    let d = withFaults(f)
    check d != Endpoint(f)          # it really is decorated
    check bufferedNotice(d.describe()) == bufferedNotice(f.describe())
    check bufferedNotice(d.describe()).len > 0

  test "an unbuffered endpoint has no notice":
    check bufferedNotice(OpenInfo(role: rDst, endpoint: "x")) == ""

suite "an injected transfer error settles the record (F61)":
  test "finish is idempotent: the injected error is the record's result":
    let dir = getTempDir() / "windd-f61"
    createDir(dir)
    let path = dir / "mid.midfail.bin"
    writeFile(path, newString(4096 * 4))
    let f = openSourceFile(path, path, stop = noStop()).get
    let d = withFaults(f)
    check d != Endpoint(f)
    let unit = f.geo.unit
    let io = d.newIo().get
    let buf = newAlignedBuf(unit).get
    check d.start(io, ioRead, int64(unit), unit, buf.data) in {stDone, stPending}
    let first = d.finish(io)
    check first.isErr
    check first.error.code == 87'u32
    check io.state == ioSettled
    check io.res.isErr
    let second = d.finish(io)
    check second.isErr
    check second.error.code == 87'u32

suite "a decorator carries every Endpoint field (F61)":
  test "each base field of the wrapper equals the wrapped endpoint's":
    let dir = getTempDir() / "windd-f61"
    createDir(dir)
    let path = dir / "carry.midfail.bin"
    writeFile(path, newString(4096 * 2))
    let f = openSourceFile(path, path, stop = noStop()).get
    let d = withFaults(f)
    check d != Endpoint(f)
    var n = 0
    for a, b in fields(Endpoint(d)[], Endpoint(f)[]):
      check $a == $b
      inc n
    check n == 5    # geo, caps, identity, role, spelling: a new field fails here, then is carried
