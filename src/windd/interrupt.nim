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
## The child's side (B4): a relaunched child also listens to its parent
## (`watchStops`). One watcher thread waits on the parent's stop event (duplicated
## into the child), the parent process and a quit event, handles one stop as the
## ordinary stop (`raiseStop`, `driveStop`) without touching `handling`, and is
## joined by `interruptDone`. The first source to raise a stop is recorded
## (`stopVia`) for the child's trace.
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
import attach, counter, errors, output, stop, stopkind, win32, win32error, win32own

{.push raises: [].}

type Interrupt = object
  flag: Atomic[bool]
  kind: Atomic[StopKind]   # stored before the flag; a close escalates an interrupt
  via: Atomic[int]         # ord(StopVia) of the first source to raise the stop; stored before the flag.
                           # An int, not the enum: a compare-exchange on an Atomic[enum] field wrote past
                           # the field on vcc and clobbered `handling` and `rounds` (t_stop_watch: the
                           # press after a watcher stop came back FALSE)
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

proc raiseStop(kind: StopKind; via: StopVia): StopKind =
  ## Raise the stop: the kind, the flag, the event, in that order, and nothing
  ## else (no cancel, no wait). Idempotent: the kind only ever escalates, the flag
  ## and the event are only ever set. Returns the kind that stood before, so the
  ## handler can tell a first close from a repeat. The kind is stored before the
  ## flag, so whoever sees the flag sees the kind; the flag is stored before the
  ## event, so a thread the event wakes already sees `stopped`.
  ##
  ## `via` is the source that raised it: the first to arrive keeps the cell
  ## (compare-exchange from `svNone`), stored before the flag like the kind, so
  ## whoever sees the flag sees the source. The relaunched child's trace line
  ## reads it once, on the main thread, when the run ends (`stopVia`).
  ##
  ## Runs on a handler thread: it touches atomics and an event handle, indexes
  ## nothing and allocates nothing.
  result = state.kind.load()
  escalate(state.kind, kind)
  var unset = ord(svNone)
  discard state.via.compareExchange(unset, ord(via))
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
    # More than one driver can bump this: the console handler (`handling`
    # gates a second press out of driving) and the child's watcher (which
    # leaves `handling` alone) can both be in this loop at once. That is safe:
    # the cancel and the wake are idempotent under the region lock, and each
    # driver ends on `finished`. The count is then the passes made by all
    # drivers together, so two drivers advance it about twice as fast. It is a
    # diagnostic (`cancelRounds`): a test waits for it to reach 1, never for an
    # exact value. The bump is a compare-exchange loop (counter.nim), so no
    # pass is lost.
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
      let before = raiseStop(kind, svConsole)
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
  state.via.store(ord(svNone))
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

# ---- the child's watcher (RFC-0009 B4, s4a) ----------------------------------

type Watcher = object
  ## Written by the main thread only, and read by the watcher thread only between
  ## the thread's creation and its join: createThread and joinThread order every
  ## access, so no field here is atomic.
  parent: Owned[OpenedProcess]   # the parent process: signalled when it ends
  stop: Owned[EventHandle]       # the parent's stop event, duplicated (SYNCHRONIZE)
  quit: Owned[EventHandle]       # manual-reset, set by `interruptDone`
  thread: Thread[void]
  started: bool

proc `=destroy`(w: Watcher) =
  ## Nothing, as for `state`: a global's destructor must not close what a late
  ## thread reads. `endWatcher` is the only closer, after the join.
  discard

var watcher: Watcher

proc stopVia*(): StopVia =
  ## The first source that raised the stop, or `svNone`. Read on the main thread
  ## when the run ends, to name the stop in the relaunched child's trace.
  StopVia(state.via.load())

proc watchBody() =
  ## One wait, one stop, then the thread is done. The wait set is {quit, the
  ## parent's stop event, the parent process}, in that order, because
  ## WaitForMultipleObjects reports the lowest signalled index: a quit that is
  ## up means the main thread is finished and a stop no longer matters, and the
  ## event (a press the parent saw) names the stop better than the death that
  ## may follow it. The handles a hand-made header left out are not in the set.
  ##
  ## A stop is `raiseStop(skInterrupt, via)` and then `driveStop(none)`: the
  ## ordinary stop with the cancel and wake rounds, held until `finished`. It
  ## does not touch `handling`, so this stop is never counted as a press that the
  ## operator's next press would override; and the thread returns after one
  ## stop, so a second never needs deciding here: the structure is the rule.
  var waits: array[3, Waitable]
  var via: array[3, StopVia]
  var n = 1
  waits[0] = waitable(borrow(watcher.quit))
  if held(watcher.stop):
    waits[n] = Waitable(pointer(borrow(watcher.stop)))
    via[n] = svParentEvent
    inc n
  if held(watcher.parent):
    waits[n] = Waitable(pointer(borrow(watcher.parent)))
    via[n] = svParentDeath
    inc n
  let woke = waitForMultipleObjects(DWORD(n), addr waits[0], 0, INFINITE)
  if woke == WAIT_OBJECT_0: return
  # A wait that failed cannot see the parent any more: an orderly stop is the
  # safe end for a run nobody can reach, named as the parent's loss.
  let source = if woke > WAIT_OBJECT_0 and woke < WAIT_OBJECT_0 + DWORD(n):
                 via[int(woke - WAIT_OBJECT_0)]
               else: svParentDeath
  discard raiseStop(skInterrupt, source)
  driveStop(none(uint32))

