## A decorator forwards every method of the Endpoint interface (F81, F98). It
## holds that by construction: each base method's default forwards to the
## wrapped endpoint when there is one, so a decorator that overrides nothing
## still reaches every method. The proof is behavioural, so it needs no list of
## methods and no scan of the source: a bare decorator over a recording
## endpoint, every method called, each one seen to arrive.

import std/unittest
import vendor/results
import windd/[alignedbuf, endpoint, faults, tracewriter, win32io]
import ../support/[completions, rawoff, teststop]

type
  Recorder = ref object of Endpoint
    log: seq[string]

  Bare = ref object of Endpoint
    ## A decorator that overrides nothing.

proc newRecorder(spelling: string): Recorder =
  result = Recorder()
  result.init(OpenInfo(role: rSrc, spelling: spelling,
                       geo: Geometry(unit: Unit(512), maxTransfer: unlimited),
                       caps: {cRead, cWrite, cResize}))

method newIo(e: Recorder; q: Completions): Result[Io, WinddError] =
  e.log.add "newIoQ"
  Result[Io, WinddError].ok(newRecord(q))

method start(e: Recorder; io: Io; rq: Xfer): Started =
  e.log.add "start"
  io.arm(rq)
  io.settle(IoResult.ok(rq.len))
  stDone(io)

method finish(e: Recorder; io: Io): Result[int, WinddError] =
  e.log.add "finish"
  io.res

method cancel(e: Recorder; io: Io) =
  e.log.add "cancel"

method setEof(e: Recorder; n: int64): Result[void, WinddError] =
  e.log.add "setEof"
  VoidResult.ok()

method flush(e: Recorder): Result[void, WinddError] =
  e.log.add "flush"
  VoidResult.ok()

type
  Pender = ref object of Endpoint
    ## An endpoint whose transfers pend on a queue and finish whole once reaped.

method start(e: Pender; io: Io; rq: Xfer): Started =
  io.arm(rq)
  io.settle(IoResult.ok(rq.len))
  io.pend()

method finish(e: Pender; io: Io): Result[int, WinddError] =
  io.res

proc callEvery(d: Endpoint) =
  ## Every method of the interface, once.
  let io = d.newIo(newInlineCompletions()).get
  let buf = newAlignedBuf(512).get
  check d.rawStart(io, ioRead, 0, 512, buf.data).isDone
  discard d.finish(io)
  d.cancel(io)
  check d.setEof(0).isOk
  check d.flush().isOk

const everyMethod = ["newIoQ", "start", "finish", "cancel", "setEof", "flush"]
  ## What `callEvery` calls. A base method added to endpoint.nim is added here
  ## with its call; the forwarding default beside the method is review.

var sunk {.threadvar.}: seq[string]

proc collect(line: string) {.raises: [], gcsafe.} = sunk.add line

suite "a decorator forwards by construction (F81, F98)":
  test "a decorator with no overrides delivers every method to the wrapped endpoint":
    let inner = newRecorder("m.bin")
    let d = Bare()
    d.decorate(inner)
    callEvery(d)
    check inner.log == @everyMethod

  test "a decorator holds no facts of its own: it answers with the wrapped endpoint's":
    let inner = newRecorder("m.bin")
    let d = Bare()
    d.decorate(inner)
    check d.spelling == "m.bin"
    check d.role == rSrc
    check d.caps == {cRead, cWrite, cResize}
    check d.geo.unit == 512
    check d.inner == Endpoint(inner)
    check inner.inner == nil

  test "FaultEndpoint, which intercepts only some methods, still reaches the rest":
    let inner = newRecorder("m.midfail.bin")
    let d = withFaults(inner, fileSink(""))
    check d != Endpoint(inner)       # it really is decorated
    callEvery(d)
    check inner.log == @everyMethod

  test "an endpoint with no wrapped one still answers with typed errors":
    let bare = Bare()
    bare.init(OpenInfo(role: rDst))
    check bare.setEof(1).isErr
    check bare.flush().isErr

  test "a hung source answers the transfer methods itself and forwards the rest":
    let inner = newRecorder("m.hang.bin")
    let d = withFaults(inner, fileSink(""))
    check d != Endpoint(inner)
    let q = newScriptedCompletions()
    let io = d.newIo(q).get
    let buf = newAlignedBuf(512).get
    check d.rawStart(io, ioRead, 0, 512, buf.data).isPending
    check io.state == ioPending
    check q.outstanding == 1
    d.cancel(io)                     # the abort is the outcome the cancel releases
    var batch: array[1, Io]
    check q.reap(batch) == 1
    check q.outstanding == 0
    check d.finish(io).isErr
    check io.state == ioSettled
    check d.setEof(0).isOk
    check d.flush().isOk
    check inner.log == @["setEof", "flush"]

  test ".hang. with .noskip. on a port queue still gives the source its plain record (R2-14)":
    let inner = newRecorder("m.hang.noskip.bin")
    let d = withFaults(inner, fileSink(""))
    let q = quietQueue().get
    let io = d.newIo(q).get
    check inner.log.len == 0         # the inner endpoint was never asked for a handle's record
    check not (io of Win32Io)
    let buf = newAlignedBuf(512).get
    check d.rawStart(io, ioRead, 0, 512, buf.data).isPending
    d.cancel(io)
    q.drain()
    check q.outstanding == 0
    q.close()

  test "an injected fault lands on a record the queue reaped, not only on an inline one":
    let inner = Pender()
    inner.init(OpenInfo(role: rDst, spelling: "m.midfail.bin",
                        geo: Geometry(unit: Unit(512), maxTransfer: unlimited),
                        caps: {cRead, cWrite}))
    let d = withFaults(inner, fileSink(""))
    check d != Endpoint(inner)
    let q = newScriptedCompletions()
    let buf = newAlignedBuf(512).get
    var batch: array[1, Io]
    for off in [0'i64, 512]:
      let io = d.newIo(q).get
      check d.rawStart(io, ioWrite, off, 512, buf.data).isPending
      q.post(io)
      check q.reap(batch) == 1
      check io.state == ioCompleted
      let r = d.finish(io)
      if off == 0: check r.isOk           # midfail spares offset 0
      else: check r.isErr                 # and takes the reaped record past it

suite "a fault announces itself to the sink it was given (s3b-sink)":
  test "a hung source's lines reach the sink of withFaults, in order":
    sunk = @[]
    let d = withFaults(newRecorder("m.hang.bin"), collect)
    let q = newScriptedCompletions()
    let io = d.newIo(q).get
    let buf = newAlignedBuf(512).get
    check d.rawStart(io, ioRead, 0, 512, buf.data).isPending
    d.cancel(io)
    var batch: array[1, Io]
    check q.reap(batch) == 1
    check d.finish(io).isErr
    check sunk == @["fault hang pending", "fault hang cancelled", "fault hang finished"]
