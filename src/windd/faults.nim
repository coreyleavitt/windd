## Test-build fault injection (RFC-0001 s19, s23, s27). Compiled only into the
## seam exe (-d:winddNobufSeam, via seam.nim); the release exe never contains
## this module or its marker strings.
##
## A marker in an operand's spelling makes that file "fail" the way a
## redirector or a dying device does. The markers are parsed once, here, into a
## typed FaultSpec; nothing else looks at a spelling for them. A fault is
## injected where it is expressible as what the endpoint does:
##  - a failure of the open itself (the filesystem refusing FILE_FLAG_NO_BUFFERING,
##    the probe I/O, the sector-size query) happens before an endpoint exists,
##    so it goes through win32file's OpenHooks;
##  - a failure of a transfer or a flush after the open is a FaultEndpoint,
##    which wraps the opened endpoint;
##  - the buffer allocator is the engine's own injection point.

include "warnings.inc"

import std/[atomics, os, strutils]
import alignedbuf, counter, endpoint, identity, relaunch, role, stop, stopwait, trace, tracewriter, uac, wide, win32, win32error, win32own, win32file, win32handle, win32io, win32port

{.push raises: [].}

type
  Fault* = enum
    fNoBuf = ".nobuf."          ## the unbuffered open is refused (87)
    fProbeFail = ".probefail."  ## the open-time probe I/O is refused (87)
    fMidFail = ".midfail."      ## a transfer past offset 0 fails (87)
    fIoRef = ".ioref."          ## the open succeeds; the probe and every unbuffered transfer give 87 (s23)
    fFlushFail = ".flushfail."  ## a target's final flush fails with ERROR_IO_DEVICE (s27)
    fAllocFail = ".allocfail."  ## the transfer buffers fail as under a commit limit (8)
    fPortFail = ".portfail."    ## the session's completion port cannot be created (as a handle or memory quota would refuse it)
    fUnitFail = ".unitfail."    ## the FileStorageInfo query is rejected (87)
    fUnitZero = ".unitzero."    ## FileStorageInfo reports a logical sector size of 0
    fStall = ".stall."        ## an open (either side's) waits (stallMs) first, announcing it: a pre-copy phase a test can interrupt, with no blocked call to cancel
    fBlockUnit = ".blockunit." ## the sector-size query, after the handle exists (a target is already created), blocks in a synchronous Win32 call only CancelSynchronousIo ends; its error is the query's
    fHang = ".hang."            ## every read stays pending until cancelled (a source that never answers)
    fNoSkip = ".noskip."        ## the handle cannot take FILE_SKIP_COMPLETION_PORT_ON_SUCCESS: it is associated in always-dequeue mode (either side's spelling)
    fBlockOpen = ".blockopen."  ## the target's open blocks in a synchronous Win32 call nothing completes; only CancelSynchronousIo ends it, and its error is the open's

    fSwap = ".swap."            ## immediately before the target's data open (once) the file at the target is moved aside to <spelling>.swapped (if there is one) and a new one holding "THEIRS" put in its place: an existing target changes identity, an absent one appears
    fNoIdent = ".noident."      ## the open handle's identity is unreadable, as on a provider that answers no identity query (no container filesystem does)
    fHangProbe = ".hangprobe." ## the source's open-time read probe never completes by itself; only a stop ends it (a source that stalls at the first read)
    # The three Defects exit 6's message tells apart, one per phase it claims.
    fIndexDefect = ".indexdefect."       ## the first finish settles its record, then an IndexDefect (during the copy)
    fOverflowDefect = ".overflowdefect." ## a target's final flush computes an int64 overflow (after the copy returned)
    fAssertDefect = ".assertdefect."     ## the sector-size query, after the handle exists, fails a doAssert (before the copy; a target is already created)

  FaultSpec* = set[Fault]

func allMarkers(): array[Fault, string] =
  for f in Fault: result[f] = $f

const
  markers* = allMarkers()
    ## Every marker, derived from the enum, for tests that must cover all.
  runtimeFaults = {fMidFail, fIoRef, fFlushFail, fHang, fNoSkip, fIndexDefect, fOverflowDefect}
  stallBoundMs = 60000
  swapContent* = "THEIRS"

