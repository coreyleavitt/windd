## The copy phase both targets share: what a copy runs in (`CopyEnv`, its seams
## `CopyPorts`), the shape it runs at (`resolveShape`: tune, plan, fit, in that
## order, here and nowhere else), the announcement of that shape (`announce`),
## and the timed copy itself (`timedCopy`: the power request, the clock, the
## `awake` and `done` trace lines). A file or nul target (cli's `copyToFile`)
## and a device (devicewrite's `writeSession`) each resolve, announce and copy
## through these, and keep only what is theirs: the flush and the report.
##
## The clock reads the copy call alone: the power request is held and traced
## before the first reading, so the `done` line's `ns` (which bench/compare.ps1
## reads) and `Timed.copyNs` exclude it. The summary's elapsed time is the copy
## plus the final flush on both targets (the `flush` line's own `ns`), never the
## open, the locks or the release.

include "warnings.inc"

import std/[monotimes, options, strutils, times]
import vendor/results
from pipeline import arenaBytes
import wincodes, alignedbuf, endpoint, engine, errors, output, plan, setback, shape, stop, trace,
       tracewriter, win32error, win32own

{.push raises: [].}

type
  Notice* = proc (line: string) {.nimcall, raises: [].}
    ## Where a one-line stderr notice goes (the cut notices, the device's
    ## locked-and-dismounted line).

  Clock* = proc (): MonoTime {.nimcall, raises: [], gcsafe.}
    ## The monotonic clock the copy's timing reads (a test substitutes its own).

  HoldAwake* = proc (reason: string): Awake {.nimcall, raises: [].}
    ## win32own's `holdAwake`: the power request held across the copy alone.

  CopyBegan* = proc (at: MonoTime) {.closure, raises: [], gcsafe.}
    ## Called as the copy begins (the power request held and traced), with the
    ## reading the copy's clock starts from, so the caller's progress meter
    ## counts the copy's time and not the session's.

proc sayErr*(line: string) = say(sErr, line)

type
  CopyPorts* = object
    ## The seams every copy takes, to a file or to a device: the monotonic
    ## clock, the power request held across the copy, the stderr notice and the
    ## engine's buffer allocator. `alloc` nil is the product's choice, which
    ## depends on the target (`seam.allocatorFor`) and is made by the one that
    ## knows it (cli's runCopy); a supplied one is used as given, on every path.
    now*: Clock = getMonoTime
    hold*: HoldAwake = holdAwake
    notice*: Notice = sayErr
    alloc*: BufAlloc

  CopyEnv* = object
    ## What every copy of a run runs in, whatever its target: the stop, the
    ## trace, the session's queue, the caller's `Phase` (a pointer to the
    ## caller's variable, which outlives the run and survives a Defect that
    ## unwinds through it; advance it with `enter`), the bytes the buffers may
    ## take (cli: `memoryBudget`) and the copy-general seams.
    stop*: StopSignal
    tr*: Tracer
    q*: Completions
    phase*: ptr Phase
    budget*: int64
    ports*: CopyPorts

  Shaped* = object
    ## A copy resolved: the plan, the shape the budget allows, the cuts that
    ## took it from the one asked for, and the `xfer` line that says so.
    plan*: CopyPlan
    shape*: Shape
    cuts*: seq[Reduction]
    xfer*: TraceEvent

  Timed* = object
    ## The engine's outcome, and the copy call's own nanoseconds.
    outcome*: Outcome
    copyNs*: int64

proc enter*(env: CopyEnv; p: Phase) =
  ## Advance the caller's `Phase`.
  env.phase[] = p

proc resolveShape*(env: CopyEnv; req: PlanRequest; queueDepth: Option[Depth];
                   srcEnd: Ended[rSrc]; dstEnd: Ended[rDst]): Result[Shaped, Setback] =
  ## Tune, plan, fit. The plan makes every refusal (identity, capability,
  ## geometry, same file, overlap), as an `sbRefused` that carries whether the
  ## open created the target. One slot that does not fit the budget is the
  ## allocation failure (`sbFailed`), refused here as the engine's allocator
  ## would refuse it: before the `xfer` line, with nothing run or flushed.
  let src = srcEnd.endpoint
  let dst = dstEnd.endpoint
  let tuned = tune(queueDepth, src.maxDepth, dst.maxDepth)
  let planned = plan(req, src.info, dst.info)
  if planned.isErr:
    return err(Setback(kind: sbRefused, refusal: planned.error, created: dst.facts.created))
  let p = planned.get
  let fitted = fit(tuned, p, env.budget)
  if not fitted.fits:
    return err(Setback(kind: sbFailed, err: allocFailure(int(fitted.need),
                                                         systemCause(errNotEnoughMemory),
                                                         fitRemedy)))
  let finalLen = int64(finalEof(p, p.len))
  let shape = fitted.shape
  ok(Shaped(plan: p, shape: shape, cuts: fitted.cuts,
            xfer: pipelineXfer(p.transfer, int(shape.readDepth), int(shape.writeDepth),
                               int(shape.slots),
                               prepFor(dst.facts.kind, p.eof, dst.facts.created, finalLen,
                                       int64(p.oldLen)),
                               asked = queueDepth)))

proc announce*(env: CopyEnv; s: Shaped; silent: bool) =
  ## The `xfer` line, then each cut as a notice (not under status=none).
  env.tr.emit s.xfer
  if not silent:
    for cut in s.cuts: env.ports.notice(notice(cut).strip(leading = false))

proc timedCopy*(env: CopyEnv; s: Shaped; srcEnd: Ended[rSrc]; dstEnd: Ended[rDst];
                reason: string; obs: Observer; began: CopyBegan = nil): Timed =
  ## RFC-0003 s26: the copy under a power request held across it alone (its
  ## owner clears and closes it on every way out). The request is traced
  ## (`awake`), `began` is told the clock's first reading, the engine copies,
  ## and the `done` line says what the loop moved and how long it took.
  let awake = env.ports.hold(reason)
  env.tr.emit TraceEvent(kind: teAwake, awakeOk: awake.ok, awakeStep: awake.step,
                         awakeCode: awake.code)
  let at = env.ports.now()
  if began != nil: began(at)
  result.outcome = copy(s.plan, srcEnd, dstEnd, s.shape, env.q, onConfirmed(obs), env.stop,
                        env.ports.alloc)
  result.copyNs = (env.ports.now() - at).inNanoseconds
  env.tr.emit TraceEvent(kind: teDone, doneIn: result.outcome.bytesIn,
                         doneOut: result.outcome.bytesOut, doneNs: result.copyNs,
                         srcMode: srcEnd.endpoint.mode, dstMode: dstEnd.endpoint.mode)

proc sinceNs*(env: CopyEnv; t0: MonoTime): int64 =
  ## Nanoseconds since `t0` on the copy's clock: the flush's own time.
  (env.ports.now() - t0).inNanoseconds
