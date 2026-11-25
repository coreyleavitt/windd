## The device write session (RFC-0002 s8b): the one scope that opens the
## confirmed disk for write, pins it, plans, locks and dismounts its volumes,
## copies, flushes and releases. Everything the write needs held is held here,
## and one `finally` gives it back on every way out, so the cleanup is a
## property of the scope and not of the path through it.
##
## The steps, in order (RFC-0002 Phase order 7 to 16):
##  1. open the disk, or the confirmed volume of it (s13a), through
##     `deviceWritePlan`, the one write plan (s8a);
##  2. re-read the pin on the write handle: not the clearance's is `wTargetChanged`.
##     A volume target's handle cannot read the disk's layout, so for it the
##     handle's own extent (device number, offset, length) is read and compared
##     with the clearance's, then the disk's pin through a zero-access open of
##     the disk itself: a swapped volume (another partition under the letter, a
##     volume on another disk) and a swapped disk are each refused;
##  3. plan (s4: the too-small refusal, `eofKeep` for a device);
##  4. lock and dismount the volume set (s7b), tracing every event it made; a
##     volume target's set is the one volume, locked on the write handle itself
##     (win32lock's `lockLent`), so any other handle on it makes the lock fail.
##     That lock is the volume target's exclusion: its handle is opened shared
##     for read and write (openplan), since an open excluding writers fails with
##     a sharing violation while files are open on the volume, before any lock.
##     A set that stayed busy through the whole schedule (lockplan's vBusy) is
##     answered once with the handle-table walk (s14, holders.nim) over every
##     member's NT device, traced as `holders`, and its words go into the exit-2
##     error's hint: the volume, who holds it, who could not be inspected, and
##     Resource Monitor when the walk has no answer;
##  5. enumerate the volumes again by the write handle's device number: for a
##     disk, a GUID set other than the confirmed one is `wVolumesChanged`; for a
##     volume, the confirmed GUID must still sit at the confirmed extent;
##  6. say `locked and dismounted E:, F: on disk N` on stderr, unless status=none
##     (and never for a disk with no volume: nothing was locked);
##  7. copy.
## Then, in one `finally`, under `shielded` so a Ctrl+C cancels none of it:
##  8. flush, unconditionally, whatever conv= said and however the copy ended;
##     its error goes into `Finished.flush`, so cli's `copyClass` makes a failed
##     flush exit 3 even after a stop;
##  9. `afterFlush`, RFC-0004's verify seam, while the locks are still held,
##     traced as `verify` when a hook is given;
## 10. IOCTL_DISK_UPDATE_PROPERTIES on the disk handle: a failure is
##     `Finished.updateFailed`, a warning, never an exit class. Not for a volume
##     target: its write changes no partition table, and the dismount already
##     makes the file system mount the new contents on the next access;
## 11. release the locks, tracing the unlock events;
## 12. close the disk handle, explicitly: the session owns it, not the ref
##     endpoint's destructor.
##
## The cancellable region is each blocking call, never the session: the open,
## the pin and extent reads, each lock control (win32lock) and the lock's own
## volume open (win32lock realOpen) and the device-number read are regions of
## their own, and the stop is checked before each. The lock
## waits end on the stop's wake, the volume enumeration (step 5) is stop-less and
## synchronous so it stays outside, and so does the copy. A stop seen between
## the calls, or before step 7, ends the session as `sbStopped`: nothing was
## written. The caller's `Phase` becomes `phDuringCopy` at step 7 and
## `phAfterDeviceCopy` the moment the copy returns, before the flush, the update
## and the release, so a Defect in the cleanup reads as after the copy, in the
## device's words (the flush, the update or the unlock may not have run).
##
## What the finally runs depends only on how far the steps got. The handle is
## closed exactly once on every exit after the open succeeded:
##
## | exit at                      | flush | verify | update | release | close |
## |------------------------------|-------|--------|--------|---------|-------|
## | 1 open failed                | -     | -      | -      | -       | -     |
## | 2 pin (changed, failed, stop)| -     | -      | -      | -       | yes   |
## | 3 plan refused               | -     | -      | -      | -       | yes   |
## | 4 lock (busy, failed, stop)  | -     | -      | -      | (a)     | yes   |
## | 5 volumes (changed, failed, stop) | - | -     | -      | yes     | yes   |
## | 7 copy (ended, failed, stop) | yes   | (b)    | yes    | yes     | yes   |
## | a Defect anywhere            | -     | -      | -      | -       | -     |
##
## (a) `lockSet` has already unlocked what it held before it reports a failure
## or a stop, and its events say so; nothing is held, so nothing is released.
## (b) when `afterFlush` is given. Before step 7 nothing was written, so a
## flush, a verify and a partition-table re-read have nothing to act on and are
## not made; a refusal before the lock holds nothing, so only the handle goes.
## A Defect is a bug: the finally sees it propagating and makes no call, as the
## RFC's exit table says; process exit closes the handles, which releases the
## file-object-scoped locks.
##
## Seams, nimcall procs as win32lock's `LockPort`. The copy-general ones
## (clock, power request, buffer allocator) are `CopyPorts`, which a file copy
## takes as the session does; the device-only ones are `DevicePorts` (a test
## builds either; the product's is `realPorts()`): `DeviceOpener` is the
## write handle and what is asked of it (open, pin, extent, the handle itself
## for the lock, device number, flush, update, close), `DiskReads` the disk's
## pin and its volumes by number, `LockPort` is win32lock's own, `HolderWalk` is
## the handle-table walk (holders.nim's `findHolders` in the product), and
## `Notice` is the stderr line. What one run asks is a `WriteJob`. The real
## device opener opens `\\.\PhysicalDriveN` for the disk of
## the plan, or `\\?\Volume{G}` for its volume; its handle ops take the endpoint
## it returned and no other.

