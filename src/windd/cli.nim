## The only module that prints: argv in, messages out, an exit code back to
## the entry point. The operand grammar itself is operands.nim's; which opener
## an operand gets, or why none, is admit.nim's; every exit number is
## errors.exitCode's.

import std/[monotimes, options, os, strutils, times]
import errors, win32error
import admit, engine, endpoint, help, interrupt, inventory, nobuf, nullendpoint, operands, output, plan, probe, progress, seam, stop,
       spelling, summary, trace, version, win32device, win32file, win32inventory

proc progressInterval(): Duration =
  ## One second, as GNU; WINDD_PROGRESS_INTERVAL_MS overrides it so a fast
  ## copy can be observed. Anything that is not a positive integer is ignored.
  var ms = 1000
  try: ms = parseInt(getEnv("WINDD_PROGRESS_INTERVAL_MS", "1000"))
  except ValueError: discard
  initDuration(milliseconds = if ms > 0: ms else: 1000)

proc complain(e: WinddError; spelling: string; note = "") =
  ## The only place an error becomes text. The adapter that raised the error
  ## stamped the role (the one authority for it); the caller knows what the
  ## user typed for that side and supplies it when the adapter did not.
  ## A stop is not a failure: its error value renders as the interrupt.
  ## `note` is appended to the message.
  var v = e
  if v.endpoint.len == 0: v.endpoint = spelling
  say(sErr, "windd: " & $v & note)

proc report(e: WinddError; spelling: string): int =
  ## Print an error and return the exit code of its class.
  complain(e, spelling)
  exitCode(failureClass(e))

proc emptyTargetNote(target: string): string =
  "; the empty target " & target & " was created"

proc reportTargetOpen(f: OpenError; spelling: string): int =
  ## A failed target open. One that a stop aborted after the open had created
  ## the file says the file is there, empty.
  complain(f.err, spelling,
           if f.created and f.err.kind == ekStopped: emptyTargetNote(spelling) else: "")
  exitCode(failureClass(f.err))

proc reportProbe(e: WinddError; spec: EndpointSpec): int =
  ## A failed zero-access probe: there is no handle to ask what the endpoint
  ## is, so the spelling decides whether access denied carries the elevation
  ## hint (a Mount-DiskImage volume refuses the probe itself).
  var v = e
  if wantsElevationHint(v.code, isDeviceEndpoint(spec), processIsElevated):
    v.hint = elevationHint
  report(v, spec.spelling)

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
  ## proc returning Result[_, int]. A step not made created nothing.
  if stop.stopped: return err(stoppedBeforeCopy(target, false))
  withCancellable(call)

proc tracedProbe(tr: Tracer; role: Role; r: Result[Probed, WinddError]
                ): Result[Probed, WinddError] =
  ## The probe's trace line, written after its region has closed.
  if r.isOk: tr.traceProbe(role, r.get)
  r

proc openSource(route: SrcRoute; spec: EndpointSpec; probed: Probed;
                pol: PolicyBits; stop: StopSignal): Result[Endpoint, WinddError] =
  ## The blocking call only; the caller reports.
  case route
  of srDevice:
    let d = openDevice(spec.path, spec.spelling, spec.hint, probed.deviceType, stop)
    if d.isErr: return err(d.error)
    ok(Endpoint(d.get))
  of srFile:
    let f = openSourceFile(spec.path, spec.spelling, allowFallback = not pol.srcDirect,
                           hooks = fileHooks(), stop = stop)
    if f.isErr: return err(f.error)
    ok(decorate(f.get))

proc openTarget(route: DstRoute; spec: EndpointSpec; probed: Probed; pol: PolicyBits;
                src: Endpoint; stop: StopSignal): Result[Endpoint, OpenError] =
  ## The blocking call only; the caller reports.
  case route
  of dsNull:
    # nul has no length and no sectors; take the source's unit, at least 512.
    ok(Endpoint(newNullEndpoint(max(src.geo.unit, 512), spec.spelling)))
  of dsFile:
    let disp = if pol.excl: tdCreateNew elif pol.nocreat: tdExisting else: tdAlways
    # A probed file with no identity is refused here, before any open.
    let pin = targetPin(probed)
    if pin.isErr: return err(OpenError(err: pin.error))
    let f = openTargetFile(spec.path, spec.spelling, pin.get, disp, pol.writeThrough,
                           allowFallback = not pol.dstDirect, hooks = fileHooks(),
                           stop = stop)
    if f.isErr: return err(f.error)
    ok(decorate(f.get))

type Opened = object
  src, dst: Endpoint
  created: bool    ## the target did not exist and the open created it