proc faultTrace(sink: TraceSink; fault, state: string) {.raises: [].} =
  ## A fault announcing that it is in effect, to the trace sink the seam was
  ## given: the positive signal an e2e test waits for instead of sleeping.
  ## Faults run before the CLI's Tracer exists, so they write through a sink of
  ## their own (`fileSink`), which the CLI builds from the ambient's path; this
  ## module reads no environment.
  emit(sink, TraceEvent(kind: teFault, fault: fault, state: state))

proc blockInSyncCall(sink: TraceSink; fault, state: string): uint32 =
  ## ConnectNamedPipe, synchronous, on a private pipe no client ever opens:
  ## the call returns only when something cancels it, and its error (995 when
  ## CancelSynchronousIo did) is the result, as a refused open's code.
  let name = toWide(r"\\.\pipe\windd-blockopen-" & $getCurrentProcessId())
  var made = adopt(createNamedPipeW(unsafeAddr name[0], PIPE_ACCESS_INBOUND,
                                    PIPE_TYPE_BYTE or PIPE_WAIT, 1, 512, 512, 0, nil))
  if made.isErr: return uint32(failedCode(made.error))
  let pipe = move(made.get)
  faultTrace sink, fault, state
  if connectNamedPipe(borrow(pipe), nil) != 0: return uint32(errInvalidParameter)   # cannot happen: no client
  uint32(lastError())

var hungPipes: Atomic[int]

proc hungReadHandle*(): WinFileHandle =
  ## The client end of a private pipe nobody writes to, opened overlapped: a
  ## read on it stays pending until cancelled. The server end stays open for
  ## the life of the process (the seam exe and the tests exit shortly), and the
  ## caller owns the returned handle. Each pipe has its own number (`tick`;
  ## std/atomics' fetchAdd returns 0 on vcc, and the second pipe of a process
  ## would then fail to open under the first one's name).
  let n = tick(hungPipes)
  let name = toWide(r"\\.\pipe\windd-hangprobe-" & $getCurrentProcessId() & "-" & $n)
  let server = createNamedPipeW(unsafeAddr name[0], PIPE_ACCESS_OUTBOUND,
                                PIPE_TYPE_BYTE or PIPE_WAIT, 1, 512, 512, 0, nil)
  if pointer(server) == invalidHandleValue: return server
  createFile(unsafeAddr name[0], GENERIC_READ, NO_SHARE, OPEN_EXISTING,
             FILE_ATTRIBUTE_NORMAL or FILE_FLAG_OVERLAPPED)

proc parseFaults*(spelling: string): FaultSpec =
  for f in Fault:
    if $f in spelling: result.incl f

# Real checks on runtime values, so the compiler can fold none of them away and
# what they raise is what a bug would: each stands behind `raises: []`, as the
# frames a real Defect crosses do (RFC-0007 fact j).

proc indexPastEnd(spelling: string): int {.raises: [].} =
  let slots = newSeq[int](spelling.len)
  slots[spelling.len]

proc overflowedSum(spelling: string): int64 {.raises: [].} =
  result = high(int64) - int64(spelling.len)
  result += int64(spelling.len) + 1

type FaultEndpoint* = ref object of Endpoint
  faults: FaultSpec
  indexDefectSpent: bool
  sink: TraceSink

proc withFaults*(ep: Endpoint; sink: TraceSink): Endpoint =
  ## `ep` itself when its spelling carries no run-time fault; otherwise a
  ## decorator that shares its facts (one value, so none can be dropped) and
  ## injects the faults. It overrides only what it intercepts; the base
  ## methods' defaults forward the rest (t_faultmethods.nim).
  let fs = parseFaults(ep.spelling) * runtimeFaults
  if fs == {}: return ep
  result = FaultEndpoint(faults: fs, sink: sink)
  result.decorate(ep)

method newIo*(e: FaultEndpoint; q: Completions): Result[Io, WinddError] =
  ## A ".hang." source's record of a queue is a plain record: `pend` counts its
  ## never-issued read, and only cancel releases it (`post`).
  if fHang in e.faults:
    # Checked before .noskip.: a hang never issues, so it has no handle whose
    # completion mode could differ (R2-14).
    return Result[Io, WinddError].ok(newRecord(q))
  if fNoSkip in e.faults and q of Win32Completions:
    # The handle is associated on the first record made for it, under the
    # queue's requested mode; ask for the fallback for exactly that call.
    let wq = Win32Completions(q)
    wq.forceMode(mrAlwaysDequeue)
    result = e.inner.newIo(q)
    wq.forceMode(mrAuto)
    return
  e.inner.newIo(q)

