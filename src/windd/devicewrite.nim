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
##     (win32lock's lent `LockOn`), so any other handle on it makes the lock fail.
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
## Seams, nimcall procs as win32lock's `LockPort`: `DeviceOpener` is the write
## handle and what is asked of it (open, pin, extent, the disk's pin by number,
## the handle itself for the lock, device number, the volumes by number, flush,
## update, close), `LockPort` is win32lock's own, `HolderWalk` is the
## handle-table walk (holders.nim's `findHolders` in the product), and `Notice`
## is the stderr line. `realOpener` opens `\\.\PhysicalDriveN` for the disk of
## the plan, or `\\?\Volume{G}` for its volume; its handle ops take the endpoint
## it returned and no other.

include "warnings.inc"

import std/[algorithm, options, sequtils, strutils]
import vendor/results
import alignedbuf, devdesc, devquery, endpoint, engine, errors, guard, holders, holderwords,
       inventory, openplan, operands, output, plan, refusal, setback, spelling, stop, trace,
       tracewriter, win32, win32device, win32error, win32inventory, win32io, win32lock, win32own

{.push raises: [].}

type
  Finished* = object
    ## How the session ended once the copy had started: the engine's outcome, the
    ## flush's error (cli's `copyClass` classes it with the ending) and the
    ## update's failure, which is a warning line and exit 0.
    outcome*: Outcome
    flush*: Option[WinddError]
    updateFailed*: Option[Cause]

  AfterFlush* = proc (dst: Ended[rDst]; p: CopyPlan; outcome: Outcome) {.closure, raises: [], gcsafe.}
    ## RFC-0004's verify seam: called after the flush, while the volumes are
    ## locked and dismounted and the disk handle is open, whatever the flush
    ## and the copy came to (the outcome says). Its result is RFC-0004's to carry.

  Notice* = proc (line: string) {.nimcall, raises: [].}
    ## Where the one stderr line of the session goes.

  HolderWalk* = proc (devices: openArray[string]; stop: StopSignal;
                      skipPid: uint32): HoldersReport {.nimcall, raises: [].}
    ## holders.nim's `findHolders`: the processes holding handles on the NT
    ## devices, but for `skipPid` (windd's own). Run once, after the lock
    ## schedule was exhausted busy, and never on any other way out.

  DeviceOpener* = object
    ## The write handle and what is asked of it. Proc fields, not closures: a
    ## test's fake keeps its record in a global. Every op but `open` and
    ## `volumesOn` takes the endpoint `open` returned.
    open*: proc (dplan: DevicePlan; disk: int; spelling: string;
                 stop: StopSignal): Result[Ended[rDst], Setback] {.nimcall, raises: [].}
      ## The disk opened by the plan; `spelling` is what the user typed for the target.
    pin*: proc (dst: Ended[rDst]; stop: StopSignal): Called[DiskPin] {.nimcall, raises: [].}
      ## The pin read on the write handle, built as the inventory builds it.
    extent*: proc (dst: Ended[rDst]; stop: StopSignal): Called[VolumePin] {.nimcall, raises: [].}
      ## A volume target's one extent, read on the write handle (s13a).
    pinOfDisk*: proc (disk: int; stop: StopSignal): Called[DiskPin] {.nimcall, raises: [].}
      ## The pin of `\\.\PhysicalDrive<disk>` through its own zero-access open:
      ## a volume target's disk, whose layout its volume handle cannot read.
    handle*: proc (dst: Ended[rDst]): WinFileHandle {.nimcall, raises: [].}
      ## The write handle itself, lent to the lock of a volume target.
    deviceNumber*: proc (dst: Ended[rDst]; stop: StopSignal): Called[int] {.nimcall, raises: [].}
      ## IOCTL_STORAGE_GET_DEVICE_NUMBER of the write handle: the disk, for a
      ## disk's and a volume's handle alike.
    volumesOn*: proc (disk: int): Result[seq[VolumeInfo], ListFailure] {.nimcall, raises: [].}
      ## The volumes with an extent on the disk, with their GUID paths and extents.
    flush*: proc (dst: Ended[rDst]): Result[void, Cause] {.nimcall, raises: [].}
    update*: proc (dst: Ended[rDst]): Result[void, Cause] {.nimcall, raises: [].}
      ## IOCTL_DISK_UPDATE_PROPERTIES on the disk handle.
    close*: proc (dst: Ended[rDst]) {.nimcall, raises: [].}

