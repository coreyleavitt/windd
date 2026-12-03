## The module that prints the run's messages: argv in, messages out, an exit
## code back to the entry point. devicewrite's default notice (sayErr) prints
## the one locked-and-dismounted line itself. The operand grammar itself is operands.nim's; which opener
## an operand gets, or why none, is admit.nim's; every exit number is
## errors.exitCode's.

include "warnings.inc"

import std/[monotimes, options, os, strutils, times]
import ambient, attach, elevation, errors, relaunch, relaunchwire, setback, wide, win32error
import admit, devicewrite, engine, endpoint, guard, help, interrupt, inventory, nullendpoint, operands, output, plan, ports, probe,
       listdisks, progress, seam, shape, stop, refusal, spelling, summary, trace, tracewriter, version, win32device, win32file,
       win32inventory, win32io, win32system, sudoadvice, uac

proc complain(e: WinddError; spelling: string; note = "") =
  ## The only place an error becomes text. The adapter that raised the error
  ## stamped the role (the one authority for it); the caller knows what the
  ## user typed for that side and supplies it when the adapter did not.
  ## `note` is appended to the message.
  var v = e
  if v.endpoint.len == 0: v.endpoint = spelling
  say(sErr, "windd: " & $v & note)

type Advisor = ref object
  ## The sudo advice of this run, computed on first use: the sudo port is asked
  ## once, and only on a path that prints advice.
  sudo: SudoPort
  invocation: string   ## the raw command line, as typed
  lines: Option[seq[string]]

proc newAdvisor(sudo: SudoPort; invocation: string): Advisor =
  Advisor(sudo: sudo, invocation: invocation)

proc advice(a: Advisor): seq[string] =
  if a.lines.isNone: a.lines = some(sudoAdvice(a.sudo(), a.invocation))
  a.lines.get

proc withAdvice(e: WinddError; adv: Advisor): WinddError =
  ## The advice lines in place of errors.nim's bare `elevationHint`, in the hint
  ## of a failed open that carries it; any other hint is left as it is.
  result = e
  if e.hint == elevationHint: result.hint = adv.advice.join("\n")

proc advised(s: Setback; adv: Advisor): Setback =
  result = s
  if s.kind == sbFailed: result.err = withAdvice(s.err, adv)

proc report(s: Setback; role: Role; ops: Spellings; note = ""): int =
  ## Print a setback of the pre-copy phase, about the end `role`, and return the
  ## exit code of its class.
  case s.kind
  of sbStopped, sbRefused: say(sErr, "windd: " & render(s, ops) & note)
  of sbFailed: complain(s.err, ops[role], note)
  exitCode(classOf(s))

type Reported* = distinct int
  ## An exit code whose message has already been printed: the failure side of
  ## the pre-copy phase, so a code that still has to be reported cannot be
  ## mistaken for one that has.

proc halt(code: int): Reported = Reported(code)

proc reportTargetOpen(f: Setback; ops: Spellings): int =
  ## A failed target open. One that a stop aborted after the open had created
  ## the file says the file is there, empty.
  report(f, rDst, ops,
         if f.created and f.kind == sbStopped: emptyTargetNote(ops[rDst]) else: "")

proc reportProbe(s: Setback; role: Role; spec: OpenSpec; ops: Spellings; adv: Advisor): int =
  ## A failed zero-access probe: there is no handle to ask what the endpoint
  ## is, so the spelling decides whether access denied carries the elevation
  ## hint (a Mount-DiskImage volume refuses the probe itself).
  var v = s
  if v.kind == sbFailed:
    let hint = elevationHintFor(v.err.cause, isDeviceEndpoint(spec))
    if hint.isSome: v.err.hint = hint.get
  v = advised(v, adv)
  report(v, role, ops)

proc usageFail(msg: string): int =
  say(sErr, "windd: " & msg)
  exitCode(ecUsage)

proc stoppedBeforeCopy(target: string; created: bool): int =
  ## The one message for a stop seen between the pre-copy phase's calls, or
  ## after the last of them: nothing was copied.
  emit(sErr, "windd: interrupted before the copy started; nothing was copied" &
             (if created: emptyTargetNote(target) else: "") & "\n")
  exitCode(ecStopped)

template stoppedEarly(target: string): untyped =
  ## What a pre-copy `blocking` call (stop.nim) returns when the stop was up
  ## before it: "interrupted before the copy started", exit 4. A step not made
  ## created nothing. For a proc returning Result[_, Reported].
  err(halt(stoppedBeforeCopy(target, false)))

proc emitProbe(tr: Tracer; role: Role; side: SideAdmit) =
  ## The probe's trace line of an admitted side, written after its region has
  ## closed; a denied probe has none.
  if side.kind == saAdmitted:
    tr.emit TraceEvent(kind: teProbe, probeRole: role, probed: side.probed)

