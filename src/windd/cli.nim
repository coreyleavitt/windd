## The module that prints the run's messages: argv in, messages out, an exit
## code back to the entry point. devicewrite's default notice (sayErr) prints
## the one locked-and-dismounted line itself. The operand grammar itself is operands.nim's; which opener
## an operand gets, or why none, is admit.nim's; every exit number is
## errors.exitCode's.

include "warnings.inc"

import std/[monotimes, options, os]
import elevation, errors, setback, wide, win32error
import admit, devicewrite, engine, endpoint, guard, help, interrupt, inventory, nobuf, nullendpoint, operands, output, plan, probe,
       progress, seam, stop, refusal, spelling, summary, trace, tracewriter, version, win32device, win32file, win32inventory,
       win32system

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

template blockingStep(stop: StopSignal; target: string; call: untyped): untyped =
  ## One blocking call of the pre-copy phase, and only that call, is the
  ## cancellable region: a press cancels it, and nothing the caller does with
  ## its result (a report, a usage failure, a trace line) can be cancelled.
  ## The stop is checked first: once it is up, the call is not made and the
  ## phase ends as "interrupted before the copy started" (exit 4). For use in a
  ## proc returning Result[_, Reported]. A step not made created nothing.
  if stop.stopped: return err(halt(stoppedBeforeCopy(target, false)))
  cancellable(stop, call)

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

proc openTarget(route: DstRoute; spec: OpenSpec; pol: CopyPolicy;
                src: Ended[rSrc]; stop: StopSignal): Result[Ended[rDst], Setback] =
  ## The blocking call only; the caller reports. A disk route is not opened
  ## here: the write session opens it (writeDevice).
  case route.kind
  of dsDisk, dsVolume:
    doAssert false, "a device target is opened by the write session"
    err(Setback(kind: sbStopped))   # not reached: the case is kept total
  of dsNull:
    # nul has no length and no sectors; take the source's unit, at least 512.
    ok(Endpoint(newNullEndpoint(max(src.endpoint.geo.unit, Unit(512)), spec.spelling)).asEnd(rDst))
  of dsFile:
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
  ## blocking call is its own cancellable region (`blockingStep`: a stop aborts
  ## it, and is checked before it); reports, usage failures and trace lines
  ## run outside any region. err carries the exit code, the failure already
  ## reported. A target's refusal comes before the source is opened.
  let ops = spelled(a.src, a.dst)
  let sp = tracedProbe(tr, rSrc, blockingStep(stop, a.dst, probe(ss.path, rSrc, stop, ss.spec.kind)))
  if sp.isErr: return err(halt(reportProbe(sp.error, rSrc, ss, ops)))
  let srcRoute = admitSource(sp.get.kind)
  if srcRoute.isErr: return err(halt(usageFail(render(srcRoute.error, ops))))
  let dp = tracedProbe(tr, rDst, blockingStep(stop, a.dst, probe(ds.path, rDst, stop, ds.spec.kind)))
  if dp.isErr: return err(halt(reportProbe(dp.error, rDst, ds, ops)))
  let dstRoute = admitTarget(dp.get, ds.spec.kind)
  if dstRoute.isErr: return err(halt(usageFail(render(dstRoute.error, ops))))
  ok(Admitted(srcRoute: srcRoute.get, srcProbed: sp.get, route: dstRoute.get, probed: dp.get))

proc openSourceStep(a: CopyOperands; adm: Admitted; ss: OpenSpec; pol: CopyPolicy;
                    tr: Tracer; stop: StopSignal): Result[Ended[rSrc], Reported] =
  ## The source open. Its line is traced as soon as it is open, so a target that
  ## fails to open, or is refused by the guard, keeps it.
  let so = blockingStep(stop, a.dst, openSource(adm.srcRoute, ss, adm.srcProbed, pol, stop))
  if so.isErr: return err(halt(report(so.error, rSrc, spelled(a.src, a.dst))))
  tr.emit TraceEvent(kind: teOpen, info: so.get.endpoint.facts)
  ok(so.get)

proc openTargetStep(a: CopyOperands; adm: Admitted; ds: OpenSpec; pol: CopyPolicy;
                    src: Ended[rSrc]; tr: Tracer; stop: StopSignal): Result[Ended[rDst], Reported] =
  ## The target open of a file or nul route, traced before any refusal below, so
  ## a refused copy still shows where each side's identity came from.
  let to = blockingStep(stop, a.dst, openTarget(adm.route, ds, pol, src, stop))
  if to.isErr: return err(halt(reportTargetOpen(to.error, spelled(a.src, a.dst))))
  tr.emit TraceEvent(kind: teOpen, info: to.get.endpoint.facts)
  ok(to.get)

# ---- the copy and its report --------------------------------------------------