# ---- the Win32 opener ---------------------------------------------------------

proc handleOf(dst: Ended[rDst]): WinFileHandle =
  ## The handle behind an endpoint `realOpen` made. Any other endpoint here is a
  ## caller's mistake (an object conversion Defect), never a silent wrong handle.
  borrow(OverlappedEndpoint(dst.endpoint).fh)

proc realOpen(dplan: DevicePlan; disk: int; spelling: string;
              stop: StopSignal): Result[Ended[rDst], Setback] =
  ## The disk by number, or the plan's volume by its GUID path as the device
  ## (`\\?\Volume{G}`, as win32lock opens it): the volume spelling makes
  ## openDevice apply FSCTL_ALLOW_EXTENDED_DASD_IO, so the trailing sectors
  ## past the file system's end are written too.
  let d = if dplan.volume.isSome:
            openDevice(deviceName(dplan.volume.get), spelling, stop, spec = esVolume, dplan = dplan)
          else:
            openDevice("\\\\.\\PhysicalDrive" & $disk, spelling, stop, spec = esDisk, dplan = dplan)
  if d.isErr: return err(d.error)
  ok(Endpoint(d.get).asEnd(rDst))

proc realPin(dst: Ended[rDst]; stop: StopSignal): Called[DiskPin] =
  readDiskPin(handleOf(dst), stop)

proc realExtent(dst: Ended[rDst]; stop: StopSignal): Called[VolumePin] =
  readVolumePin(handleOf(dst), stop)

proc realPinOfDisk(disk: int; stop: StopSignal): Called[DiskPin] =
  let z = openZero("\\\\.\\PhysicalDrive" & $disk)
  if z.isErr: return failed(z.error)
  readDiskPin(borrow(z.get), stop)

proc realHandle(dst: Ended[rDst]): WinFileHandle = handleOf(dst)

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
  OverlappedEndpoint(dst.endpoint).fh = Owned[WinFileHandle]()

const realOpener* = DeviceOpener(open: realOpen, pin: realPin, extent: realExtent,
                                 pinOfDisk: realPinOfDisk, handle: realHandle,
                                 deviceNumber: realDeviceNumber, volumesOn: realVolumesOn,
                                 flush: realFlush, update: realUpdate, close: realClose)

proc sayErr(line: string) = say(sErr, line)

# ---- the re-enumeration ---------------------------------------------------------

func stillConfirmed*(now: openArray[VolumeInfo]; c: Clearance): bool =
  ## Whether the volumes enumerated once the locks are held are the ones
  ## confirmed. A disk target: the same GUID set, exactly (`guids`). A volume
  ## target: a volume with the confirmed GUID path still sits at the confirmed
  ## extent (another volume at that extent, or the GUID gone or moved, is a
  ## change); the disk's other volumes are not this write's.
  if c.extent.isNone:
    var found: seq[string] = @[]
    for v in now: found.add v.guidPath
    return sorted(found) == guids(c.volumes)
  if c.volumes.members.len != 1: return false
  let e = c.extent.get
  for v in now:
    if v.guidPath == c.volumes.members[0].guidPath:
      return v.extents == @[(disk: e.disk, off: e.off, len: e.len)]
  false

# ---- the words -----------------------------------------------------------------

func memberWord*(m: VolumeMember): string =
  ## What a message calls a member: its drive letter (`E:`), or its GUID path
  ## when it has none.
  if m.letter.isSome: m.letter.get & ":" else: m.guidPath