proc sideOf(r: Result[Probed, Setback]; spec: OpenSpec): Result[SideAdmit, Setback] =
  ## A probe's admission: admitted, or denied (access denied on a device
  ## spelling); any other failure, and a stop, is the probe's own setback.
  if r.isOk: return ok(admitted(r.get))
  let s = r.error
  if s.kind == sbFailed and deniedProbe(s.err, spec): return ok(denied(s.err))
  err(s)

proc openSource(route: SrcRoute; spec: OpenSpec; probed: Probed;
                pol: CopyPolicy; stop: StopSignal; sink: TraceSink): Result[Ended[rSrc], Setback] =
  ## The blocking call only; the caller reports.
  case route
  of srDevice:
    let d = openDevice(spec.path, spec.spelling, stop = stop, spec = spec.spec.kind,
                       deviceType = probed.deviceType)
    if d.isErr: return err(d.error)
    ok(Endpoint(d.get).asEnd(rSrc))
  of srFile:
    let f = openSourceFile(spec.path, spec.spelling, stop = stop,
                           opts = FileOptions(direct: pol.srcDirect),
                           hooks = fileHooks(stop, sink))
    if f.isErr: return err(f.error)
    ok(decorate(f.get, sink).asEnd(rSrc))

proc openTarget(route: StreamRoute; spec: OpenSpec; pol: CopyPolicy;
                src: Ended[rSrc]; stop: StopSignal; sink: TraceSink): Result[Ended[rDst], Setback] =
  ## The blocking call only; the caller reports. A device route is not a
  ## `StreamRoute`: the write session opens it (writeDevice).
  case route.kind
  of skNull:
    # nul has no length and no sectors; take the source's unit, at least `defaultUnit`.
    ok(Endpoint(newNullEndpoint(max(src.endpoint.geo.unit, defaultUnit), spec.spelling)).asEnd(rDst))
  of skFile:
    # A probed file with no identity is refused by the open, before any handle,
    # unless conv=excl (which never adopts it).
    let f = openTargetFile(spec.path, spec.spelling, route.pin, stop = stop,
                           disposition = pol.disposition,
                           writeThrough = pol.writeThrough,
                           opts = FileOptions(direct: pol.dstDirect),
                           hooks = fileHooks(stop, sink))
    if f.isErr: return err(f.error)
    ok(decorate(f.get, sink).asEnd(rDst))

type Admitted = object
  ## Both operands probed and admitted, nothing opened yet. A file target is
  ## opened next; a disk target is opened by the write session, after the
  ## guard and the confirmation. (Kept apart from the opened source: an
  ## `Ended` beside a case-object field cannot sit in a `Result`.)
  srcRoute: SrcRoute
  srcProbed: Probed
  route: DstRoute
  probed: Probed    ## the target's probe: for a disk, its device number and pin

type Sides = object
  ## What admission found: each side's probe outcome, and the routes when both
  ## sides were admitted (none when a side was denied: there is nothing to open).
  src, dst: SideAdmit
  routes: Option[Admitted]

proc admitOperands(a: CopyOperands; ss, ds: OpenSpec; probe: ProbePort; live: Tracer; stop: StopSignal;
                   adv: Advisor
                   ): Result[Sides, Reported] =
  ## The pre-copy phase's first half: probe and admit both operands. Each
  ## blocking call is its own cancellable region (`blocking`: a stop aborts
  ## it, and is checked before it); usage failures and the live trace lines
  ## run outside any region. A denied probe is not a failure here: the other
  ## side is still probed and admitted, and the denial is the caller's to
  ## report. err carries the exit code, the failure already reported. A target's
  ## refusal comes before the source is opened.
  let ops = spelled(a.src, a.dst)
  let sp = sideOf(blocking(stop, stoppedEarly(a.dst), probe(ss.path, rSrc, stop, ss.spec.kind)), ss)
  if sp.isErr: return err(halt(reportProbe(sp.error, rSrc, ss, ops, adv)))
  live.emitProbe(rSrc, sp.get)
  var srcRoute = srFile
  if sp.get.kind == saAdmitted:
    let r = admitSource(sp.get.probed.kind)
    if r.isErr: return err(halt(usageFail(render(r.error, ops))))
    srcRoute = r.get
  let dp = sideOf(blocking(stop, stoppedEarly(a.dst), probe(ds.path, rDst, stop, ds.spec.kind)), ds)
  if dp.isErr: return err(halt(reportProbe(dp.error, rDst, ds, ops, adv)))
  live.emitProbe(rDst, dp.get)
  case dp.get.kind
  of saDenied:
    let r = admitDeniedTarget(a.policy.disposition)
    if r.isErr: return err(halt(usageFail(render(r.error, ops))))
    ok(Sides(src: sp.get, dst: dp.get))
  of saAdmitted:
    let r = admitTarget(dp.get.probed, ds.spec.kind, a.policy.disposition)
    if r.isErr: return err(halt(usageFail(render(r.error, ops))))
    if sp.get.kind == saDenied: return ok(Sides(src: sp.get, dst: dp.get))
    ok(Sides(src: sp.get, dst: dp.get,
             routes: some(Admitted(srcRoute: srcRoute, srcProbed: sp.get.probed,
                                   route: r.get, probed: dp.get.probed))))