type Running = object
  ## The progress meter of one copy, started when the copy is.
  started: MonoTime
  prog: Progress
  seen: int64
  width: int

proc startRunning(): Running =
  Running(started: getMonoTime(), prog: initProgress(intervalFromMs(getEnv(progressIntervalEnv))),
          width: consoleWidth(sErr))

proc observer(r: ptr Running; a: CopyOperands): Observer =
  ## status=progress ticks the meter on stderr; otherwise there is no observer.
  if a.status != some(stProgress): return nil
  proc (dstOff: Pos[rDst]; payload: openArray[byte]) {.closure, raises: [], gcsafe.} =
    r.seen += payload.len
    emit(sErr, r.prog.tick(r.seen, getMonoTime() - r.started, r.width))

proc reportCopy(a: CopyOperands; outcome: Outcome; flushErr: Option[WinddError]; deviceTarget: bool;
                notices: string; r: Running): int =
  ## The copy's error, the exit code and the statistics. The flush's error was
  ## already printed by whoever flushed. Interrupted: the engine has already
  ## finalised EOF by the final-length rule; a failure (exit 3) wins over the
  ## interrupt. GNU prints the statistics after a mid-copy error too, after the
  ## message.
  case outcome.ending.kind
  of ekFailed:
    let oe = withWriteHint(outcome.ending.error, deviceTarget and outcome.ending.error.role == rDst,
                           outcome.bytesOut == 0)
    complain(oe, if oe.role == rSrc: a.src else: a.dst)
  of ekEnded, ekStopped: discard
  let code = exitCode(copyClass(outcome.ending, flushErr))
  if a.status != some(stNone): emit(sErr, notices)
  emit(sErr, render(outcome, int(a.ibs), int(a.obs), getMonoTime() - r.started, a.status))
  code

proc copyToFile(a: CopyOperands; req: PlanRequest; pol: CopyPolicy; srcEnd: Ended[rSrc];
                dstEnd: Ended[rDst]; tr: Tracer; stop: StopSignal; phase: var Phase): int =
  ## A file or nul target: plan, copy, flush, report.
  let ops = spelled(a.src, a.dst)
  let src = srcEnd.endpoint
  let dst = dstEnd.endpoint
  let created = dst.facts.created
  let notices = bufferedNotice(src.facts) & bufferedNotice(dst.facts)

  # Plan. The planner makes every refusal: identity, capability, geometry,
  # same file and overlap.
  let p = plan(req, src.info, dst.info)
  if p.isErr:
    return usageFail(render(p.error, ops, created))
  tr.emit TraceEvent(kind: teXfer, size: p.get.transfer)
  let sw = skipWarning("skip=" & $a.skipGiven, a.src, req.srcOff, src.geo.length,
                       a.status == some(stNone))
  if sw.isSome: emit(sErr, sw.get & "\n")

  # Copy.
  var r = startRunning()
  phase = phDuringCopy
  let outcome = copy(p.get, srcEnd, dstEnd, observer(addr r, a), stop, allocatorFor(a.dst))
  phase = phAfterCopy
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
  reportCopy(a, outcome, flushErr, false, notices, r)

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
  ## (`sizeCheck`, the planner's own refusal, same words and exit as session step
  ## 3, which stays as the race backstop): no prompt is shown and no token is
  ## read, under --yes or with no console alike.
  let big = sizeCheck(c, req, src)
  if big.isErr: return err(halt(report(Setback(kind: sbRefused, refusal: big.error), rDst, ops)))
  # The prompt block: shown when asking, and under --yes unless status=none.
  # The answer is read as one blocking call: a press at the prompt is exit 4.
  var typed = none(string)
  if a.yes:
    if promptToStderr(a.yes, a.status): io.show(promptText(c, consoleWidthOr(sErr, 80)))
  else:
    io.show(promptText(c, consoleWidthOr(sErr, 80)))
    let read = blockingStep(stop, a.dst, io.read(stop))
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
                 req: PlanRequest; pol: CopyPolicy; tr: Tracer; stop: StopSignal;
                 phase: var Phase): int =
  ## A disk or volume target: guard, confirm, then the write session
  ## (devicewrite.nim), which opens, pins, plans, locks, copies, flushes and
  ## releases, and traces its own open and xfer lines. conv=excl is a usage
  ## refusal, as GNU dd's EEXIST is; conv=nocreat, conv=notrunc and oflag=direct
  ## have no effect on a device (it exists, it cannot be truncated, and it is
  ## always unbuffered).
  let ops = spelled(a.src, a.dst)
  if pol.disposition == tdCreateNew:
    return usageFail("conv=excl: the target exists (a device cannot be created): " & a.dst)
  let confirmed = confirmDevice(a, probed, kind, srcEnd, req, tr, stop)
  if confirmed.isErr: return int(confirmed.error)
  if stop.stopped: return stoppedBeforeCopy(a.dst, false)
  let src = srcEnd.endpoint
  let sw = skipWarning("skip=" & $a.skipGiven, a.src, req.srcOff, src.geo.length,
                       a.status == some(stNone))
  if sw.isSome: emit(sErr, sw.get & "\n")

  var r = startRunning()
  # The session's own blocking calls are its cancellable regions, and it advances
  # `phase` to phDuringCopy when its copy begins (step 7), not before.
  let fin = writeSession(confirmed.get, a.dst, pol.writeThrough, req, srcEnd,
                         observer(addr r, a), stop, tr, a.status, phase,
                         alloc = allocatorFor(a.dst))
  emit(sErr, r.prog.finish())
  if fin.isErr:
    # A setback before the copy: nothing was written, and `phase` still says so.
    # A stop inside the session (a pin read, a lock wait, between its steps) is
    # the pre-copy stop.
    if fin.error.kind == sbStopped: return stoppedBeforeCopy(a.dst, false)
    var failure = fin.error
    if failure.kind == sbFailed: failure.err = withWriteHint(failure.err, true, true)
    return report(failure, rDst, ops)
  # An ok session set `phase` to phAfterDeviceCopy itself, the moment the copy returned.
  let f = fin.get
  if f.flush.isSome: complain(f.flush.get, a.dst)
  if f.updateFailed.isSome:      # a fault, like the flush error: under every status=
    say(sErr, "windd: " & updateFailedLine(confirmed.get.clearance.disk.number, f.updateFailed.get,
                                           writtenAndFlushed(f)))
  reportCopy(a, f.outcome, f.flush, true, bufferedNotice(src.facts), r)

