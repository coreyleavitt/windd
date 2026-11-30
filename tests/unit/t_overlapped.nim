## R1h2: the Io interface expresses N independent transfers in flight on one
## overlapped handle. A real, overlapped, unbuffered file: records are created
## once, started together, and settled in any order, and are then re-armed.
##
## The reverse-order finish asserts record independence (each record carries
## its own OVERLAPPED and byte count), not the order the kernel completes in,
## which is its own business. The records belong to a Win32 completion queue:
## the packets say when each is released.

import std/[options, os, osproc, unittest]
import vendor/results
import windd/[alignedbuf, endpoint, shape, stop, win32, win32file, win32io, wincodes]
import ../support/[rawoff, scratch, spawn, teststop]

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
  q: Win32Completions
  src: Win32File
  ios: seq[Io]
  bufs: seq[AlignedBuf]

proc rig(path: string): Rig =
  let q = quietQueue()
  doAssert q.isOk
  result.q = q.get
  result.src = openSourceFile(path, path, stop = noStop()).get
  for i in 0 ..< nRec:
    result.ios.add result.src.newIo(result.q).get.tagged(int32(i))
    result.bufs.add newAlignedBuf(MiB).get

proc reapAll(r: Rig): seq[Io] =
  ## Every record still outstanding, in the order the port released them.
  var batch: array[nRec, Io]
  while r.q.outstanding > 0:
    let n = r.q.reap(batch)
    for k in 0 ..< n: result.add batch[k]

proc drainBy(r: Rig; base: int64): bool =
  ## Settle every record, in the order the port releases them; each must hold
  ## its own slice of the pattern. Reuses the records already started by the
  ## caller (a record that settled at issue is finished too).
  for io in r.reapAll():
    doAssert io.state == ioCompleted
  for i in 0 ..< nRec:
    let got = r.src.finish(r.ios[i])
    if got.isErr or got.get != MiB: return false
    if not r.bufs[i].matches(base + int64(i) * MiB, MiB): return false
  true

suite "N overlapped records on one handle":
  let path = scratchFile("pattern16.bin")
  makePattern(path)

  test "eight records, each its own table entry, finished in reverse order":
    let r = rig(path)
    check not r.src.facts.buffered
    check r.q.tableSize == nRec
    for i in 0 ..< nRec:
      discard r.src.rawStart(r.ios[i], ioRead, (int64(i) * MiB), MiB, r.bufs[i].data)
    discard r.reapAll()
    for i in countdown(nRec - 1, 0):
      let got = r.src.finish(r.ios[i])
      check got.isOk
      if got.isOk:
        check got.get == MiB
        check r.bufs[i].matches(int64(i) * MiB, MiB)
    r.q.close()

  test "finish is idempotent once settled":
    let r = rig(path)
    discard r.src.rawStart(r.ios[0], ioRead, 0, MiB, r.bufs[0].data)
    discard r.reapAll()
    let a = r.src.finish(r.ios[0])
    let b = r.src.finish(r.ios[0])
    check a.isOk and b.isOk
    check a.get == MiB and b.get == MiB
    check r.ios[0].state == ioSettled
    r.q.close()

  test "records are reused through reap and finish":
    let r = rig(path)
    for i in 0 ..< nRec:
      discard r.src.rawStart(r.ios[i], ioRead, (int64(i) * MiB), MiB, r.bufs[i].data)
    check r.drainBy(0)
    for i in 0 ..< nRec:                   # the same records, re-armed
      discard r.src.rawStart(r.ios[i], ioRead, (int64(nRec + i) * MiB), MiB, r.bufs[i].data)
    check r.drainBy(int64(nRec) * MiB)
    r.q.close()

  test "cancel, reap, finish (ok or cancelled), then reuse":
    let r = rig(path)
    discard r.src.rawStart(r.ios[0], ioRead, 0, MiB, r.bufs[0].data)
    r.src.cancel(r.ios[0])
    discard r.reapAll()
    let c = r.src.finish(r.ios[0])
    check c.isOk or c.error.cause.code == cancelled
    discard r.src.rawStart(r.ios[0], ioRead, (3 * int64(MiB)), MiB, r.bufs[0].data)
    discard r.reapAll()
    let again = r.src.finish(r.ios[0])
    check again.isOk
    if again.isOk:
      check again.get == MiB
      check r.bufs[0].matches(3 * int64(MiB), MiB)
    r.q.close()

  test "a read at the end settles inside start: stDone, ok(0)":
    let r = rig(path)
    let st = r.src.rawStart(r.ios[0], ioRead, (int64(fileMiB) * MiB), MiB, r.bufs[0].data)
    check st.isDone
    check r.ios[0].state == ioSettled
    let got = r.src.finish(r.ios[0])
    check got.isOk
    if got.isOk: check got.get == 0
    r.q.close()

