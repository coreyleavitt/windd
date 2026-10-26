## The synchronous executor: runs a plan, owns no policy.

import std/[atomics, options]
import alignedbuf, endpoint, plan

type
  Outcome* = object
    bytesIn*, bytesOut*: int64    # bytesOut = the confirmed payload prefix
    stopped*: bool                # the stop flag ended the copy early
    error*: Option[WinddError]    # takes precedence over stopped

const targetShorterMsg = "target shorter than planned (changed during the copy?)"

proc readInto(e: Endpoint; off: int64; len: int;
              buf: ptr UncheckedArray[byte]): Result[int, WinddError] =
  ## Reads [off, off + len) in pieces no larger than the endpoint's maximum
  ## transfer. Returns the bytes read; fewer than len means the end was hit.
  let step = max(e.geo.unit, e.geo.maxTransfer div e.geo.unit * e.geo.unit)
  var done = 0
  while done < len:
    let n = min(step, len - done)
    let io = e.newIo(ioRead, off + done, n,
                     cast[ptr UncheckedArray[byte]](cast[int](buf) + done))
    e.start(io)
    let got = e.finish(io)
    if got.isErr:
      return got
    done += got.get
    if got.get < n:
      break
  IoResult.ok(done)

proc at(b: ptr UncheckedArray[byte]; i: int): ptr UncheckedArray[byte] =
  cast[ptr UncheckedArray[byte]](cast[int](b) + i)

proc copy*(p: CopyPlan; src, dst: Endpoint; stop: ptr Atomic[bool] = nil): Outcome =
  let unit = p.unit
  let wmax = windowBytes(p)
  let win = newAlignedBuf(max(wmax, unit))
  let stage = newAlignedBuf(wmax + unit)
  let resizable = cResize in dst.caps

  if resizable and p.truncateTo.isSome:
    let r = dst.setEof(p.truncateTo.get)
    if r.isErr:
      result.error = some(r.error)
      return

  for t in transfers(p):
    if stop != nil and stop[].load():
      result.stopped = true
      break

    let w = win.data
    # 1. The target sectors that keep existing bytes.
    let oneSector = t.len == unit
    if t.headMerge > 0 or t.tailMerge > 0:
      let tailAt = t.dstSkip + t.payload      # window offset of the payload end
      if t.headMerge > 0:
        let need = if oneSector and t.tailMerge > 0: tailAt + t.tailMerge
                   else: t.headMerge
        let got = readInto(dst, t.dstOff, unit, w)
        if got.isErr:
          result.error = some(got.error)
          break
        if got.get < need:
          result.error = some(WinddError(op: opRead, role: rDst, offset: t.dstOff,
                                         msg: targetShorterMsg))
          break
      if t.tailMerge > 0 and not (oneSector and t.headMerge > 0):
        let at = t.len - unit
        let got = readInto(dst, t.dstOff + at, unit, w.at(at))
        if got.isErr:
          result.error = some(got.error)
          break
        if got.get < tailAt - at + t.tailMerge:
          result.error = some(WinddError(op: opRead, role: rDst,
                                         offset: t.dstOff + at, msg: targetShorterMsg))
          break

    # 2. The source window.
    let direct = t.srcSkip == 0 and t.dstSkip == 0 and t.headMerge == 0 and
                 t.tailMerge == 0
    let into = if direct: w else: stage.data
    let got = readInto(src, t.srcOff, t.srcLen, into)
    if got.isErr:
      result.error = some(got.error)
      break
    if got.get < t.srcSkip + t.payload:
      result.error = some(WinddError(op: opRead, role: rSrc, offset: t.srcOff,
                                     msg: sourceShorterMsg))
      break
    result.bytesIn += t.payload

    # 3. Compose the window: kept bytes, payload, zeros everywhere else.
    if direct:
      zeroMem(w.at(t.payload), t.len - t.payload)
    else:
      zeroMem(w.at(t.headMerge), t.dstSkip - t.headMerge)
      copyMem(w.at(t.dstSkip), stage.data.at(t.srcSkip), t.payload)
      let after = t.dstSkip + t.payload
      zeroMem(w.at(after + t.tailMerge), t.len - after - t.tailMerge)

    # 4. Write it whole.
    let wr = dst.newIo(ioWrite, t.dstOff, t.len, w)
    dst.start(wr)
    let put = dst.finish(wr)
    if put.isErr:
      result.error = some(put.error)
      break
    if put.get != t.len:
      result.error = some(WinddError(op: opWrite, role: rDst, offset: t.dstOff,
                                     msg: "short write"))
      break
    result.bytesOut += t.payload

  if resizable:
    let r = dst.setEof(finalEof(p, result.bytesOut))
    if r.isErr and result.error.isNone:
      result.error = some(r.error)
