## The only module that prints: argv in, messages out, an exit code back to
## the entry point. The operand grammar itself is operands.nim's.

import std/[monotimes, options, os, strutils, times]
import errors, win32io
import alignedbuf, engine, endpoint, help, interrupt, inventory, memendpoint, nobuf, operands, output, plan, probe, progress,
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

proc complainProbe(e: WinddError; spec: EndpointSpec) =
  ## A failed zero-access probe: there is no handle to ask what the endpoint
  ## is, so the spelling decides whether access denied carries the elevation
  ## hint (a Mount-DiskImage volume refuses the probe itself).
  var v = e
  if wantsElevationHint(v.code, isDeviceEndpoint(spec), processIsElevated):
    v.hint = elevationHint
  complain(v, spec.spelling)

proc fail(msg: string): int =
  say(sErr, "windd: " & msg)
  result = 1

proc runCli*(args: seq[string]): int =
  let parsed = parse(args)
  if parsed.isErr:
    let e = parsed.error
    # One write, so the message and the synopsis reach a pipe together.
    var text = if e.msg.len > 0: "windd: " & e.msg & "\n" else: ""
    if e.showUsage: text.add usageSynopsis & "\n"
    emit(sErr, text)
    return 1
  let a = parsed.get
  case a.action
  of aVersion:
    say(sOut, "windd " & winddVersion)
    return 0
  of aHelp:
    emit(sOut, helpText)
    return 0
  of aList:
    let disks = enumerate()
    if disks.isErr:
      say(sErr, "windd: " & $disks.error)
      return 2
    # Partial information is still the answer: a disk or volume that could not
    # be read is listed with its reason (see inventory.nim), so the exit is 0.
    let inv = disks.get
    emit(sOut, render(inv.disks, consoleWidthOr(sOut, 120), inv.unmapped,
                      inv.unreadable))
    return 0
  of aCopy: discard
  let pol = policy(a)
  let reqResult = toPlanRequest(a)
  if reqResult.isErr: return fail(reqResult.error.msg)
  let ss = classify(a.src)
  if ss.isErr: return fail(ss.error.msg)
  let ds = classify(a.dst)
  if ds.isErr: return fail(ds.error.msg)
  if ds.get.hint != hkPath:
    # disk:N and vol:X are devices by their spelling. Still probe the object,
    # with zero access, so the trace records what the target really is; a
    # failed probe changes nothing, the refusal stands.
    let early = probe(ds.get.path, rDst)
    if early.isOk: trace(probeLine(rDst, early.get))
    return fail("device targets are not supported (planned: RFC-0002, safe device writes): " &
                a.dst)

  # Classify what each path opens as, before anything is opened for I/O.
  let sp = probe(ss.get.path, rSrc)
  if sp.isErr:
    complainProbe(sp.error, ss.get)
    return 2
  trace(probeLine(rSrc, sp.get))
  case sp.get.kind
  of okFile, okAbsent: discard    # an absent source fails to open, exit 2
  of okStorageDevice: discard     # opened below as a read-only device
  of okNull:
    return fail("nul is not a source: " & a.src)
  of okDirectory:
    return fail("source is a directory: " & a.src)
  of okPipe, okCharDevice:
    return fail("pipes and character devices are not supported " &
                "(planned: RFC-0006, streams): " & a.src)

  let dp = probe(ds.get.path, rDst)
  if dp.isErr:
    complainProbe(dp.error, ds.get)
    return 2
  trace(probeLine(rDst, dp.get))
  case dp.get.kind
  of okFile, okAbsent, okNull: discard
  of okStorageDevice:
    return fail("device targets are not supported (planned: RFC-0002, safe device writes): " &
                a.dst)
  of okPipe, okCharDevice:
    return fail("pipes and character devices are not supported " &
                "(planned: RFC-0006, streams): " & a.dst)
  of okDirectory:
    return fail("target is a directory: " & a.dst)

  var src: Endpoint
  var srcOpen: string
  var notices = ""      # one line per endpoint opened buffered (s19)
  if sp.get.kind == okStorageDevice:
    let hint = case ss.get.hint
      of hkDisk: dkDisk
      of hkVolume: dkVolume
      of hkPath: dkUnknown
    let d = openDevice(ss.get.path, a.src, hint, sp.get.deviceType)
    if d.isErr:
      complain(d.error, a.src)
      return 2
    src = d.get
    srcOpen = openLine(rSrc, a.src, kindName(d.get.kind), d.get.geo.unit,
                       d.get.geo.maxTransfer, d.get.mode, d.get.attrs,
                       evidence = $d.get.evidence)
  else:
    let f = openFile(ss.get.path, a.src, rSrc, allowFallback = not pol.srcDirect)
    if f.isErr:
      complain(f.error, a.src)
      return 2
    src = f.get
    srcOpen = openLine(rSrc, a.src, "file", f.get.geo.unit, f.get.geo.maxTransfer,
                       f.get.mode, f.get.attrs, f.get.geo.identity, f.get.buffered)
    if f.get.buffered: notices.add bufferedNotice(rSrc, a.src, f.get.bufferedWhy) & "\n"
  # As soon as the source is open, so a target that fails to open keeps it.
  trace(srcOpen)
  var dst: Endpoint
  var dstOpen: string
  if dp.get.kind == okNull:
    # nul has no length and no sectors; take the source's unit, at least 512.
    dst = newNullEndpoint(max(src.geo.unit, 512))
    dstOpen = openLine(rDst, a.dst, "null", dst.geo.unit, dst.geo.maxTransfer, 0, 0)
  else:
    let disp = if pol.excl: tdCreateNew elif pol.nocreat: tdExisting else: tdAlways
    let f = openFile(ds.get.path, a.dst, rDst, dp.get.id, disp, pol.writeThrough,
                     allowFallback = not pol.dstDirect)
    if f.isErr:
      if f.error.msg == targetChangedMsg:
        return fail(targetChangedMsg & ": " & a.dst)
      complain(f.error, a.dst)
      return 2
    dst = f.get
    dstOpen = openLine(rDst, a.dst, "file", f.get.geo.unit, f.get.geo.maxTransfer,
                       f.get.mode, f.get.attrs, f.get.geo.identity, f.get.buffered)
    if f.get.buffered: notices.add bufferedNotice(rDst, a.dst, f.get.bufferedWhy) & "\n"

  # Traced before any refusal below, so a refused copy still shows where each
  # side's identity came from.
  trace(dstOpen)

  # A file whose identity cannot be established cannot be checked against the
  # other side, and an unverifiable same-file check must not silently pass.
  if sp.get.kind != okStorageDevice and src.geo.identity.isNone:
    return fail("the source's identity could not be established, so the " &
                "same-file check cannot run: " & a.src)
  if dp.get.kind != okNull and dst.geo.identity.isNone:
    return fail("the target's identity could not be established, so the " &
                "same-file check cannot run: " & a.dst)

  let p = plan(reqResult.get, src.geo, dst.geo)
  if p.isErr:
    return fail(p.error.msg)

  trace(xferLine(p.get.transfer))
  let sw = skipWarning("skip=" & $a.skip, a.src, reqResult.get.srcOff, src.geo.length,
                       a.status == stNone)
  if sw.isSome: emit(sErr, sw.get & "\n")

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
  let code = exitCode(outcome.error, outcome.stopped, flushFailed)
  # GNU prints the statistics after a mid-copy error too, after the message.
  if a.status != stNone: emit(sErr, notices)
  emit(sErr, render(outcome, int(a.ibs), int(a.obs), getMonoTime() - started, a.status))
  code
