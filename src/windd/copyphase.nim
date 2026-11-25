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

import std/[monotimes, options, times]
import vendor/results
from pipeline import arenaBytes
import nobuf, openinfo, wincodes, alignedbuf, endpoint, engine, errors, inventory, output, plan, setback, shape, stop, trace,
       tracewriter, win32error, win32own, writecheck

{.push raises: [].}

type
  NoteKind* = enum nkCut, nkLocked, nkBuffered, nkSkipPast

  Note* = object
    ## A stderr notice of the copy as data: a cut of the shape asked for, the
    ## volumes a device copy locked and dismounted, an endpoint opened buffered,
    ## or a skip past the end of the source. The sink renders it (`line`).
    case kind*: NoteKind
    of nkCut: cut*: Reduction
    of nkLocked: volumes*: VolumeSet
    of nkBuffered: opened*: OpenInfo
    of nkSkipPast:
      skipOperand*: string      ## `skip=N` as the user spelled it
      skipSource*: string       ## the source as the user spelled it
      skipOffset*: Pos[rSrc]    ## where the skip lands
      skipLength*: Extent       ## the source's length

  Notice* = proc (n: Note) {.nimcall, raises: [].}
    ## Where a stderr notice goes: the sink renders the `Note` (`line`).

  Clock* = proc (): MonoTime {.nimcall, raises: [], gcsafe.}
    ## The monotonic clock the copy's timing reads (a test substitutes its own).

  HoldAwake* = proc (reason: string): Awake {.nimcall, raises: [].}
    ## win32own's `holdAwake`: the power request held across the copy alone.

  CopyBegan* = proc (at: MonoTime) {.closure, raises: [], gcsafe.}
    ## Called as the copy begins (the power request held and traced), with the
    ## reading the copy's clock starts from, so the caller's progress meter
    ## counts the copy's time and not the session's.

func line*(n: Note): string =
  ## The notice's words, one line, no line end (the sink ends it).
  case n.kind
  of nkCut: notice(n.cut)
  of nkLocked: lockedLine(n.volumes)
  of nkBuffered: bufferedLine(n.opened.role, n.opened.spelling, n.opened.bufferedWhy)
  of nkSkipPast:
    # The wording is windd's own; the condition is plan.nim's `skipPastEnd`.
    "windd: " & n.skipOperand & " (" & $n.skipOffset & " bytes) is past the end of the source " &
      n.skipSource & " (" & $n.skipLength.heldBytes & " bytes); nothing was copied"

proc sayErr*(n: Note) = say(sErr, line(n))

type
  CopyPorts* = object
    ## The seams every copy takes, to a file or to a device: the monotonic
    ## clock, the power request held across the copy, the stderr notice and the
    ## engine's buffer allocator. Every field defaults to the product's, so a
    ## `CopyEnv` built from `CopyPorts()` always has a working allocator; the
    ## seam build's fault allocator (`seam.allocatorFor`) is applied over it by
    ## cli's runCopy.
    now*: Clock = getMonoTime
    hold*: HoldAwake = holdAwake
    notice*: Notice = sayErr
    alloc*: BufAlloc = newAlignedBuf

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
    silent*: bool      ## status=none: no notice of the copy (a `Note`) is printed

  ShapedBody = object
    src: Ended[rSrc]
    dst: Ended[rDst]
    plan: CopyPlan
    shape: Shape
    cuts: seq[Reduction]
    xfer: TraceEvent

  Shaped0 = distinct ShapedBody
    ## The body behind a distinct type, for the reason guard's `Cleared` is one:
    ## an `Ended` field makes the body `requiresInit`, and a `requiresInit` object
    ## mixing it with plain fields cannot sit in a `Result`'s err branch (Nim
    ## 2.2.10); one distinct field can.

  Shaped* {.requiresInit.} = object
    ## A copy resolved: the two endpoints it was resolved against, the plan, the
    ## shape the budget allows, the cuts that took it from the one asked for,
    ## and the `xfer` line that says so. Resolve-then-copy is this one value;
    ## `resolveShape` is the one place that makes it.
    body: Shaped0

  Timed* = object
    ## The engine's outcome, and the copy call's own nanoseconds.
    outcome*: Outcome
    copyNs*: int64

proc enter*(env: CopyEnv; p: Phase) =
  ## Advance the caller's `Phase`.
  env.phase[] = p