proc reportDenied(sides: Sides; ss, ds: OpenSpec; ops: Spellings; adv: Advisor): int =
  ## The first denied side, source then target, as a failed probe.
  if sides.src.kind == saDenied:
    reportProbe(Setback(kind: sbFailed, err: sides.src.error), rSrc, ss, ops, adv)
  else:
    reportProbe(Setback(kind: sbFailed, err: sides.dst.error), rDst, ds, ops, adv)

proc openSourceStep(a: CopyOperands; adm: Admitted; ss: OpenSpec; pol: CopyPolicy; adv: Advisor;
                    tr: Tracer; stop: StopSignal; sink: TraceSink): Result[Ended[rSrc], Reported] =
  ## The source open. Its line is traced as soon as it is open, so a target that
  ## fails to open, or is refused by the guard, keeps it.
  let so = blocking(stop, stoppedEarly(a.dst), openSource(adm.srcRoute, ss, adm.srcProbed, pol, stop, sink))
  if so.isErr: return err(halt(report(advised(so.error, adv), rSrc, spelled(a.src, a.dst))))
  tr.emit TraceEvent(kind: teOpen, info: so.get.endpoint.facts)
  ok(so.get)

proc openTargetStep(a: CopyOperands; route: StreamRoute; ds: OpenSpec; pol: CopyPolicy;
                    src: Ended[rSrc]; tr: Tracer; stop: StopSignal; sink: TraceSink): Result[Ended[rDst], Reported] =
  ## The target open of a file or nul route, traced before any refusal below, so
  ## a refused copy still shows where each side's identity came from.
  let to = blocking(stop, stoppedEarly(a.dst), openTarget(route, ds, pol, src, stop, sink))
  if to.isErr: return err(halt(reportTargetOpen(to.error, spelled(a.src, a.dst))))
  tr.emit TraceEvent(kind: teOpen, info: to.get.endpoint.facts)
  ok(to.get)

# ---- the copy and its report --------------------------------------------------

type Running = object
  ## The progress meter of one copy. `started` is the copy's own start (the
  ## power request is held, and traced, before it is read), for the rate of the
  ## meter and of the summary alike.
  now: Clock
  started: MonoTime
  prog: Progress
  seen: int64
  width: int

proc startRunning(now: Clock; interval: Duration): Running =
  Running(now: now, started: now(),
          prog: initProgress(interval),
          width: consoleWidth(sErr))

proc observer(r: ptr Running; a: CopyOperands): Observer =
  ## status=progress ticks the meter on stderr; otherwise there is no observer.
  if a.status != some(stProgress): return nil
  proc (dstOff: Pos[rDst]; payload: openArray[byte]) {.closure, raises: [], gcsafe.} =
    r.seen += payload.len
    emit(sErr, r.prog.tick(r.seen, r.now() - r.started, r.width))

proc traceDrained(tr: Tracer; outcome: Outcome) =
  ## One `drained` line per error that arrived after the ending was decided, after `done`.
  for e in outcome.later: tr.emit TraceEvent(kind: teDrained, drainedErr: e)

type Landing = enum
  ## What the copy wrote to, as far as its report is concerned: the one fact the
  ## write hint and the indeterminate-window notice both derive from.
  lnDevice    ## a disk or volume
  lnFile      ## a file
  lnOther     ## nul

func indeterminate(target: Landing; eof: EofPolicy): bool =
  ## Whether a window issued and not confirmed leaves the target in a state no
  ## cut to the confirmed prefix cleans: a device, or a file that is not
  ## truncated (`notrunc`).
  target == lnDevice or (target == lnFile and eof == eofKeep)

proc complainCopy(a: CopyOperands; outcome: Outcome; target: Landing) =
  ## The copy's error, when it ended in one. GNU prints the statistics after a
  ## mid-copy error too, after the message (`reportCopy`).
  case outcome.ending.kind
  of ekFailed:
    let oe = withWriteHint(outcome.ending.error, target == lnDevice and outcome.ending.error.role == rDst,
                           outcome.bytesOut == 0)
    complain(oe, if oe.role == rSrc: a.src else: a.dst)
  of ekEnded, ekStopped: discard