func lockedLine*(s: VolumeSet): string =
  ## `locked and dismounted E:, F: on disk N`: each member by `memberWord`.
  ## Empty for a set with no member.
  if s.members.len == 0: return ""
  "locked and dismounted " & s.members.mapIt(memberWord(it)).join(", ") & " on disk " & $s.disk

func withHolders*(e: WinddError; busy: VolumeMember; r: HoldersReport): WinddError =
  ## The busy-exhausted lock error with the walk's words as its hint (after the
  ## code): `locking target \\?\Volume{G}\: Access is denied (error 5); E: is in
  ## use; held by: pwsh.exe (51000) \Device\HarddiskVolume4\held.bin; ...`.
  result = e
  result.hint = inUseWords(memberWord(busy), r)

func holdersEvent*(busy: VolumeMember; r: HoldersReport): TraceEvent =
  ## The `holders` trace line of the walk's report, for the busy member.
  TraceEvent(kind: teHolders, holdersVol: busy.guidPath, found: r.holders.len,
             uninspectable: r.uninspectable.len, stalled: r.stalled, visited: r.visited,
             named: r.named)

func writtenAndFlushed*(f: Finished): bool =
  ## Whether the session may say the disk was written and flushed: the copy
  ## ran to its end and the flush was good.
  f.outcome.ending.kind == ekEnded and f.flush.isNone

func updateFailedLine*(disk: int; c: Cause; wroteAndFlushed: bool): string =
  ## The warning when IOCTL_DISK_UPDATE_PROPERTIES failed (a warning, never an
  ## exit class; printed under every status=). After a good write and flush
  ## (`writtenAndFlushed`) it says so; otherwise it claims neither, only that
  ## Windows did not re-read the partition table.
  let how = " (" & $c & "): unplug and replug it, or for a fixed disk run Update-HostStorageCache"
  if wroteAndFlushed:
    "warning: disk " & $disk & " was written and flushed, but Windows did not re-read its " &
      "partition table" & how
  else:
    "warning: Windows did not re-read disk " & $disk & "'s partition table" & how &
      " before using it"

# ---- the session ---------------------------------------------------------------

type
  Session = object
    ## What the steps leave for the finally: how far they got, and what they hold.
    dst: Ended[rDst]
    disk: int
    volume: bool        ## a volume target: locked on `dst`'s handle, no table re-read
    spelling: string
    plan: CopyPlan
    held: Held          ## nothing until the lock verdict was vHeld
    holding: bool       ## `held` holds the set's locks
    copied: bool        ## step 7 was entered: the finally flushes, verifies and updates
    fin: Finished

proc setupFailure(s: Session; stop: StopSignal; context: string; c: Cause): Setback =
  ## A query of the write handle that failed: a set-up failure (opOpen, exit 2)
  ## about the target, with what was being asked of it. A call that came back
  ## cancelled under the stop is the stop (`setbackOf`), not a failure.
  setbackOf(inContext(c, opOpen, rDst, 0, s.spelling, context), stop)

template blocking(stop: StopSignal; call: untyped): untyped =
  ## One blocking call of the session, and only that call, is the cancellable
  ## region (cli's `blockingStep` is the same rule): a press cancels it, and
  ## nothing between two calls can be cancelled. The stop is checked first: once
  ## it is up the call is not made and the session ends as the stop. For use in
  ## a proc returning Result[_, Setback].
  if stop.stopped: return err(Setback(kind: sbStopped))
  cancellable(stop, call)

proc refused(why: Why): Setback =
  Setback(kind: sbRefused, refusal: aboutSide(why, rDst))

