## The volume lock adapter (RFC-0002 s7b): opens each volume of a disk's set,
## locks and dismounts them as lockplan.nim orders, and holds them until
## `release`. lockplan decides; this module makes the calls, each at most once,
## and comes back with the events it made as data, because the trace is written
## by the session that owns it (s8b).
##
## Every call goes through `LockPort`, three procs, so each mapping is
## testable without a volume; `realPort` is the Win32 one.
##
## A volume is opened as `\\?\Volume{GUID}` (the device), not with the GUID
## path's trailing backslash, which would open its root directory. Access
## denied and a sharing violation, at the open or at the lock, are busy: someone
## holds the volume open and may let go. Anything else is a failure.
##
## Outcomes: held; a stop (exit 4); a failure (exit 2). A volume that stays busy
## through the whole schedule is `opLock` with the cause of its last attempt,
## the same words as a failure. A failure after some volumes were locked
## releases them before returning, and their unlock events come back too.
##
## `release` is idempotent and never an error: an unlock that fails is only
## ignored (the trace line has no field for it), since
## IOCTL_DISK_UPDATE_PROPERTIES may already have removed the device.

include "warnings.inc"

import std/[options, strutils]
import vendor/results
import devquery, errors, inventory, lockplan, printable, setback, stop, stopwait, trace, wide, win32,
       win32own, wincodes

{.push raises: [].}

type
  VolumeControl* = Ioctl[void, void]

  LockPort* = object
    ## The three calls the adapter makes. Proc fields, not closures: a test's
    ## fake keeps its record in a global.
    open*: proc (device: string; stop: StopSignal): Result[Owned[WinFileHandle], Cause] {.nimcall, raises: [].}
      ## The volume device, GENERIC_READ and GENERIC_WRITE, sharing read and write.
      ## A cancellable region of its own, like `control`: a cancelled open comes
      ## back 995 under the stop.
    control*: proc (h: WinFileHandle; code: VolumeControl; stop: StopSignal): Called[void]
      {.nimcall, raises: [].}
    wait*: proc (ms: int; stop: StopSignal): bool {.nimcall, raises: [].}
      ## Sleep `ms`; true when a stop ended it early (or was already up).

  LockOn = object
    ## Whose handle a member's lock goes on; private, minted by `lockSet` and
    ## `lockLent` only. Not lent: a handle the adapter opens per attempt (a
    ## disk's volumes, s7b). Lent: the one handle the caller holds and writes
    ## through (a volume target, RFC-0002 s13a), unlocked by `release` and never
    ## closed here. Only `lockLent` makes it, and it takes the one member, so a
    ## lent set is of one by construction.
    case lent: bool
    of false: discard
    of true: handle: WinFileHandle

  Held* = object
    ## The locked, dismounted volumes of one disk. `=copy` is an error through
    ## `Owned`, so a second owner of the locks cannot be made.
    port: LockPort
    on: LockOn
    volumes: seq[string]                    ## GUID paths of the locked members, in set order
    handles: seq[Owned[WinFileHandle]]      ## parallel to `volumes` when not lent; empty when lent

  LockRun* = object
    ## `held` is the product or the setback (sbStopped, or sbFailed with opLock or
    ## opDismount naming the volume). `events` is what was done, in order, either way.
    ## `busy` is the member that stayed busy through the whole schedule
    ## (lockplan's vBusy; held by value, so there is no index to go out of range):
    ## the one verdict the session answers with the holder walk (RFC-0002 s14);
    ## none for any other way out.
    held*: Result[Held, Setback]
    events*: seq[TraceEvent]
    busy*: Option[VolumeMember]

proc `=copy`*(dst: var Held; src: Held) {.error.}
  ## Said in words, so the refusal is Held's own and a test can name the hook.

const
  ctlLock* = VolumeControl(FSCTL_LOCK_VOLUME)
  ctlDismount* = VolumeControl(FSCTL_DISMOUNT_VOLUME)
  ctlUnlock* = VolumeControl(FSCTL_UNLOCK_VOLUME)

func deviceName*(guidPath: string): string =
  ## `\\?\Volume{GUID}\` to `\\?\Volume{GUID}`.
  result = guidPath
  result.removeSuffix('\\')

proc realOpen(device: string; stop: StopSignal): Result[Owned[WinFileHandle], Cause] =
  let w = toWide(device)
  cancellable(stop, adopt(createFile(unsafeAddr w[0], GENERIC_READ or GENERIC_WRITE,
                                     FILE_SHARE_READ or FILE_SHARE_WRITE, OPEN_EXISTING, NO_FLAGS)))

proc realControl(h: WinFileHandle; code: VolumeControl; stop: StopSignal): Called[void] =
  cancellable(stop, call(h, code, stop))

