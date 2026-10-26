## The synchronous executor: runs a plan, owns no policy.

import std/options
import alignedbuf, endpoint, plan

type
  Outcome* = object
    bytesIn*, bytesOut*: int64
    error*: Option[WinddError]

proc copy*(p: CopyPlan; src, dst: Endpoint): Outcome =
  let buf = newAlignedBuf(p.transfer)
  let resizable = cResize in dst.caps

  if resizable:
    let r = dst.setEof(p.dstOff)
    if r.isErr:
      result.error = some(r.error)
      return

  for t in transfers(p):
    let rd = src.newIo(ioRead, t.srcOff, t.len, buf.data)
    src.start(rd)
    let got = src.finish(rd)
    if got.isErr:
      result.error = some(got.error)
      break
    if got.get != t.len:
      result.error = some(WinddError(op: opRead, role: rSrc, offset: t.srcOff,
                                     msg: sourceShorterMsg))
      break
    result.bytesIn += t.len
    let wr = dst.newIo(ioWrite, t.dstOff, t.len, buf.data)
    dst.start(wr)
    let put = dst.finish(wr)
    if put.isErr:
      result.error = some(put.error)
      break
    if put.get != t.len:
      result.error = some(WinddError(op: opWrite, role: rDst, offset: t.dstOff,
                                     msg: "short write"))
      break
    result.bytesOut += t.len

  if resizable:
    let r = dst.setEof(p.dstOff + result.bytesOut)
    if r.isErr and result.error.isNone:
      result.error = some(r.error)