proc steps(s: var Session; c: Confirmed; req: PlanRequest; src: Ended[rSrc]; obs: Observer;
           phase: var Phase; stop: StopSignal; tr: Tracer; status: Option[Status]; open: DeviceOpener;
           locks: LockPort; walk: HolderWalk; notice: Notice; alloc: BufAlloc): Result[void, Setback] =
  ## Steps 2 to 7, each a return on its own way out; the finally in `writeSession`
  ## reads `s` to know what to give back.
  # 2. The pin on the write handle, against the one the guard cleared. A volume
  # handle gives its own extent first (the volume itself has not moved), then
  # the disk's pin through the disk (the disk under it is the one confirmed).
  let extent = c.clearance.extent
  if extent.isSome:
    let ex = blocking(stop, open.extent(s.dst, stop))
    if ex.isErr: return err(Setback(kind: sbStopped))
    if ex.get.isErr:
      return err(setupFailure(s, stop, "reading the volume extent on the write handle", ex.get.error))
    if ex.get.get != extent.get: return err(refused(Why(kind: wTargetChanged)))
  let pinRead = if extent.isSome: blocking(stop, open.pinOfDisk(s.disk, stop))
                else: blocking(stop, open.pin(s.dst, stop))
  if pinRead.isErr: return err(Setback(kind: sbStopped))
  if pinRead.get.isErr:
    return err(setupFailure(s, stop, "reading the disk identity on the write handle", pinRead.get.error))
  if pinRead.get.get != c.clearance.pin: return err(refused(Why(kind: wTargetChanged)))

  # 3. The plan, with the size refusal, before any lock.
  let planned = plan(req, src.endpoint.info, s.dst.endpoint.info)
  if planned.isErr: return err(Setback(kind: sbRefused, refusal: planned.error))
  s.plan = planned.get
  tr.emit TraceEvent(kind: teXfer, size: s.plan.transfer)

  # 4. The locks. Whatever the verdict, every event the adapter made is traced,
  # in its order; a failure or a stop has already given back what it held. A set
  # that stayed busy through the schedule is asked who holds it, once, outside
  # the schedule's budget: the walk's words become the error's hint, and the
  # walk is traced. The stop reaches the walk, so a Ctrl+C ends it with what it
  # has; the exit stays 2, the lock's own.
  let on = if s.volume: LockOn(lent: true, handle: open.handle(s.dst)) else: LockOn(lent: false)
  var run = lockSet(c.clearance.volumes, stop, locks, on)
  for ev in run.events: tr.emit ev
  if run.held.isErr:
    var setback = run.held.error
    if run.busy.isSome and setback.kind == sbFailed:
      let members = c.clearance.volumes.members
      let busy = members[run.busy.get]
      let report = walk(members.mapIt(it.device), stop, uint32(currentProcessId()))
      tr.emit holdersEvent(busy, report)
      setback.err = withHolders(setback.err, busy, report)
    return err(setback)
  s.held = move(run.held.get)
  s.holding = true

  # 5. The volume set again, by the write handle's own device number.
  let dn = blocking(stop, open.deviceNumber(s.dst, stop))
  if dn.isErr: return err(Setback(kind: sbStopped))
  if dn.get.isErr:
    return err(setupFailure(s, stop, "reading the device number of the write handle", dn.get.error))
  # The enumeration is stop-less and synchronous: outside the region, as cli's
  # copyToFile keeps its copy. Its own failure under the stop is the stop, and a
  # stop that arrived meanwhile is seen here.
  let now = open.volumesOn(dn.get.get)
  if now.isErr: return err(setupFailure(s, stop, now.error.step, now.error.cause))
  if stop.stopped: return err(Setback(kind: sbStopped))
  if not stillConfirmed(now.get, c.clearance):
    return err(refused(Why(kind: wVolumesChanged)))

  # 6. The one line.
  if status != some(stNone):
    let line = lockedLine(c.clearance.volumes)
    if line.len > 0: notice(line)

  # 7. The copy. From here the finally flushes, verifies and updates, and a
  # Defect is a Defect during the copy. A stop seen here ends the session before
  # any byte: nothing was written.
  if stop.stopped: return err(Setback(kind: sbStopped))
  phase = phDuringCopy
  s.copied = true
  s.fin.outcome = copy(s.plan, src, s.dst, obs, stop, alloc)
  phase = phAfterDeviceCopy
  ok()

