## The synchronous executor: runs a plan, owns no policy.

import std/[atomics, options]
import alignedbuf, endpoint, plan, wide

type
  Outcome* = object
    bytesIn*, bytesOut*: int64    # bytesOut = the confirmed payload prefix
    stopped*: bool                # the stop flag ended the copy early
    error*: Option[WinddError]    # takes precedence over stopped

type
  Observer* = proc (dstOff: int64; len: int) {.closure.}
    ## blockDone: called once per transfer, in plan order, after the write is
    ## confirmed. `len` is the payload bytes the transfer copied. The single
    ## hook the engine offers; progress is its first consumer.

const targetShorterMsg = "target shorter than planned (changed during the copy?)"

proc readInto(e: Endpoint; off: int64; len: int;
              buf: ptr UncheckedArray[byte]): Result[int, WinddError] =
  ## One read of [off, off + len); the planner keeps it within the endpoint's
  ## maximum transfer. Returns the bytes read; fewer than len means the end.
  let io = e.newIo(ioRead, off, len, buf)
  e.start(io)
  e.finish(io)

proc at(b: ptr UncheckedArray[byte]; i: int): ptr UncheckedArray[byte] =
  cast[ptr UncheckedArray[byte]](cast[int](b) + i)

proc needsTargetRead(p: CopyPlan): bool =
  ## Whether any transfer keeps existing target bytes. A target with no
  ## existing bytes (oldLen 0, e.g. nul) never merges.
  if p.oldLen == 0: return false
  for t in transfers(p):
    if t.headMerge > 0 or t.tailMerge > 0: return true

proc capRefusal(p: CopyPlan; src, dst: Endpoint): Option[WinddError] =
  ## The one capability check (RFC "Endpoints"), made before any I/O: the
  ## source must read, the target must write, and read too when the plan
  ## merges. The CLI stamps the spelling.
  proc refuse(role: Role; why: string): Option[WinddError] =
    some(WinddError(op: opOpen, role: role, msg: why))
  if cRead notin src.caps: return refuse(rSrc, "does not support reading")
  if cWrite notin dst.caps: return refuse(rDst, "does not support writing")
  if cRead notin dst.caps and needsTargetRead(p):
    return refuse(rDst, "does not support reading, which keeping its existing bytes needs")

proc allocFailure(size: int; code: uint32): WinddError =
  ## The window or stage could not be allocated: before any I/O, so an
  ## open-class failure (exit 2), with the way out in the hint.
  let text = messageFor(code)
  WinddError(op: opAlloc, code: code,
             msg: $size & " bytes requested" & (if text.len > 0: ": " & text else: ""),
             hint: "use a smaller bs= or --transfer-size=")

proc copy*(p: CopyPlan; src, dst: Endpoint; obs: Observer = nil;
           stop: ptr Atomic[bool] = nil; alloc: BufAlloc = newAlignedBuf): Outcome =
  ## `alloc` makes the window and the stage buffer; a test passes one that
  ## fails where a real machine would have to be out of commit.
  let refusal = capRefusal(p, src, dst)
  if refusal.isSome:
    result.error = refusal
    return
  let unit = p.unit
  let wmax = windowBytes(p)
  let winSize = max(wmax, unit)
  let winBuf = alloc(winSize)
  if winBuf.isErr:
    result.error = some(allocFailure(winSize, winBuf.error))
    return
  let stageSize = wmax + unit
  let stageBuf = alloc(stageSize)
  if stageBuf.isErr:
    result.error = some(allocFailure(stageSize, stageBuf.error))
    return
  let win = winBuf.get
  let stage = stageBuf.get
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
    if obs != nil: obs(t.dstOff, t.payload)

  if resizable:
    let r = dst.setEof(finalEof(p, result.bytesOut))
    if r.isErr and result.error.isNone:
      result.error = some(r.error)
