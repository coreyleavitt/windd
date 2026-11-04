## R2-M2: an issuer takes the endpoint of its own end. The end is a type
## (`Ended[R]`), minted once by `asEnd` where an endpoint is handed over, so an
## endpoint of the other end at an issuer is a compile error (`t_compile_rules`
## block `endSpaces`). What remains at run time is the mint: an endpoint whose
## own role is not the one asked for is a Defect (exit 6), not an `Ended`.

import std/[options, unittest]
import vendor/results
import windd/[endpoint, errors, units]
import ../support/manualendpoint

suite "an endpoint is minted as its own end":
  test "an issuer of the endpoint's own end starts the transfer":
    var raw: array[512, byte]
    let buf = cast[ptr UncheckedArray[byte]](addr raw[0])
    let src = newManualEndpoint(512, rSrc, some(4096'i64)).asEnd(rSrc)
    let dst = newManualEndpoint(512, rDst, some(4096'i64)).asEnd(rDst)
    check src.issueRead(src.endpoint.newIo().get, Pos[rSrc](0), 512, buf) == stPending
    check dst.issueWrite(dst.endpoint.newIo().get, Pos[rDst](0), 512, buf) == stPending

  test "the minted end hands back the same endpoint":
    let e = newManualEndpoint(512, rDst, some(4096'i64))
    check Endpoint(e) == e.asEnd(rDst).endpoint

  test "a target endpoint is not a source end":
    let dst = newManualEndpoint(512, rDst, some(4096'i64))
    expect AssertionDefect:
      discard dst.asEnd(rSrc)

  test "a source endpoint is not a target end":
    let src = newManualEndpoint(512, rSrc, some(4096'i64))
    expect AssertionDefect:
      discard src.asEnd(rDst)
