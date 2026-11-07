## The only module that prints: argv in, messages out, an exit code back to
## the entry point. The operand grammar itself is operands.nim's; which opener
## an operand gets, or why none, is admit.nim's; every exit number is
## errors.exitCode's.

include "warnings.inc"

import std/[monotimes, options, os]
import elevation, errors, setback, wide
import admit, engine, endpoint, guard, help, interrupt, inventory, nobuf, nullendpoint, operands, output, plan, probe, progress, seam, stop,
       refusal, spelling, summary, trace, tracewriter, version, win32device, win32file, win32inventory, win32system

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

type Reported = distinct int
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
  ## The blocking call only; the caller reports.
  case route.kind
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

type Opened = object
  src: Ended[rSrc]
  dst: Ended[rDst]
  created: bool    ## the open created the target (the endpoint's own fact, not the probe's guess)

proc openOperands(a: CopyOperands; ss, ds: OpenSpec; pol: CopyPolicy;
                  tr: Tracer; stop: StopSignal): Result[Opened, Reported] =
  ## The pre-copy phase: probe, admit and open both operands. Each blocking
  ## call is its own cancellable region (`blockingStep`: a stop aborts it, and
  ## is checked before it); reports, usage failures and trace lines run
  ## outside any region. err carries the exit code, the failure already
  ## reported.
  let ops = spelled(a.src, a.dst)
  if refusedBySpelling(ds.spec.kind):
    # disk:N and vol:X are refused before the source is probed (a device
    # target is reported ahead of any source problem). Still probe the object,
    # with zero access, so the trace records what the target really is; a
    # failed probe changes nothing, the refusal stands. The refusal is decided
    # by the spelling alone, so it is also what a stop ends with, whenever the
    # press lands (before the probe, which is then not made, or during it):
    # always exit 1, never 4. The probe is only the trace's.
    if not stop.stopped:
      discard tracedProbe(tr, rDst, cancellable(stop, probe(ds.path, rDst, stop)))
    return err(halt(usageFail(render(deviceTargetRefusal(), ops))))

  # Probe and admit each side, before anything is opened for I/O.
  let sp = tracedProbe(tr, rSrc, blockingStep(stop, a.dst, probe(ss.path, rSrc, stop)))
  if sp.isErr: return err(halt(reportProbe(sp.error, rSrc, ss, ops)))
  let srcRoute = admitSource(sp.get.kind)
  if srcRoute.isErr: return err(halt(usageFail(render(srcRoute.error, ops))))
  let dp = tracedProbe(tr, rDst, blockingStep(stop, a.dst, probe(ds.path, rDst, stop)))
  if dp.isErr: return err(halt(reportProbe(dp.error, rDst, ds, ops)))
  let dstRoute = admitTarget(dp.get)
  if dstRoute.isErr: return err(halt(usageFail(render(dstRoute.error, ops))))

  # Open. The source line is traced as soon as the source is open, so a target
  # that fails to open keeps it.
  let so = blockingStep(stop, a.dst, openSource(srcRoute.get, ss, sp.get, pol, stop))
  if so.isErr: return err(halt(report(so.error, rSrc, ops)))
  let src = so.get
  tr.emit TraceEvent(kind: teOpen, info: src.endpoint.facts)
  let to = blockingStep(stop, a.dst,
                        openTarget(dstRoute.get, ds, pol, src, stop))
  if to.isErr: return err(halt(reportTargetOpen(to.error, ops)))
  # Traced before any refusal below, so a refused copy still shows where each
  # side's identity came from.
  let dst = to.get
  tr.emit TraceEvent(kind: teOpen, info: dst.endpoint.facts)
  ok(Opened(src: src, dst: dst, created: dst.endpoint.facts.created))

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
  let opened = openOperands(a, ss.get, ds.get, pol, tr, stop)
  if opened.isErr: return int(opened.error)
  if stop.stopped: return stoppedBeforeCopy(a.dst, opened.get.created)
  let srcEnd = opened.get.src
  let dstEnd = opened.get.dst
  let src = srcEnd.endpoint
  let dst = dstEnd.endpoint
  let notices = bufferedNotice(src.facts) & bufferedNotice(dst.facts)

  # Plan. The planner makes every refusal: identity, capability, geometry,
  # same file and overlap.
  let p = plan(req, src.info, dst.info)
  if p.isErr:
    return usageFail(render(p.error, ops, opened.get.created))
  tr.emit TraceEvent(kind: teXfer, size: p.get.transfer)
  let sw = skipWarning("skip=" & $a.skipGiven, a.src, req.srcOff, src.geo.length,
                       a.status == some(stNone))
  if sw.isSome: emit(sErr, sw.get & "\n")

  # Copy.
  let started = getMonoTime()
  var prog = initProgress(intervalFromMs(getEnv(progressIntervalEnv)))
  var seen = 0'i64
  let width = consoleWidth(sErr)
  var obs: Observer
  if a.status == some(stProgress):
    obs = proc (dstOff: Pos[rDst]; payload: openArray[byte]) {.closure, raises: [], gcsafe.} =
      seen += payload.len
      emit(sErr, prog.tick(seen, getMonoTime() - started, width))
  phase = phDuringCopy
  let outcome = copy(p.get, srcEnd, dstEnd, obs, stop, allocatorFor(a.dst))
  phase = phAfterCopy
  emit(sErr, prog.finish())

  # Report.
  case outcome.ending.kind
  of ekFailed:
    let oe = outcome.ending.error
    complain(oe, if oe.role == rSrc: a.src else: a.dst)
  of ekEnded, ekStopped: discard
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
  # Interrupted: the engine has already finalised EOF by the final-length rule;
  # a failure above (exit 3) wins over the interrupt.
  let code = exitCode(copyClass(outcome.ending, flushErr))
  # GNU prints the statistics after a mid-copy error too, after the message.
  if a.status != some(stNone): emit(sErr, notices)
  emit(sErr, render(outcome, int(a.ibs), int(a.obs), getMonoTime() - started, a.status))
  code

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
