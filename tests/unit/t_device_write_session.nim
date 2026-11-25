## RFC-0002 s8b gate: the device write session over an in-memory disk, a fake
## `DeviceOpener` and a fake `LockPort` (the s7b test's, with scratch-file
## handles). Every path asserts the exact call order, the trace lines and that
## the handle is closed exactly once; the table at the end runs "fail at step k"
## for every step and checks the finally against the module doc's table.

import std/[monotimes, options, os, sequtils, strutils, tables, times, unittest]
import vendor/results
import windd/[alignedbuf, cli, nullendpoint, shape, devicewrite, devquery, endpoint, engine, errors, guard, holderwords, inventory, printable, lockplan,
              openinfo, openplan, operands, plan, refusal, setback, stop, tracewriter, units, wide, win32,
              win32error, win32lock, win32own]
import ../support/[confirmed, completions, memendpoint, scratch, shapes, teststop, trace_parse]

{.push raises: [].}  # the fakes only; the suites below may raise

const
  volA = confirmedVolume              # \\?\Volume{a}\ : the confirmed disk's one volume, E:
  volB = "\\\\?\\Volume{b}\\"
  devA = "\\\\?\\Volume{a}"           # the device win32lock opens for it
  devB = "\\\\?\\Volume{b}"           # ... and for F:, the second volume
  unit = 512
  diskBytes = 8 * unit

type
  Script = object
    ## What the fakes answer. The zero value is the success path.
    openFail: bool
    openContext: string               # a contextual failure out of the open: a query's, not CreateFile's
    openQuery: bool                   # a contextless failure out of the open that is not CreateFile's (the sector-size one)
    pinChanged, pinFail, pinStop: bool
    pinDenied: bool           ## the pin read fails ERROR_ACCESS_DENIED, not the usual code
    lockCode: uint32          ## every lock attempt's code: 0 held, 5 busy, 87 a failure
    stopOnLock, stopOnWait: bool
    devNum: int               ## what the write handle says its disk is
    volumesNow: seq[string]   ## what the enumeration finds on that disk
    volAMoved: bool           ## the enumeration finds volA at another extent
    volumesFail: bool
    volumeTarget: bool        ## the session is over E: (vol:E), not the disk (s13a)
    extentChanged, extentFail: bool
    diskPinChanged, diskPinFail: bool
    volumesDefect: bool       ## a bug in the enumeration: a Defect
    stopInVolumes: bool       ## the stop lands inside the enumeration
    volumesAborted: bool      ## ... and the enumeration's call comes back 995
    copyDefect: bool          ## a bug in the copy (the observer): a Defect
    flushDefect, updateDefect: bool  ## a bug in a cleanup port: a Defect after the copy
    flushCode, updateCode, unlockCode: uint32
    failWriteAt: Option[int64]
    stopAfterWrite: int       ## trigger the stop after this many writes (0: never)
    report: HoldersReport     ## what the holder walk answers (s14)
    askDepth: Option[Depth]   ## --queue-depth
    budget: int64             ## the buffer budget (0: memoryBudget)
    refuseAlloc: bool         ## the supplied allocator refuses every request
    srcBuffered, dstBuffered: bool  ## the endpoint opened buffered: its maxDepth is 1
    second: bool              ## the disk has a second volume, F.: a set of two
    busyOn: string            ## lockCode applies to this device only ("": every volume)
    clock: bool               ## a fake clock, which the power request advances by five seconds
    flushStepNs: int64        ## what the fake flush advances the fake clock by

const
  ntDevA = "\\Device\\HarddiskVolume5"   # the confirmed volume's NT device (tests/support/confirmed.nim)
  ntDevB = "\\Device\\HarddiskVolume6"
  heldPath = ntDevA & "\\held.bin"

func foundReport(): HoldersReport =
  ## One holder with one path, one process that could not be inspected.
  HoldersReport(snapshotOk: true,
                holders: @[Holder(pid: 51000, image: lit("C:\\Program Files\\PowerShell\\7\\pwsh.exe"),
                                  paths: @[printable(heldPath)])],
                uninspectable: @[Uninspectable(pid: 4, image: lit("System"))],
                stalled: 1, visited: 300, named: 120)

var
  sc: Script
  log: seq[string]                  # every call, in order
  target: MemEndpoint
  owner: Table[pointer, string]     # volume handle to its device
  scratchFile: string
  ts: TestStop
  queue: InlineCompletions         # the session's queue, a fresh one per run
  second: seq[string]               # what the verify-seam hook's second copy saw
  walkSkipped: uint32               # the skipPid the last walk was given
  lastPhase: Phase                  # the caller's phase, as the session left it

proc code(c: uint32): Cause = systemCause(Win32Code(c))

proc fakeOpen(wplan: DeviceWritePlan; spelling: string;
              stop: StopSignal): Result[Ended[rDst], Setback] =
  let rw = (DWORD(wplan.plan.access) and DWORD(GENERIC_WRITE)) != 0
  let t = wplan.target
  let what = case t.kind
    of tkVolume: "volume " & t.member.guidPath
    of tkDisk: "disk " & $t.diskNumber
  log.add "open " & what & (if rw: " rw " else: " ro ") & spelling
  if sc.openFail:
    return err(Setback(kind: sbFailed, err: WinddError(op: opOpen, role: rDst,
                                                       endpoint: spelling, context: sc.openContext,
                                                       createRefused: sc.openContext.len == 0 and not sc.openQuery,
                                                       cause: code(5))))
  ok(Endpoint(target).asEnd(rDst))

proc fakePin(dst: Ended[rDst]; stop: StopSignal): Called[DiskPin] =
  log.add "pin"
  if sc.pinStop: return err(Stopped())
  if sc.pinFail: return failed(code(if sc.pinDenied: 5 else: 21))
  var p = confirmedPin
  if sc.pinChanged: p.serial = "OTHER"
  answered(p)

proc fakeExtent(dst: Ended[rDst]; stop: StopSignal): Called[VolumePin] =
  log.add "extent"
  if sc.extentFail: return failed(code(1))
  var e = confirmedExtent
  if sc.extentChanged: e.off += 4096
  answered(e)

proc fakePinOfDisk(disk: int; stop: StopSignal): Called[DiskPin] =
  log.add "diskpin " & $disk
  if sc.diskPinFail: return failed(code(2))
  var p = confirmedPin
  if sc.diskPinChanged: p.serial = "OTHER"
  answered(p)

var writeHandle: Owned[WinFileHandle]   # the fake write handle lent to the lock, kept open by the test