proc runCopy(a: CopyOperands; phase: var Phase): int =
  let tr = tracerFromEnv()      # WINDD_TRACE is read here, once
  defer: tr.close()
  let pol = a.policy
  let req = toPlanRequest(a)
  let ops = spelled(a.src, a.dst)

  # Resolve spellings.
  let ss = resolveOperand(a.src, rSrc)
  if ss.isErr: return usageFail(render(ss.error, ops))
  let ds = resolveOperand(a.dst, rDst)
  if ds.isErr: return usageFail(render(ds.error, ops))
  # The pre-copy phase is the one place a Ctrl+C aborts a blocked call, one
  # call at a time (see blockingStep). A stop that lands after the last call
  # is seen here, before the target is truncated or the first byte moves.
  let stop = stopSignal()       # the run's one stop signal
  let adm = admitOperands(a, ss.get, ds.get, tr, stop)
  if adm.isErr: return int(adm.error)
  let src = openSourceStep(a, adm.get, ss.get, pol, tr, stop)
  if src.isErr: return int(src.error)
  case adm.get.route.kind
  of dsDisk:
    writeDevice(a, adm.get.probed, tkDisk, src.get, req, pol, tr, stop, phase)
  of dsVolume:
    writeDevice(a, adm.get.probed, tkVolume, src.get, req, pol, tr, stop, phase)
  of dsNull, dsFile:
    let dst = openTargetStep(a, adm.get, ds.get, pol, src.get, tr, stop)
    if dst.isErr: return int(dst.error)
    if stop.stopped: return stoppedBeforeCopy(a.dst, dst.get.endpoint.facts.created)
    copyToFile(a, req, pol, src.get, dst.get, tr, stop, phase)

proc runCli*(args: seq[string]; phase: var Phase;
             installStop: proc (): Result[void, Cause] = installInterrupt): int =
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
    let disks = enumerate()
    if disks.isErr:
      say(sErr, "windd: " & $disks.error)
      return exitCode(ecOpen)
    # Partial information is still the answer: a disk or volume that could not
    # be read is listed with its reason (see inventory.nim), so the exit is 0.
    let inv = disks.get
    # RFC-0002 s2b: the facts are read once, traced, and judged for each disk
    # (no source, no flags), so the GUARD column and a refusal read one verdict.
    let sys = readSystemFacts()
    tracerFromEnv().emit TraceEvent(kind: teSystem, facts: sys)
    var words: seq[string] = @[]
    for d in inv.disks:
      words.add guardWord[verdict(d, inv.unmapped, sys, GuardFlags()).kind]
    emit(sOut, render(inv.disks, consoleWidthOr(sOut, 120), words, inv.unmapped,
                      inv.unreadable))
    exitCode(ecOk)
  of aCopy:
    phase = phBeforeCopy
    let installed = installStop()
    if installed.isErr:
      # A run that cannot be stopped does not start: nothing has been touched.
      say(sErr, "windd: " & stepFailed("cannot set up Ctrl+C handling", installed.error))
      return exitCode(ecOpen)
    runCopy(a.copy, phase)