proc notify*(env: CopyEnv; n: Note) =
  ## A notice of the copy to the sink, unless status=none: the one place that
  ## silences a `Note`. Every other stderr write is not a `Note` and decides for
  ## itself. By status: the summary (summary.render: nothing under none, no
  ## transfer line under noxfer), the progress meter (cli's `observer`: only
  ## under progress) and the --yes prompt block (guard.promptToStderr: not
  ## under none; the guard's text, with its own tested predicate)
  ## Under every status: errors and setbacks (`complain`,
  ## `report`) with a setback's empty-target note, the flush error, the
  ## update-failed line, the ending notices (summary.endingNotices), the
  ## interrupted-before-copy line, and the usage and Ctrl+C set-up errors.
  if not env.silent: env.ports.notice(n)

proc notifyBuffered*(env: CopyEnv; i: OpenInfo) =
  ## The buffered-open notice for an endpoint, when it opened buffered.
  if i.buffered: env.notify Note(kind: nkBuffered, opened: i)

proc notifySkip*(env: CopyEnv; skipOperand, srcSpelling: string; srcOff: Pos[rSrc];
                 srcLen: Extent) =
  ## The skip-past-the-end warning, when the skip lands past the source's end.
  if skipPastEnd(srcOff, srcLen):
    env.notify Note(kind: nkSkipPast, skipOperand: skipOperand, skipSource: srcSpelling,
                    skipOffset: srcOff, skipLength: srcLen)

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
  ok(Shaped(body: Shaped0(ShapedBody(
    src: srcEnd, dst: dstEnd, plan: p, shape: shape, cuts: fitted.cuts,
    xfer: pipelineXfer(p.transfer, int(shape.readDepth), int(shape.writeDepth),
                       int(shape.slots),
                       prepFor(dst.facts.kind, p.eof, dst.facts.created, finalLen,
                               int64(p.oldLen)),
                       asked = queueDepth)))))

func src*(s: Shaped): lent Ended[rSrc] = ShapedBody(s.body).src
func dst*(s: Shaped): lent Ended[rDst] = ShapedBody(s.body).dst
func plan*(s: Shaped): lent CopyPlan = ShapedBody(s.body).plan
func shape*(s: Shaped): Shape = ShapedBody(s.body).shape
func cuts*(s: Shaped): lent seq[Reduction] = ShapedBody(s.body).cuts
func xfer*(s: Shaped): lent TraceEvent = ShapedBody(s.body).xfer

proc announce*(env: CopyEnv; s: Shaped) =
  ## The `xfer` line, then each cut as a notice (not under status=none).
  env.tr.emit s.xfer
  for cut in s.cuts: env.notify Note(kind: nkCut, cut: cut)

proc timedCopy*(env: CopyEnv; s: Shaped; obs: Observer; began: CopyBegan = nil): Timed =
  ## RFC-0003 s26: the copy under a power request held across it alone (its
  ## owner clears and closes it on every way out; the hold is scoped to the
  ## copy, so it is released before the `done` line is traced). The request is
  ## traced (`awake`), `began` is told the clock's first reading, the engine
  ## copies, and the `done` line says what the loop moved and how long it took.
  ## The request's reason names the target as the user spelled it.
  block held:
    let awake = env.ports.hold("windd: copying to " & s.dst.endpoint.spelling)
    env.tr.emit TraceEvent(kind: teAwake, awakeOk: awake.ok, awakeStep: awake.step,
                           awakeCode: awake.code)
    let at = env.ports.now()
    if began != nil: began(at)
    result.outcome = copy(s.plan, s.src, s.dst, s.shape, env.q, onConfirmed(obs), env.stop,
                          env.ports.alloc)
    result.copyNs = (env.ports.now() - at).inNanoseconds
  env.tr.emit TraceEvent(kind: teDone, doneIn: result.outcome.bytesIn,
                         doneOut: result.outcome.bytesOut, doneNs: result.copyNs,
                         srcMode: s.src.endpoint.mode, dstMode: s.dst.endpoint.mode)

proc sinceNs*(env: CopyEnv; t0: MonoTime): int64 =
  ## Nanoseconds since `t0` on the copy's clock: the flush's own time.
  (env.ports.now() - t0).inNanoseconds