# The scratch directory does not outlive the run.
removeTree(getTempDir() / "windd-r1h2")

suite "the depth a real open allows (RFC-0003 s15)":
  test "a file made compressed is one deep; the same file plain is unbounded":
    let path = scratchFile("s15-compressed.bin")
    writeFile(path, newString(65536))
    let plain = openSourceFile(path, path, stop = noStop())
    check plain.isOk
    if plain.isOk: check plain.get.maxDepth.isNone
    let (_, rc) = execCmdEx("compact /c \"" & path & "\"")
    if rc != 0 and not inContainer():
      skip()      # outside the container the scratch volume may not compress
    else:
      let comp = openSourceFile(path, path, stop = noStop())
      check comp.isOk
      if comp.isOk: check comp.get.maxDepth == some(Depth(1))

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

# RFC-0003 s7: a record of the Win32 queue. The handle is associated with the
# queue's port by newIo(e, q); start settles at issue or pends from the call's
# own return; reap marks a record completed; finish reads the result without
# waiting. The pipe and file rigs are ordinary OverlappedEndpoints.

import std/importutils
import windd/[errors, wide, win32error, win32own, win32port]

privateAccess(Win32Io)
privateAccess(OvBox)

const deleteOnClose = OpenFlags(0x04000000'u32)   # FILE_FLAG_DELETE_ON_CLOSE

var qSerial = 0

proc newQ(): Win32Completions =
  let q = quietQueue()
  require q.isOk
  q.get

proc info(spelling: string): OpenInfo =
  OpenInfo(role: rSrc, spelling: spelling,
           geo: Geometry(unit: Unit(512), maxTransfer: unlimited), caps: {cRead})

proc pipeEnd(message = false): (OverlappedEndpoint, Owned[WinFileHandle]) =
  ## A pipe server end as an endpoint, and the client end that feeds it.
  inc qSerial
  let name = toWide(r"\\.\pipe\windd-s7-" & $qSerial)
  let kind = if message: PIPE_TYPE_MESSAGE or PIPE_READMODE_MESSAGE else: PIPE_TYPE_BYTE
  var s = adopt(createNamedPipeW(unsafeAddr name[0], PIPE_ACCESS_INBOUND or DWORD(FILE_FLAG_OVERLAPPED),
                                 kind or PIPE_WAIT, 1, 512, 512, 0, nil))
  require s.isOk
  var c = adopt(createFile(unsafeAddr name[0], GENERIC_WRITE, NO_SHARE, OPEN_EXISTING, NO_FLAGS))
  require c.isOk
  let e = OverlappedEndpoint()
  e.adoptHandle(move(s.get))
  e.init(info("pipe"))
  (e, move(c.get))

proc send(c: Owned[WinFileHandle]; n: int) =
  var buf: array[512, byte]
  var wrote: DWORD
  check writeFile(borrow(c), addr buf[0], DWORD(n), addr wrote, nil) != 0

proc bufferedFile(): OverlappedEndpoint =
  ## A buffered overlapped file holding 4096 bytes: a read at the start and one at
  ## 8192 (end of file) usually complete inline, but that is the kernel's choice
  ## and no contract of ReadFile, so a test using this source accepts a pending
  ## issue too. The deterministic inline source is a pipe with its data written.
  inc qSerial
  let w = toWide(getTempDir() / ("windd-s7-" & $qSerial & ".bin"))
  var h = adopt(createFile(unsafeAddr w[0], GENERIC_READ or GENERIC_WRITE, NO_SHARE,
                           CREATE_NEW, FILE_ATTRIBUTE_NORMAL or FILE_FLAG_OVERLAPPED or deleteOnClose))
  require h.isOk
  var data: array[4096, byte]
  var ov = Overlapped(hEvent: createEventW(nil, 1, 0, nil))
  var n: DWORD
  if writeFile(borrow(h.get), addr data[0], 4096, nil, addr ov) == 0:
    check lastError() == errIoPending
  check getOverlappedResult(borrow(h.get), addr ov, addr n, 1) != 0
  discard closeHandle(ov.hEvent)
  result = OverlappedEndpoint()
  result.adoptHandle(move(h.get))
  result.init(info("file"))

proc go(e: Endpoint; io: Io; off: int64; len: int; buf: var array[512, byte]): Started =
  e.rawStart(io, ioRead, off, len, cast[ptr UncheckedArray[byte]](addr buf[0]))

proc reapOne(q: Win32Completions): seq[Io] =
  var batch: array[8, Io]
  let n = q.reap(batch)
  for i in 0 ..< n: result.add batch[i]

suite "records of the Win32 completion queue":
  test "an inline success settles at issue in skip mode: no packet, nothing outstanding":
    # A pipe whose data is already written: ReadFile completes at issue, always.
    let q = newQ()
    let (e, c) = pipeEnd()
    let io = e.newIo(q).get
    check e.mode == cmSkip
    check q.tableSize == 1
    c.send(512)
    var buf: array[512, byte]
    check e.go(io, 0, 512, buf).isDone
    check q.outstanding == 0
    check e.finish(io).get == 512
    q.drain()                                  # nothing outstanding: no dequeue
    q.retire(io)
    check q.tableSize == 0
    q.close()

  test "a forced always-dequeue handle pends an inline success and settles it once":
    let q = newQ()
    q.forceMode(mrAlwaysDequeue)
    let (e, c) = pipeEnd()
    let io = e.newIo(q).get
    check e.mode == cmAlwaysDequeue
    c.send(512)                                # completes at issue: the pend is the mode's
    var buf: array[512, byte]
    check e.go(io, 0, 512, buf).isPending
    check q.outstanding == 1
    let got = q.reapOne()
    check got.len == 1 and got[0] == io
    check q.outstanding == 0
    doAssert io.state == ioCompleted
    check e.finish(io).get == 512
    q.postWake()
    check q.reapOne().len == 0                 # no second packet for the same transfer
    check q.outstanding == 0
    q.close()

  test "a read pending through a pipe is released by its packet":
    let q = newQ()
    let (e, c) = pipeEnd()
    let io = e.newIo(q).get
    var buf: array[512, byte]
    check e.go(io, 0, 512, buf).isPending
    check q.outstanding == 1
    c.send(5)
    let got = q.reapOne()
    check got.len == 1 and got[0] == io
    check e.finish(io).get == 5
    check io.state == ioSettled
    q.retire(io)
    q.close()

  test "a message-mode short read pends with a warning and finishes as ERROR_MORE_DATA":
    let q = newQ()
    let (e, c) = pipeEnd(message = true)
    c.send(100)
    let io = e.newIo(q).get
    var buf: array[512, byte]
    check e.go(io, 0, 10, buf).isPending
    check q.reapOne().len == 1
    let r = e.finish(io)
    check r.isErr
    if r.isErr: check r.error.cause.code == errMoreData
    check q.tombstones == 0
    q.close()

  for want in [mrAuto, mrAlwaysDequeue]:
    test "an inline end-of-file read is stDone, ok(0), no packet, no tombstone (" & $want & ")":
      let q = newQ()
      q.forceMode(want)
      let e = bufferedFile()
      let io = e.newIo(q).get
      var buf: array[512, byte]
      let st = e.go(io, 8192, 512, buf)
      if st.isDone:
        check io.state == ioSettled
        check e.finish(io).get == 0
        check q.outstanding == 0
        check q.tombstones == 0
        q.close()
      else:
        # The kernel pended the read: no inline branch to hold on this storage
        # stack. The pending read must still end ok(0) through its packet.
        check st.isPending
        check q.reapOne().len == 1
        check e.finish(io).get == 0
        check q.outstanding == 0
        q.close()
        skip()

    test "a pending end-of-file read is released by its packet and finishes ok(0) (" & $want & ")":
      # No kernel path here ends a pending read with STATUS_END_OF_FILE, so the
      # status is written where the kernel would write it, and its packet posted.
      let q = newQ()
      q.forceMode(want)
      let (e, c) = pipeEnd()
      discard c
      let io = e.newIo(q).get
      io.arm(rawXfer(ioRead, 0, 512, nil))
      discard io.pend()
      Win32Io(io).box.ov.internal = 0xC0000011'u        # STATUS_END_OF_FILE
      check win32port.post(q.portHandle, keyKernel, addr Win32Io(io).box.ov).isOk
      check q.reapOne().len == 1
      check e.finish(io).get == 0
      q.close()

  test "a refused call with the IOSB unwritten is an error with no packet and no tombstone":
    let q = newQ()
    let (e, c) = pipeEnd()
    discard c
    let io = e.newIo(q).get
    io.arm(rawXfer(ioRead, 0, 512, nil))
    check settleRefused(rSrc, "pipe", Win32Io(io), errAccessDenied, uint(uint32(STATUS_PENDING))).isDone
    check io.state == ioSettled
    check io.res.isErr
    check q.tombstones == 0
    check q.outstanding == 0
    q.close()

  test "a refused call that left a warning tombstones its OVERLAPPED, and the stale packet is discarded":
    # No real call has been seen to return this (s3 found none); the return is
    # supplied to the settle decision, the one place the branch lives.
    let q = newQ()
    let (e, c) = pipeEnd()
    discard c
    let io = e.newIo(q).get
    io.arm(rawXfer(ioRead, 0, 512, nil))
    let old = addr Win32Io(io).box.ov
    check settleRefused(rSrc, "pipe", Win32Io(io), errMoreData, uint(uint32(STATUS_BUFFER_OVERFLOW))).isDone
    check io.state == ioSettled
    check io.res.isErr
    check q.tombstones == 1
    check q.tableSize == 1                                   # re-enrolled under the fresh OVERLAPPED
    check (addr Win32Io(io).box.ov) != old
    check pointer(Win32Io(io).box.ov.hEvent) == nil          # a data record has no event
    check q.outstanding == 0
    check win32port.post(q.portHandle, keyKernel, old).isOk   # the packet arrives late
    q.postWake()
    check q.reapOne().len == 0                               # discarded, not a Defect
    check q.tombstones == 0
    q.close()

  test "a packet for an OVERLAPPED the table never held is a Defect once nothing is outstanding":
    let q = newQ()
    var stranger: Overlapped
    check win32port.post(q.portHandle, keyKernel, addr stranger).isOk
    expect AssertionDefect:
      discard q.reapOne()

  test "a stranger seen while a record is outstanding is raised when that record is reaped":
    let q = newQ()
    let (e, c) = pipeEnd()
    let io = e.newIo(q).get
    var buf: array[512, byte]
    check e.go(io, 0, 512, buf).isPending
    var stranger: Overlapped
    check win32port.post(q.portHandle, keyKernel, addr stranger).isOk
    c.send(1)
    expect AssertionDefect:
      q.drain()
    check q.outstanding == 0
    doAssert io.state == ioCompleted

  test "drain reaps every pending read":
    let q = newQ()
    let (e, c) = pipeEnd()
    var bufs: array[3, array[512, byte]]
    var ios: seq[Io]
    for i in 0 ..< 3:
      ios.add e.newIo(q).get
      check e.go(ios[i], 0, 1, bufs[i]).isPending
    check q.outstanding == 3
    c.send(3)
    q.drain()
    check q.outstanding == 0
    for io in ios:
      check io.state == ioCompleted
      check e.finish(io).get == 1
      q.retire(io)
    check q.tableSize == 0
    q.close()
    check q.closed

  test "newIo on the same queue is idempotent, another queue or a handle on a foreign port is refused":
    let q = newQ()
    let (e, c) = pipeEnd()
    discard c
    check e.newIo(q).isOk
    check e.newIo(q).isOk                                    # the kernel would refuse a second association
    let other = newQ()
    let r = e.newIo(other)
    check r.isErr
    if r.isErr: check r.error.op == opOpen
    let (e2, c2) = pipeEnd()
    discard c2
    check associate(other.portHandle, raw(e2.dataOf), 9).isOk
    let r2 = e2.newIo(q)
    check r2.isErr
    if r2.isErr: check r2.error.op == opOpen

  test "newIo with a queue that is not the Win32 queue is a Defect":
    let (e, c) = pipeEnd()
    discard c
    expect AssertionDefect:
      discard e.newIo(Completions())