proc reportCopy(a: CopyOperands; outcome: Outcome; flushErr: Option[WinddError]; target: Landing;
                stop: StopSignal; elapsed: Duration): int =
  ## The exit code and the statistics (`elapsed` is the rate's time: the copy
  ## call and the final flush, on either target). The flush's error was already
  ## printed by whoever flushed, the copy's by `complainCopy`. Interrupted: the
  ## engine has already finalised EOF by the final-length rule; a failure
  ## (exit 3) wins over the interrupt.
  let code = exitCode(copyClass(outcome.ending, flushErr))
  # Safety notices are not informational: they print under every status=, as the error does.
  emit(sErr, endingNotices(outcome, stop.kind, indeterminate(target, a.eof), a.src, a.dst))
  emit(sErr, render(outcome, int(a.ibs), int(a.obs), elapsed, a.status))
  code

proc copyToFile(a: CopyOperands; srcEnd: Ended[rSrc]; dstEnd: Ended[rDst];
                env: CopyEnv; interval: Duration): int =
  ## A file or nul target: plan, copy, flush, report, in the env the device
  ## session copies in (the budget, the clock, the power request, the allocator).
  let req = toPlanRequest(a)
  let pol = a.policy
  let stop = env.stop
  let tr = env.tr
  let ops = spelled(a.src, a.dst)
  let src = srcEnd.endpoint
  let dst = dstEnd.endpoint

  # Resolve: the planner makes every refusal (identity, capability, geometry,
  # same file and overlap) and one slot that does not fit the budget is the
  # allocation failure, both before the xfer line, with nothing run, flushed or
  # summarised, as the device session resolves.
  let shaped = resolveShape(env, req, a.queueDepth, srcEnd, dstEnd)
  if shaped.isErr:
    let f = shaped.error
    return report(f, rDst, ops,
                  if f.kind == sbRefused and f.created: emptyTargetNote(ops[rDst]) else: "")
  announce(env, shaped.get)
  env.notifySkip("skip=" & $a.skipGiven, a.src, req.srcOff, src.geo.length)

  # Copy. The meter's clock starts with the copy's (timedCopy tells it when).
  var r = startRunning(env.ports.now, interval)
  let meter = addr r
  env.enter phDuringCopy
  let timed = timedCopy(env, shaped.get, observer(meter, a),
                        proc (at: MonoTime) {.closure, raises: [], gcsafe.} = meter.started = at)
  let outcome = timed.outcome
  traceDrained(tr, outcome)
  env.enter phAfterCopy
  emit(sErr, r.prog.finish())

  var flushErr = none(WinddError)    # outside Outcome: the flush is the CLI's step
  var flushNs = 0'i64
  if pol.flush:
    # conv=fsync and conv=fdatasync: one FlushFileBuffers, after the final EOF,
    # whatever the copy's status (GNU runs synchronize_output after dd_copy).
    # Traced here, and only once it has succeeded: the CLI owns every trace line.
    let t0 = env.ports.now()
    let fl = dst.flush()
    flushNs = sinceNs(env, t0)
    if fl.isErr:
      complain(fl.error, a.dst)
      flushErr = some(fl.error)
    else:
      tr.emit TraceEvent(kind: teFlush, flushRole: rDst, flushNs: flushNs)
  let landing = if dst.facts.kind == ekFile: lnFile else: lnOther
  complainCopy(a, outcome, landing)
  env.notifyBuffered src.facts
  env.notifyBuffered dst.facts
  reportCopy(a, outcome, flushErr, landing, stop, initDuration(nanoseconds = timed.copyNs + flushNs))

# ---- a disk or volume target (RFC-0002 s9c, s13a) -----------------------------

type PromptIo* = object
  ## The two things the prompt phase does at the console, so a test can stand in:
  ## print the prompt block, and read the answer (one blocking call).
  show*: proc (text: string) {.raises: [].}
  read*: proc (stop: StopSignal): Answer[Option[string]] {.raises: [].}

proc confirmCleared*(c: Clearance; a: CopyOperands; req: PlanRequest; src: EndpointInfo;
                     ops: Spellings; stop: StopSignal; io: PromptIo): Result[Confirmed, Reported] =
  ## Phase 6 of RFC-0002, the confirmation, over a cleared target. An image the
  ## target cannot hold is refused first, whenever the source length is known
  ## (`spanOf` and `fits`, the very derivation, rule and words `plan` applies
  ## at session step 3, which stays as the race backstop): no prompt is shown
  ## and no token is read, under --yes or with no console alike. Only what the
  ## clearance knows of the target goes in (its capacity and unit); no endpoint
  ## is invented.
  let spanned = spanOf(req, src.geo.length, src.geo.unit, c.unit)
  if spanned.isSome:
    let span = spanned.get
    let big = fits(span, c.capacity)
    if big.isErr: return err(halt(report(Setback(kind: sbRefused, refusal: big.error), rDst, ops)))
  # The prompt block: shown when asking, and under --yes unless status=none.
  # The answer is read as one blocking call: a press at the prompt is exit 4.
  var typed = none(string)
  if a.yes:
    if promptToStderr(a.yes, a.status): io.show(promptText(c, consoleWidthOr(sErr, 80)))
  else:
    io.show(promptText(c, consoleWidthOr(sErr, 80)))
    let read = blocking(stop, stoppedEarly(a.dst), io.read(stop))
    if read.isErr: return err(halt(stoppedBeforeCopy(a.dst, false)))
    typed = read.get
  let confirmed = answer(c, a.yes, typed)
  if confirmed.isErr: return err(halt(usageFail(render(confirmed.error, ops))))
  ok(confirmed.get)