include "warnings.inc"

import std/[monotimes, options, strutils, times]
import vendor/results
from pipeline import arenaBytes
import wide, wincodes, alignedbuf, devdesc, devquery, elevation, endpoint, engine, errors, guard, holders, holderwords,
       inventory, openplan, operands, output, plan, refusal, setback, shape, spelling, stop, trace,
       tracewriter, writecheck, win32, win32device, win32error, win32inventory, win32io, win32lock, win32own

{.push raises: [].}

export writecheck

type
  AfterFlush* = proc (dst: Ended[rDst]; p: CopyPlan; outcome: Outcome;
                      q: Completions) {.closure, raises: [], gcsafe.}
    ## RFC-0004's verify seam: called after the flush, while the volumes are
    ## locked and dismounted and the disk handle is open, whatever the flush
    ## and the copy came to (the outcome says). `q` is the session's queue, to
    ## which the disk handle is attached: a second copy (the verify read) runs on
    ## it. Its result is RFC-0004's to carry.

  Notice* = proc (line: string) {.nimcall, raises: [].}
    ## Where the one stderr line of the session goes.

  Clock* = proc (): MonoTime {.nimcall, raises: [], gcsafe.}
    ## The monotonic clock the copy's timing reads (a test substitutes its own).

  HoldAwake* = proc (reason: string): Awake {.nimcall, raises: [].}
    ## win32own's `holdAwake`: the power request held across the copy alone.

  CopyBegan* = proc () {.closure, raises: [], gcsafe.}
    ## Called as the copy begins (the power request held and traced), so the
    ## caller's progress meter counts the copy's time and not the session's.

  HolderWalk* = proc (devices: openArray[string]; stop: StopSignal;
                      skipPid: uint32): HoldersReport {.nimcall, raises: [].}
    ## holders.nim's `findHolders`: the processes holding handles on the NT
    ## devices, but for `skipPid` (windd's own). Run once, after the lock
    ## schedule was exhausted busy, and never on any other way out.

  DeviceOpener* = object
    ## The write handle and what is asked of it. Proc fields, not closures: a
    ## test's fake keeps its record in a global. Every op but `open` takes the
    ## endpoint `open` returned.
    open*: proc (wplan: DeviceWritePlan; spelling: string;
                 stop: StopSignal): Result[Ended[rDst], Setback] {.nimcall, raises: [].}
      ## The disk or volume the plan names, opened; `spelling` is what the user
      ## typed for the target.
    pin*: proc (dst: Ended[rDst]; stop: StopSignal): Called[DiskPin] {.nimcall, raises: [].}
      ## The pin read on the write handle, built as the inventory builds it.
    extent*: proc (dst: Ended[rDst]; stop: StopSignal): Called[VolumePin] {.nimcall, raises: [].}
      ## A volume target's one extent, read on the write handle (s13a).
    handle*: proc (dst: Ended[rDst]): DataHandle {.nimcall, raises: [].}
      ## The write handle itself, lent to the lock of a volume target.
    deviceNumber*: proc (dst: Ended[rDst]; stop: StopSignal): Called[int] {.nimcall, raises: [].}
      ## IOCTL_STORAGE_GET_DEVICE_NUMBER of the write handle: the disk, for a
      ## disk's and a volume's handle alike.
    flush*: proc (dst: Ended[rDst]): Result[void, Cause] {.nimcall, raises: [].}
    update*: proc (dst: Ended[rDst]): Result[void, Cause] {.nimcall, raises: [].}
      ## IOCTL_DISK_UPDATE_PROPERTIES on the disk handle.
    close*: proc (dst: Ended[rDst]) {.nimcall, raises: [].}

  DiskReads* = object
    ## What the session asks of the system about a disk by its number, with no
    ## handle of the write: the identity and the volume set it re-checks.
    pinOf*: proc (disk: int; stop: StopSignal): Called[DiskPin] {.nimcall, raises: [].}
      ## The pin of `\\.\PhysicalDrive<disk>` through its own zero-access open:
      ## a volume target's disk, whose layout its volume handle cannot read.
    volumesOn*: proc (disk: int): Result[seq[VolumeInfo], ListFailure] {.nimcall, raises: [].}
      ## The volumes with an extent on the disk, with their GUID paths and extents.

  CopyPorts* = object
    ## The seams every copy takes, to a file or to a device: the monotonic
    ## clock, the power request held across the copy, and the engine's buffer
    ## allocator. `alloc` nil is the product's choice, which depends on the
    ## target (`seam.allocatorFor`) and is made by the one that knows it (cli's
    ## runCopy); a supplied one is used as given, on every path.
    now*: Clock = getMonoTime
    hold*: HoldAwake = holdAwake
    alloc*: BufAlloc

  DevicePorts* = object
    ## What only the device session substitutes: `opener` is the write handle,
    ## `disks` the by-number reads, `locks` win32lock's port, `holders` the walk
    ## a busy-exhausted lock is answered with, `notice` the stderr line, and
    ## `elevated` the token question the write-open's policy hint asks.
    opener*: DeviceOpener
    disks*: DiskReads
    locks*: LockPort
    holders*: HolderWalk
    notice*: Notice
    elevated*: Elevated

  RunPorts* = object
    ## Everything a run substitutes in a test, as one value: `realPorts()` is
    ## the product's.
    copy*: CopyPorts
    device*: DevicePorts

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

  WriteJob* = object
    ## What one run asks for, as data. `spelling` is what the user typed for the
    ## target (the errors and the `open` trace line); `writeThrough` is
    ## oflag=sync, which the plan carries and nothing forces; `plan` is the
    ## request the plan is made from; `status` decides the stderr line;
    ## `src` and `obs` are the copy's source and its observer.
    spelling*: string
    writeThrough*: bool
    plan*: PlanRequest
    queueDepth*: Option[Depth]   ## --queue-depth, for both sides; none: the default shape
    status*: Option[Status]
    src*: Ended[rSrc]
    obs*: Observer
    afterFlush*: AfterFlush
    began*: CopyBegan            ## called as the copy begins; nil: nothing

