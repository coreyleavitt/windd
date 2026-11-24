## R1h1: every data handle is opened FILE_FLAG_OVERLAPPED, and every other
## call made on it (the Nt queries, GetFileInformationByHandleEx,
## SetFileInformationByHandle, FlushFileBuffers, DeviceIoControl) still works.
## An overlapped handle has no FILE_SYNCHRONOUS_IO_NONALERT (0x20) in its
## FileModeInformation; that bit is the kernel's own evidence.

import std/[os, options, unittest]
import vendor/results
import windd/[admit, alignedbuf, devquery, endpoint, errors, probe, probetypes, spelling, stop, wide, win32, win32device,
              win32file, win32io, win32port]
import ../support/[hookcodes, rawoff, scratch, teststop]

const
  fileSynchronousIoNonalert = 0x20'u32
  fileNoIntermediateBuffering = 0x08'u32

proc scratchFile(name: string): string =
  let dir = getTempDir() / "windd-r1h1"
  createDir(dir)
  dir / name

proc openDst(path, spelling: string): Result[Win32File, WinddError] =
  ## A target is opened as its probe saw it.
  let r = openTargetFile(path, spelling, (let route = admitTarget(probe(path, rDst, noStop()).get, esPath, tdAlways).get; doAssert route.kind == dsStream; let st = route.stream; doAssert st.kind == skFile; st.pin),
                         stop = noStop())
  if r.isOk: ok(r.get) else: err(r.error.err)

proc newQ(): Win32Completions =
  let q = newWin32Completions()
  doAssert q.isOk
  q.get

proc roundTrip(f: Endpoint; q: Win32Completions; buf: AlignedBuf; kind: IoKind;
               off: int64): int =
  ## One transfer through the Io interface, on the endpoint's queue: -1 on failure.
  let io = f.newIo(q).get
  if f.rawStart(io, kind, off, int(f.geo.unit), buf.data) == stPending:
    var batch: array[1, Io]
    doAssert q.reap(batch) == 1
  let r = f.finish(io)
  q.retire(io)
  if r.isOk: r.get else: -1

suite "file handles are overlapped":
  test "unbuffered source and target: no synchronous bit, still unbuffered":
    let path = scratchFile("a.bin")
    writeFile(path, newString(8192))
    let src = openSourceFile(path, path, stop = noStop()).get
    let dst = openDst(scratchFile("b.bin"), "b.bin").get
    check not src.facts.buffered and not dst.facts.buffered
    for f in [src, dst]:
      check (f.facts.mode and fileSynchronousIoNonalert) == 0
      check (f.facts.mode and fileNoIntermediateBuffering) != 0

  test "the buffered fallback handle is overlapped too":
    let path = scratchFile("c.bin")
    writeFile(path, newString(8192))
    var hooks = realHooks()
    hooks.refuseOpen = proc (spelling: string): Result[void, Cause] = refusal(87)
    let f = openSourceFile(path, path, hooks = hooks, stop = noStop()).get
    check f.facts.buffered
    check (f.facts.mode and fileSynchronousIoNonalert) == 0
    check (f.facts.mode and fileNoIntermediateBuffering) == 0

  test "transfer, setEof and flush work on an overlapped target":
    let q = newQ()
    let dst = openDst(scratchFile("d.bin"), "d.bin").get
    let unit = int(dst.geo.unit)
    let buf = newAlignedBuf(unit).get
    for i in 0 ..< unit: buf.data[i] = byte(i and 0xFF)
    check roundTrip(dst, q, buf, ioWrite, 0) == unit
    check dst.setEof(int64(unit)).isOk
    check dst.flush().isOk
    zeroMem(buf.data, unit)
    check roundTrip(dst, q, buf, ioRead, 0) == unit
    check buf.data[5] == 5
    q.close()

  test "a read at the end settles ok(0)":
    let path = scratchFile("e.bin")
    writeFile(path, newString(4096))
    let src = openSourceFile(path, path, stop = noStop()).get
    let buf = newAlignedBuf(int(src.geo.unit)).get
    let q = newQ()
    check roundTrip(src, q, buf, ioRead, 4096) == 0
    q.close()

suite "synchronous calls on a handle attached to a completion port":
  # SetEndOfFile (the final EOF) and FlushFileBuffers (conv=fsync) are not
  # overlapped: after a pipeline write on an attached handle they must succeed and
  # post nothing. A stray packet is a Defect at the next reap, so a reap that
  # returns on a wake alone proves none came.
  for want in [mrAuto, mrAlwaysDequeue]:
    test "final EOF and flush after a pipeline write, mode " & $want:
      let qr = newWin32Completions()
      require qr.isOk
      let q = qr.get
      q.forceMode(want)
      let dst = openDst(scratchFile("sync-" & $want & ".bin"), "sync.bin").get
      let unit = int(dst.geo.unit)
      let buf = newAlignedBuf(unit).get
      let io = dst.newIo(q).get
      if dst.rawStart(io, ioWrite, 0, unit, buf.data) == stPending:
        var batch: array[4, Io]
        check q.reap(batch) == 1
      check dst.finish(io).get == unit
      q.retire(io)
      check dst.setEof(int64(unit)).isOk
      check dst.flush().isOk
      q.wakeOnce()
      var batch: array[4, Io]
      check q.reap(batch) == 0
      check q.outstanding == 0
      q.close()

suite "queries on an overlapped handle":
  test "ioctl answers on an overlapped and on a synchronous handle":
    let w = toWide("\\\\.\\C:")
    var lengths: array[2, int64]
    var k = 0
    for flags in [FILE_FLAG_OVERLAPPED, NO_FLAGS]:
      let h = createFile(addr w[0], GENERIC_READ,
                         FILE_SHARE_READ or FILE_SHARE_WRITE, OPEN_EXISTING,
                         FILE_ATTRIBUTE_NORMAL or flags)
      check pointer(h) != invalidHandleValue
      if pointer(h) != invalidHandleValue:
        let r = call(h, Ioctl[void, int64](IOCTL_DISK_GET_LENGTH_INFO), noStop())
        discard closeHandle(h)
        check r.isOk
        if r.isOk and r.get.isOk: lengths[k] = r.get.get
        else: check false
      inc k
    check lengths[0] > 0
    check lengths[0] == lengths[1]

  test "a device endpoint opened through it: overlapped, queries all answered":
    let d = openDevice("\\\\.\\C:", "\\\\.\\C:", stop = noStop())
    check d.isOk
    if d.isOk:
      let e = d.get
      check (e.facts.mode and fileSynchronousIoNonalert) == 0
      check (e.facts.mode and fileNoIntermediateBuffering) != 0
      check e.geo.length.kind == bkBytes and e.geo.length.heldBytes > 0
      check e.geo.maxTransfer.admits(e.geo.unit)

# The scratch directory does not outlive the run.
removeTree(getTempDir() / "windd-r1h1")
