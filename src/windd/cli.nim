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

proc complain(e: WinddError; spelling: string) =
  ## The only place an error becomes text. The adapter that raised the error
  ## stamped the role (the one authority for it); the caller knows what the
  ## user typed for that side and supplies it when the adapter did not.
  ## An operation the stop request aborted is not a failure: it says so.
  var v = e
  if v.endpoint.len == 0: v.endpoint = spelling
  if abortedByStop(v, stopSignal().stopped):
    say(sErr, "windd: " & interruptedText(v))
  else:
    say(sErr, "windd: " & $v)

proc report(e: WinddError; spelling: string): int =
  ## Print an error and return the exit code of its class (an abort the stop
  ## request caused is exit 4, here and at the end of the copy alike).
  complain(e, spelling)
  exitCode(failureClass(e, stopSignal().stopped))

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

type Opened = object
  ep: Endpoint
  notice: string    # the buffered notice, one line, when the endpoint is buffered (s19)

proc probeTraced(tr: Tracer; spec: EndpointSpec; role: Role): Result[Probed, WinddError] =
  ## The one probe of an operand, with its trace line.
  result = probe(spec.path, role)
  if result.isOk: tr.traceProbe(role, result.get)

proc fileOpened(f: Win32File): Opened =
  Opened(ep: decorate(f), notice: if f.buffered:
                          bufferedNotice(f.role, f.spelling, f.bufferedWhy) & "\n"
                        else: "")

proc openSource(route: Route; spec: EndpointSpec; probed: Probed;
                pol: PolicyBits): Result[Opened, int] =
  ## Ok, or the exit code of the failure, already reported.
  case route
  of rtDevice:
    let d = openDevice(spec.path, spec.spelling, spec.hint, probed.deviceType,
                       stopSignal())
    if d.isErr: return err(report(d.error, spec.spelling))
    ok(Opened(ep: d.get))
  of rtFile:
    let f = openFile(spec.path, spec.spelling, rSrc, allowFallback = not pol.srcDirect, hooks = fileHooks())
    if f.isErr: return err(report(f.error, spec.spelling))
    ok(fileOpened(f.get))
  of rtNull:
    raiseAssert "admit never routes a source to nul"

proc openTarget(route: Route; spec: EndpointSpec; probed: Probed; pol: PolicyBits;
                src: Endpoint): Result[Opened, int] =
  case route
  of rtNull:
    # nul has no length and no sectors; take the source's unit, at least 512.
    ok(Opened(ep: newNullEndpoint(max(src.geo.unit, 512), spec.spelling)))
  of rtFile:
    let disp = if pol.excl: tdCreateNew elif pol.nocreat: tdExisting else: tdAlways
    let f = openFile(spec.path, spec.spelling, rDst, probed.id, disp, pol.writeThrough,
                     allowFallback = not pol.dstDirect, hooks = fileHooks())
    if f.isErr: return err(report(f.error, spec.spelling))
    ok(fileOpened(f.get))
  of rtDevice:
    raiseAssert "admit never routes a target to a device"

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
  let early = spellingRefusal(rDst, a.dst, ds.get.hint)
  if early.isSome:
    # disk:N and vol:X are devices by their spelling. Still probe the object,
    # with zero access, so the trace records what the target really is; a
    # failed probe changes nothing, the refusal stands.
    discard probeTraced(tr, ds.get, rDst)
    return usageFail(early.get.msg)

  # Probe and admit each side, before anything is opened for I/O.
  let sp = probeTraced(tr, ss.get, rSrc)
  if sp.isErr: return reportProbe(sp.error, ss.get)
  let srcRoute = admit(rSrc, a.src, ss.get.hint, sp.get.kind)
  if srcRoute.isErr: return usageFail(srcRoute.error.msg)
  let dp = probeTraced(tr, ds.get, rDst)
  if dp.isErr: return reportProbe(dp.error, ds.get)
  let dstRoute = admit(rDst, a.dst, ds.get.hint, dp.get.kind)
  if dstRoute.isErr: return usageFail(dstRoute.error.msg)

  # Open. The source line is traced as soon as the source is open, so a target
  # that fails to open keeps it.
  let so = openSource(srcRoute.get, ss.get, sp.get, pol)
  if so.isErr: return so.error
  let src = so.get.ep
  tr.traceOpen(src)
  let to = openTarget(dstRoute.get, ds.get, dp.get, pol, src)
  if to.isErr: return to.error
  # Traced before any refusal below, so a refused copy still shows where each
  # side's identity came from.
  let dst = to.get.ep
  tr.traceOpen(dst)
  let notices = so.get.notice & to.get.notice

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
  let stopNow = stopSignal()
  let outcome = copy(p.get, src, dst, obs, stopNow, allocatorFor(a.dst))
  emit(sErr, prog.finish())

  # Report.
  if outcome.error.isSome:
    let oe = outcome.error.get
    complain(oe, if oe.role == rSrc: a.src else: a.dst)
  var flushFailed = false
  var flushAborted = false      # the stop request aborted the flush: an interrupt
  if pol.flush:
    # conv=fsync and conv=fdatasync: one FlushFileBuffers, after the final EOF,
    # whatever the copy's status (GNU runs synchronize_output after dd_copy).
    # Traced here, and only once it has succeeded: the CLI owns every trace line.
    let fl = dst.flush()
    if fl.isErr:
      complain(fl.error, a.dst)
      flushAborted = abortedByStop(fl.error, stopNow.stopped)
      flushFailed = not flushAborted
    else:
      tr.traceFlush(rDst)
  # Interrupted: the engine has already finalised EOF by the final-length rule;
  # a failure above (exit 3) wins over the interrupt.
  let code = exitCode(copyClass(outcome.error, outcome.stopped or flushAborted,
                                flushFailed, stopNow.stopped))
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