# ---- the Win32 opener ---------------------------------------------------------

proc handleOf(dst: Ended[rDst]): DataHandle =
  ## The handle behind an endpoint `realOpen` made. Any other endpoint here is a
  ## caller's mistake (an object conversion Defect), never a silent wrong handle.
  OverlappedEndpoint(dst.endpoint).dataOf

proc realOpen(wplan: DeviceWritePlan; spelling: string;
              stop: StopSignal): Result[Ended[rDst], Setback] =
  ## The plan's disk by number, or its volume by its GUID path as the device
  ## (`\\?\Volume{G}`, as win32lock opens it): the volume spelling makes
  ## openDevice apply FSCTL_ALLOW_EXTENDED_DASD_IO, so the trailing sectors
  ## past the file system's end are written too.
  let t = wplan.target
  let dplan = wplan.device
  let d = case t.kind
    of tkVolume:
      openDevice(deviceName(t.member.guidPath), spelling, stop, spec = esVolume, dplan = dplan)
    of tkDisk:
      openDevice("\\\\.\\PhysicalDrive" & $t.diskNumber, spelling, stop, spec = esDisk, dplan = dplan)
  if d.isErr: return err(d.error)
  ok(Endpoint(d.get).asEnd(rDst))

proc realPin(dst: Ended[rDst]; stop: StopSignal): Called[DiskPin] =
  readDiskPin(handleOf(dst), stop)

