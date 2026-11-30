## Ctrl+C, Ctrl+Break and console close: an atomic stop flag, a manual-reset
## stop event, and a gate that holds the system's handler thread until the main
## thread has finished its orderly stop. The process's signal is `stopSignal()`
## (stop.nim); the engine, the CLI and devquery take it as a value, and reach the
## cancellable region through it.
##
## The first press sets the flag, sets the event (which ends devquery's ioctl wait)
## and posts the waker (the only thing that ends the engine's wait in `reap`)
## and, only while the main thread is inside the
## cancellable region (`cancellable`: the pre-copy probes, opens and
## queries), calls CancelSynchronousIo on it. The flag and the event come
## first so a thread the cancel releases already sees `stopped`. Outside the
## region (the copy's finalisation, the write probe's restore, the report) a
## press cancels nothing: the main thread sees the flag where the region
## closes. The region is one blocking call wide (the CLI checks the stop before
## each call, so none starts once the flag is up), but a call can start between
## a check and the press, or after a shielded step ends, so the handler repeats
## the cancel on a short period for as long as it waits. The handler waits for
## the main thread, so the process exits 4
## through the normal path. A second press
## while the first is still being handled returns FALSE at once: the default
## handler terminates the process. A forced second press is the operator's
## explicit override of an orderly stop that is taking too long.
##
## RFC-0009 B4: a parent that relaunches elevated yields its stop (`yieldStop`).
## From then the handler is in waiter mode: it raises the stop (`raiseStop`) and
## returns, with no cancel rounds (`driveStop`) and no hold, because the elevated
## child, which has the console, does the stopping and the parent only waits.
##
## The handler runs on a thread the system creates and takes no argument, so
## what it reads is the one process global here, `state`. It touches only that
## object's flag, events and region, indexes nothing and allocates nothing.
##
## The system can start that thread at any moment until the process is gone, and
## nothing can make it wait or tell it to stay away, so `state` outlives it: its
## events are closed only by the system at process end, or when a later
## `initInterrupt` replaces them (a test's, with its handler threads joined).

include "warnings.inc"

import std/[atomics, options]
import vendor/results
import counter, errors, stop, win32, win32error, win32own

{.push raises: [].}

type Interrupt = object
  flag: Atomic[bool]
  kind: Atomic[StopKind]   # stored before the flag; a close escalates an interrupt
  handling: Atomic[bool]   # a press is being handled; the next one is the override
  waiter: Atomic[bool]     # the parent has yielded its stop (yieldStop): the handler only raises it
  rounds: Atomic[int]      # passes the handler has made through {check region, cancel}
  closeWait: Atomic[uint32]  # the bound a close holds to, ms; closeWaitMs unless a test sets it
  stopEvent: Owned[EventHandle]    # manual-reset, set by the handler beside the flag
  finished: Owned[EventHandle]     # manual-reset, set when the main thread is done
  mainThread: Owned[ThreadHandle]  # a real handle to the thread to cancel, for CancelSynchronousIo
  region: Region

proc `=destroy`(s: Interrupt) =
  ## Nothing: a global's destructor runs at the end of the main module, and a press
  ## then would find its events closed. The fields are replaced by assignment, which
  ## does close what they held, and the system closes the last ones.
  discard

var state: Interrupt

const closeWaitMs = 4500'u32
  ## CTRL_CLOSE_EVENT: the system terminates the process about five seconds after
  ## the handler is called (SetConsoleCtrlHandler / HandlerRoutine documentation),
  ## so the wait stays below that. The other events wait without a bound. The
  ## wait is what the handler holds back: on return the system ends the process
  ## at once, so a flush that runs past this bound is cut by the system, not
  ## completed (the guarantee is "the flush if it finishes in time"). The
  ## handler holds for the whole bound even after the main thread is done, so
  ## that main's exit 4 ends the process before the system's own code can.

const cancelPeriodMs = 50'u32
  ## How often a press that is waiting for the main thread repeats its cancel.

