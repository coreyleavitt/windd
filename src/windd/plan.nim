## The pure planner: operands and endpoint geometry in, a schedule out.

import std/options
import vendor/results
import endpoint

const defaultTransfer = 1024 * 1024

type
  PlanRequest* = object
    srcOff*, dstOff*: int64
    count*: Option[int64]     # bytes; none = to the source's end
    transferSize*: int        # requested; 0 means the default (1 MiB)

  Refusal* = object
    msg*: string

  Transfer* = object
    srcOff*, dstOff*: int64
    len*: int

  CopyPlan* = object
    srcOff*, dstOff*, len*: int64
    unit*: int                # max(src.unit, dst.unit)
    transfer*: int            # multiple of unit, <= both maxTransfers

proc roundUp(n, unit: int): int = (n + unit - 1) div unit * unit

proc plan*(r: PlanRequest; src, dst: Geometry): Result[CopyPlan, Refusal] =
  let unit = max(src.unit, dst.unit)
  let requested = if r.transferSize == 0: defaultTransfer else: r.transferSize
  let cap = min(src.maxTransfer, dst.maxTransfer)
  if cap < unit:
    return err(Refusal(msg: "the endpoints' maximum transfer is smaller than the sector size"))
  let transfer = min(roundUp(requested, unit), cap div unit * unit)

  var len: int64
  if r.count.isSome:
    len = r.count.get
  elif src.length.isSome:
    len = max(0'i64, src.length.get - r.srcOff)
  else:
    return err(Refusal(msg: "the source has no length, so a count is required"))

  if r.srcOff mod unit != 0 or r.dstOff mod unit != 0 or len mod unit != 0:
    return err(Refusal(msg: "unaligned offsets and counts are not supported yet " &
                            "(arrive with RFC-0001 s4)"))
  ok(CopyPlan(srcOff: r.srcOff, dstOff: r.dstOff, len: len, unit: unit,
              transfer: transfer))

iterator transfers*(p: CopyPlan): Transfer =
  var done = 0'i64
  while done < p.len:
    let n = int(min(int64(p.transfer), p.len - done))
    yield Transfer(srcOff: p.srcOff + done, dstOff: p.dstOff + done, len: n)
    done += n