proc realExtent(dst: Ended[rDst]; stop: StopSignal): Called[VolumePin] =
  readVolumePin(handleOf(dst), stop)

proc realHandle(dst: Ended[rDst]): DataHandle = handleOf(dst)

proc realDeviceNumber(dst: Ended[rDst]; stop: StopSignal): Called[int] =
  let q = ?call(handleOf(dst), ioctlDeviceNumber, stop)
  if q.isErr: return failed(q.error)
  if not isDiskType(q.get.deviceType):
    return failed(ownCause("the write handle is not a disk"))
  answered(int(q.get.deviceNumber))

proc realVolumesOn(disk: int): Result[seq[VolumeInfo], ListFailure] =
  volumesOn(disk)

proc realFlush(dst: Ended[rDst]): Result[void, Cause] =
  if flushFileBuffers(handleOf(dst)) == 0: return err(lastCause())
  ok()

const ioctlUpdateProperties = Ioctl[void, void](IOCTL_DISK_UPDATE_PROPERTIES)

proc realUpdate(dst: Ended[rDst]): Result[void, Cause] =
  call(handleOf(dst), ioctlUpdateProperties)

proc realClose(dst: Ended[rDst]) =
  ## The one explicit close: the owner is replaced by an empty one, which
  ## releases the handle it held. The endpoint stays, with no handle.
  OverlappedEndpoint(dst.endpoint).releaseHandle()

proc sayErr(line: string) = say(sErr, line)

proc realPorts*(): RunPorts =
  ## The Win32 ports: the write handle, the disk reads, the lock port, the
  ## handle-table walk, stderr, the real clock and power request. The
  ## allocator is left to the target (`CopyPorts.alloc`).
  RunPorts(
    copy: CopyPorts(),
    device: DevicePorts(
      opener: DeviceOpener(open: realOpen, pin: realPin, extent: realExtent, handle: realHandle,
                           deviceNumber: realDeviceNumber, flush: realFlush, update: realUpdate,
                           close: realClose),
      disks: DiskReads(pinOf: readDiskPinOf, volumesOn: realVolumesOn),
      locks: realPort, holders: findHolders, notice: sayErr, elevated: processIsElevated))

# ---- the session ---------------------------------------------------------------

type
  Session = object
    ## What the steps leave for the finally: how far they got, and what they hold.
    dst: Ended[rDst]
    spelling: string
    plan: CopyPlan
    shape: Shape        ## what step 3 fitted: the depths and ring the copy runs at
    held: Held          ## nothing until the lock verdict was vHeld; `release` of nothing is nothing
    copied: bool        ## step 7 was entered: the finally flushes, verifies and updates
    fin: Finished

proc enter*(env: CopyEnv; p: Phase) =
  ## Advance the caller's `Phase`.
  env.phase[] = p

proc setupFailure(s: Session; stop: StopSignal; context: string; c: Cause): Setback =
  ## A query of the write handle that failed: a set-up failure (opOpen, exit 2)
  ## about the target, with what was being asked of it. A call that came back
  ## cancelled under the stop is the stop (`setbackOf`), not a failure.
  setbackOf(inContext(c, opOpen, rDst, 0, s.spelling, context), stop)

template blocked(stop: StopSignal; call: untyped): untyped =
  ## stop.nim's `blocking`, ending the session as the stop; for a proc
  ## returning Result[_, Setback].
  blocking(stop, err(Setback(kind: sbStopped)), call)

template asked(s: Session; stop: StopSignal; context: string; call: untyped): untyped =
  ## One query of the write handle, as a region of its own: the call's value,
  ## or the enclosing proc returns the setback (the stop, or the set-up failure
  ## `context` names). For a proc returning Result[_, Setback].
  let answer = blocked(stop, call)
  if answer.isErr: return err(Setback(kind: sbStopped))
  if answer.get.isErr: return err(setupFailure(s, stop, context, answer.get.error))
  answer.get.get

proc refused(why: Why): Setback =
  Setback(kind: sbRefused, refusal: aboutSide(why, rDst))