method start*(e: FaultEndpoint; io: Io; rq: Xfer): Started =
  if fHang in e.faults:
    io.arm(rq)
    faultTrace e.sink, "hang", "pending"
    return io.pend()
  e.inner.start(io, rq)

method cancel*(e: FaultEndpoint; io: Io) =
  if fHang in e.faults:
    if io.state == ioPending:
      # Nothing was issued, so the abort is the outcome the cancel releases.
      # No finish follows on a queue (the backstop completes, never finishes), so
      # the cancel is what says the drain reached this slot.
      faultTrace e.sink, "hang", "cancelled"
      io.settleAndPost(IoResult.err(inContext(errOperationAborted, opRead, e.role, io.off,
                                              e.spelling)))
    return
  e.inner.cancel(io)

method finish*(e: FaultEndpoint; io: Io): Result[int, WinddError] =
  if fHang in e.faults:
    if io.state == ioSettled: return io.res
    # What says the drain reached this slot: nothing else watches a record whose
    # transfer never existed.
    faultTrace e.sink, "hang", "finished"
    return io.settle(IoResult.err(inContext(errOperationAborted, opRead, e.role, io.off,
                                            e.spelling)))
  # The transfer completes first so its resources are released; its outcome is
  # then replaced. A refusal past the first transfer has the shape of an
  # alignment bug, which must stay exit 3; ".ioref." refuses every transfer of
  # an unbuffered handle.
  let real = e.inner.finish(io)
  # One shot, its record already settled: a finish the drain re-enters returns
  # the settled result, so it cannot raise again out of the finally and skip the
  # other slot.
  if fIndexDefect in e.faults and not e.indexDefectSpent:
    e.indexDefectSpent = true
    faultTrace e.sink, "indexdefect", "raising"
    discard indexPastEnd(e.spelling)
  if (fIoRef in e.faults and not e.facts.buffered) or (fMidFail in e.faults and io.off > 0):
    # The injected error becomes the record's outcome, so a second finish
    # returns it too (the Io contract).
    return io.settle(IoResult.err(inContext(errInvalidParameter,
                                            if io.kind == ioRead: opRead else: opWrite,
                                            e.role, io.off, e.spelling)))
  real

method flush*(e: FaultEndpoint): Result[void, WinddError] =
  if fFlushFail in e.faults and e.role == rDst:
    return VoidResult.err(inContext(errIoDevice, opFlush, e.role, 0, e.spelling))
  if fOverflowDefect in e.faults and e.role == rDst:
    # Printed so the sum is used; with --overflowChecks:off it wraps and the
    # flush goes on, which is how t_internal_error proves the cfg's line is live.
    faultTrace e.sink, "overflowdefect", "wrapped to " & $overflowedSum(e.spelling)
  e.inner.flush()

proc faultHooks*(stop: StopSignal; sink: TraceSink): OpenHooks =
  ## The real hooks, with the open-time faults of the spelling laid over them.
  ## `stop` is what a ".stall." wait ends on; `sink` is where the faults say they are in effect.
  let real = realHooks()
  var swapped = false
  OpenHooks(
    beforeOpen: proc (spelling: string; role: Role) =
      real.beforeOpen(spelling, role)
      let fs = parseFaults(spelling)
      if fStall in fs:
        faultTrace sink, "stall", "pending"
        # Ends when the stop arrives, so a press cannot miss it by a margin; the
        # bound only keeps a run nobody interrupts from waiting forever.
        discard waitAny([stop.waitable], stallBoundMs)
      if fSwap in fs and role == rDst and not swapped:
        swapped = true
        try:
          if fileExists(spelling): moveFile(spelling, spelling & ".swapped")
          writeFile(spelling, swapContent)
        except OSError, IOError: discard,
    refuseOpen: proc (spelling: string): Result[void, Cause] =
      let fs = parseFaults(spelling)
      if fBlockOpen in fs:
        Result[void, Cause].err(systemCause(Win32Code(blockInSyncCall(sink, "blockopen", "pending"))))
      elif fNoBuf in fs: Result[void, Cause].err(systemCause(errInvalidParameter))
      else: real.refuseOpen(spelling),
    refuseProbe: proc (spelling: string): Result[void, Cause] =
      if {fProbeFail, fIoRef} * parseFaults(spelling) != {}:
        Result[void, Cause].err(systemCause(errInvalidParameter))
      else: real.refuseProbe(spelling),
    probeHandle: proc (spelling: string; h: WinFileHandle): WinFileHandle =
      if fHangProbe in parseFaults(spelling):
        let hung = hungReadHandle()
        if pointer(hung) != invalidHandleValue:
          faultTrace sink, "hangprobe", "pending"
          return hung
      real.probeHandle(spelling, h),
    reprobe: real.reprobe,
    readback: proc (spelling: string; info: var HandleInfo): Result[void, Cause] =
      result = real.readback(spelling, info)
      if result.isOk and fNoIdent in parseFaults(spelling): info.identity = unverifiable(),
    beforeProbe: real.beforeProbe,
    storage: proc (spelling: string; h: WinFileHandle;
                   storage: var FileStorageInfo): Result[void, Cause] =
      let fs = parseFaults(spelling)
      if fBlockUnit in fs:
        return Result[void, Cause].err(
          systemCause(Win32Code(blockInSyncCall(sink, "blockunit", "pending"))))
      if fUnitFail in fs: return Result[void, Cause].err(systemCause(errInvalidParameter))
      if fAssertDefect in fs: doAssert spelling.len == 0, "fault assertdefect"
      result = real.storage(spelling, h, storage)
      if result.isOk and fUnitZero in fs: storage.logicalBytesPerSector = 0)