proc realWait(ms: int; stop: StopSignal): bool =
  if stop.stopped: return true
  let deadline = getTickCount64() + uint64(max(ms, 0))
  while true:
    let now = getTickCount64()
    if now >= deadline: return stop.stopped
    let left = DWORD(min(deadline - now, 10'u64))
    if stop.hasWake:
      if waitAny([stop.waitable], left) == 0: return true
    else:
      sleepMs(left)
    if stop.stopped: return true

const realPort* = LockPort(open: realOpen, control: realControl, wait: realWait)

proc outcomeOf(c: Cause): LockOutcome =
  ## Busy is someone holding the volume open: access denied or a sharing violation.
  if c.isWin32(errAccessDenied) or c.isWin32(errSharingViolation): lockBusy(c)
  else: lockFailed(c)

proc handleAt(on: LockOn; handles: seq[Owned[WinFileHandle]]; i: int): WinFileHandle =
  ## The handle member `i`'s lock is on: the lent one, or the one opened for it.
  if on.lent: on.handle else: borrow(handles[i])

proc unlockAll(handles: var seq[Owned[WinFileHandle]]; volumes: var seq[string];
               on: LockOn; port: LockPort; events: var seq[TraceEvent]) =
  ## Unlock each held volume in the set's order, then close what was opened
  ## here (a lent handle stays its owner's). A failed unlock is ignored: the
  ## device may be gone.
  for i in 0 ..< volumes.len:
    discard port.control(handleAt(on, handles, i), ctlUnlock, noStop())
    events.add TraceEvent(kind: teUnlock, unlockVol: volumes[i])
  reset(handles)
  reset(volumes)

proc release*(h: var Held): seq[TraceEvent] =
  ## FSCTL_UNLOCK_VOLUME to each volume, then close it. Idempotent: a second
  ## call finds nothing and makes no event.
  result = @[]
  unlockAll(h.handles, h.volumes, h.on, h.port, result)

proc lockFailure(op: IoOp; vol: Printable; c: Cause): Setback =
  Setback(created: false, kind: sbFailed,
          err: WinddError(op: op, role: rDst, endpoint: $vol, cause: c))

proc lockOn(s: VolumeSet; stop: StopSignal; port: LockPort; on: LockOn): LockRun =
  ## Lock every volume of the set, then dismount each, as lockplan.nim orders.
  ## `on` says whose handle each lock goes on.
  var events: seq[TraceEvent] = @[]
  var handles: seq[Owned[WinFileHandle]] = @[]
  var volumes: seq[string] = @[]
  let n = s.members.len
  var lastCause = ownCause("")      # the cause of the latest busy or failed call
  var step = start(n)
  var setbackOut = Setback(kind: sbStopped)
  var busy = none(VolumeMember)
  var finished = false
  while not finished:
    if step.kind == sNeed:
      case step.need.kind
      of nLock:
        let i = step.need.volume
        let attempt = step.need.attempt
        let vol = s.members[i].guidPath
        var outcome = locked()
        if stop.stopped:
          # None starts once the flag is up (interrupt.nim): not even the open,
          # and so no lock line for an attempt that never began.
          setbackOut = Setback(kind: sbStopped)
          finished = true
          continue
        events.add TraceEvent(kind: teLock, lockVol: vol, lockDisk: s.disk, attempt: attempt)
        var opened = if on.lent: Result[Owned[WinFileHandle], Cause].ok(Owned[WinFileHandle]())
                     else: port.open(deviceName(vol), stop)
        if opened.isErr:
          if stop.aborted(opened.error):
            # The open came back cancelled under the stop: the stop, not a failure.
            setbackOut = Setback(kind: sbStopped)
            finished = true
            continue
          outcome = outcomeOf(opened.error)
        else:
          let h = if on.lent: on.handle else: borrow(opened.get)
          let r = port.control(h, ctlLock, stop)
          if r.isErr:
            # Stopped: the handle just opened closes with `opened`.
            setbackOut = Setback(kind: sbStopped)
            finished = true
            continue
          if r.get.isErr:
            outcome = outcomeOf(r.get.error)
          else:
            if not on.lent: handles.add move(opened.get)
            volumes.add vol
        if not outcome.succeeded: lastCause = outcome.cause
        step = afterLock(n, i, attempt, outcome)
      of nWait:
        let w = step.need
        step = afterWait(w.waitVolume, w.waitAttempt, port.wait(w.ms, stop))
      of nDismount:
        let i = step.need.dismountVolume
        let vol = s.members[i].guidPath
        events.add TraceEvent(kind: teDismount, dismountVol: vol)
        var outcome = locked()
        let r = port.control(handleAt(on, handles, i), ctlDismount, stop)
        if r.isErr:
          setbackOut = Setback(kind: sbStopped)
          finished = true
          continue
        if r.get.isErr:
          outcome = lockFailed(r.get.error)
          lastCause = r.get.error
        step = afterDismount(n, i, outcome)
    else:
      let v = step.verdict
      case v.kind
      of vHeld:
        var held = Held(port: port, on: on, volumes: move(volumes), handles: move(handles))
        return LockRun(held: Result[Held, Setback].ok(move(held)), events: events)
      of vStopped:
        setbackOut = Setback(kind: sbStopped)
      of vBusy:
        setbackOut = lockFailure(opLock, memberWord(s.members[v.busyVolume]), lastCause)
        busy = some(s.members[v.busyVolume])
      of vFailed:
        # A lock that failed is a lock failure; a dismount failure leaves every
        # volume held, so the dismount is the one whose index is below the held count.
        let op = if volumes.len == n: opDismount else: opLock
        setbackOut = lockFailure(op, memberWord(s.members[v.failedVolume]), v.failure)
      finished = true
  unlockAll(handles, volumes, on, port, events)
  LockRun(held: Result[Held, Setback].err(setbackOut), events: events, busy: busy)

proc lockSet*(s: VolumeSet; stop: StopSignal; port: LockPort = realPort): LockRun =
  ## Lock and dismount every volume of a disk's set, each on a handle opened for it.
  lockOn(s, stop, port, LockOn(lent: false))

proc lockLent*(disk: int; member: VolumeMember; handle: WinFileHandle; stop: StopSignal;
               port: LockPort = realPort): LockRun =
  ## Lock and dismount the one volume of a volume target on the very handle that
  ## writes (RFC-0002 s13a), so any other handle on the volume makes the lock
  ## fail. The handle stays its owner's: `release` unlocks it, never closes it.
  lockOn(VolumeSet(disk: disk, members: @[member]), stop, port, LockOn(lent: true, handle: handle))