proc steps(s: var Session; c: Confirmed; job: WriteJob; env: CopyEnv;
           dev: DevicePorts): Result[void, Setback] =
  ## Steps 2 to 7, each a return on its own way out; the finally in `writeSession`
  ## reads `s` to know what to give back.
  let stop = env.stop
  let tr = env.tr
  # 2. The pin on the write handle, against the one the guard cleared. A volume
  # handle gives its own extent first (the volume itself has not moved), then
  # the disk's pin through the disk (the disk under it is the one confirmed).
  let ct = c.clearance.target
  const pinContext = "reading the disk identity on the write handle"
  let pinRead = case ct.kind
    of tkVolume:
      let ex = asked(s, stop, "reading the volume extent on the write handle",
                     dev.opener.extent(s.dst, stop))
      if ex != ct.extent: return err(refused(Why(kind: wTargetChanged)))
      asked(s, stop, pinContext, dev.disks.pinOf(ct.diskNumber, stop))
    of tkDisk: asked(s, stop, pinContext, dev.opener.pin(s.dst, stop))
  if pinRead != c.clearance.pin: return err(refused(Why(kind: wTargetChanged)))

  # 3. The plan, with the size refusal, before any lock; then the shape the
  # budget allows. One slot that does not fit is the allocation failure, which
  # (as the allocator's refusal does) ends the session before any lock or write.
  let tuned = tune(job.queueDepth, job.src.endpoint.maxDepth, s.dst.endpoint.maxDepth)
  let planned = plan(job.plan, job.src.endpoint.info, s.dst.endpoint.info)
  if planned.isErr: return err(Setback(kind: sbRefused, refusal: planned.error))
  s.plan = planned.get
  let fitted = fit(tuned, s.plan, env.budget)
  if not fitted.fits:
    return err(Setback(kind: sbFailed, err: allocFailure(int(fitted.need),
                                                         systemCause(errNotEnoughMemory),
                                                         fitRemedy)))
  s.shape = fitted.shape
  tr.emit pipelineXfer(s.plan.transfer, int(s.shape.readDepth), int(s.shape.writeDepth),
                       int(s.shape.slots), prDevice, asked = job.queueDepth)
  if job.status != some(stNone):
    for cut in fitted.cuts: dev.notice(notice(cut).strip(leading = false))

  # 4. The locks. Whatever the verdict, every event the adapter made is traced,
  # in its order; a failure or a stop has already given back what it held. A set
  # that stayed busy through the schedule is asked who holds it, once, outside
  # the schedule's budget: the walk's words become the error's hint, and the
  # walk is traced. The stop reaches the walk, so a Ctrl+C ends it with what it
  # has; the exit stays 2, the lock's own.
  var run = case ct.kind
    of tkVolume: lockLent(ct.diskNumber, ct.member, dev.opener.handle(s.dst), stop, dev.locks)
    of tkDisk: lockSet(c.clearance.volumes, stop, dev.locks)
  for ev in run.events: tr.emit ev
  if run.held.isErr:
    var setback = run.held.error
    if run.busy.isSome and setback.kind == sbFailed:
      let busy = run.busy.get
      # Only the busy member: the lock succeeded on the others.
      let report = dev.holders([busy.device], stop, uint32(currentProcessId()))
      tr.emit holdersEvent(busy, report)
      setback.err = withHolders(setback.err, busy, report)
    return err(setback)
  s.held = move(run.held.get)

  # 5. The volume set again, by the write handle's own device number.
  let dn = asked(s, stop, "reading the device number of the write handle",
                 dev.opener.deviceNumber(s.dst, stop))
  # The enumeration is stop-less and synchronous: outside the region, as cli's
  # copyToFile keeps its copy. Its own failure under the stop is the stop, and a
  # stop that arrived meanwhile is seen here.
  let now = dev.disks.volumesOn(dn)
  if now.isErr: return err(setupFailure(s, stop, now.error.step, now.error.cause))
  if stop.stopped: return err(Setback(kind: sbStopped))
  if not stillConfirmed(now.get, c.clearance):
    return err(refused(Why(kind: wVolumesChanged)))

  # 6. The one line.
  if job.status != some(stNone):
    let line = lockedLine(c.clearance.volumes)
    if line.len > 0: dev.notice(line)

  # 7. The copy. From here the finally flushes, verifies and updates, and a
  # Defect is a Defect during the copy. A stop seen here ends the session before
  # any byte: nothing was written.
  if stop.stopped: return err(Setback(kind: sbStopped))
  env.enter phDuringCopy
  s.copied = true
  block:
    # RFC-0003 s26: a power request held across the copy alone, as cli.nim's
    # copyToFile holds it; its owner clears and closes it on every way out.
    # The copy's clock starts once the request is held and traced: the done
    # line's ns, and the summary's rate (`Finished.copyNs`), time the copy call.
    let awake = env.ports.hold("windd: copying to " & job.spelling)
    tr.emit TraceEvent(kind: teAwake, awakeOk: awake.ok, awakeStep: awake.step,
                       awakeCode: awake.code)
    if job.began != nil: job.began()
    let began = env.ports.now()
    s.fin.outcome = copy(s.plan, job.src, s.dst, s.shape, env.q, onConfirmed(job.obs), stop,
                         env.ports.alloc)
    s.fin.copyNs = (env.ports.now() - began).inNanoseconds
  tr.emit TraceEvent(kind: teDone, doneIn: s.fin.outcome.bytesIn, doneOut: s.fin.outcome.bytesOut,
                     doneNs: s.fin.copyNs,
                     srcMode: job.src.endpoint.mode, dstMode: s.dst.endpoint.mode)
  env.enter phAfterDeviceCopy
  ok()