proc confirmDevice(a: CopyOperands; probed: Probed; kind: TargetKind; src: Ended[rSrc];
                   req: PlanRequest; tr: Tracer; stop: StopSignal): Result[Confirmed, Reported] =
  ## Phases 4 to 6 of RFC-0002: the inventory and the system facts, read once;
  ## the guard over the probed target (the whole disk, for a volume too) and
  ## where this run's handles live; the confirmation. Nothing here opens the
  ## device for write or locks anything.
  let ops = spelled(a.src, a.dst)
  let inv = enumerate()
  if inv.isErr:
    # No inventory, no guard: a set-up failure about the target (exit 2).
    return err(halt(report(Setback(kind: sbFailed, err: inContext(inv.error.cause, opOpen, rDst, 0,
                                                                   a.dst, inv.error.step)),
                           rDst, ops)))
  let sys = readSystemFacts()
  tr.emit TraceEvent(kind: teSystem, facts: sys)
  let places = [whSource: src.endpoint.facts.place, whTrace: tr.place,
                whCwd: currentDirectoryPlace(), whImage: imagePlace()]
  let cleared = guardTarget(probed, inv.get.disks, inv.get.unmapped, places, sys,
                            GuardFlags(allowFixed: a.allowFixed), kind)
  if cleared.isErr: return err(halt(usageFail(render(cleared.error, ops))))
  confirmCleared(cleared.get, a, req, src.endpoint.info, ops, stop,
                 PromptIo(show: proc (text: string) = emit(sErr, text), read: readAnswer))

proc writeDevice(a: CopyOperands; probed: Probed; kind: TargetKind; srcEnd: Ended[rSrc]; adv: Advisor;
                 env: CopyEnv; dev: DevicePorts; interval: Duration): int =
  ## A disk or volume target: guard, confirm, then the write session
  ## (devicewrite.nim), which opens, pins, plans, locks, copies, flushes and
  ## releases, and traces its own open and xfer lines.
  let req = toPlanRequest(a)
  let pol = a.policy
  let stop = env.stop
  let tr = env.tr
  let ops = spelled(a.src, a.dst)
  let confirmed = confirmDevice(a, probed, kind, srcEnd, req, tr, stop)
  if confirmed.isErr: return int(confirmed.error)
  if stop.stopped: return stoppedBeforeCopy(a.dst, false)
  let src = srcEnd.endpoint
  env.notifySkip("skip=" & $a.skipGiven, a.src, req.srcOff, src.geo.length)

  var r = startRunning(env.ports.now, interval)
  # The session's own blocking calls are its cancellable regions, and it advances
  # the phase to phDuringCopy when its copy begins (step 7), not before.
  let meter = addr r
  # The meter times the copy, not the session (open, pin, locks): the session
  # restarts it as the copy begins. The summary's time is the copy plus the final
  # flush (`elapsedNs`), not the open, the locks or the release.
  let job = WriteJob(spelling: a.dst, writeThrough: pol.writeThrough, plan: req,
                     queueDepth: a.queueDepth,
                     src: srcEnd, obs: observer(meter, a),
                     began: proc (at: MonoTime) {.closure, raises: [], gcsafe.} = meter.started = at)
  let fin = writeSession(confirmed.get, job, env, dev)
  emit(sErr, r.prog.finish())
  if fin.isErr:
    # A setback before the copy: nothing was written, and `phase` still says so.
    # A stop inside the session (a pin read, a lock wait, between its steps) is
    # the pre-copy stop.
    if fin.error.kind == sbStopped: return stoppedBeforeCopy(a.dst, false)
    return report(advised(fin.error, adv), rDst, ops)
  # An ok session set `phase` to phAfterDeviceCopy itself, the moment the copy returned.
  let f = fin.get
  if f.flush.isSome: complain(f.flush.get, a.dst)
  if f.updateFailed.isSome:      # a fault, like the flush error: under every status=
    say(sErr, "windd: " & updateFailedLine(confirmed.get.clearance.diskNumber, f))
  traceDrained(tr, f.outcome)
  complainCopy(a, f.outcome, lnDevice)
  env.notifyBuffered src.facts
  reportCopy(a, f.outcome, f.flush, lnDevice, stop, initDuration(nanoseconds = f.elapsedNs))

