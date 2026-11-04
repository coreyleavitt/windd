## R1h2: the Io interface expresses N independent transfers in flight on one
## overlapped handle. A real, overlapped, unbuffered file: records are created
## once, started together, and settled in any order, and are then re-armed.
##
## The reverse-order finish asserts record independence (each record carries
## its own OVERLAPPED, event and byte count), not the order the kernel
## completes in, which is its own business.

import std/[os, unittest]
import vendor/results
import windd/[alignedbuf, endpoint, stop, stopwait, win32, win32file, win32io, wincodes]
import ../support/[rawoff, scratch]

const
  MiB = 1 shl 20
  nRec = 8
  fileMiB = 16
  cancelled = errOperationAborted

proc patternByte(i: int64): byte =
  ## Non-repeating bytes: each index hashed, so a shifted read cannot match.
  byte(((uint64(i) + 1) * 2654435761'u64 shr 7) and 0xFF)

proc matches(b: AlignedBuf; off: int64; n: int): bool =
  for i in 0 ..< n:
    if b.data[i] != patternByte(off + i):
      return false
  true

proc scratchFile(name: string): string =
  let dir = getTempDir() / "windd-r1h2"
  createDir(dir)
  dir / name

proc makePattern(path: string) =
  var s = newString(fileMiB * MiB)
  for i in 0 ..< s.len: s[i] = char(patternByte(int64(i)))
  writeFile(path, s)

type Rig = object
  src: Win32File
  ios: seq[Io]
  bufs: seq[AlignedBuf]

proc rig(path: string): Rig =
  result.src = openSourceFile(path, path, stop = noStop()).get
  for i in 0 ..< nRec:
    result.ios.add result.src.newIo().get
    result.bufs.add newAlignedBuf(MiB).get

proc drainBy(r: Rig; base: int64): bool =
  ## Settle every record, whichever completes first, until none is left; each
  ## must hold its own slice of the pattern. Reuses the records already
  ## started by the caller.
  var live: seq[int]
  for i in 0 ..< nRec: live.add i
  while live.len > 0:
    var pick = -1
    for k, i in live:                       # a record that is already done
      if r.src.poll(r.ios[i]):
        pick = k
        break
    if pick < 0:
      var wakes: seq[Waitable]
      for i in live: wakes.add r.ios[i].wake
      pick = waitAny(wakes, 10_000)
      if pick < 0: return false
      if not r.src.poll(r.ios[live[pick]]): return false
    let i = live[pick]
    let got = r.src.finish(r.ios[i])
    if got.isErr or got.get != MiB: return false
    if not r.bufs[i].matches(base + int64(i) * MiB, MiB): return false
    live.delete pick
  true

suite "N overlapped records on one handle":
  let path = scratchFile("pattern16.bin")
  makePattern(path)

  test "eight records, distinct wakes, finished in reverse order":
    let r = rig(path)
    check not r.src.facts.buffered
    for i in 0 ..< nRec:
      check pointer(r.ios[i].wake) != nil
      for j in 0 ..< i:
        check pointer(r.ios[i].wake) != pointer(r.ios[j].wake)
    for i in 0 ..< nRec:
      discard r.src.rawStart(r.ios[i], ioRead, (int64(i) * MiB), MiB, r.bufs[i].data)
    for i in countdown(nRec - 1, 0):
      let got = r.src.finish(r.ios[i])
      check got.isOk
      if got.isOk:
        check got.get == MiB
        check r.bufs[i].matches(int64(i) * MiB, MiB)

  test "finish is idempotent once settled":
    let r = rig(path)
    discard r.src.rawStart(r.ios[0], ioRead, 0, MiB, r.bufs[0].data)
    let a = r.src.finish(r.ios[0])
    let b = r.src.finish(r.ios[0])
    check a.isOk and b.isOk
    check a.get == MiB and b.get == MiB
    check r.ios[0].state == ioSettled

  test "records are reused through waitAny, poll and finish":
    let r = rig(path)
    for i in 0 ..< nRec:
      discard r.src.rawStart(r.ios[i], ioRead, (int64(i) * MiB), MiB, r.bufs[i].data)
    check r.drainBy(0)
    for i in 0 ..< nRec:                   # the same records, re-armed
      discard r.src.rawStart(r.ios[i], ioRead, (int64(nRec + i) * MiB), MiB, r.bufs[i].data)
    check r.drainBy(int64(nRec) * MiB)

  test "cancel, finish (ok or cancelled), then reuse":
    let r = rig(path)
    discard r.src.rawStart(r.ios[0], ioRead, 0, MiB, r.bufs[0].data)
    r.src.cancel(r.ios[0])
    let c = r.src.finish(r.ios[0])
    check c.isOk or c.error.cause.code == cancelled
    discard r.src.rawStart(r.ios[0], ioRead, (3 * int64(MiB)), MiB, r.bufs[0].data)
    let again = r.src.finish(r.ios[0])
    check again.isOk
    if again.isOk:
      check again.get == MiB
      check r.bufs[0].matches(3 * int64(MiB), MiB)

  test "a read at the end settles inside start: stDone, ok(0)":
    let r = rig(path)
    let st = r.src.rawStart(r.ios[0], ioRead, (int64(fileMiB) * MiB), MiB, r.bufs[0].data)
    check st == stDone
    check r.src.poll(r.ios[0])
    let got = r.src.finish(r.ios[0])
    check got.isOk
    if got.isOk: check got.get == 0

# The scratch directory does not outlive the run.
removeTree(getTempDir() / "windd-r1h2")

suite "the end-of-file code and the transfer length (L12, L13)":
  test "ERROR_HANDLE_EOF ends a read and fails a write":
    check readsToEnd(ioRead, errHandleEof)
    check not readsToEnd(ioWrite, errHandleEof)
    check not readsToEnd(ioRead, cancelled)

  test "a length that fits a DWORD passes, one that does not is a Defect":
    check dwordLen(0) == 0
    check dwordLen(int(high(uint32))) == high(uint32)
    expect AssertionDefect:
      discard dwordLen(int(high(uint32)) + 1)
    expect AssertionDefect:
      discard dwordLen(-1)