proc stopSignal*(): StopSignal =
  ## The process's stop signal: the flag and the event the handler sets. Valid
  ## once `initInterrupt` has run (`installInterrupt` does). Before it, the
  ## signal could never wake a wait, which is a caller's bug, not a value.
  doAssert held(state.stopEvent), "stopSignal: initInterrupt has not made the stop event"
  initStop(addr state.flag, waitable(borrow(state.stopEvent)), addr state.region,
           addr state.kind)

type Yielded* {.requiresInit.} = object
  ## The proof that the parent has yielded its stop (`yieldStop`): minted only
  ## there, so a relaunch cannot carry a stop event the handler is not
  ## prepared to leave to the child. Declared on its own line, as rules.list's
  ## init row reads it.
  event: EventHandle

func stopEvent*(y: Yielded): EventHandle = y.event
  ## The manual-reset stop event, the value the wire carries. A borrowed view.

proc yieldStop*(): Result[Yielded, Stopped] =
  ## The parent is about to hand the stop to an elevated child and wait: put the
  ## handler in waiter mode, unless a stop is already up. An err is the stop
  ## itself (the caller exits 4 without launching); an ok is the `Yielded` that
  ## carries the stop event to the child.
  ##
  ## Why no press is lost between this and the handler (a Dekker pair, both
  ## sides sequentially consistent, which is Nim's default for `Atomic`):
  ##
  ##   yieldStop:  W := true ;  r1 := load F
  ##   handler:    F := true (raiseStop) ;  r2 := load W
  ##
  ## Each side stores, then loads what the other stores. In the one total order
  ## of the sequentially consistent operations, if r1 read false then the load
  ## of F precedes the handler's store of F, and our store of W precedes that
  ## load, so the handler's later load of W reads true. So r1 and r2 are never
  ## both false. If r1 is true the stop is seen here: err, no launch, exit 4
  ## (waiter mode is left again, so a close that follows is not treated as a
  ## waiter's). If r1 is false the handler is in waiter mode and has already
  ## set the stop event (raiseStop is complete before it loads W): the caller,
  ## waiting on the event, sees it. No press falls between the two: it is
  ## handled either with the cancel rounds (it came first, and this sees the
  ## flag) or as a waiter's (it came second, and the event reaches the wait).
  ##
  ## The event is the process-long `stopEvent`, owned here and closed only by a
  ## later `initInterrupt` or the system at process end, so `Yielded` borrows it:
  ## a view in the value's own right, with no destructor, so it never closes the
  ## event, which the handler thread may still be setting.
  doAssert held(state.stopEvent), "yieldStop: initInterrupt has not made the stop event"
  state.waiter.store(true, moSequentiallyConsistent)
  if state.flag.load(moSequentiallyConsistent):
    state.waiter.store(false, moSequentiallyConsistent)
    return err(Stopped())
  ok(Yielded(event: borrow(state.stopEvent)))

when defined(winddUnitHooks):
  proc closeWaitDefaultMs*(): uint32 = closeWaitMs
    ## Exists only with -d:winddUnitHooks. The bound a close holds to unless a
    ## test shortens it: what the product uses.

  proc setCloseWaitMs*(ms: uint32) =
    ## Exists only with -d:winddUnitHooks. Shortens the bound a close holds to,
    ## for the current `initInterrupt` (which resets it to closeWaitMs), so a
    ## test need not sleep out the product's 4.5 s.
    state.closeWait.store(ms)

  proc cancelRounds*(): int =
    ## Exists only with -d:winddUnitHooks. How many times the handler has decided
    ## whether to cancel (and cancelled, when the main thread was in the region)
    ## since `initInterrupt`. A test that must act only after the cancel has been
    ## issued, or ruled out, waits for this to reach 1 instead of sleeping: the
    ## flag and the event are up well before the first round, so they say nothing
    ## about the cancel.
    state.rounds.load()