proc fakeHandle(dst: Ended[rDst]): DataHandle =
  log.add "handle"
  let w = toWide(scratchFile)
  var made = adopt(createFile(unsafeAddr w[0], GENERIC_READ, FILE_SHARE_READ or FILE_SHARE_WRITE,
                              OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL))
  doAssert made.isOk
  writeHandle = move(made.get)
  owner[pointer(borrow(writeHandle))] = "write handle"
  dataHandle(borrow(writeHandle))

proc fakeDeviceNumber(dst: Ended[rDst]; stop: StopSignal): Called[int] =
  log.add "devnum"
  answered(sc.devNum)

proc fakeVolumesOn(disk: int): Result[seq[VolumeInfo], ListFailure] =
  log.add "volumes " & $disk
  doAssert not sc.volumesDefect, "a bug in the enumeration"
  if sc.stopInVolumes: trigger(ts)
  if sc.volumesAborted:
    return err(ListFailure(step: "enumerating volumes (FindFirstVolumeW)", cause: code(995)))
  if sc.volumesFail:
    return err(ListFailure(step: "enumerating volumes (FindFirstVolumeW)", cause: code(5)))
  var vols: seq[VolumeInfo] = @[]
  for g in sc.volumesNow:
    # volA sits at the confirmed extent (unless moved); any other at some other place.
    let off = if g == volA and not sc.volAMoved: confirmedExtent.off else: 4 * confirmedExtent.off
    vols.add VolumeInfo(guidPath: g, extents: @[(disk: disk, off: off, len: confirmedExtent.len)])
  ok(vols)

var fakeNs = 0'i64                # the fake clock's reading, advanced by the fake power request and flush

proc fakeFlush(dst: Ended[rDst]): Result[void, Cause] =
  log.add "flush"
  {.cast(gcsafe).}:
    fakeNs += sc.flushStepNs
  doAssert not sc.flushDefect, "a bug in the flush"
  if sc.flushCode != 0: return err(code(sc.flushCode))
  ok()

proc fakeUpdate(dst: Ended[rDst]): Result[void, Cause] =
  log.add "update"
  doAssert not sc.updateDefect, "a bug in the update"
  if sc.updateCode != 0: return err(code(sc.updateCode))
  ok()

proc fakeClose(dst: Ended[rDst]) =
  log.add "close"

const fakeOpener = DeviceOpener(open: fakeOpen, pin: fakePin, extent: fakeExtent, handle: fakeHandle,
                                deviceNumber: fakeDeviceNumber, flush: fakeFlush,
                                update: fakeUpdate, close: fakeClose)

proc codeResult(c: uint32): Called[void] =
  if c == 0: ok(Result[void, Cause].ok())
  else: ok(Result[void, Cause].err(code(c)))

proc lockOpen(device: string; stop: StopSignal): Result[Owned[WinFileHandle], Cause] =
  log.add "vopen " & device
  let w = toWide(scratchFile)
  var made = adopt(createFile(unsafeAddr w[0], GENERIC_READ, FILE_SHARE_READ or FILE_SHARE_WRITE,
                              OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL))
  doAssert made.isOk
  owner[pointer(borrow(made.get))] = device
  result = move(made)

proc lockControl(h: WinFileHandle; c: VolumeControl; stop: StopSignal): Called[void] =
  let dev = owner.getOrDefault(pointer(h), "?")
  if uint32(c) == uint32(ctlLock):
    log.add "lock " & dev
    if sc.stopOnLock: return err(Stopped())
    return codeResult(if sc.busyOn == "" or sc.busyOn == dev: sc.lockCode else: 0)
  if uint32(c) == uint32(ctlDismount):
    log.add "dismount " & dev
    return codeResult(0)
  log.add "unlock " & dev
  codeResult(sc.unlockCode)

proc lockWait(ms: int; stop: StopSignal): bool =
  log.add "wait"
  if sc.stopOnWait: trigger(ts)
  stop.stopped

const fakePort = LockPort(open: lockOpen, control: lockControl, wait: lockWait)

proc fakeNotice(n: Note) =
  log.add "notice " & line(n)

proc fakeWalk(devices: openArray[string]; stop: StopSignal; skipPid: uint32): HoldersReport =
  log.add "walk " & devices.join(" ")
  walkSkipped = skipPid
  sc.report

proc fakeElevated(): bool {.nimcall, raises: [].} = true

proc refusingAlloc(size: int): AllocResult {.raises: [], gcsafe.} =
  AllocResult.err(systemCause(errNotEnoughMemory))

const
  awakeNs = 5_000_000_000'i64     # what the fake power request costs on the fake clock

let fakeBase = getMonoTime()

proc fakeNow(): MonoTime {.nimcall, raises: [], gcsafe.} =
  {.cast(gcsafe).}:
    fakeBase + initDuration(nanoseconds = fakeNs)

proc fakeHold(reason: string): Awake {.nimcall, raises: [].} =
  {.cast(gcsafe).}:
    fakeNs += awakeNs
  Awake(ok: true)

const fakePorts = DevicePorts(opener: fakeOpener,
                               disks: DiskReads(pinOf: fakePinOfDisk, volumesOn: fakeVolumesOn),
                               locks: fakePort, holders: fakeWalk,
                               elevated: fakeElevated)

{.pop.}