proc faultAlloc*(dst: string; base: BufAlloc): BufAlloc =
  ## The engine's buffer allocator (`base` unless a fault asks), failing as
  ## VirtualAlloc does under a commit limit when the target's spelling says so.
  if fAllocFail in parseFaults(dst):
    return proc (size: int): AllocResult = AllocResult.err(systemCause(errNotEnoughMemory))
  base

proc faultQueue*(dst: string; stop: StopSignal): Result[Win32Completions, WinddError] =
  ## The session's completion port, failing as CreateIoCompletionPort does when
  ## the target's spelling says so (RFC-0003 s12).
  if fPortFail in parseFaults(dst):
    return Result[Win32Completions, WinddError].err(
      inContext(systemCause(errNotEnoughMemory), opAlloc, rSrc, 0, "", "creating the completion port"))
  newWin32Completions(stop)

# The elevation seam (RFC-0009 s3c-seam). A marker in a FILE operand's name
# stands in for what the container cannot be: a limited token on an interactive
# desktop, a source or target that needs administrator rights. The ports are
# plain procs (they capture nothing), so the markers a run was armed with live in
# one process-wide value, set once by `armElevation` before the run's first port
# is asked, and read by the three stand-ins below. The hidden entry never arms
# (`seam.seamPorts` arms enUser only), so no marker reaches the relaunched child:
# it asks the real ports about its real, elevated token. Each marker fakes its
# own leg only; `.ctlaunch.` alone swaps the launcher for the CreateProcessW
# stand-in, on a host that cannot `runas` (the container).

type
  ElevationMarker* = enum
    emLimited = ".limited."     ## `standing` answers tkLimited, the desktop legs interactive
    emNoDesk = ".nodesk."       ## the desktop legs negated: session 0, an invisible window station
    emNeedSrc = ".needsrc."     ## the source is a device that needs (src operand only)
    emNeedDst = ".needdst."     ## the target is a device that needs (dst operand only)
    emSlowLaunch = ".slowlaunch." ## the launcher waits `slowLaunchMs` first (s4a's latched-press row)
    emCtLaunch = ".ctlaunch."   ## this host cannot `runas` (the container): the CreateProcessW stand-in launches

const slowLaunchMs* = 3000
  ## The fixed delay of `.slowlaunch.`: long enough for a test to press Ctrl+C
  ## between the notice and the process's creation, short enough for a row.

var armedMarkers: set[ElevationMarker]

proc parseElevation*(src, dst: string): set[ElevationMarker] =
  ## `.limited.`, `.nodesk.`, `.slowlaunch.` and `.ctlaunch.` from either operand's name;
  ## `.needsrc.` from the source's and `.needdst.` from the target's only.
  for m in [emLimited, emNoDesk, emSlowLaunch, emCtLaunch]:
    if $m in src or $m in dst: result.incl m
  if $emNeedSrc in src: result.incl emNeedSrc
  if $emNeedDst in dst: result.incl emNeedDst

