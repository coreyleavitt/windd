## The module that prints the run's messages: argv in, messages out, an exit
## code back to the entry point. devicewrite's default notice (sayErr) prints
## the one locked-and-dismounted line itself. The operand grammar itself is operands.nim's; which opener
## an operand gets, or why none, is admit.nim's; every exit number is
## errors.exitCode's.

include "warnings.inc"

import std/[monotimes, options, os, times]
from pipeline import arenaBytes
import elevation, errors, setback, wide, win32error, wincodes
import admit, devicewrite, engine, endpoint, guard, help, interrupt, inventory, nobuf, nullendpoint, operands, output, plan, probe,
       listdisks, progress, seam, shape, stop, refusal, spelling, summary, trace, tracewriter, version, win32device, win32file,
       win32inventory, win32io, win32own, win32system

proc complain(e: WinddError; spelling: string; note = "") =
  ## The only place an error becomes text. The adapter that raised the error
  ## stamped the role (the one authority for it); the caller knows what the
  ## user typed for that side and supplies it when the adapter did not.
  ## `note` is appended to the message.
  var v = e
  if v.endpoint.len == 0: v.endpoint = spelling
  say(sErr, "windd: " & $v & note)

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

proc reportProbe(s: Setback; role: Role; spec: OpenSpec; ops: Spellings): int =
  ## A failed zero-access probe: there is no handle to ask what the endpoint
  ## is, so the spelling decides whether access denied carries the elevation
  ## hint (a Mount-DiskImage volume refuses the probe itself).
  var v = s
  if v.kind == sbFailed:
    let hint = elevationHintFor(v.err.cause, isDeviceEndpoint(spec))
    if hint.isSome: v.err.hint = hint.get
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

proc tracedProbe(tr: Tracer; role: Role; r: Result[Probed, Setback]
                ): Result[Probed, Setback] =
  ## The probe's trace line, written after its region has closed.
  if r.isOk: tr.emit TraceEvent(kind: teProbe, probeRole: role, probed: r.get)
  r

proc openSource(route: SrcRoute; spec: OpenSpec; probed: Probed;
                pol: CopyPolicy; stop: StopSignal): Result[Ended[rSrc], Setback] =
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
                           hooks = fileHooks(stop))
    if f.isErr: return err(f.error)
    ok(decorate(f.get).asEnd(rSrc))

proc openTarget(route: StreamRoute; spec: OpenSpec; pol: CopyPolicy;
                src: Ended[rSrc]; stop: StopSignal): Result[Ended[rDst], Setback] =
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
                           hooks = fileHooks(stop))
    if f.isErr: return err(f.error)
    ok(decorate(f.get).asEnd(rDst))

type Admitted = object
  ## Both operands probed and admitted, nothing opened yet. A file target is
  ## opened next; a disk target is opened by the write session, after the
  ## guard and the confirmation. (Kept apart from the opened source: an
  ## `Ended` beside a case-object field cannot sit in a `Result`.)
  srcRoute: SrcRoute
  srcProbed: Probed
  route: DstRoute
  probed: Probed    ## the target's probe: for a disk, its device number and pin

proc admitOperands(a: CopyOperands; ss, ds: OpenSpec; tr: Tracer; stop: StopSignal
                   ): Result[Admitted, Reported] =
  ## The pre-copy phase's first half: probe and admit both operands. Each
  ## blocking call is its own cancellable region (`blocking`: a stop aborts
  ## it, and is checked before it); reports, usage failures and trace lines
  ## run outside any region. err carries the exit code, the failure already
  ## reported. A target's refusal comes before the source is opened.
  let ops = spelled(a.src, a.dst)
  let sp = tracedProbe(tr, rSrc, blocking(stop, stoppedEarly(a.dst), probe(ss.path, rSrc, stop, ss.spec.kind)))
  if sp.isErr: return err(halt(reportProbe(sp.error, rSrc, ss, ops)))
  let srcRoute = admitSource(sp.get.kind)
  if srcRoute.isErr: return err(halt(usageFail(render(srcRoute.error, ops))))
  let dp = tracedProbe(tr, rDst, blocking(stop, stoppedEarly(a.dst), probe(ds.path, rDst, stop, ds.spec.kind)))
  if dp.isErr: return err(halt(reportProbe(dp.error, rDst, ds, ops)))
  let dstRoute = admitTarget(dp.get, ds.spec.kind, a.policy.disposition)
  if dstRoute.isErr: return err(halt(usageFail(render(dstRoute.error, ops))))
  ok(Admitted(srcRoute: srcRoute.get, srcProbed: sp.get, route: dstRoute.get, probed: dp.get))