type Run* = object
  ## What one run is given, as one value: `realRun()` is the product's, and a
  ## test replaces a field.
  budget*: int64     ## the bytes the copy's buffers may take
  ports*: RunPorts   ## the copy seams (clock, power request and allocator, for both
                     ## kinds of target alike), the device session's own, the probe,
                     ## the Ctrl+C setup and the elevation host
  ambient*: Ambient  ## the facts of the run's surroundings, by value: the trace path,
                     ## the invocation the advice quotes, the progress interval
  provenance*: Provenance
                     ## where the run came from: a user's, or a relaunch's child with its
                     ## evidence; the verdict reads its origin

proc ambientFromEnv(): Ambient =
  ## The parent's ambient, and the one place the CLI reads WINDD_TRACE, the
  ## progress interval and the raw command line: the invocation is the line as
  ## typed, program token included, as the advice has always quoted it.
  newAmbient(getEnv(traceEnv), commandLineText(),
             intervalMsFromText(getEnv(progressIntervalEnv)))

proc realRun*(): Run =
  Run(budget: memoryBudget, ports: realPorts(), ambient: ambientFromEnv())

type Need = tuple[needs: set[Role], verdict: ElevationVerdict]

proc verdictOf(sides: Sides; ss: OpenSpec; policy: ElevatePolicy; run: Run; standing: Standing): Need =
  ## The elevation decision of an admitted pair. The source's open is measured
  ## only under a limited token and only for an admitted source: a denied probe
  ## needs no measurement, and any other token needs nothing. Whether the source
  ## is a device is `uac.needs`' business, not asked here.
  let token = standing.token
  var srcOpens = true
  if token == tkLimited and sides.src.kind == saAdmitted:
    srcOpens = run.ports.elevation.sourceOpens(ss, sides.src.probed)
  let needed = needs(token, markedSide(rSrc, sideNeed(sides.src, srcOpens)),
                   markedSide(rDst, sideNeed(sides.dst, true)))
  (needed, elevation(needed, token, recourse(run.provenance.origin, policy, standing.session)))

proc denyRun(tr: Tracer; adv: Advisor; about: Role; why: Denied; ops: Spellings): int =
  ## The run needs administrator rights and may not ask for them (B6): the trace
  ## line, then the error with the reason and the advice, exit 2.
  tr.emit TraceEvent(kind: teElevate, deniedWhy: why)
  report(Setback(kind: sbFailed, err: deniedError(about, why, adv.advice)), about, ops)

proc probedTracer(run: Run; sides: Sides): Tracer =
  ## The deferred tracer of a run that does not go on: opened now, with the
  ## probe lines of the admitted sides that the live path would have written.
  result = newTracer(run.ambient.tracePath)
  result.emitProbe(rSrc, sides.src)
  result.emitProbe(rDst, sides.dst)

proc reportSetup(e: WinddError; about: Role; ops: Spellings): int =
  ## A failure of the parent's own preparation: the placeholder role is the
  ## side the run needed administrator rights for.
  var v = e
  v.role = about
  report(Setback(kind: sbFailed, err: v), about, ops)

proc stoppedBeforeLaunch(run: Run; sides: Sides): int =
  ## A stop ended the parent with no child to wait for: the trace line and exit 4.
  let tr = probedTracer(run, sides)
  defer: tr.close()
  tr.emit TraceEvent(kind: teElevate, elevate: elStopped)
  exitCode(ecStopped)

proc relaunchRun(a: CopyOperands; sides: Sides; needs: set[Role]; standing: Standing;
                 run: Run; adv: Advisor; ops: Spellings): int =
  ## The verdict is a relaunch (B2): the checks that need no elevation, the
  ## notice, the launch, and the exit the child's end decides. The parent opens
  ## no tracer and no queue unless the run ends here without a child.
  let about = aboutOf(needs)
  if rDst in needs and not answerable(a.yes, standing.stdinConsole):
    let tr = probedTracer(run, sides)
    defer: tr.close()
    return report(Setback(kind: sbRefused, refusal: aboutSide(Why(kind: wNoTerminal), rDst)),
                  rDst, ops)
  let tail = tailAfterProgram(run.ambient.invocation)
  let drives = run.ports.elevation.sessionDrives()
  let cap = capture(run.ambient, drives, stopSignal().waitable)
  if cap.isErr: return reportSetup(cap.error, about, ops)
  let c = cap.get
  var paths: seq[OperandPath] = @[]
  for spelling in pathOperands(a):
    let spec = classify(spelling)
    if spec.isOk: paths.add spec.get
  let checked = launchable(lineUnits(c, tail), paths, c.parentCwd, c.crossedCwd, drives)
  if checked.isErr:
    let tr = probedTracer(run, sides)
    defer: tr.close()
    tr.emit TraceEvent(kind: teElevate, elevate: elLaunchDenied, launchWhy: checked.error)
    return report(Setback(kind: sbFailed, err: launchDeniedError(about, checked.error)), about, ops)
  case noticeTo(standing.stderrConsole)
  of ntStderr: say(sErr, elevationNotice)
  of ntConsole: sayOnConsole(elevationNotice)
  # The stop is yielded here, after every check that can end the run and the
  # notice, right before the launch: from this call a press only raises the stop,
  # which the wait below hears. A stop already up is the run's end (exit 4, no
  # launch).
  var yielded = yieldStop()
  if yielded.isErr: return stoppedBeforeLaunch(run, sides)
  let launched = relaunch(c, tail, seamLauncher(run.ports.elevation.launch),
                          move(yielded.get))
  if launched.isErr: return reportSetup(launched.error, about, ops)
  let fin = parentEnd(launched.get.launched, launched.get.stopped)
  case fin.kind
  of peMirror: exitCode(fin.class)
  of peKilled: int(fin.status)       # the child's own status, as a direct run ends
  of peStopped: stoppedBeforeLaunch(run, sides)
  of peNotStarted:
    let tr = probedTracer(run, sides)
    defer: tr.close()
    # 1223 alone asks the host whether policy refused it: no prompt was shown then.
    let refused = fin.code == 1223 and run.ports.elevation.consentAutoDenies()
    tr.emit TraceEvent(kind: teElevate, elevate: elOutcome, outcomeCode: fin.code,
                       policyRefused: refused)
    report(Setback(kind: sbFailed,
                   err: launchError(about, fin.code, adv.advice, refused)), about, ops)
  of peFailed:
    say(sErr, "windd: " & fin.words)
    exitCode(ecOpen)