proc raiseStop(kind: StopKind): StopKind =
  ## Raise the stop: the kind, the flag, the event, in that order, and nothing
  ## else (no cancel, no wait). Idempotent: the kind only ever escalates, the flag
  ## and the event are only ever set. Returns the kind that stood before, so the
  ## handler can tell a first close from a repeat. The kind is stored before the
  ## flag, so whoever sees the flag sees the kind; the flag is stored before the
  ## event, so a thread the event wakes already sees `stopped`.
  ##
  ## Runs on a handler thread: it touches atomics and an event handle, indexes
  ## nothing and allocates nothing.
  result = state.kind.load()
  escalate(state.kind, kind)
  state.flag.store(true)
  if held(state.stopEvent): discard setEvent(borrow(state.stopEvent))

proc driveStop(bound: Option[uint32]) =
  ## The cancel and wake rounds, until the main thread is done (`finished`) or,
  ## with a `bound` (ms), until that long has passed. With a bound it then holds
  ## for the rest of it. Call after `raiseStop`.
  ##
  ## A blocked synchronous call (an open, probe, flush or set-end) does not
  ## watch the event: abort it. The main thread then runs its normal path
  ## to exit 4; a write in flight is overlapped, which this does not touch.
  ## One cancel is not enough: a call that starts after it (between the
  ## main thread's stop check and the call it guards, or after a shielded
  ## step ends) would block unreached. So the cancel is repeated every
  ## cancelPeriodMs until the main thread is done.
  ## Each cancel is made only while the main thread is inside the
  ## cancellable region and not in a shielded step, and the check and the
  ## cancel are one step under the region lock: leaving the region takes the
  ## same lock, so no cancel can land after the main thread has left (on the
  ## finalisation, the write probe's restore or the report). Outside, the
  ## flag and the event are all the press does; the main thread sees them
  ## at the region's close.
  let started = getTickCount64()
  let limit = if bound.isSome: uint64(bound.get) else: 0'u64
  while true:
    locked(state.region):
      if state.region.mayCancel and held(state.mainThread):
        discard cancelSynchronousIo(borrow(state.mainThread))
      # A wait the event cannot end (a completion port's reap) is woken here,
      # every round: the waker posts at most one packet until it is reaped.
      wake(state.region)
    # One handler thread at a time bumps this (`handling` gates a second
    # press out, and the child's watcher runs only if no press does), so
    # fetchAdd's vcc fault never bit here; counter.nim is used all the same,
    # so no counter in src depends on it.
    bump(state.rounds)
    # No event to wait on (initInterrupt partly failed): do not spin.
    if not held(state.finished): break
    if waitForSingleObject(waitable(borrow(state.finished)), cancelPeriodMs) != WAIT_TIMEOUT: break
    if bound.isSome and getTickCount64() - started >= limit: break
  # A close does not return when the copy is done: on return the system
  # ends the process with STATUS_CONTROL_C_EXIT, racing main's own exit 4.
  # The handler keeps holding, with no lock held, so main's exit ends the
  # process with windd's code; returning at the bound is the backstop.
  if bound.isSome:
    let spent = getTickCount64() - started
    if spent < limit: sleepMs(DWORD(limit - spent))

proc handleCtrl*(ctrlType: DWORD): bool =
  ## What the console handler does, callable without a console: true when the
  ## event is handled (the process then continues to its orderly exit), false
  ## to let the default handler terminate the process.
  {.cast(gcsafe).}:
    case ctrlType
    of CTRL_C_EVENT, CTRL_BREAK_EVENT, CTRL_CLOSE_EVENT:
      let kind = if ctrlType == CTRL_CLOSE_EVENT: skClose else: skInterrupt
      let before = raiseStop(kind)
      # The waiter branch, tested before `handling` (see `yieldStop` for why the
      # stop is raised first and the mode loaded after). The parent has handed
      # the stop to its child and waits for it: there is nothing here to cancel,
      # so no `driveStop`, and the press does not hold. Ctrl+C and Ctrl+Break are
      # handled (the stop is up, and the child sees its own native press); a
      # close is not, so the default ends the parent while the child's own
      # close-hold protects the device. `handling` is not touched, so any number
      # of waiter presses never reach the override below: the operator's
      # insisting is the child's to see, and the child's default handler ends it.
      if state.waiter.load(moSequentiallyConsistent):
        return kind != skClose
      # The override: a press while an earlier one is still being handled is
      # the operator insisting. Not handled here, so the default handler runs
      # and ends the process. The exception is a console close arriving during
      # a Ctrl+C (D-stop-kind): that is the system closing the window, not an
      # operator insisting, so it escalates the stop to a close and waits like
      # one (a second close, or a Ctrl+C after a close, is still the override).
      # The stop is raised before this test, so a press the override refuses
      # has still raised it (idempotently: it is already up).
      if state.handling.exchange(true):
        if kind != skClose or before == skClose: return false
      let bound = if ctrlType == CTRL_CLOSE_EVENT: some(state.closeWait.load())
                  else: none(uint32)
      driveStop(bound)
      true
    else:
      false