proc openSourceStep(a: CopyOperands; adm: Admitted; ss: OpenSpec; pol: CopyPolicy;
                    tr: Tracer; stop: StopSignal): Result[Ended[rSrc], Reported] =
  ## The source open. Its line is traced as soon as it is open, so a target that
  ## fails to open, or is refused by the guard, keeps it.
  let so = blocking(stop, stoppedEarly(a.dst), openSource(adm.srcRoute, ss, adm.srcProbed, pol, stop))
  if so.isErr: return err(halt(report(so.error, rSrc, spelled(a.src, a.dst))))
  tr.emit TraceEvent(kind: teOpen, info: so.get.endpoint.facts)
  ok(so.get)

proc openTargetStep(a: CopyOperands; route: StreamRoute; ds: OpenSpec; pol: CopyPolicy;
                    src: Ended[rSrc]; tr: Tracer; stop: StopSignal): Result[Ended[rDst], Reported] =
  ## The target open of a file or nul route, traced before any refusal below, so
  ## a refused copy still shows where each side's identity came from.
  let to = blocking(stop, stoppedEarly(a.dst), openTarget(route, ds, pol, src, stop))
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

proc startRunning(now: Clock): Running =
  Running(now: now, started: now(),
          prog: initProgress(intervalFromMs(getEnv(progressIntervalEnv))),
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

proc reportCopy(a: CopyOperands; outcome: Outcome; flushErr: Option[WinddError]; target: Landing;
                stop: StopSignal; notices: string; elapsed: Duration): int =
  ## The copy's error, the exit code and the statistics (`elapsed` is the rate's
  ## time: the copy call, and a file target's flush after it). The flush's error was
  ## already printed by whoever flushed. Interrupted: the engine has already
  ## finalised EOF by the final-length rule; a failure (exit 3) wins over the
  ## interrupt. GNU prints the statistics after a mid-copy error too, after the
  ## message.
  case outcome.ending.kind
  of ekFailed:
    let oe = withWriteHint(outcome.ending.error, target == lnDevice and outcome.ending.error.role == rDst,
                           outcome.bytesOut == 0)
    complain(oe, if oe.role == rSrc: a.src else: a.dst)
  of ekEnded, ekStopped: discard
  let code = exitCode(copyClass(outcome.ending, flushErr))
  if a.status != some(stNone): emit(sErr, notices)
  # Safety notices are not informational: they print under every status=, as the error does.
  emit(sErr, endingNotices(outcome, stop.kind, indeterminate(target, a.eof), a.src, a.dst))
  emit(sErr, render(outcome, int(a.ibs), int(a.obs), elapsed, a.status))
  code

proc copyToFile(a: CopyOperands; srcEnd: Ended[rSrc]; dstEnd: Ended[rDst];
                env: CopyEnv): int =
  ## A file or nul target: plan, copy, flush, report, in the env the device
  ## session copies in (the budget, the clock, the power request, the allocator).
  let req = toPlanRequest(a)
  let pol = a.policy
  let stop = env.stop
  let tr = env.tr
  let ops = spelled(a.src, a.dst)
  let src = srcEnd.endpoint
  let dst = dstEnd.endpoint
  let created = dst.facts.created
  let tuned = tune(a.queueDepth, src.maxDepth, dst.maxDepth)
  var notices = bufferedNotice(src.facts) & bufferedNotice(dst.facts)

  # Plan. The planner makes every refusal: identity, capability, geometry,
  # same file and overlap.
  let p = plan(req, src.info, dst.info)
  if p.isErr:
    return usageFail(render(p.error, ops, created))
  let finalLen = int64(finalEof(p.get, p.get.len))
  # The ring and depth the budget allows. One slot that does not fit is the
  # allocation failure, refused here as the device session refuses it (devicewrite
  # step 3): before the xfer line, with nothing run, flushed or summarised.
  let fitted = fit(tuned, p.get, env.budget)
  if not fitted.fits:
    return report(Setback(kind: sbFailed, err: allocFailure(int(fitted.need),
                                                            systemCause(errNotEnoughMemory),
                                                            fitRemedy)),
                  rDst, ops)
  let shape = fitted.shape
  tr.emit pipelineXfer(p.get.transfer, int(shape.readDepth), int(shape.writeDepth), int(shape.slots),
                       prepFor(dst.facts.kind, p.get.eof, created, finalLen, int64(p.get.oldLen)),
                       asked = a.queueDepth)
  if a.status != some(stNone): emit(sErr, cutNotices(fitted.cuts))
  let sw = skipWarning("skip=" & $a.skipGiven, a.src, req.srcOff, src.geo.length,
                       a.status == some(stNone))
  if sw.isSome: emit(sErr, sw.get & "\n")

  # Copy.
  var r = startRunning(env.ports.now)
  var copyNs = 0'i64
  env.enter phDuringCopy
  let outcome = block:
    # RFC-0003 s26: a power request held across the copy alone; its owner
    # clears and closes it on every way out of this block. The copy's clock
    # starts once the request is held and traced: the done line's ns and the
    # summary's rate time the copy call (and the flush after it), not the request.
    let awake = env.ports.hold("windd: copying " & a.src)
    tr.emit TraceEvent(kind: teAwake, awakeOk: awake.ok, awakeStep: awake.step,
                       awakeCode: awake.code)
    r.started = r.now()
    let o = copy(p.get, srcEnd, dstEnd, shape, env.q, onConfirmed(observer(addr r, a)), stop,
                 env.ports.alloc)
    copyNs = (r.now() - r.started).inNanoseconds
    o
  tr.emit TraceEvent(kind: teDone, doneIn: outcome.bytesIn, doneOut: outcome.bytesOut,
                     doneNs: copyNs,
                     srcMode: src.mode, dstMode: dst.mode)
  traceDrained(tr, outcome)
  env.enter phAfterCopy
  emit(sErr, r.prog.finish())

  var flushErr = none(WinddError)    # outside Outcome: the flush is the CLI's step
  if pol.flush:
    # conv=fsync and conv=fdatasync: one FlushFileBuffers, after the final EOF,
    # whatever the copy's status (GNU runs synchronize_output after dd_copy).
    # Traced here, and only once it has succeeded: the CLI owns every trace line.
    let fl = dst.flush()
    if fl.isErr:
      complain(fl.error, a.dst)
      flushErr = some(fl.error)
    else:
      tr.emit TraceEvent(kind: teFlush, flushRole: rDst)
  reportCopy(a, outcome, flushErr, if dst.facts.kind == ekFile: lnFile else: lnOther, stop, notices,
             r.now() - r.started)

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

proc writeDevice(a: CopyOperands; probed: Probed; kind: TargetKind; srcEnd: Ended[rSrc];
                 env: CopyEnv; dev: DevicePorts): int =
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
  let sw = skipWarning("skip=" & $a.skipGiven, a.src, req.srcOff, src.geo.length,
                       a.status == some(stNone))
  if sw.isSome: emit(sErr, sw.get & "\n")

  var r = startRunning(env.ports.now)
  # The session's own blocking calls are its cancellable regions, and it advances
  # the phase to phDuringCopy when its copy begins (step 7), not before.
  let meter = addr r
  # The meter and the summary time the copy, not the session (open, pin, locks,
  # flush, unlock): the session restarts the meter as the copy begins and says
  # how long the copy took.
  let job = WriteJob(spelling: a.dst, writeThrough: pol.writeThrough, plan: req,
                     queueDepth: a.queueDepth,
                     status: a.status, src: srcEnd, obs: observer(meter, a),
                     began: proc () {.closure, raises: [], gcsafe.} = meter.started = meter.now())
  let fin = writeSession(confirmed.get, job, env, dev)
  emit(sErr, r.prog.finish())
  if fin.isErr:
    # A setback before the copy: nothing was written, and `phase` still says so.
    # A stop inside the session (a pin read, a lock wait, between its steps) is
    # the pre-copy stop.
    if fin.error.kind == sbStopped: return stoppedBeforeCopy(a.dst, false)
    return report(fin.error, rDst, ops)
  # An ok session set `phase` to phAfterDeviceCopy itself, the moment the copy returned.
  let f = fin.get
  if f.flush.isSome: complain(f.flush.get, a.dst)
  if f.updateFailed.isSome:      # a fault, like the flush error: under every status=
    say(sErr, "windd: " & updateFailedLine(confirmed.get.clearance.diskNumber, f))
  traceDrained(tr, f.outcome)
  reportCopy(a, f.outcome, f.flush, lnDevice, stop, bufferedNotice(src.facts),
             initDuration(nanoseconds = f.copyNs))

proc runCopy(a: CopyOperands; phase: var Phase; budget: int64; ports: RunPorts): int =
  let tr = tracerFromEnv()      # WINDD_TRACE is read here, once
  defer: tr.close()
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
  # The session port of this copy: created here for a copy command only, armed so a
  # stop wakes its reap, and closed last, after every flush and set-end.
  let made = newQueue(a.dst)
  if made.isErr:
    complain(made.error, a.dst)
    return exitCode(failureClass(made.error))
  let q = made.get
  doAssert stop.hasRegion, "the run's stop signal carries a region for the port's waker"
  q.arm(stop)
  defer:
    q.disarm(stop)
    q.close()
  # The allocator is a seam on every path: a caller's own is used as given; the
  # product's depends on the target (the seam build's fault allocator).
  var copyPorts = ports.copy
  if copyPorts.alloc == nil: copyPorts.alloc = allocatorFor(a.dst)
  let env = CopyEnv(stop: stop, tr: tr, q: q, phase: addr phase, budget: budget, ports: copyPorts)
  let adm = admitOperands(a, ss.get, ds.get, tr, stop)
  if adm.isErr: return int(adm.error)
  let src = openSourceStep(a, adm.get, ss.get, pol, tr, stop)
  if src.isErr: return int(src.error)
  let route = adm.get.route
  case route.kind
  of dsDevice:
    writeDevice(a, adm.get.probed, route.target, src.get, env, ports.device)
  of dsStream:
    let dst = openTargetStep(a, route.stream, ds.get, pol, src.get, tr, stop)
    if dst.isErr: return int(dst.error)
    if stop.stopped: return stoppedBeforeCopy(a.dst, dst.get.endpoint.facts.created)
    copyToFile(a, src.get, dst.get, env)

proc runCli*(args: seq[string]; phase: var Phase;
             installStop: proc (): Result[void, Cause] = installInterrupt;
             budget: int64 = memoryBudget; ports: RunPorts = realPorts()): int =
  ## `budget` (the bytes the copy's buffers may take) and `ports` (the copy
  ## seams: clock, power request and allocator, for both kinds of target alike,
  ## and the device session's own) are what a test substitutes.
  ## `installStop` sets up Ctrl+C handling, or says what stopped it. Only a copy needs it: --help, --version and `list`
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
    listDisks()
  of aCopy:
    phase = phBeforeCopy
    let installed = installStop()
    if installed.isErr:
      # A run that cannot be stopped does not start: nothing has been touched.
      say(sErr, "windd: " & stepFailed("cannot set up Ctrl+C handling", installed.error))
      return exitCode(ecOpen)
    runCopy(a.copy, phase, budget, ports)