proc armElevation*(origin: RunOrigin; src, dst: string) =
  ## Only a user's run is armed: the relaunched child's stays empty.
  armedMarkers = if origin == orUser: parseElevation(src, dst) else: {}


proc markedStanding*(real: Standing): Standing =
  ## `real`, with the token and the desktop legs the markers ask for.
  ## The console legs stay GetConsoleMode's, so a `2>NUL <NUL` row is a real
  ## seNoConsole.
  result = real
  if emLimited in armedMarkers: result.token = tkLimited
  if {emLimited, emNoDesk} * armedMarkers != {}:
    let desk = emNoDesk notin armedMarkers
    result.session = sessionOf(result.stdinConsole, result.stderrConsole,
                               if desk: 1'u32 else: 0'u32, desk)

proc markedNeed*(role: Role; n: SideNeed): SideNeed =
  ## A side the markers name is a device that needs: denied its probe, as a
  ## device the token cannot open is.
  if (role == rSrc and emNeedSrc in armedMarkers) or (role == rDst and emNeedDst in armedMarkers):
    SideNeed(device: true, probeDenied: true, opens: false)
  else: n

proc containerLauncher*(exe, params: string; hwnd: pointer
                       ): Result[Owned[OpenedProcess], uint32] =
  ## The container's stand-in for the `runas` launch: no elevation, but the
  ## child is made the way AppInfo makes the elevated one, so nothing but the
  ## wire can reach it.
  ##  - a new hidden console (CREATE_NEW_CONSOLE, SW_HIDE; CREATE_NO_WINDOW
  ##    would give it none): the child's FreeConsole/AttachConsole path is the
  ##    real one, as under AppInfo;
  ##  - bInheritHandles FALSE and no std handles: nothing is inherited;
  ##  - an environment of SystemRoot alone, which a process needs to start;
  ##    PATH is not needed (the image is a full path and the DLLs are
  ##    system ones), and WINDD_TRACE and WINDD_PROGRESS are absent, so their
  ##    values reach the child only through the wire;
  ##  - the system directory as the current directory, so the parent's cwd does
  ##    not arrive by inheritance either;
  ##  - CREATE_NEW_PROCESS_GROUP: the `runas` child is created by the AppInfo
  ##    service and attaches to the caller's console only later, so it cannot
  ##    share the caller's console process group at creation (fact l found it
  ##    in the caller's job and with the caller as parent, not in a group), and
  ##    s4a's stop channel must not rely on group delivery. A new group here
  ##    keeps a test from proving a delivery the product does not have.
  if emSlowLaunch in armedMarkers: sleep(slowLaunchMs)
  var sys = newSeq[uint16](260)
  let n = int(getSystemDirectoryW(addr sys[0], uint32(sys.len)))
  if n == 0 or n >= sys.len: return err(getLastErrorRaw())
  let sysDir = fromWide(sys.toOpenArray(0, n - 1))
  var env = toWide("SystemRoot=" & parentDir(sysDir))     # NUL-terminated entry
  env.add 0'u16                                            # the block's own terminator
  var cmd = toWide("\"" & exe & "\" " & params)
  let cwd = toWide(sysDir)
  var si = StartupInfo(cb: uint32(sizeof StartupInfo), dwFlags: STARTF_USESHOWWINDOW,
                       wShowWindow: uint16(SW_HIDE))
  var pi: ProcessInformation
  if createProcessW(nil, addr cmd[0], nil, nil, 0,
                    CREATE_NEW_CONSOLE or CREATE_NEW_PROCESS_GROUP or CREATE_UNICODE_ENVIRONMENT,
                    addr env[0], unsafeAddr cwd[0], addr si, addr pi) == 0:
    return err(getLastErrorRaw())
  let thread = adopt(ThreadHandle(pi.hThread))    # the owner closes it on the way out
  discard thread
  var made = adopt(OpenedProcess(pi.hProcess))
  if made.isErr: return ok(default(Owned[OpenedProcess]))
  ok(move(made.get))

proc chooseLauncher*(real: Launcher): Launcher =
  ## The launcher a run starts its child with: the container's stand-in only when
  ## the run opted in with `.ctlaunch.`, `real` otherwise. A fake-standing marker
  ## fakes its own leg and nothing else, so an elevated host (the CI runner) with
  ## `.limited.` relaunches through the product launcher.
  if emCtLaunch in armedMarkers: containerLauncher else: real
