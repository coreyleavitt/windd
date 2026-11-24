## s2 gate: the pure aligned engine over memory endpoints.

import std/[options, strutils, unittest]
import vendor/results
import windd/[alignedbuf, endpoint, errors, nullendpoint, plan, refusal, engine, shape, stop]
from windd/pipeline import arenaBytes
import ../support/[completions, window, memendpoint, rawoff, runcopy, shapes]

let inline = newInlineCompletions()   # Mem and Bare endpoints never pend

proc pattern(n: int): seq[byte] =
  ## Non-repeating bytes: each index hashed, so a shifted copy cannot match.
  result = newSeq[byte](n)
  for i in 0 ..< n:
    result[i] = byte(((uint64(i) + 1) * 2654435761'u64 shr 7) and 0xFF)

proc readAt(e: Endpoint; buf: AlignedBuf; off: int64; len: int): Result[int, WinddError] =
  let io = e.newIo(inline).get
  discard e.rawStart(io, ioRead, off, len, buf.data)
  e.finish(io)

suite "MemEndpoint enforces unbuffered rules":
  test "an aligned read returns the data":
    let src = pattern(8192)
    let e = newMemEndpoint(src, 4096, role = rSrc)
    let b = newAlignedBuf(4096).get
    let r = readAt(e, b, 4096, 4096)
    check r.isOk
    check r.get == 4096
    check @(toOpenArray(b.data, 0, 4095)) == src[4096 ..< 8192]

  test "a misaligned offset, length or buffer address is error 87":
    let e = newMemEndpoint(pattern(8192), 4096, role = rSrc)
    let b = newAlignedBuf(8192).get
    check readAt(e, b, 512, 4096).error.cause.code == errInvalidParameter
    check readAt(e, b, 0, 512).error.cause.code == errInvalidParameter
    let io = e.newIo(inline).get
    discard e.rawStart(io, ioRead, 0, 4096,
                    cast[ptr UncheckedArray[byte]](cast[int](b.data) + 512))
    check e.finish(io).error.cause.code == errInvalidParameter

  test "a transfer longer than maxTransfer is error 87":
    let e = newMemEndpoint(pattern(8192), 512, maxTransfer = boundedBytes(4096), role = rSrc)
    let b = newAlignedBuf(8192).get
    check readAt(e, b, 0, 8192).error.cause.code == errInvalidParameter
    check readAt(e, b, 0, 4096).isOk

  test "a read crossing the end returns only the bytes up to the end":
    let e = newMemEndpoint(pattern(1000), 512, role = rSrc)
    let b = newAlignedBuf(1024).get
    check readAt(e, b, 512, 512).get == 488
    check readAt(e, b, 1024, 512).get == 0

  test "out-of-order finish: each Io carries its own state":
    let src = pattern(16384)
    let e = newMemEndpoint(src, 4096, role = rSrc)
    let b1 = newAlignedBuf(4096).get
    let b2 = newAlignedBuf(8192).get
    let io1 = e.newIo(inline).get
    let io2 = e.newIo(inline).get
    check e.rawStart(io1, ioRead, 4096, 4096, b1.data) == stDone
    check e.rawStart(io2, ioRead, 8192, 8192, b2.data) == stDone
    check io1.state == ioSettled and io2.state == ioSettled
    check e.finish(io2).get == 8192
    check e.finish(io1).get == 4096
    check @(toOpenArray(b1.data, 0, 4095)) == src[4096 ..< 8192]
    check @(toOpenArray(b2.data, 0, 8191)) == src[8192 ..< 16384]

proc geo(unit: int; length = unboundedExtent; maxTransfer = unlimited): EndpointInfo =
  EndpointInfo(geo: Geometry(length: length, unit: Unit(unit), maxTransfer: maxTransfer),
               caps: {cRead, cWrite, cResize})

suite "plan":
  test "transfer is the requested size rounded up to the unit":
    let r = plan(PlanRequest(transferSize: 5000), geo(4096, knownExtent(1'i64 shl 20)),
                 geo(4096))
    check r.isOk
    check r.get.transfer == 8192
    check r.get.len == 1 shl 20

  test "the default transfer size is 1 MiB":
    let r = plan(PlanRequest(transferSize: anyTransfer), geo(512, knownExtent(1'i64 shl 30)), geo(512))
    check r.get.transfer == 1 shl 20

  test "mixed units plan at the larger unit":
    let r = plan(PlanRequest(transferSize: anyTransfer), geo(512, knownExtent(8192'i64)), geo(4096))
    check r.get.unit == 4096

  test "maxTransfer caps the transfer, rounded down to the unit":
    let cap = 64 * 1024 + 100
    let r = plan(PlanRequest(transferSize: 1 shl 20), geo(512, knownExtent(1'i64 shl 22)),
                 geo(512, maxTransfer = boundedBytes(cap)))
    check r.get.transfer == 64 * 1024
    var n = 0
    var total = 0'i64
    for t in transfers(r.get):
      check t.len <= 64 * 1024
      total += t.len
      inc n
    check total == 1'i64 shl 22
    check n == 64

  test "a cap below the unit is refused":
    let r = plan(PlanRequest(transferSize: anyTransfer), geo(4096, knownExtent(8192'i64)), geo(4096, maxTransfer = boundedBytes(2048)))
    check r.isErr

  test "no count on a lengthless source is refused":
    check plan(PlanRequest(transferSize: anyTransfer), geo(512), geo(512)).isErr
    check plan(PlanRequest(count: some(4096'i64), transferSize: anyTransfer), geo(512), geo(512)).isOk

  test "srcOff past the end plans zero bytes":
    let r = plan(PlanRequest(srcOff: Pos[rSrc](16384), transferSize: anyTransfer), geo(4096, knownExtent(8192'i64)), geo(4096))
    check r.get.len == 0
    var n = 0
    for t in transfers(r.get): inc n
    check n == 0

  test "transfers ascend by whole units; the last may be shorter":
    let r = plan(PlanRequest(srcOff: Pos[rSrc](4096), dstOff: Pos[rDst](8192), transferSize: 8192),
                 geo(4096, knownExtent(24576'i64)), geo(4096))
    var got: seq[Transfer]
    for t in transfers(r.get): got.add t
    check got.len == 3
    check (got[0].srcOff, got[0].dstOff, got[0].len) == (Pos[rSrc](4096), Pos[rDst](8192), 8192)
    check (got[1].srcOff, got[1].dstOff, got[1].len) == (Pos[rSrc](12288), Pos[rDst](16384), 8192)
    check (got[2].srcOff, got[2].dstOff, got[2].len) == (Pos[rSrc](20480), Pos[rDst](24576), 4096)

proc runCopy(srcData: seq[byte]; srcUnit: int; dstData: seq[byte]; dstUnit: int;
             req: PlanRequest; srcMax = unlimited; dstMax = unlimited):
    tuple[outcome: Outcome, src, dst: MemEndpoint] =
  let src = newMemEndpoint(srcData, srcUnit, srcMax, rSrc)
  let dst = newMemEndpoint(dstData, dstUnit, dstMax, rDst)
  let p = plan(req, src.info, dst.info).get
  (copyInline(p, src.asEnd(rSrc), dst.asEnd(rDst), nil, noStop()), src, dst)

suite "engine":
  test "a 4 KiB-unit source copies byte for byte":
    let data = pattern(3 * 65536 + 4096)
    let r = runCopy(data, 4096, @[], 4096, PlanRequest(transferSize: 65536))
    check r.outcome.ending.kind != ekFailed
    check r.dst.contents == data
    check r.outcome.bytesIn == data.len
    check r.outcome.bytesOut == data.len

  test "a 512-unit source copies byte for byte":
    let data = pattern(200 * 512)
    let r = runCopy(data, 512, @[], 512, PlanRequest(transferSize: 8192))
    check r.outcome.ending.kind != ekFailed
    check r.dst.contents == data
    check r.outcome.bytesIn == data.len
    check r.outcome.bytesOut == data.len

  test "a 512 source into a 4096 target copies at the larger unit":
    let data = pattern(16384)
    let r = runCopy(data, 512, @[], 4096, PlanRequest(transferSize: anyTransfer))
    check r.outcome.ending.kind != ekFailed
    check r.dst.contents == data

  test "a window copies exactly that window and truncates the target after it":
    let data = pattern(65536)
    let old = pattern(131072)
    let req = PlanRequest(srcOff: Pos[rSrc](8192), dstOff: Pos[rDst](16384), count: some(24576'i64),
                          transferSize: 8192)
    let r = runCopy(data, 4096, old, 4096, req)
    check r.outcome.ending.kind != ekFailed
    let got = r.dst.contents
    check got.len == 16384 + 24576
    check got[0 ..< 16384] == old[0 ..< 16384]
    check got[16384 ..< got.len] == data[8192 ..< 32768]
    check r.outcome.bytesOut == 24576

  test "srcOff past the end copies nothing but still truncates":
    let old = pattern(16384)
    let r = runCopy(pattern(8192), 4096, old, 4096,
                    PlanRequest(srcOff: Pos[rSrc](32768), dstOff: Pos[rDst](4096), transferSize: anyTransfer))
    check r.outcome.ending.kind != ekFailed
    check r.outcome.bytesIn == 0
    check r.dst.contents == old[0 ..< 4096]

  test "maxTransfer is honoured end to end":
    let data = pattern(1 shl 20)
    let cap = 64 * 1024 + 100
    let r = runCopy(data, 512, @[], 512, PlanRequest(transferSize: 1 shl 20),
                    srcMax = boundedBytes(cap), dstMax = boundedBytes(cap))
    check r.outcome.ending.kind != ekFailed
    check r.dst.contents == data

  test "a short source read is the source-shorter error at its offset":
    let data = pattern(64 * 1024)
    let src = newMemEndpoint(data, 4096, role = rSrc, length = some(int64(128 * 1024)))
    let dst = newMemEndpoint(pattern(256 * 1024), 4096, role = rDst)
    let p = plan(PlanRequest(dstOff: Pos[rDst](8192), transferSize: 32768), src.info, dst.info).get
    let o = copyInline(p, src.asEnd(rSrc), dst.asEnd(rDst), nil, noStop())
    check o.ending.kind == ekFailed
    check o.ending.error.op == opRead
    check o.ending.error.role == rSrc
    check o.ending.error.at == 64 * 1024
    check o.ending.error.cause.origin == oOwn
    check o.ending.error.cause.text == "source shorter than planned (changed during the copy?)"
    check o.bytesIn == 64 * 1024
    check o.bytesOut == 64 * 1024
    check dst.contents.len == 8192 + 64 * 1024
    check dst.contents[8192 ..< dst.contents.len] == data

  test "copying to a null endpoint attempts no setEof":
    let data = pattern(32768)
    let src = newMemEndpoint(data, 512, role = rSrc)
    let dst = newNullEndpoint()
    let p = plan(PlanRequest(transferSize: anyTransfer), src.info, dst.info).get
    let o = copyInline(p, src.asEnd(rSrc), dst.asEnd(rDst), nil, noStop())
    check o.ending.kind != ekFailed
    check o.bytesOut == data.len
    check o.bytesIn == data.len

type ShortWriter = ref object of MemEndpoint
  ## A target whose write after the first transfer reports one unit fewer
  ## than asked, as a full disk or a quota can.
  writes: int

method finish(e: ShortWriter; io: Io): Result[int, WinddError] =
  let r = procCall finish(MemEndpoint(e), io)
  if io.kind == ioWrite:
    inc e.writes
    if e.writes == 2:
      return IoResult.ok(io.len - int(e.geo.unit))
  r

suite "engine write count":
  test "a short write is an error at its offset and is not confirmed":
    let data = pattern(4 * 8192)
    let src = newMemEndpoint(data, 4096, role = rSrc)
    let base = newMemEndpoint(@[], 4096, role = rDst)
    let dst = ShortWriter()
    dst.init(base.facts)
    let p = plan(PlanRequest(dstOff: Pos[rDst](4096), transferSize: 8192), src.info, dst.info).get
    let o = copyInline(p, src.asEnd(rSrc), dst.asEnd(rDst), nil, noStop())
    check o.ending.kind == ekFailed
    check o.ending.error.op == opWrite
    check o.ending.error.role == rDst
    check o.ending.error.at == 4096 + 8192
    check o.ending.error.cause.origin == oOwn
    check o.ending.error.cause.text == "short write"
    check o.bytesOut == 8192
    check dst.contents.len == 4096 + 8192

suite "planner capability refusals (F7)":
  ## RFC "Endpoints": the planner refuses an endpoint that lacks the
  ## capability the copy needs, as a Refusal (exit 1), before any endpoint is
  ## touched; the engine trusts the plan.
  test "a source without cRead is refused for the source":
    let src = newNullEndpoint(Unit(512))          # {cWrite}: cannot be read
    let dst = newMemEndpoint(@[], 512, role = rDst)
    let p = plan(PlanRequest(count: some(4096'i64), transferSize: anyTransfer), src.info, dst.info)
    check p.isErr
    check render(p.error, spelled("S", "D")).endsWith(": S")

  test "a target without cWrite is refused for the target":
    let src = newMemEndpoint(pattern(8192), 512, role = rSrc)
    let dst = newMemEndpoint(@[], 512, role = rDst, caps = {cRead, cResize})
    let p = plan(PlanRequest(transferSize: anyTransfer), src.info, dst.info)
    check p.isErr
    check render(p.error, spelled("S", "D")).endsWith(": D")

  test "a target that must be read for a merge needs cRead":
    let src = newMemEndpoint(pattern(4096), 512, role = rSrc)
    let dst = newMemEndpoint(pattern(8192), 512, role = rDst, caps = {cWrite, cResize})
    let p = plan(PlanRequest(dstOff: Pos[rDst](100), count: some(1000'i64), eof: eofKeep, transferSize: anyTransfer),
                 src.info, dst.info)
    check p.isErr
    check render(p.error, spelled("S", "D")).endsWith(": D")

  test "a target that is never merged needs no cRead":
    let src = newMemEndpoint(pattern(4096), 512, role = rSrc)
    let dst = newMemEndpoint(pattern(8192), 512, role = rDst, caps = {cWrite, cResize})
    check plan(PlanRequest(transferSize: anyTransfer), src.info, dst.info).isOk     # aligned, truncating

  test "a write-only target needs no cRead when nothing merges":
    let src = newMemEndpoint(pattern(4096), 512, role = rSrc)
    let dst = newNullEndpoint(Unit(512))
    let p = plan(PlanRequest(transferSize: anyTransfer), src.info, dst.info).get
    let o = copyInline(p, src.asEnd(rSrc), dst.asEnd(rDst), nil, noStop())
    check o.ending.kind != ekFailed
    check o.bytesOut == 4096

suite "engine allocation (F1)":
  ## A window the machine cannot commit (bs=4G on a commit-limited box) is an
  ## error value before any I/O, never a raised defect. The allocator is
  ## injected, so no machine has to be exhausted.
  proc failing(onCall: int; code: Win32Code; sizes: ref seq[int]): BufAlloc =
    ## The onCall-th allocation fails with `code`; the others succeed.
    var calls = 0
    result = proc (size: int): AllocResult =
      inc calls
      sizes[].add size
      if calls == onCall: AllocResult.err(win32Cause(code)) else: newAlignedBuf(size)

  proc attempt(onCall: int; code: Win32Code; srcOff = 0'i64):
      tuple[o: Outcome, dst: MemEndpoint, sizes: ref seq[int], arena: int] =
    let src = newMemEndpoint(pattern(64 * 1024), 4096, role = rSrc)
    let dst = newMemEndpoint(pattern(128 * 1024), 4096, role = rDst)
    let p = plan(PlanRequest(srcOff: Pos[rSrc](srcOff), transferSize: 32768), src.info, dst.info).get
    var sizes: ref seq[int]
    new sizes
    (copyInline(p, src.asEnd(rSrc), dst.asEnd(rDst), nil, noStop(), alloc = failing(onCall, code, sizes)),
     dst, sizes, int(arenaBytes(p, depthOne)))

  test "an arena that cannot be allocated is an opAlloc error, nothing written":
    let r = attempt(1, Win32Code(8))
    check r.o.ending.kind == ekFailed
    check r.o.ending.error.op == opAlloc
    check r.o.ending.error.cause.code == errNotEnoughMemory
    check r.o.ending.error.cause.text.startsWith($r.arena & " bytes requested")
    check r.o.ending.error.hint.len > 0
    check r.o.bytesIn == 0
    check r.o.bytesOut == 0
    check r.dst.writeLog.len == 0
    check r.dst.contents == pattern(128 * 1024)      # not even truncated

  test "an aligned copy that keeps nothing allocates the arena alone (F63)":
    # The allocation sequence is the arena's: one allocation, of arenaBytes,
    # before the first transfer (D-one-executor).
    let r = attempt(0, Win32Code(0))          # no allocation fails
    check r.o.ending.kind != ekFailed
    check r.sizes[] == @[r.arena]
    check r.arena == 3 * 32768

  test "a staged plan's stages are in the same single allocation, and its failure names the whole size":
    let ok = attempt(0, Win32Code(0), srcOff = 512)      # a shifted source stages
    check ok.o.ending.kind != ekFailed
    check ok.sizes[] == @[ok.arena]
    check ok.arena == 3 * 32768 + 36864
    let r = attempt(1, Win32Code(1455), srcOff = 512)
    check r.o.ending.kind == ekFailed
    check r.o.ending.error.op == opAlloc
    check r.o.ending.error.cause.code == Win32Code(1455)
    check r.o.ending.error.cause.text.startsWith($r.arena & " bytes requested")
    check r.sizes[] == @[r.arena]
    check r.dst.writeLog.len == 0
    check r.dst.contents == pattern(128 * 1024)

  test "at (8, 8) the slots and every stage are still the one allocation (s17)":
    # 17 slots of one window each, and for a shifted source 8 stages: one
    # VirtualAlloc of arenaBytes, every part carved at a sector offset inside it.
    let shape = ringOf(Depth(8), Depth(8))
    for srcOff in [0'i64, 512]:
      let src = newMemEndpoint(pattern(256 * 1024), 4096, role = rSrc)
      let dst = newMemEndpoint(pattern(512 * 1024), 4096, role = rDst)
      let p = plan(PlanRequest(srcOff: Pos[rSrc](srcOff), transferSize: 32768), src.info, dst.info).get
      var sizes: ref seq[int]
      new sizes
      let o = copyOver(newInlineCompletions(), p, src.asEnd(rSrc), dst.asEnd(rDst), shape, Taps(),
                       noStop(), failing(0, Win32Code(0), sizes))
      check o.ending.kind != ekFailed
      check sizes[] == @[int(arenaBytes(p, shape))]
      check o.bytesOut == p.len

  test "it renders as a normal windd error and exits 2":
    let r = attempt(1, Win32Code(8))
    let text = $r.o.ending.error
    check text.startsWith("allocating the transfer buffers: " & $r.arena & " bytes requested")
    check "(error 8)" in text
    check allocRemedy in text
    check exitCode(copyClass(r.o.ending, none(WinddError))) == 2

type BareDst = ref object of Endpoint
  ## An endpoint that overrides nothing.

proc newBareDst(oi: OpenInfo): BareDst =
  result = BareDst()
  result.init(oi)

suite "endpoint interface is total (F14)":
  test "the defaults are typed errors, not crashes":
    let e = newBareDst(OpenInfo(role: rDst, caps: {cWrite, cResize}))
    let s = e.setEof(10)
    check s.isErr
    check s.error.op == opSetEof
    check s.error.role == rDst
    let f = e.flush()
    check f.isErr
    check f.error.op == opFlush
    let io = e.newIo(inline).get
    check e.rawStart(io, ioWrite, 0, 512, nil) == stDone
    let r = e.finish(io)
    check r.isErr
    check r.error.op == opWrite

  test "a copy onto an endpoint with no overrides reports the failure":
    let src = newMemEndpoint(pattern(8192), 512, role = rSrc)
    let geo = Geometry(length: knownExtent(0), unit: Unit(512), maxTransfer: unlimited)
    # Resizable: the engine's first call, truncate, reports it.
    let resizable = newBareDst(OpenInfo(role: rDst, caps: {cWrite, cResize}, geo: geo))
    let p = plan(PlanRequest(transferSize: anyTransfer), src.info, resizable.info).get
    let o = copyInline(p, src.asEnd(rSrc), resizable.asEnd(rDst), nil, noStop())
    check o.ending.kind == ekFailed
    check o.ending.error.op == opTruncate
    check o.ending.error.role == rDst
    check o.bytesOut == 0
    # Not resizable: the first write reports it.
    let fixed = newBareDst(OpenInfo(role: rDst, caps: {cWrite}, geo: geo))
    let o2 = copyInline(p, src.asEnd(rSrc), fixed.asEnd(rDst), nil, noStop())
    check o2.ending.kind == ekFailed
    check o2.ending.error.op == opWrite
    check o2.bytesOut == 0

type EofFailer = ref object of Endpoint
  ## A target whose set-end fails on its `failOn`th call, as a full or locked
  ## volume can.
  calls: int
  failOn: int

method setEof(e: EofFailer; n: int64): Result[void, WinddError] {.raises: [], gcsafe.} =
  inc e.calls
  if e.calls == e.failOn:
    return err(WinddError(op: opSetEof, role: rDst, at: n,
                          cause: win32Cause(errLockViolation, "set-end failed")))
  e.inner.setEof(n)

suite "a failed set-end is classified by whether a byte had moved":
  proc run(failOn: int): tuple[o: Outcome, mem: MemEndpoint] =
    let src = newMemEndpoint(pattern(8192), 512, role = rSrc)
    let mem = newMemEndpoint(@[], 512, role = rDst)
    let dst = EofFailer(failOn: failOn)
    dst.decorate(mem)
    let p = plan(PlanRequest(transferSize: anyTransfer), src.info, dst.info).get
    (copyInline(p, src.asEnd(rSrc), dst.asEnd(rDst), nil, noStop()), mem)

  test "the truncate before the first transfer is exit 2: nothing has moved":
    let r = run(1)
    check r.o.ending.kind == ekFailed
    check r.o.ending.error.op == opTruncate
    check r.o.bytesOut == 0
    check r.mem.contents.len == 0
    check exitCode(copyClass(r.o.ending, none(WinddError))) == 2

  test "the final set-end after the loop is exit 3: the bytes have moved":
    let r = run(2)
    check r.o.ending.kind == ekFailed
    check r.o.ending.error.op == opSetEof
    check r.o.bytesOut == 8192
    check exitCode(copyClass(r.o.ending, none(WinddError))) == 3