proc watchWork() {.thread.} =
  ## The thread's own top-level guard (windd.nim's covers the main thread only):
  ## a Defect here is exit 6 as on main. It allocates nothing the main thread
  ## reads, since a Nim thread frees its own heap at exit.
  try:
    {.cast(gcsafe).}:
      watchBody()
  except Exception as e:
    try:
      say(sErr, internalErrorMessage(e.msg, phNoCopy))
    except Exception:
      discard
    exitProcess(uint32(exitCode(ecInternal)))

proc endWatcher() =
  ## Main thread: tell the watcher to quit, join it, and only then close the
  ## handles it waited on, so a handle is never closed under a wait. Idempotent.
  if watcher.started:
    if held(watcher.quit): discard setEvent(borrow(watcher.quit))
    joinThread(watcher.thread)
    watcher.started = false
  watcher.parent = default(Owned[OpenedProcess])
  watcher.stop = default(Owned[EventHandle])
  watcher.quit = default(Owned[EventHandle])

proc watchStops*(a: sink Attached): Result[void, Cause] =
  ## The child's half of the stop channel: take over the attach's handles (the
  ## parent process and the duplicated parent stop event) and watch them on a
  ## thread of its own, until `interruptDone`. Call after `initInterrupt`, which
  ## resets the state, and after the handler is installed.
  ##
  ## The sources are checked once, synchronously and with no timeout, before the
  ## thread starts: a stop the parent latched before this registration is raised
  ## here, on the calling thread (`raiseStop` alone: the main thread is not in
  ## the cancellable region yet and sees the flag at its first check), and no
  ## thread is needed. Otherwise the thread's wait catches every later change.
  ## The event is manual-reset, so a set that came first is still up when this
  ## looks, and a process that ended is signalled for good: no stop falls between
  ## the check and the thread's first wait.
  ##
  ## Fails with the cause when the quit event or the thread cannot be made, which
  ## the caller reports as a failure to install, as for the handler.
  doAssert held(state.stopEvent), "watchStops: initInterrupt has not made the stop event"
  endWatcher()
  var h = intoHandles(move(a))
  watcher.parent = move(h.parent)
  watcher.stop = move(h.stop)
  var set: array[2, Waitable]    # the handles held, in the thread's wait order
  var vias: array[2, StopVia]
  var n = 0
  if held(watcher.stop):
    set[n] = Waitable(pointer(borrow(watcher.stop)))
    vias[n] = svParentEvent
    inc n
  if held(watcher.parent):
    set[n] = Waitable(pointer(borrow(watcher.parent)))
    vias[n] = svParentDeath
    inc n
  if n == 0: return ok()        # nothing to watch
  let woke = waitForMultipleObjects(DWORD(n), addr set[0], 0, 0)
  if woke < WAIT_OBJECT_0 + DWORD(n):
    discard raiseStop(skInterrupt, vias[int(woke - WAIT_OBJECT_0)])
    return ok()
  var made = adopt(createEventW(nil, 1, 0, nil))
  if made.isErr: return err(made.error)
  watcher.quit = move(made.get)
  try:
    createThread(watcher.thread, watchWork)
  except CatchableError:
    return err(systemCause(errNotEnoughMemory))
  watcher.started = true
  ok()

proc interruptDone*() =
  ## The main thread has finished (summary printed, target finalised): release
  ## a handler thread that is waiting, and close the thread handle. Call on
  ## every path out of main.
  ##
  ## The order is: `finished` first, so a handler (or the watcher, inside its
  ## cancel rounds) is released; then the watcher is told to quit and joined, and
  ## its handles closed (`endWatcher`), so it no longer reads `mainThread` or the
  ## events; only then the thread handle goes. A watcher that woke on a stop just
  ## before the quit finds `finished` already up and ends its rounds at once.
  if held(state.finished): discard setEvent(borrow(state.finished))
  endWatcher()
  # The handler reads `mainThread` under the region lock and cancels on it
  # there; the handle is taken out under the same lock and closed after, so
  # a cancel that read it has finished, and none can follow, before it is
  # closed (never against a closed or reused handle). `thread` closes it on the
  # way out of this proc.
  var thread: Owned[ThreadHandle]
  locked(state.region):
    thread = move(state.mainThread)