proc cleanup(s: var Session; stop: StopSignal; tr: Tracer; afterFlush: AfterFlush;
             open: DeviceOpener) =
  ## Steps 8 to 12, as far as the steps got (the table in the module doc). Under
  ## `shielded`: a Ctrl+C that lands here cancels nothing, and the flush, the
  ## verify, the update and the unlocks run to their end.
  shielded(stop, quiet):
    if s.copied:
      let fl = open.flush(s.dst)
      if fl.isErr:
        s.fin.flush = some(inContext(fl.error, opFlush, rDst, 0, s.spelling))
      else:
        tr.emit TraceEvent(kind: teFlush, flushRole: rDst)
      if afterFlush != nil:
        tr.emit TraceEvent(kind: teVerify)
        afterFlush(s.dst, s.plan, s.fin.outcome)
      if not s.volume:
        let up = open.update(s.dst)
        if up.isErr: s.fin.updateFailed = some(up.error)
        else: tr.emit TraceEvent(kind: teUpdate, updateDisk: s.disk)
    if s.holding:
      for ev in release(s.held): tr.emit ev
      s.holding = false
    # `quiet` goes to nothing: release takes no signal and the handle ops are
    # synchronous; the shield (no cancel reaches them) is what matters here.
    open.close(s.dst)

proc writeSession*(c: Confirmed; spelling: string; writeThrough: bool; req: PlanRequest;
                   src: Ended[rSrc]; obs: Observer; stop: StopSignal; tr: Tracer;
                   status: Option[Status]; phase: var Phase; afterFlush: AfterFlush = nil;
                   open: DeviceOpener = realOpener; locks: LockPort = realPort;
                   notice: Notice = sayErr; alloc: BufAlloc = newAlignedBuf;
                   walk: HolderWalk = findHolders): Result[Finished, Setback] =
  ## The session (the module doc has the steps and the table). `spelling` is
  ## what the user typed for the target, for the errors and the `open` trace
  ## line; `writeThrough` is oflag=sync, which the plan carries and nothing
  ## forces; `status` decides the stderr line; `alloc` is the engine's buffer
  ## allocator (the seam build's fault allocator, else the real one); `walk` is
  ## the holder walk a busy-exhausted lock is answered with. An err is a setback
  ## before the copy: nothing was written. An ok is a copy that was entered,
  ## however it ended: the outcome, the flush and the update say how. `phase` is
  ## the caller's, advanced to `phDuringCopy` when step 7 begins and to
  ## `phAfterDeviceCopy` when the copy returns, so a Defect before the copy reads as
  ## before it and one in the cleanup as after it.
  let dplan = deviceWritePlan(c, writeThrough)
  # A write plan is built from `c`, so its disk is always the confirmed one; the
  # default is unreachable and only keeps the read total.
  let disk = dplan.disk.get(c.clearance.disk.number)
  let opened = blocking(stop, open.open(dplan, disk, spelling, stop))
  if opened.isErr: return err(opened.error)
  var s = Session(dst: opened.get, disk: disk, volume: dplan.volume.isSome, spelling: spelling)
  tr.emit TraceEvent(kind: teOpen, info: s.dst.endpoint.facts)
  var early: Result[void, Setback]
  try:
    early = steps(s, c, req, src, obs, phase, stop, tr, status, open, locks, walk, notice, alloc)
  finally:
    # A Defect propagating through here is a bug: no ioctl is made on a disk in an
    # unknown state, and process exit closes the handles, which unlocks the volumes.
    if getCurrentException() == nil:
      cleanup(s, stop, tr, afterFlush, open)
  if early.isErr: return err(early.error)
  ok(s.fin)
