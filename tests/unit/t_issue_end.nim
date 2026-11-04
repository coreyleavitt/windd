## M11: an issuer takes the positions of its own end only. The static end of a
## `Pos[R]` meets the endpoint's runtime role in one place, and a mismatch is a
## Defect (exit 6), not a transfer started on the wrong end.

import std/[options, unittest]
import vendor/results
import windd/[endpoint, errors, units]
import ../support/manualendpoint

suite "issuers hold the endpoint's end":
  test "an issuer of the endpoint's own end starts the transfer":
    var raw: array[512, byte]
    let buf = cast[ptr UncheckedArray[byte]](addr raw[0])
    let src = newManualEndpoint(512, rSrc, some(4096'i64))
    let dst = newManualEndpoint(512, rDst, some(4096'i64))
    check src.issueRead(src.newIo().get, Pos[rSrc](0), 512, buf) == stPending
    check dst.issueWrite(dst.newIo().get, Pos[rDst](0), 512, buf) == stPending

  test "a target endpoint refuses a source read":
    let dst = newManualEndpoint(512, rDst, some(4096'i64))
    expect AssertionDefect:
      discard dst.issueRead(dst.newIo().get, Pos[rSrc](0), 0, nil)

  test "a source endpoint refuses a write, a merge read and an end":
    let src = newManualEndpoint(512, rSrc, some(4096'i64))
    expect AssertionDefect:
      discard src.issueWrite(src.newIo().get, Pos[rDst](0), 0, nil)
    expect AssertionDefect:
      discard src.issueMergeRead(src.newIo().get, Pos[rDst](0), 0, nil)
    expect AssertionDefect:
      discard src.issueEof(Pos[rDst](0))