proc runCopy(a: CopyOperands; phase: var Phase; run: Run): int =
  armSeam(run.provenance.origin, a.src, a.dst)
  let pol = a.policy
  let ops = spelled(a.src, a.dst)

  # Resolve spellings.
  let ss = resolveOperand(a.src, rSrc)
  if ss.isErr: return usageFail(render(ss.error, ops))
  let ds = resolveOperand(a.dst, rDst)
  if ds.isErr: return usageFail(render(ds.error, ops))
  # The pre-copy phase is the one place a Ctrl+C aborts a blocked call, one
  # call at a time (see blocking). A stop that lands after the last call
  # is seen here, before the target is truncated or the first byte moves.
  let stop = stopSignal()       # the run's one stop signal
  let sink = fileSink(run.ambient.tracePath)   # the seam's fault lines (product: never written through)
  # B8: a run that could relaunch elevated defers its tracer until both probes
  # are in, so a run that never gets that far leaves no trace file; any other
  # run traces live. the trace path is the ambient's, whichever creates the tracer.
  let standing = seamStanding(run.ports.elevation.standing())
  let deferred = relaunchable(standing.token, run.provenance.origin, a.elevate, standing.session)
  let live = if deferred: newTracer("") else: newTracer(run.ambient.tracePath)
  defer: live.close()
  # The stop's source, written once, here, by the main thread: the watcher and the
  # handler only record it (an atomic, set before the flag), because the trace
  # writer is the main thread's. Registered after `live`'s close, so it runs first,
  # on every path out of the run: a stop that was raised leaves one line naming
  # where it first came from (the console's own press, the parent's event or the
  # parent's death), whether or not the copy got as far as noticing it. A direct
  # run never writes it, so its trace is as before.
  defer:
    if run.provenance.origin == orRelaunched and stop.stopped:
      live.emit TraceEvent(kind: teStop, stopVia: stopVia())
  if run.provenance.origin == orRelaunched:
    # the child's first line, before any probe (never deferred: it cannot relaunch)
    live.emit TraceEvent(kind: teElevate, elevate: elRelaunched,
                         parentPid: run.provenance.parentPid,
                         userMatch: run.provenance.userMatch)
  # The allocator is a seam on every path: the ports' own (the product's by
  # default, or a caller's), under the seam build's fault allocator, which
  # replaces it only when the target's spelling asks.
  var copyPorts = run.ports.copy
  copyPorts.alloc = allocatorFor(a.dst, copyPorts.alloc)
  let adv = newAdvisor(run.ports.elevation.sudo, run.ambient.invocation)
  let adm = admitOperands(a, ss.get, ds.get, run.ports.probe, live, stop, adv)
  if adm.isErr: return int(adm.error)
  let decided = verdictOf(adm.get, ss.get, a.elevate, run, standing)
  # A relaunch ends in the parent without a tracer, a queue or a waker: the
  # elevated child opens its own. Only its ends without a child write a trace.
  if decided.verdict.kind == evRelaunch:
    return relaunchRun(a, adm.get, decided.needs, standing, run, adv, ops)
  let tr = if deferred: probedTracer(run, adm.get) else: live
  defer: tr.close()
  if decided.verdict.kind == evDenied:
    return denyRun(tr, adv, decided.verdict.about, decided.verdict.why, ops)
  # The session port of this copy: created here for a copy command only, bound to
  # the stop so a stop wakes its reap, and closed last, after every flush and set-end.
  doAssert stop.hasRegion, "the run's stop signal carries a region for the port's waker"
  let made = newQueue(a.dst, stop)
  if made.isErr:
    complain(made.error, a.dst)
    return exitCode(failureClass(made.error))
  let q = made.get
  defer: q.close()                # clears the waker, then closes the port
  if adm.get.routes.isNone: return reportDenied(adm.get, ss.get, ds.get, ops, adv)
  let env = CopyEnv(stop: stop, tr: tr, q: q, phase: addr phase, budget: run.budget, ports: copyPorts,
                    silent: a.status == some(stNone))
  let src = openSourceStep(a, adm.get.routes.get, ss.get, pol, adv, tr, stop, sink)
  if src.isErr: return int(src.error)
  let route = adm.get.routes.get.route
  case route.kind
  of dsDevice:
    writeDevice(a, adm.get.routes.get.probed, route.target, src.get, adv, env, run.ports.device,
                intervalOf(run.ambient.progressInterval))
  of dsStream:
    let dst = openTargetStep(a, route.stream, ds.get, pol, src.get, tr, stop, sink)
    if dst.isErr: return int(dst.error)
    if stop.stopped: return stoppedBeforeCopy(a.dst, dst.get.endpoint.facts.created)
    copyToFile(a, src.get, dst.get, env, intervalOf(run.ambient.progressInterval))