proc cleanup(s: var Session; ct: ClearanceTarget; afterFlush: AfterFlush; env: CopyEnv;
             dev: DeviceOpener) =
  ## Steps 8 to 12, as far as the steps got (the table in the module doc). `ct`
  ## is the confirmed clearance's target: a volume target is locked on the
  ## write handle and re-reads no partition table. Under
  ## `shielded`: a Ctrl+C that lands here cancels nothing, and the flush, the
  ## verify, the update and the unlocks run to their end.
  let stop = env.stop
  let tr = env.tr
  shielded(stop, quiet):
    if s.copied:
      let fl = dev.flush(s.dst)
      if fl.isErr:
        s.fin.flush = some(inContext(fl.error, opFlush, rDst, 0, s.spelling))
      else:
        tr.emit TraceEvent(kind: teFlush, flushRole: rDst)
      if afterFlush != nil:
        tr.emit TraceEvent(kind: teVerify)
        afterFlush(s.dst, s.plan, s.fin.outcome, env.q)
      if ct.kind == tkDisk:
        let up = dev.update(s.dst)
        if up.isErr: s.fin.updateFailed = some(up.error)
        else: tr.emit TraceEvent(kind: teUpdate, updateDisk: ct.diskNumber)
    for ev in release(s.held): tr.emit ev
    # `quiet` goes to nothing: release takes no signal and the handle ops are
    # synchronous; the shield (no cancel reaches them) is what matters here.
    dev.close(s.dst)

proc writeSession*(c: Confirmed; job: WriteJob; env: CopyEnv;
                   dev: DevicePorts): Result[Finished, Setback] =
  ## The session (the module doc has the steps and the table): the confirmed
  ## target, what this run asks (`job`), the env every copy runs in and the
  ## device ports it is done through. An
  ## err is a setback before the copy: nothing was written. An ok is a copy that was entered,
  ## however it ended: the outcome, the flush and the update say how. `env.phase`
  ## is the caller's, advanced to `phDuringCopy` when step 7 begins and to
  ## `phAfterDeviceCopy` when the copy returns, so a Defect before the copy reads as
  ## before it and one in the cleanup as after it.
  let stop = env.stop
  let tr = env.tr
  let wplan = deviceWritePlan(c, job.writeThrough)
  let opened = blocked(stop, dev.opener.open(wplan, job.spelling, stop))
  if opened.isErr:
    # The write-open's own refusal (CreateFile, stamped `createRefused` where it
    # is made) is where the removable-media policy and write-protect hints
    # belong; any other failure out of the open is not a policy refusal.
    var failure = opened.error
    if failure.kind == sbFailed and failure.err.createRefused:
      failure.err = withWriteHint(failure.err, true, true, dev.elevated)
    return err(failure)
  var s = Session(dst: opened.get, spelling: job.spelling)
  tr.emit TraceEvent(kind: teOpen, info: s.dst.endpoint.facts)
  var early: Result[void, Setback]
  try:
    early = steps(s, c, job, env, dev)
  finally:
    # A Defect propagating through here is a bug: no ioctl is made on a disk in an
    # unknown state, and process exit closes the handles, which unlocks the volumes.
    if getCurrentException() == nil:
      cleanup(s, c.clearance.target, job.afterFlush, env, dev.opener)
  if early.isErr: return err(early.error)
  ok(s.fin)
