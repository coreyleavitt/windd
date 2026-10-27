## The only module that prints: argv in, messages out, an exit code back to
## the entry point. The operand grammar itself is operands.nim's; which opener
## an operand gets, or why none, is admit.nim's; every exit number is
## errors.exitCode's.

import std/[monotimes, options, os, strutils, times]
import errors, win32io
import admit, alignedbuf, engine, endpoint, help, interrupt, inventory, memendpoint, nobuf, operands, output, plan, probe, progress,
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
  var v = e
  if v.endpoint.len == 0: v.endpoint = spelling
  say(sErr, "windd: " & $v)

proc report(e: WinddError; spelling: string): int =
  ## Print an error and return the exit code of its class.
  complain(e, spelling)
  exitCode(failureClass(e))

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

proc deviceHint(h: Hint): DeviceKind =
  case h
  of hkDisk: dkDisk
  of hkVolume: dkVolume
  of hkPath: dkUnknown

type Opened = object
  ep: Endpoint
  line: string      # the `open` trace line
  notice: string    # the buffered notice, one line, when the endpoint is buffered (s19)

proc probeTraced(spec: EndpointSpec; role: Role): Result[Probed, WinddError] =
  ## The one probe of an operand, with its trace line.
  result = probe(spec.path, role)
  if result.isOk: trace(probeLine(role, result.get))

proc openSource(route: Route; spec: EndpointSpec; probed: Probed;
                pol: PolicyBits): Result[Opened, int] =
  ## Ok, or the exit code of the failure, already reported.
  case route
  of rtDevice:
    let d = openDevice(spec.path, spec.spelling, deviceHint(spec.hint), probed.deviceType)
    if d.isErr: return err(report(d.error, spec.spelling))
    ok(Opened(ep: d.get,
              line: openLine(rSrc, spec.spelling, kindName(d.get.kind), d.get.geo.unit,
                             d.get.geo.maxTransfer, d.get.mode, d.get.attrs,
                             evidence = $d.get.evidence)))
  of rtFile:
    let f = openFile(spec.path, spec.spelling, rSrc, allowFallback = not pol.srcDirect)
    if f.isErr: return err(report(f.error, spec.spelling))
    ok(Opened(ep: f.get,
              line: openLine(rSrc, spec.spelling, "file", f.get.geo.unit,
                             f.get.geo.maxTransfer, f.get.mode, f.get.attrs,
                             f.get.geo.identity, f.get.buffered),
              notice: if f.get.buffered:
                        bufferedNotice(rSrc, spec.spelling, f.get.bufferedWhy) & "\n"
                      else: ""))
  of rtNull:
    raiseAssert "admit never routes a source to nul"

proc openTarget(route: Route; spec: EndpointSpec; probed: Probed; pol: PolicyBits;
                src: Endpoint): Result[Opened, int] =
  case route
  of rtNull:
    # nul has no length and no sectors; take the source's unit, at least 512.
    let n = newNullEndpoint(max(src.geo.unit, 512))
    ok(Opened(ep: n, line: openLine(rDst, spec.spelling, "null", n.geo.unit,
                                    n.geo.maxTransfer, 0, 0)))
  of rtFile:
    let disp = if pol.excl: tdCreateNew elif pol.nocreat: tdExisting else: tdAlways
    let f = openFile(spec.path, spec.spelling, rDst, probed.id, disp, pol.writeThrough,
                     allowFallback = not pol.dstDirect)
    if f.isErr: return err(report(f.error, spec.spelling))
    ok(Opened(ep: f.get,
              line: openLine(rDst, spec.spelling, "file", f.get.geo.unit,
                             f.get.geo.maxTransfer, f.get.mode, f.get.attrs,
                             f.get.geo.identity, f.get.buffered),
              notice: if f.get.buffered:
                        bufferedNotice(rDst, spec.spelling, f.get.bufferedWhy) & "\n"
                      else: ""))
  of rtDevice:
    raiseAssert "admit never routes a target to a device"

proc runCopy(a: Operands): int =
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
    discard probeTraced(ds.get, rDst)
    return usageFail(early.get.msg)

  # Probe and admit each side, before anything is opened for I/O.
  let sp = probeTraced(ss.get, rSrc)
  if sp.isErr: return reportProbe(sp.error, ss.get)
  let srcRoute = admit(rSrc, a.src, ss.get.hint, sp.get.kind)
  if srcRoute.isErr: return usageFail(srcRoute.error.msg)
  let dp = probeTraced(ds.get, rDst)
  if dp.isErr: return reportProbe(dp.error, ds.get)
  let dstRoute = admit(rDst, a.dst, ds.get.hint, dp.get.kind)
  if dstRoute.isErr: return usageFail(dstRoute.error.msg)

  # Open. The source line is traced as soon as the source is open, so a target
  # that fails to open keeps it.
  let so = openSource(srcRoute.get, ss.get, sp.get, pol)
  if so.isErr: return so.error
  trace(so.get.line)
  let src = so.get.ep
  let to = openTarget(dstRoute.get, ds.get, dp.get, pol, src)
  if to.isErr: return to.error
  # Traced before any refusal below, so a refused copy still shows where each
  # side's identity came from.
  trace(to.get.line)
  let dst = to.get.ep
  let notices = so.get.notice & to.get.notice

  # A file whose identity cannot be established cannot be checked against the
  # other side, and an unverifiable same-file check must not silently pass.
  if sp.get.kind != okStorageDevice and src.geo.identity.isNone:
    return usageFail("the source's identity could not be established, so the " &
                     "same-file check cannot run: " & a.src)
  if dp.get.kind != okNull and dst.geo.identity.isNone:
    return usageFail("the target's identity could not be established, so the " &
                     "same-file check cannot run: " & a.dst)

  # Plan.
  let p = plan(reqResult.get, src.geo, dst.geo)
  if p.isErr: return usageFail(p.error.msg)
  trace(xferLine(p.get.transfer))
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
    obs = proc (dstOff: int64; len: int) =
      seen += len
      emit(sErr, prog.tick(seen, getMonoTime() - started, width))
  var alloc: BufAlloc = newAlignedBuf
  when defined(winddNobufSeam):
    # Test-build seam (with win32file's markers): ".allocfail." in the target
    # spelling makes the transfer buffers fail as VirtualAlloc does under a
    # commit limit, ERROR_NOT_ENOUGH_MEMORY (8).
    if ".allocfail." in a.dst:
      alloc = proc (size: int): AllocResult = AllocResult.err(8'u32)
  let outcome = copy(p.get, src, dst, obs, addr stopFlag, alloc)
  emit(sErr, prog.finish())

  # Report.
  if outcome.error.isSome:
    let oe = outcome.error.get
    complain(oe, if oe.role == rSrc: a.src else: a.dst)
  var flushFailed = false
  if pol.flush:
    # conv=fsync and conv=fdatasync: one FlushFileBuffers, after the final EOF,
    # whatever the copy's status (GNU runs synchronize_output after dd_copy).
    # The endpoint traces the flush once it has succeeded.
    let fl = dst.flush()
    if fl.isErr:
      complain(fl.error, a.dst)
      flushFailed = true
  # Interrupted: the engine has already finalised EOF by the final-length rule;
  # a failure above (exit 3) wins over the interrupt.
  let code = exitCode(copyClass(outcome.error, outcome.stopped, flushFailed))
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