proc runCli*(args: seq[string]; phase: var Phase; run: var Run): int =
  ## `run` is what a test substitutes: the budget and the ports.
  ## `run.ports.installStop` sets up Ctrl+C handling, or says what stopped it. Only a copy needs it: --help, --version and `list`
  ## neither start work a stop could cut short nor leave a target to finish,
  ## so they run, and take the system's default Ctrl+C, even where it fails.
  ## `phase` is the caller's, advanced here: it survives a Defect that unwinds
  ## through this proc, which a return value would not.
  let parsed = parse(args)
  if parsed.isErr:
    let e = parsed.error
    # One write, so the message and the synopsis reach a pipe together.
    var text = if e.msg.len > 0: "windd: " & e.msg & "\n" else: ""
    if e.showUsage: text.add usageSynopsis & "\n"
    emit(sErr, text)
    return exitCode(ecUsage)
  let a = parsed.get
  case a.action
  of aVersion:
    say(sOut, "windd " & winddVersion)
    exitCode(ecOk)
  of aHelp:
    emit(sOut, helpText)
    exitCode(ecOk)
  of aList:
    listDisks(run.ambient.tracePath)
  of aCopy:
    phase = phBeforeCopy
    let installed = run.ports.installStop()
    if installed.isErr:
      # A run that cannot be stopped does not start: nothing has been touched.
      say(sErr, "windd: " & stepFailed("cannot set up Ctrl+C handling", installed.error))
      return exitCode(ecOpen)
    if run.provenance.origin == orRelaunched:
      # The relaunched child listens to its parent from here: after the handler
      # (installStop) and the state's reset (initInterrupt, inside it), so a
      # press the parent latched is honoured by watchStops' first check and no
      # later reset can erase it. The attach's handles move to the watcher.
      let watching = watchStops(move(run.provenance.attached))
      if watching.isErr:
        say(sErr, "windd: " & stepFailed("cannot watch the parent", watching.error))
        return exitCode(ecOpen)
    runCopy(a.copy, phase, run)

proc runMain*(args: seq[string]; phase: var Phase; run: var Run): int =
  ## The one entry of the program: the line is the user's, or carries the hidden
  ## header (`entry`). A malformed header is a usage error, never a Defect.
  let e = entry(args)
  if e.isErr:
    say(sErr, "windd: " & e.error.msg)
    return exitCode(ecUsage)
  case e.get.kind
  of enUser:
    runCli(e.get.args, phase, run)
  of enElevated:
    # The child: the line must carry its own header (a tampered one is usage),
    # then it attaches to its parent. It writes nothing on a failure: the exit
    # code is the attach's and the parent reports.
    let rl = e.get.relaunch
    let tail = userTail(rl, run.ambient.invocation)
    if tail.isErr:
      say(sErr, "windd: " & tail.error.msg)
      return exitCode(ecUsage)
    var attached = run.ports.attach(rl)
    if attached.isErr: return int(attachExit(attached.error))
    run.ambient = ambientOf(rl, tail.get)
    let parent = attached.get.parentPid
    let match = attached.get.userMatch
    # The one note, before the run's first line: it says whose files these will be.
    if match == umOther: say(sErr, otherUserNote(attached.get.account))
    run.provenance = Provenance(origin: orRelaunched, attached: move(attached.get),
                                parentPid: parent, userMatch: match)
    runCli(e.get.userArgs, phase, run)
