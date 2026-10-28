## The fault decorator forwards every method of the Endpoint interface (F81).
## Nim cannot enumerate methods, so the set is pinned two ways: `baseMethods`
## (kept beside the base type in endpoint.nim) must name every {.base.} method
## declared there, and every name on it must reach the wrapped endpoint when
## called on a decorated one. A base method added without an override in
## FaultEndpoint fails the second half; one added without a list entry, the first.

import std/[os, strutils, unittest]
import vendor/results
import windd/[alignedbuf, endpoint, faults]

type
  Recorder = ref object of Endpoint
    log: seq[string]

proc newRecorder(spelling: string): Recorder =
  Recorder(facts: OpenInfo(role: rSrc, spelling: spelling,
                           geo: Geometry(unit: 512, maxTransfer: int.high),
                           caps: {cRead, cWrite, cResize}))

method newIo(e: Recorder): Result[Io, WinddError] =
  e.log.add "newIo"
  Result[Io, WinddError].ok(Io())

method start(e: Recorder; io: Io; kind: IoKind; off: int64; len: int;
             buf: ptr UncheckedArray[byte]): Started =
  e.log.add "start"
  io.arm(kind, off, len, buf)
  io.settle(IoResult.ok(len))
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

const endpointSource = staticRead("../../src/windd/endpoint.nim")

suite "the decorator's method set (F81)":
  test "baseMethods names every base method declared in endpoint.nim":
    check endpointSource.count("{.base") == baseMethods.len
    for m in baseMethods: check ("method " & m & "*(") in endpointSource

  test "each base method called on a decorated endpoint reaches the wrapped one":
    let inner = newRecorder("m.midfail.bin")
    let d = withFaults(inner)
    check d != Endpoint(inner)       # it really is decorated
    let io = d.newIo().get
    let buf = newAlignedBuf(512).get
    check d.start(io, ioRead, 0, 512, buf.data) == stDone
    discard d.poll(io)
    discard d.finish(io)
    d.cancel(io)
    check d.setEof(0).isOk
    check d.flush().isOk
    check inner.log.len == baseMethods.len
    for m in baseMethods: check m in inner.log