proc pattern(n: int; seed = 0): seq[byte] =
  result = newSeq[byte](n)
  for i in 0 ..< n:
    result[i] = byte(((uint64(i + seed) + 1) * 2654435761'u64 shr 7) mod 255 + 1)

proc reset() =
  sc = Script(devNum: 3, volumesNow: @[volA], report: foundReport())
  log = @[]
  owner.clear()
  walkSkipped = 0

type Run = object
  res: Result[Finished, Setback]
  trace: seq[string]
  flushNs: seq[int64]       ## the ns of each flush line
  src: seq[byte]

proc run(srcBytes = diskBytes; withHook = false; status = none(Status)): Run =
  ## One session over a fresh disk of `diskBytes`, from a source of `srcBytes`.
  queue = newInlineCompletions()
  second = @[]
  ts = newTestStop()
  target = newMemEndpoint(pattern(diskBytes, 7), unit, role = rDst, caps = {cRead, cWrite})
  target.failAt = sc.failWriteAt
  target.onWrite = proc (e: MemEndpoint; writes: int) =
    {.cast(gcsafe).}:
      log.add "write " & $e.writeLog[^1].off
      if writes == sc.stopAfterWrite: trigger(ts)
  result.src = pattern(srcBytes)
  let src = newMemEndpoint(result.src, unit, role = rSrc, caps = {cRead})
  for (e, b) in [(Endpoint(src), sc.srcBuffered), (Endpoint(target), sc.dstBuffered)]:
    var oi = e.facts
    oi.buffered = b
    if e.role == rDst: oi.kind = ekDisk
    e.init(oi)
  let tracePath = scratchPath("s8b", "trace.txt")
  removeFile(tracePath)
  let tr = newTracer(tracePath)
  let req = PlanRequest(srcOff: Pos[rSrc](0), dstOff: Pos[rDst](0), count: none(int64),
                        transferSize: 2 * unit, eof: eofTruncate)
  var obs: Observer = nil
  if sc.copyDefect:
    obs = proc (dstOff: Pos[rDst]; payload: openArray[byte]) {.closure, raises: [], gcsafe.} =
      doAssert false, "a bug in the copy"
  lastPhase = phBeforeCopy
  var hook: AfterFlush = nil
  if withHook:
    hook = proc (dst: Ended[rDst]; p: CopyPlan; outcome: Outcome; q: Completions) =
      {.cast(gcsafe).}:
        log.add "verify bytes=" & $outcome.bytesOut & " locked=" & $(log.count("unlock " & devA) == 0)
        # RFC-0004's verify: a second copy, the written disk to nul, on the same queue and handle.
        second.add "table=" & $queue.tableSize
        let again = newMemEndpoint(MemEndpoint(dst.endpoint).contents, unit, role = rSrc, caps = {cRead})
        let sink = newNullEndpoint(Unit(unit), "nul")
        let p2 = plan(req, again.info, sink.info)
        if p2.isOk:
          let o2 = copy(p2.get, again.asEnd(rSrc), Endpoint(sink).asEnd(rDst), depthOne, q,
                                 Taps(), ts.sig)
          second.add "bytes=" & $o2.bytesOut & " ended=" & $(o2.ending.kind == ekEnded)
        second.add "table=" & $queue.tableSize
  let job = WriteJob(spelling: if sc.volumeTarget: "vol:E" else: "disk:3", plan: req,
                     queueDepth: sc.askDepth,
                     src: src.asEnd(rSrc), obs: obs, afterFlush: hook)
  let confirmedTarget = if sc.volumeTarget: confirmedVolumeTarget(3)
                        else: confirmedDisk(3, sc.second)
  var copyPorts = CopyPorts(alloc: if sc.refuseAlloc: refusingAlloc else: newAlignedBuf,
                            notice: fakeNotice)
  if sc.clock:
    fakeNs = 0
    copyPorts.now = fakeNow
    copyPorts.hold = fakeHold
  let env = CopyEnv(stop: ts.sig, tr: tr, q: queue, phase: addr lastPhase,
                    budget: (if sc.budget == 0: memoryBudget else: sc.budget), ports: copyPorts,
                    silent: status == some(stNone))
  result.res = writeSession(confirmedTarget, job, env, fakePorts)
  writeHandle = Owned[WinFileHandle]()   # the lent handle closes with the session's
  tr.close()
  if fileExists(tracePath):
    for l in readFile(tracePath).splitLines.filterIt(it.len > 0):
      # The flush line's own time is a field of the run, so the sequences below
      # state the flush line by its role alone.
      if l.startsWith("flush role=dst ns="):
        result.flushNs.add parseBiggestInt(l["flush role=dst ns=".len .. ^1])
        result.trace.add "flush role=dst"
      else:
        result.trace.add l

const
  opened = "open disk 3 rw disk:3"
  noticed = "notice locked and dismounted E: on disk 3"
  writes = @["write 0", "write 1024", "write 2048", "write 3072"]
  lockLine = "lock vol=" & volA & " disk=3 attempt=1"
  dismountLine = "dismount vol=" & volA
  unlockLine = "unlock vol=" & volA
  ops = spelled("img.bin", "disk:3")

proc rest(r: Run): seq[string] =
  ## The trace after the open line, the loop's own lines read as fields (the
  ## xfer line once, and the done line when the copy was entered) and taken
  ## out, so the sequences below state the lock, flush and unlock lines exactly.
  let lines = r.trace[1 .. ^1]
  let at = lines.mapIt(it.split(' ')[0]).find("xfer")
  doAssert at >= 0, $lines
  let x = parseTraceLine(lines[at])
  doAssert x.get("size") == "1024" and x.get("prep") == "device" and x.get("exec") == "pipeline" and
           x.get("rdepth") == "8" and x.get("wdepth") == "8" and x.get("slots") == "17" and
           x.get("asked") == "none", lines[at]
  # RFC-0003 s26: a copy that was entered holds its power request, so its awake
  # line (ok on a host, an error in the container) sits between xfer and done.
  let aw = lines.mapIt(it.split(' ')[0]).find("awake")
  let dn = lines.mapIt(it.split(' ')[0]).find("done")
  doAssert (aw >= 0) == (dn >= 0) and lines.countIt(it.startsWith("awake")) <= 1, $lines
  if aw >= 0: doAssert at < aw and aw < dn, $lines
  for i, l in lines:
    if i == at or i == aw: continue
    if l.startsWith("done "):
      # After the lock and dismount lines, before the flush.
      let d = parseTraceLine(l)
      doAssert i > at and d.get("bytesIn") == d.get("bytesOut") and d.get("ns").len > 0 and
               d.get("srcmode") == "none" and d.get("dstmode") == "none", l
      continue
    result.add l

proc refusalWords(r: Run): string =
  doAssert r.res.isErr and r.res.error.kind == sbRefused
  render(r.res.error, ops)

proc failure(r: Run): WinddError =
  doAssert r.res.isErr and r.res.error.kind == sbFailed
  r.res.error.err

proc finished(r: Run): Finished =
  doAssert r.res.isOk, "the copy was not entered"
  r.res.get

proc exitOf(r: Run): ExitClass =
  ## cli's classification of a finished session, as s9c will make it.
  copyClass(finished(r).outcome.ending, finished(r).flush)

proc xferOf(r: Run): TraceRecord =
  let at = r.trace.mapIt(it.split(' ')[0]).find("xfer")
  doAssert at >= 0, $r.trace
  parseTraceLine(r.trace[at])

suite "the device write session":
  setup:
    reset()
    scratchFile = scratchDir("windd-s8b", "f") / "f.bin"
    writeFile(scratchFile, "x")

  test "success: the order of every call, the trace, the bytes, exit 0":
    let r = run()
    let f = finished(r)
    check f.outcome.ending.kind == ekEnded
    check f.outcome.bytesOut == diskBytes
    check f.flush.isNone
    check f.updateFailed.isNone
    check exitOf(r) == ecOk
    check target.contents == r.src
    check log == @[opened, "pin", "vopen " & devA, "lock " & devA, "dismount " & devA,
                   "devnum", "volumes 3", noticed] & writes &
                 @["flush", "update", "unlock " & devA, "close"]
    check r.trace.len == 9    # open, xfer, lock, dismount, awake, done, flush, update, unlock
    check r.trace[0].startsWith("open role=dst ")
    check r.rest == @[lockLine, dismountLine, "flush role=dst", "update disk=3", unlockLine]

  test "the done line and the session's copy time are the copy call alone: the power request is not in them":
    # W6, W11: the clock starts after the awake request is held and traced, so
    # what the request took (five fake seconds) is in neither number.
    sc.clock = true
    let r = run()
    check r.res.isOk
    let d = r.trace.filterIt(it.startsWith("done "))
    check d.len == 1
    check parseTraceLine(d[0]).get("ns") == "0"
    check r.res.get.copyNs == 0
    check fakeNs == awakeNs

  test "the summary's time is the copy plus the flush: the flush line's ns is the flush alone, the done line's the copy alone":
    sc.clock = true
    sc.flushStepNs = 3_000_000
    let r = run()
    let f = finished(r)
    check f.copyNs == 0
    check f.flushNs == 3_000_000
    check f.elapsedNs == 3_000_000
    check parseTraceLine(r.trace.filterIt(it.startsWith("done "))[0]).get("ns") == "0"
    check r.flushNs == @[3_000_000'i64]

  test "a failed flush is still timed into the summary's time, and has no flush line":
    sc.clock = true
    sc.flushStepNs = 2_000_000
    sc.flushCode = 1117
    let r = run()
    check finished(r).elapsedNs == 2_000_000
    check r.flushNs.len == 0

  test "an endpoint that cannot run deep cuts the asked depth: the notice, the fitted shape reaches the copy":
    sc.askDepth = some(Depth(4))
    sc.srcBuffered = true
    let r = run()
    check r.res.isOk
    check target.contents == r.src
    let x = xferOf(r)
    check x.get("rdepth") == "1" and x.get("wdepth") == "4" and x.get("slots") == "6" and x.get("asked") == "4"
    check log.filterIt(it.startsWith("notice windd:")) ==
      @["notice windd: queue depth reduced from 4 to 1 on the source: it cannot run more than 1 in flight"]
    check log.find("notice windd: queue depth reduced from 4 to 1 on the source: it cannot run more than 1 in flight") <
          log.find("lock " & devA)

  test "a target that cannot run deep is cut on the target side":
    sc.askDepth = some(Depth(4))
    sc.dstBuffered = true
    let r = run()
    check r.res.isOk
    let x = xferOf(r)
    check x.get("rdepth") == "4" and x.get("wdepth") == "1"
    check log.filterIt(it.startsWith("notice windd:")) ==
      @["notice windd: queue depth reduced from 4 to 1 on the target: it cannot run more than 1 in flight"]

  test "status=none silences the cut notices; the shape is still fitted":
    sc.askDepth = some(Depth(4))
    sc.srcBuffered = true
    let r = run(status = some(stNone))
    check r.res.isOk
    check log.filterIt(it.startsWith("notice windd:")).len == 0
    check xferOf(r).get("wdepth") == "4"

  test "over the budget: the depth is reduced, then the ring, each noticed in order":
    sc.askDepth = some(Depth(4))
    sc.budget = 2500          # a window is 1024: (4, 4) needs 9, (1, 1) three, two fit
    let r = run()
    check r.res.isOk
    check target.contents == r.src
    let x = xferOf(r)
    check x.get("rdepth") == "1" and x.get("wdepth") == "1" and x.get("slots") == "2" and x.get("asked") == "4"
    check log.filterIt(it.startsWith("notice windd:")) == @[
      "notice windd: queue depth reduced from 4 reads and 4 writes to 1 reads and 1 writes to fit the 256 MiB buffer budget",
      "notice windd: buffer ring reduced from 3 windows to 2 to fit the 256 MiB buffer budget"]

  test "one window over the budget: the allocation failure, a setback before any lock":
    sc.budget = 1000
    let r = run()
    let e = failure(r)
    check e.op == opAlloc
    check classOf(r.res.error) == ecOpen
    check ("1024 bytes requested: " & systemCause(errNotEnoughMemory).text) in e.cause.text
    check e.hint == fitRemedy
    check log == @[opened, "pin", "close"]
    check log.filterIt(it.startsWith("vopen") or it.startsWith("lock") or it.startsWith("write")).len == 0
    check r.trace.len == 1

  test "the supplied allocator is the one the copy uses: a refusal is the allocation failure":
    sc.refuseAlloc = true
    let r = finished(run())
    check r.outcome.ending.kind == ekFailed
    check r.outcome.ending.error.op == opAlloc
    check r.outcome.bytesOut == 0
    check target.writeLog.len == 0

  test "status=none prints no line; the rest is the same":
    let r = run(status = some(stNone))
    check r.res.isOk
    check log.filterIt(it.startsWith("notice")).len == 0
    check "flush" in log and "close" in log

  test "the open plan carries GENERIC_WRITE and the confirmed disk's number":
    discard run()
    check log[0] == opened

  test "open failed: nothing else runs, nothing is traced":
    sc.openFail = true
    let r = run()
    check failure(r).op == opOpen
    check classOf(r.res.error) == ecOpen
    check log == @[opened]
    check r.trace.len == 0

  test "an access-denied write-open, elevated, carries the removable-media policy hint":
    sc.openFail = true
    check failure(run()).hint == removableWritePolicyHint

  test "an access-denied failure out of the open that names what it asked is not the create call's: no policy hint":
    sc.openFail = true
    sc.openContext = "reading the device length"
    let e = failure(run())
    check e.cause.isWin32(errAccessDenied) and e.op == opOpen
    check e.hint == ""

  test "a contextless failure out of the open that is not CreateFile's (the sector-size one) gets no policy hint (AC2)":
    sc.openFail = true
    sc.openQuery = true
    let e = failure(run())
    check e.cause.isWin32(errAccessDenied) and e.op == opOpen and e.context == ""
    check e.hint == ""

  test "an access-denied query on the opened handle is not a policy refusal: no hint (L11)":
    sc.pinFail = true
    sc.pinDenied = true
    let e = failure(run())
    check e.cause.isWin32(errAccessDenied) and e.op == opOpen
    check e.hint == ""

  test "pin changed on the write handle: wTargetChanged, no lock line, the handle closed":
    sc.pinChanged = true
    let r = run()
    check refusalWords(r) == "target changed while opening, so nothing was written: disk:3"
    check classOf(r.res.error) == ecUsage
    check log == @[opened, "pin", "close"]
    check r.trace.len == 1 and r.trace[0].startsWith("open role=dst ")

  test "pin unreadable: a set-up failure about the target, the handle closed":
    sc.pinFail = true
    let r = run()
    let e = failure(r)
    check e.op == opOpen and e.role == rDst and e.endpoint == "disk:3"
    check e.context == "reading the disk identity on the write handle"
    check classOf(r.res.error) == ecOpen
    check log == @[opened, "pin", "close"]

  test "a stop answered by the pin read is the stop":
    sc.pinStop = true
    let r = run()
    check r.res.isErr and r.res.error.kind == sbStopped
    check log == @[opened, "pin", "close"]

  test "too small (s4): refused before the lock, no xfer line, the handle closed":
    let r = run(srcBytes = 2 * diskBytes)
    check refusalWords(r) == "the write needs 8192 bytes of the target but it holds 4096"
    check log == @[opened, "pin", "close"]
    check r.trace.len == 1

  test "lock busy through the schedule: exit 2 naming the volume, every attempt traced, nothing held":
    sc.lockCode = 5
    let r = run()
    let e = failure(r)
    check e.op == opLock and e.endpoint == "E:"
    check classOf(r.res.error) == ecOpen
    var want = @[opened, "pin"]
    for k in 1 .. maxAttempts:
      want.add "vopen " & devA
      want.add "lock " & devA
      if k < maxAttempts: want.add "wait"
    want.add "walk " & ntDevA
    want.add "close"
    check log == want
    check r.trace.len == 3 + maxAttempts
    for k in 1 .. maxAttempts:
      check r.trace[1 + k] == "lock vol=" & volA & " disk=3 attempt=" & $k
    check r.trace.filterIt(it.startsWith("dismount") or it.startsWith("unlock")).len == 0

  test "lock busy (s14): the walk runs once after the last attempt, skipping this process, and its words are the hint":
    sc.lockCode = 5
    let r = run()
    let e = failure(r)
    check log.filterIt(it.startsWith("walk")).len == 1
    check log.find("walk " & ntDevA) == log.len - 2            # after every lock, before the close
    check walkSkipped == uint32(currentProcessId())
    check e.hint == "E: is in use; held by: pwsh.exe (51000) " & heldPath &
                    "; 1 process windd could not inspect (System); 1 handle could not be named in time"
    check $e == "locking target E:: Access is denied (error 5); " & e.hint
    check r.trace[^1] == "holders vol=" & volA & " found=1 uninspectable=1 stalled=1 visited=300 named=120 outoftime=0"
    check log.filterIt(it.startsWith("write")).len == 0
    check target.contents == pattern(diskBytes, 7)

  test "lock busy on one of two volumes: the walk gets that volume's device alone, and the words name it by its letter":
    sc.second = true
    sc.busyOn = devB
    sc.lockCode = 5
    let r = run()
    let e = failure(r)
    check log.filterIt(it.startsWith("walk")) == @["walk " & ntDevB]
    check e.endpoint == "F:"
    check e.hint.startsWith("F: is in use; held by: ")
    check r.trace[^1].startsWith("holders vol=" & volB & " ")
    check "unlock " & devA in log            # E: was locked, and is given back

  test "lock busy (s14): a walk that could not read the table falls back to Resource Monitor":
    sc.lockCode = 5
    sc.report = HoldersReport()
    let r = run()
    check failure(r).hint == "E: is in use; windd could not read the system handle table; " &
                             "see Resource Monitor > CPU > Associated Handles for E:"
    check r.trace[^1] == "holders vol=" & volA & " found=0 uninspectable=0 stalled=0 visited=0 named=0 outoftime=0"

  test "the walk runs on no other way out: a failed lock, a stop, a success":
    for prep in [proc () = sc.lockCode = 87, proc () = sc.stopOnLock = true,
                 proc () = (sc.lockCode = 5; sc.stopOnWait = true), proc () = discard]:
      reset()
      prep()
      let r = run()
      check log.filterIt(it.startsWith("walk")).len == 0
      check r.trace.filterIt(it.startsWith("holders")).len == 0

  test "lock failed: one attempt, exit 2, the handle closed":
    sc.lockCode = 87
    let r = run()
    check failure(r).op == opLock
    check log == @[opened, "pin", "vopen " & devA, "lock " & devA, "close"]
    check r.rest == @[lockLine]

  test "a stop answered by the lock call: exit 4, nothing held, the handle closed":
    sc.stopOnLock = true
    let r = run()
    check r.res.isErr and r.res.error.kind == sbStopped
    check log == @[opened, "pin", "vopen " & devA, "lock " & devA, "close"]

  test "a stop during the backoff wait: exit 4 after the one attempt":
    sc.lockCode = 5
    sc.stopOnWait = true
    let r = run()
    check r.res.isErr and r.res.error.kind == sbStopped
    check log == @[opened, "pin", "vopen " & devA, "lock " & devA, "wait", "close"]

  test "a stop raised inside the re-enumeration is the stop: nothing written, the locks released":
    sc.stopInVolumes = true
    let r = run()
    check r.res.isErr and r.res.error.kind == sbStopped
    check classOf(r.res.error) == ecStopped
    check log == @[opened, "pin", "vopen " & devA, "lock " & devA, "dismount " & devA,
                   "devnum", "volumes 3", "unlock " & devA, "close"]
    check target.contents == pattern(diskBytes, 7)
    check lastPhase == phBeforeCopy

  test "an enumeration aborted with 995 under the stop is the stop, not a set-up failure":
    sc.stopInVolumes = true
    sc.volumesAborted = true
    let r = run()
    check r.res.isErr and r.res.error.kind == sbStopped
    check log[^2 .. ^1] == @["unlock " & devA, "close"]
    check "flush" notin log

  test "a 995 with no stop is still an ordinary set-up failure":
    sc.volumesAborted = true
    let r = run()
    check failure(r).op == opOpen

  test "a Defect before the copy reads as before it":
    sc.volumesDefect = true
    expect AssertionDefect:
      discard run()
    check lastPhase == phBeforeCopy

  test "a Defect in the copy reads as during it":
    sc.copyDefect = true
    expect AssertionDefect:
      discard run()
    check lastPhase == phDuringCopy

  test "a Defect in the flush reads as after a device copy, in the device's words":
    sc.flushDefect = true
    expect AssertionDefect:
      discard run()
    check lastPhase == phAfterDeviceCopy
    check "replug the device" in internalErrorMessage("boom", lastPhase)

  test "a Defect in the update reads as after a device copy, in the device's words":
    sc.updateDefect = true
    expect AssertionDefect:
      discard run()
    check lastPhase == phAfterDeviceCopy
    check "replug the device" in internalErrorMessage("boom", lastPhase)

  test "volumes changed: refused with its own words, released, nothing flushed or updated":
    sc.volumesNow = @[volA, volB]
    let r = run()
    check refusalWords(r) ==
      "refused: the disk's volumes are not the ones confirmed (the set changed before the " &
      "lock was held), so nothing was written: disk:3"
    check classOf(r.res.error) == ecUsage
    check log == @[opened, "pin", "vopen " & devA, "lock " & devA, "dismount " & devA,
                   "devnum", "volumes 3", "unlock " & devA, "close"]
    check r.rest == @[lockLine, dismountLine, unlockLine]

  test "the volumes are enumerated by the write handle's device number, not the confirmed one":
    sc.devNum = 5
    sc.volumesNow = @[]
    let r = run()
    check r.res.isErr and r.res.error.kind == sbRefused
    check "volumes 5" in log

  test "a volume set that could not be read fails closed, as a set-up failure":
    sc.volumesFail = true
    let r = run()
    let e = failure(r)
    check e.op == opOpen and e.context == "enumerating volumes (FindFirstVolumeW)"
    check classOf(r.res.error) == ecOpen
    check log[^2 .. ^1] == @["unlock " & devA, "close"]
    check "flush" notin log and "update" notin log

  test "copy failure: exit 3, and the whole finally still runs":
    sc.failWriteAt = some(1024'i64)
    let r = run()
    let f = finished(r)
    check f.outcome.ending.kind == ekFailed
    check f.outcome.bytesOut == 1024
    check exitOf(r) == ecCopy
    check log[^4 .. ^1] == @["flush", "update", "unlock " & devA, "close"]
    check r.trace[^3 .. ^1] == @["flush role=dst", "update disk=3", unlockLine]

  test "a stop during the copy: the in-flight write completes, then flush, update, unlock; exit 4":
    sc.stopAfterWrite = 1
    let r = run()
    let f = finished(r)
    check f.outcome.ending.kind == ekStopped
    check f.outcome.bytesOut == 1024
    check f.flush.isNone
    check exitOf(r) == ecStopped
    check log == @[opened, "pin", "vopen " & devA, "lock " & devA, "dismount " & devA,
                   "devnum", "volumes 3", noticed, "write 0",
                   "flush", "update", "unlock " & devA, "close"]

  test "flush failure beats the stop: exit 3, the flush error in Finished, no flush line":
    sc.stopAfterWrite = 1
    sc.flushCode = 1117
    let r = run()
    let f = finished(r)
    check f.outcome.ending.kind == ekStopped
    check f.flush.isSome
    check f.flush.get.op == opFlush and f.flush.get.role == rDst and f.flush.get.endpoint == "disk:3"
    check exitOf(r) == ecCopy
    check log[^4 .. ^1] == @["flush", "update", "unlock " & devA, "close"]
    check r.trace.filterIt(it.startsWith("flush")).len == 0
    check r.trace[^2 .. ^1] == @["update disk=3", unlockLine]

  test "afterFlush runs after the flush, under the locks, before the update, traced as verify":
    let r = run(withHook = true)
    check r.res.isOk
    check log[^5 .. ^1] == @["flush", "verify bytes=4096 locked=true", "update",
                             "unlock " & devA, "close"]
    check r.trace[^4 .. ^1] == @["flush role=dst", "verify", "update disk=3", unlockLine]

  test "afterFlush runs after a failed flush too, and knows the outcome of a stopped copy":
    sc.stopAfterWrite = 1
    sc.flushCode = 1117
    let r = run(withHook = true)
    check r.res.isOk
    check "verify bytes=1024 locked=true" in log
    check r.trace[^3 .. ^1] == @["verify", "update disk=3", unlockLine]

  test "a second copy, the written disk to nul, runs on the same queue from an empty table":
    let r = run(withHook = true)
    check r.res.isOk
    check second == @["table=0", "bytes=4096 ended=true", "table=0"]
    check not queue.closed

  test "no hook, no verify line":
    let r = run()
    check r.trace.filterIt(it == "verify").len == 0

  test "a failed update is a warning in Finished with exit 0, no update line, the unlock still runs":
    sc.updateCode = 1
    let r = run()
    let f = finished(r)
    check f.outcome.ending.kind == ekEnded
    check f.updateFailed.isSome
    check f.updateFailed.get.isWin32(Win32Code(1))
    check exitOf(r) == ecOk
    check log[^4 .. ^1] == @["flush", "update", "unlock " & devA, "close"]
    check r.trace[^2 .. ^1] == @["flush role=dst", unlockLine]

  test "a failed update is still in Finished under status=none (cli prints it under every status=)":
    sc.updateCode = 1
    let r = run(status = some(stNone))
    check finished(r).updateFailed.isSome
    check exitOf(r) == ecOk

  test "a failed unlock is harmless: exit 0 and the unlock line as always":
    sc.unlockCode = 2
    let r = run()
    check exitOf(r) == ecOk
    check finished(r).updateFailed.isNone
    check r.trace[^1] == unlockLine
    check log[^1] == "close"

  test "a Defect skips the finally's calls: nothing flushed, unlocked or closed (process exit does)":
    sc.volumesDefect = true
    expect AssertionDefect:
      discard run()
    check log == @[opened, "pin", "vopen " & devA, "lock " & devA, "dismount " & devA,
                   "devnum", "volumes 3"]
    # The fake's volume handle is leaked here as the real one would be until exit;
    # the owner table is cleared by the next setup.

const
  openedVol = "open volume " & volA & " rw vol:E"
  lockLineVol = "lock vol=" & volA & " disk=3 attempt=1"

suite "a volume target (RFC-0002 s13a)":
  setup:
    reset()
    sc.volumeTarget = true
    scratchFile = scratchDir("windd-s8b", "v") / "f.bin"
    writeFile(scratchFile, "x")

  test "success: the volume is opened by its GUID path, its extent and its disk's pin are re-read, the lock and dismount go on the write handle, no update":
    let r = run()
    let f = finished(r)
    check f.outcome.ending.kind == ekEnded
    check f.outcome.bytesOut == diskBytes
    check f.flush.isNone and f.updateFailed.isNone
    check exitOf(r) == ecOk
    check target.contents == r.src
    check log == @[openedVol, "extent", "diskpin 3", "handle", "lock write handle",
                   "dismount write handle", "devnum", "volumes 3", noticed] & writes &
                 @["flush", "unlock write handle", "close"]
    check log.filterIt(it.startsWith("vopen")).len == 0
    check r.trace.len == 8    # open, xfer, lock, dismount, awake, done, flush, unlock
    check r.trace[0].startsWith("open role=dst ")
    check r.rest == @[lockLineVol, dismountLine, "flush role=dst", unlockLine]

  test "the extent on the write handle is not the confirmed one: wTargetChanged before the disk's pin is read":
    sc.extentChanged = true
    let r = run()
    check refusalWords(r).startsWith("target changed while opening")   # ops names disk:3
    check log == @[openedVol, "extent", "close"]

  test "the extent cannot be read: a set-up failure about the target":
    sc.extentFail = true
    let r = run()
    let e = failure(r)
    check e.op == opOpen and e.endpoint == "vol:E"
    check e.context == "reading the volume extent on the write handle"
    check log == @[openedVol, "extent", "close"]

  test "the disk under the volume is not the confirmed one: wTargetChanged, nothing locked":
    sc.diskPinChanged = true
    let r = run()
    check refusalWords(r).startsWith("target changed while opening")   # ops names disk:3
    check log == @[openedVol, "extent", "diskpin 3", "close"]
    check r.trace.len == 1

  test "the disk's pin cannot be read through the disk: a set-up failure, the handle closed":
    sc.diskPinFail = true
    let r = run()
    check failure(r).op == opOpen
    check log == @[openedVol, "extent", "diskpin 3", "close"]

  test "lock busy through the schedule: every attempt on the one write handle, nothing opened for it":
    sc.lockCode = 5
    let r = run()
    check failure(r).op == opLock and failure(r).endpoint == "E:"
    check log.filterIt(it.startsWith("vopen")).len == 0
    check log.filterIt(it == "lock write handle").len == maxAttempts
    check log.filterIt(it.startsWith("unlock")).len == 0
    check log[^2 .. ^1] == @["walk " & ntDevA, "close"]
    check failure(r).hint.startsWith("E: is in use; held by: pwsh.exe (51000) ")
    check r.trace[^1].startsWith("holders vol=" & volA & " found=1 ")
    # the handle is open shared for write (openplan), so the lock on it is the
    # only exclusion: a lock that never succeeds means no write
    check log.filterIt(it.startsWith("write")).len == 0
    check target.contents == pattern(diskBytes, 7)
    check r.trace.filterIt(it.startsWith("dismount") or it.startsWith("flush") or
                           it.startsWith("update") or it.startsWith("unlock")).len == 0

  test "the confirmed volume is no longer at its extent once the lock is held: wVolumesChanged, unlocked, nothing written":
    sc.volAMoved = true
    let r = run()
    check refusalWords(r).startsWith("refused: the disk's volumes are not the ones confirmed")
    check log[^3 .. ^1] == @["volumes 3", "unlock write handle", "close"]
    check "flush" notin log and log.filterIt(it.startsWith("write")).len == 0

  test "the confirmed volume is gone from the disk: wVolumesChanged":
    sc.volumesNow = @[volB]
    let r = run()
    check refusalWords(r).startsWith("refused: the disk's volumes are not the ones confirmed")
    check log[^2 .. ^1] == @["unlock write handle", "close"]

  test "another volume on the disk is not this write's: still confirmed":
    sc.volumesNow = @[volB, volA]
    let r = run()
    check r.res.isOk
    check exitOf(r) == ecOk

  test "a stop during the copy: flush and unlock on the write handle, no update; exit 4":
    sc.stopAfterWrite = 1
    let r = run()
    check finished(r).outcome.ending.kind == ekStopped
    check exitOf(r) == ecStopped
    check log[^3 .. ^1] == @["flush", "unlock write handle", "close"]
    check r.trace.filterIt(it.startsWith("update")).len == 0

suite "the words":
  test "wVolumesChanged is sided and has its own words":
    check render(aboutSide(Why(kind: wVolumesChanged), rDst), ops) ==
      "refused: the disk's volumes are not the ones confirmed (the set changed before the " &
      "lock was held), so nothing was written: disk:3"

# ---- fail at step k: the finally against the module doc's table ------------------

type Row = object
  name: string
  prep: proc ()                 ## sets the script
  srcBytes: int
  copied, held, opened: bool    ## what the finally must do: flush+update, unlock, close

proc rows(): seq[Row] =
  @[Row(name: "1 open failed", prep: proc () = sc.openFail = true, srcBytes: diskBytes),
    Row(name: "2 pin changed", prep: proc () = sc.pinChanged = true, srcBytes: diskBytes, opened: true),
    Row(name: "2 pin failed", prep: proc () = sc.pinFail = true, srcBytes: diskBytes, opened: true),
    Row(name: "2 pin stopped", prep: proc () = sc.pinStop = true, srcBytes: diskBytes, opened: true),
    Row(name: "3 too small", prep: proc () = discard, srcBytes: 2 * diskBytes, opened: true),
    Row(name: "4 lock busy", prep: proc () = sc.lockCode = 5, srcBytes: diskBytes, opened: true),
    Row(name: "4 lock failed", prep: proc () = sc.lockCode = 87, srcBytes: diskBytes, opened: true),
    Row(name: "4 lock stopped", prep: proc () = sc.stopOnLock = true, srcBytes: diskBytes, opened: true),
    Row(name: "4 wait stopped", prep: proc () = (sc.lockCode = 5; sc.stopOnWait = true),
        srcBytes: diskBytes, opened: true),
    Row(name: "5 volumes changed", prep: proc () = sc.volumesNow = @[volB], srcBytes: diskBytes,
        held: true, opened: true),
    Row(name: "5 volumes failed", prep: proc () = sc.volumesFail = true, srcBytes: diskBytes,
        held: true, opened: true),
    Row(name: "7 copy ended", prep: proc () = discard, srcBytes: diskBytes,
        copied: true, held: true, opened: true),
    Row(name: "7 copy failed", prep: proc () = sc.failWriteAt = some(1024'i64), srcBytes: diskBytes,
        copied: true, held: true, opened: true),
    Row(name: "7 copy stopped", prep: proc () = sc.stopAfterWrite = 2, srcBytes: diskBytes,
        copied: true, held: true, opened: true),
    Row(name: "8 flush failed", prep: proc () = sc.flushCode = 1117, srcBytes: diskBytes,
        copied: true, held: true, opened: true),
    Row(name: "10 update failed", prep: proc () = sc.updateCode = 1, srcBytes: diskBytes,
        copied: true, held: true, opened: true),
    Row(name: "11 unlock failed", prep: proc () = sc.unlockCode = 2, srcBytes: diskBytes,
        copied: true, held: true, opened: true)]

proc at(what: string): int = log.find(what)

suite "fail at step k":
  test "every row: close exactly once after an open, flush+update iff copied, unlock iff held, in order":
    scratchFile = scratchDir("windd-s8b", "t") / "f.bin"
    writeFile(scratchFile, "x")
    for row in rows():
      reset()
      row.prep()
      let r = run(srcBytes = row.srcBytes, withHook = true)
      let problems = block:
        var p: seq[string]
        if log.count("close") != (if row.opened: 1 else: 0): p.add "close count"
        if ("flush" in log) != row.copied: p.add "flush"
        if ("update" in log) != row.copied: p.add "update"
        if log.anyIt(it.startsWith("verify")) != row.copied: p.add "verify"
        if log.anyIt(it.startsWith("notice")) != row.copied: p.add "notice"
        if log.anyIt(it.startsWith("write")) != row.copied: p.add "write"
        if log.count("unlock " & devA) != (if row.held: 1 else: 0): p.add "unlock count"
        if r.res.isOk != row.copied: p.add "result kind"
        if row.copied:
          if not (at("flush") < at("verify bytes=" & $finished(r).outcome.bytesOut & " locked=true") and
                  at("verify bytes=" & $finished(r).outcome.bytesOut & " locked=true") < at("update") and
                  at("update") < at("unlock " & devA) and at("unlock " & devA) < at("close")):
            p.add "finally order"
          if log.filterIt(it.startsWith("write")).anyIt(at(it) > at("flush")): p.add "write after flush"
        if row.held and not row.copied:
          if not (at("volumes 3") < at("unlock " & devA) and at("unlock " & devA) < at("close")):
            p.add "release order"
        if row.opened and log[^1] != "close": p.add "close is not last"
        p
      if problems.len > 0:
        echo row.name, ": ", problems.join(", "), "\n  log: ", log.join(" | ")
      check problems.len == 0

suite "an image too big for the target is refused before the prompt (RFC-0002 s25)":
  ## The pre-prompt phase (cli.confirmCleared) over the confirmed disk (64 MiB),
  ## with the console stood in for: a counter for each thing it may do there.
  let diskSize = 64 * 1024 * 1024
  var shown, reads: int
  proc showIt(text: string) {.raises: [].} = inc shown
  proc readToken(stop: StopSignal): Answer[Option[string]] {.raises: [].} =
    inc reads
    ok(some("never"))
  proc readNothing(stop: StopSignal): Answer[Option[string]] {.raises: [].} =
    inc reads
    ok(none(string))
  let io = PromptIo(show: showIt, read: readToken)
  let noConsole = PromptIo(show: showIt, read: readNothing)

  proc srcOf(length: Extent): EndpointInfo =
    EndpointInfo(geo: Geometry(length: length, unit: Unit(512), maxTransfer: boundedBytes(1 shl 20)),
                 caps: {cRead})

  proc operandsFor(extra: openArray[string]): CopyOperands =
    let parsed = parse(@["if=img.bin", "of=disk:3"] & @extra)
    doAssert parsed.isOk
    parsed.get.copy

  proc ask(a: CopyOperands; src: EndpointInfo; io: PromptIo): Result[Confirmed, Reported] =
    shown = 0
    reads = 0
    let nobody = newTestStop().sig
    confirmCleared(confirmedDisk(3).clearance, a, toPlanRequest(a), src,
                   spelled(a.src, a.dst), nobody, io)

  test "a known-length source larger than the disk: exit 1, no prompt, no token read":
    let a = operandsFor(["bs=512"])
    let r = ask(a, srcOf(knownExtent(diskSize + 512)), io)
    check r.isErr
    check shown == 0 and reads == 0
    if r.isErr: check int(r.error) == exitCode(ecUsage)

  test "--yes refuses the same way: no prompt block under --yes either":
    let a = operandsFor(["bs=512", "--yes"])
    let r = ask(a, srcOf(knownExtent(diskSize + 512)), io)
    check r.isErr
    check shown == 0 and reads == 0
    if r.isErr: check int(r.error) == exitCode(ecUsage)

  test "no console: the size refusal comes first, not the no-terminal one":
    let a = operandsFor(["bs=512"])
    let r = ask(a, srcOf(knownExtent(diskSize + 512)), noConsole)
    check r.isErr
    check shown == 0 and reads == 0
    if r.isErr: check int(r.error) == exitCode(ecUsage)

  test "seek= counts: an image that fits at zero is refused at an offset past the room":
    let a = operandsFor(["bs=512", "seek=" & $(diskSize div 512 - 1)])
    let r = ask(a, srcOf(knownExtent(1024)), io)
    check r.isErr and shown == 0 and reads == 0

  test "an image that fits is prompted for as before":
    let a = operandsFor(["bs=512"])
    let r = ask(a, srcOf(knownExtent(diskSize)), io)
    check shown == 1 and reads == 1
    check r.isErr          # the read answer "never" is not the token: the confirmation's refusal

  test "a source of unknown length and a count too big is refused before the prompt, as step 3 would":
    let a = operandsFor(["bs=512", "count=" & $(diskSize div 512 + 1)])
    let r = ask(a, srcOf(Extent(kind: bkOpen)), io)
    check r.isErr and shown == 0 and reads == 0

  test "a source of unknown length and no count is prompted for, the rest left to step 3":
    let a = operandsFor(["bs=512"])
    let r = ask(a, srcOf(Extent(kind: bkOpen)), io)
    check shown == 1 and reads == 1

  proc askVolume(a: CopyOperands; src: EndpointInfo; io: PromptIo): Result[Confirmed, Reported] =
    shown = 0
    reads = 0
    let nobody = newTestStop().sig
    confirmCleared(confirmedVolumeTarget(3).clearance, a, toPlanRequest(a), src,
                   spelled(a.src, a.dst), nobody, io)

  test "a volume target is sized by its extent: a source that fits the disk but not the volume is refused":
    let a = operandsFor(["bs=512"])
    let r = askVolume(a, srcOf(knownExtent(diskSize)), io)
    check r.isErr and shown == 0 and reads == 0
    if r.isErr: check int(r.error) == exitCode(ecUsage)

  test "a volume target: a source that fits the extent is prompted for":
    let a = operandsFor(["bs=512"])
    let r = askVolume(a, srcOf(knownExtent(diskSize - 1024 * 1024)), io)
    check shown == 1 and reads == 1
    check r.isErr          # the read answer "never" is not the token

  test "the pre-prompt rule names the planner's words and holds nothing else":
    let c = confirmedDisk(3).clearance
    let req = toPlanRequest(operandsFor(["bs=512"]))
    let over = spanOf(req, knownExtent(diskSize + 512), Unit(512), c.unit).get
    let big = fits(over, c.capacity)
    check big.isErr
    if big.isErr:
      check render(big.error, spelled("img.bin", "disk:3")) ==
        "the write needs " & $(diskSize + 512) & " bytes of the target but it holds " & $diskSize
    let exact = spanOf(req, knownExtent(diskSize), Unit(512), c.unit).get
    check fits(exact, c.capacity).isOk
