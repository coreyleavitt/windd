## R1h3: the engine's slots and its single exit, against ManualEndpoint (records
## the test holds pending), plus the observer's payload view over memory.

import std/[options, unittest]
import vendor/results
import windd/[endpoint, engine, plan, win32, win32io]
import ../support/[manualendpoint, memendpoint]

const
  cancelled = 995'u32
  lockViolation = 33'u32

type Rig = object
  src, dst: ManualEndpoint
  p: CopyPlan

proc rig(): Rig =
  ## One staged transfer with a head merge: the engine issues the source read,
  ## then reads the target's first sector, so the source record is in flight
  ## while the target read runs.
  let src = newManualEndpoint(512, rSrc)
  let dst = newManualEndpoint(512, rDst)
  dst.geo.length = some(4096'i64)
  src.geo.length = some(4096'i64)
  dst.caps.incl cResize
  let p = plan(PlanRequest(dstOff: 5, count: some(1000'i64), notrunc: true),
               src.info, dst.info).get
  Rig(src: src, dst: dst, p: p)

suite "the engine's single exit":
  test "a record held pending across an error is cancelled and finished":
    let r = rig()
    r.dst.onStart = proc (e: ManualEndpoint; io: Io) =
      if io.kind == ioRead: e.completeErr(io, lockViolation)
    let o = copy(r.p, r.src, r.dst)
    check o.error.isSome
    check o.error.get.code == lockViolation
    check r.src.log == @["start", "cancel", "finish"]
    check r.dst.log == @["start", "finish"]

  test "a Defect inside copy leaves every record finished":
    let r = rig()
    r.dst.onStart = proc (e: ManualEndpoint; io: Io) =
      if io.kind == ioRead: raise newException(AssertionDefect, "test defect")
    var raised = false
    try:
      discard copy(r.p, r.src, r.dst)
    except AssertionDefect:
      raised = true
    check raised
    check r.src.log == @["start", "cancel", "finish"]

  test "stop during a pending read cancels it; 995 is a stop, not an error":
    let src = newManualEndpoint(512, rSrc)
    let dst = newManualEndpoint(512, rDst)
    dst.geo.length = some(4096'i64)
    src.geo.length = some(4096'i64)
    let p = plan(PlanRequest(count: some(1024'i64), notrunc: true),
                 src.info, dst.info).get
    let ev = OsHandle(h: createEventW(nil, 1, 0, nil))
    src.onStart = proc (e: ManualEndpoint; io: Io) =
      discard setEvent(ev.h)       # the operator presses Ctrl+C mid-read
    let o = copy(p, src, dst, stopWake = Waitable(ev.h))
    check o.error.isNone
    check o.stopped
    check o.bytesOut == 0
    check src.log == @["start", "cancel", "finish"]
    check dst.log.len == 0

suite "the observer's payload view":
  test "the payload is the bytes written, and the offset is the window's":
    var data = newSeq[byte](9000)
    for i in 0 ..< data.len: data[i] = byte((i * 7 + 3) mod 251)
    let src = newMemEndpoint(data, 512, role = rSrc)
    let dst = newMemEndpoint(newSeq[byte](12000), 512, role = rDst)
    let p = plan(PlanRequest(srcOff: 100, dstOff: 700, count: some(8000'i64),
                             transferSize: 2048, notrunc: true),
                 src.info, dst.info).get
    var seen: seq[byte]
    var offs: seq[int64]
    let obs = proc (dstOff: int64; payload: openArray[byte]) {.closure, raises: [], gcsafe.} =
      {.cast(gcsafe).}:      # test-level vars are globals; the test is single-threaded
        offs.add dstOff
        for b in payload: seen.add b
    let o = copy(p, src, dst, obs)
    check o.error.isNone
    check seen == data[100 ..< 8100]
    check offs[0] == 512
    check dst.contents[700 ..< 8700] == data[100 ..< 8100]
