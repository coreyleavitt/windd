## A decorator forwards every method of the Endpoint interface (F81, F98). It
## holds that by construction: each base method's default forwards to the
## wrapped endpoint when there is one, so a decorator that overrides nothing
## still reaches every method. The proof is behavioural, so it needs no list of
## methods and no scan of the source: a bare decorator over a recording
## endpoint, every method called, each one seen to arrive.

import std/unittest
import vendor/results
import windd/[alignedbuf, endpoint, faults]
import ../support/[completions, rawoff]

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

method newIo(e: Recorder): Result[Io, WinddError] =
  e.log.add "newIo"
  Result[Io, WinddError].ok(Io())

method newIo(e: Recorder; q: Completions): Result[Io, WinddError] =
  e.log.add "newIoQ"
  Result[Io, WinddError].ok(Io().attach(q))

method start(e: Recorder; io: Io; rq: Xfer): Started =
  e.log.add "start"
  io.arm(rq)
  io.settle(IoResult.ok(rq.len))
  stDone

method poll(e: Recorder; io: Io): bool =
  e.log.add "poll"
  true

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

proc callEvery(d: Endpoint) =
  ## Every method of the interface, once.
  discard d.newIo(newScriptedCompletions()).get
  let io = d.newIo().get
  let buf = newAlignedBuf(512).get
  check d.rawStart(io, ioRead, 0, 512, buf.data) == stDone
  discard d.poll(io)
  discard d.finish(io)
  d.cancel(io)
  check d.setEof(0).isOk
  check d.flush().isOk

const everyMethod = ["newIoQ", "newIo","start", "poll", "finish", "cancel", "setEof", "flush"]
  ## What `callEvery` calls. A base method added to endpoint.nim is added here
  ## with its call; the forwarding default beside the method is review.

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
    let d = withFaults(inner)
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
    let d = withFaults(inner)
    check d != Endpoint(inner)
    let io = d.newIo().get
    let buf = newAlignedBuf(512).get
    check d.rawStart(io, ioRead, 0, 512, buf.data) == stPending
    check not d.poll(io)
    d.cancel(io)
    check d.finish(io).isErr
    check d.poll(io)
    check d.setEof(0).isOk
    check d.flush().isOk
    check inner.log == @["setEof", "flush"]