proc openOperands(a: Operands; ss, ds: EndpointSpec; pol: PolicyBits;
                  tr: Tracer; stop: StopSignal): Result[Opened, int] =
  ## The pre-copy phase: probe, admit and open both operands. Each blocking
  ## call is its own cancellable region (`blockingStep`: a stop aborts it, and
  ## is checked before it); reports, usage failures and trace lines run
  ## outside any region. err carries the exit code, the failure already
  ## reported.
  if refusedBySpelling(ds.hint):
    # disk:N and vol:X are refused before the source is probed (a device
    # target is reported ahead of any source problem). Still probe the object,
    # with zero access, so the trace records what the target really is; a
    # failed probe changes nothing, the refusal stands.
    let dp = tracedProbe(tr, rDst, blockingStep(stop, a.dst, probe(ds.path, rDst, stop)))
    let refused = admitTarget(a.dst, ds.hint,
                              if dp.isOk: some(dp.get.kind) else: none(ObjectKind))
    return err(usageFail(refused.error.msg))

  # Probe and admit each side, before anything is opened for I/O.
  let sp = tracedProbe(tr, rSrc, blockingStep(stop, a.dst, probe(ss.path, rSrc, stop)))
  if sp.isErr: return err(reportProbe(sp.error, ss))
  let srcRoute = admitSource(a.src, sp.get.kind)
  if srcRoute.isErr: return err(usageFail(srcRoute.error.msg))
  let dp = tracedProbe(tr, rDst, blockingStep(stop, a.dst, probe(ds.path, rDst, stop)))
  if dp.isErr: return err(reportProbe(dp.error, ds))
  let dstRoute = admitTarget(a.dst, ds.hint, some(dp.get.kind))
  if dstRoute.isErr: return err(usageFail(dstRoute.error.msg))

  # Open. The source line is traced as soon as the source is open, so a target
  # that fails to open keeps it.
  let so = blockingStep(stop, a.dst, openSource(srcRoute.get, ss, sp.get, pol, stop))
  if so.isErr: return err(report(so.error, ss.spelling))
  let src = so.get
  tr.traceOpen(src)
  let to = blockingStep(stop, a.dst,
                        openTarget(dstRoute.get, ds, dp.get, pol, src, stop))
  if to.isErr: return err(reportTargetOpen(to.error, ds.spelling))
  # Traced before any refusal below, so a refused copy still shows where each
  # side's identity came from.
  let dst = to.get
  tr.traceOpen(dst)
  ok(Opened(src: src, dst: dst, created: dp.get.kind == okAbsent and dstRoute.get == dsFile))

proc runCopy(a: Operands): int =
  let tr = tracerFromEnv()      # WINDD_TRACE is read here, once
  defer: tr.close()
  let pol = policy(a)
  let reqResult = toPlanRequest(a)
  if reqResult.isErr: return usageFail(reqResult.error.msg)

  # Resolve spellings.
  let ss = classify(a.src)
  if ss.isErr: return usageFail(ss.error.msg)
  let ds = classify(a.dst)
  if ds.isErr: return usageFail(ds.error.msg)
  # The pre-copy phase is the one place a Ctrl+C aborts a blocked call, one
  # call at a time (see blockingStep). A stop that lands after the last call
  # is seen here, before the target is truncated or the first byte moves.
  let stop = stopSignal()       # the run's one stop signal
  let opened = openOperands(a, ss.get, ds.get, pol, tr, stop)
  if opened.isErr: return opened.error
  if stop.stopped: return stoppedBeforeCopy(a.dst, opened.get.created)
  let src = opened.get.src
  let dst = opened.get.dst
  let notices = bufferedNotice(src.facts) & bufferedNotice(dst.facts)

  # Plan. The planner makes every refusal: identity, capability, geometry,
  # same file and overlap.
  let p = plan(reqResult.get, src.info, dst.info)
  if p.isErr:
    let rf = p.error
    return usageFail(rf.msg & (if rf.role.isNone: ""
                               else: ": " & (if rf.role.get == rSrc: a.src else: a.dst)))
  tr.traceXfer(p.get.transfer)
  let sw = skipWarning("skip=" & $a.skip, a.src, reqResult.get.srcOff, src.geo.length,
                       a.status == stNone)
  if sw.isSome: emit(sErr, sw.get & "\n")

  # Copy.
  let started = getMonoTime()
  var prog = initProgress(progressInterval())
  var seen = 0'i64
  let width = consoleWidth(sErr)
  var obs: Observer
  if a.status == stProgress:
    obs = proc (dstOff: int64; payload: openArray[byte]) {.closure, raises: [], gcsafe.} =
      seen += payload.len
      emit(sErr, prog.tick(seen, getMonoTime() - started, width))
  let outcome = copy(p.get, src, dst, obs, stop, allocatorFor(a.dst))
  emit(sErr, prog.finish())

  # Report.
  if outcome.error.isSome:
    let oe = outcome.error.get
    complain(oe, if oe.role == rSrc: a.src else: a.dst)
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
      tr.traceFlush(rDst)
  # Interrupted: the engine has already finalised EOF by the final-length rule;
  # a failure above (exit 3) wins over the interrupt.
  let code = exitCode(copyClass(outcome.error, flushErr, outcome.stopped))
  # GNU prints the statistics after a mid-copy error too, after the message.
  if a.status != stNone: emit(sErr, notices)
  emit(sErr, render(outcome, int(a.ibs), int(a.obs), getMonoTime() - started, a.status))
  code

proc runCli*(args: seq[string]): int =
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
    emit(sOut, render(inv.disks, consoleWidthOr(sOut, 120), inv.unmapped,
                      inv.unreadable))
    exitCode(ecOk)
  of aCopy: runCopy(a)
