## R2-M2: an issuer takes the endpoint of its own end. The end is a type
## (`Ended[R]`), minted once by `asEnd` where an endpoint is handed over, so an
## endpoint of the other end at an issuer is a compile error (`t_compile_rules`
## block `endSpaces`). What remains at run time is the mint: an endpoint whose
## own role is not the one asked for is a Defect (exit 6), not an `Ended`.

import std/[options, os, unittest]
import vendor/results
import windd/[admit, endpoint, errors, nullendpoint, probe, probetypes, seam, spelling, stop, tracewriter, units, win32file]
import ../support/[completions, manualendpoint, scratch]

suite "an endpoint is minted as its own end":
  test "an issuer of the endpoint's own end starts the transfer":
    var raw: array[512, byte]
    let buf = cast[ptr UncheckedArray[byte]](addr raw[0])
    let src = newManualEndpoint(512, rSrc, some(4096'i64)).asEnd(rSrc)
    let dst = newManualEndpoint(512, rDst, some(4096'i64)).asEnd(rDst)
    let q = newScriptedCompletions()
    check src.issueRead(src.endpoint.newIo(q).get, Pos[rSrc](0), 512, buf).isPending
    check dst.issueWrite(dst.endpoint.newIo(q).get, Pos[rDst](0), 512, buf).isPending
    check q.outstanding == 2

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


type Wrap = ref object of Endpoint

proc wrapped(e: Endpoint): Endpoint =
  let w = Wrap()
  w.decorate(e)
  w

suite "the product endpoint kinds are minted as cli mints them":
  let dir = scratchDir("windd-mint", "kinds")
  let path = dir / "f.bin"
  writeFile(path, "x")

  test "a source file endpoint, decorated, is the source end":
    let f = openSourceFile(path, path, noStop())
    check f.isOk
    let e = seam.decorate(f.get, fileSink("")).asEnd(rSrc)
    check e.endpoint.role == rSrc

  test "a target file endpoint, decorated, is the target end":
    let p = probe(path, rDst, noStop())
    check p.isOk
    let f = openTargetFile(path, path, (let route = admitTarget(p.get, esPath, tdAlways).get; doAssert route.kind == dsStream; let st = route.stream; doAssert st.kind == skFile; st.pin), noStop())
    check f.isOk
    let e = seam.decorate(f.get, fileSink("")).asEnd(rDst)
    check e.endpoint.role == rDst

  test "the null endpoint is the target end":
    check Endpoint(newNullEndpoint()).asEnd(rDst).endpoint.role == rDst

  test "a decorator over an endpoint takes that endpoint's end":
    let w = wrapped(newNullEndpoint())
    check w.asEnd(rDst).endpoint.role == rDst
    expect AssertionDefect:
      discard w.asEnd(rSrc)