proc handler(ctrlType: DWORD): int32 {.stdcall.} =
  if handleCtrl(ctrlType): 1 else: 0

proc adoptInto[K](slot: var Owned[K]; raw: K; first: var Result[void, Cause]) =
  ## `slot` holds `raw`, or nothing with `first` saying why if nothing has yet.
  var made = adopt(raw)
  if made.isOk:
    slot = move(made.get)
  else:
    slot = Owned[K]()
    if first.isOk: first = Result[void, Cause].err(made.error)

proc initInterrupt*(target: ThreadHandle): Result[void, Cause] {.discardable.} =
  ## Make the flag and the events, and adopt `target`: a real handle to the
  ## thread CancelSynchronousIo should reach (GetCurrentThread is only a
  ## pseudo-handle, valid on the calling thread alone; the caller duplicates
  ## it). Owned from here and closed by interruptDone. Fails with the cause of
  ## the first that could not be made: without both events the stop cannot wake
  ## a wait, which is a failure to install.
  state.flag.store(false)
  state.kind.store(skNone)
  state.handling.store(false)
  state.waiter.store(false)
  state.rounds.store(0)
  state.closeWait.store(closeWaitMs)
  result = Result[void, Cause].ok()
  adoptInto(state.finished, createEventW(nil, 1, 0, nil), result)
  adoptInto(state.stopEvent, createEventW(nil, 1, 0, nil), result)
  adoptInto(state.mainThread, target, result)
  initRegion(state.region)

proc installInterruptFor*(thread: ThreadHandle): Result[void, Cause] =
  ## Install the handler for `thread`, the thread CancelSynchronousIo will
  ## reach: duplicated here into a real handle. Fails with the cause of the step
  ## that failed (the duplicate, an event, the registration); the caller reports
  ## it, since a run that cannot be stopped must not start.
  var self: ThreadHandle
  let me = getCurrentProcess()
  if duplicateHandle(me, thread, me, addr self, 0, 0, DUPLICATE_SAME_ACCESS) == 0:
    return err(lastCause())
  ?initInterrupt(self)
  # A process started in a new process group has Ctrl+C disabled. Register the
  # handler first, then clear that flag: in the other order a press between the
  # two would take the default handler. While the flag is set the registered
  # handler is simply not called, so no press is ever unowned.
  if setConsoleCtrlHandler(handler, 1) == 0: return err(lastCause())
  discard setConsoleCtrlHandler(nil, 0)
  ok()

proc installInterrupt*(): Result[void, Cause] =
  ## Call on the main thread; see `installInterruptFor`.
  installInterruptFor(getCurrentThread())

proc interruptDone*() =
  ## The main thread has finished (summary printed, target finalised): release
  ## a handler thread that is waiting, and close the thread handle. Call on
  ## every path out of main.
  if held(state.finished): discard setEvent(borrow(state.finished))
  # The handler reads `mainThread` under the region lock and cancels on it
  # there; the handle is taken out under the same lock and closed after, so
  # a cancel that read it has finished, and none can follow, before it is
  # closed (never against a closed or reused handle). `thread` closes it on the
  # way out of this proc.
  var thread: Owned[ThreadHandle]
  locked(state.region):
    thread = move(state.mainThread)
