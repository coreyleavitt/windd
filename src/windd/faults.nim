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
import alignedbuf, counter, endpoint, identity, stop, stopwait, trace, tracewriter, wide, win32, win32error, win32own, win32file, win32handle, win32io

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
  runtimeFaults = {fMidFail, fIoRef, fFlushFail, fHang, fIndexDefect, fOverflowDefect}
  stallBoundMs = 60000
  swapContent* = "THEIRS"

proc appendToTrace(line: string) {.raises: [], gcsafe.} =
  ## Faults run before the CLI's Tracer exists, and the seam is not the CLI:
  ## this sink reads WINDD_TRACE itself and opens, appends and closes per line,
  ## so it stays outside the Tracer. The line's format is not decided here:
  ## `render` owns it, as for every other event. The file is opened and judged
  ## by `openTrace`, as the Tracer's is.
  try:
    let path = getEnv(traceEnv)
    let f = openTrace(path)
    if f.held: discard appendLine(borrow(f), line)
  except OSError: discard

proc faultTrace(fault, state: string) {.raises: [].} =
  ## A fault announcing that it is in effect, appended to WINDD_TRACE: the
  ## positive signal an e2e test waits for instead of sleeping.
  emit(appendToTrace, TraceEvent(kind: teFault, fault: fault, state: state))

proc blockInSyncCall(fault, state: string): uint32 =
  ## ConnectNamedPipe, synchronous, on a private pipe no client ever opens:
  ## the call returns only when something cancels it, and its error (995 when
  ## CancelSynchronousIo did) is the result, as a refused open's code.
  let name = toWide(r"\\.\pipe\windd-blockopen-" & $getCurrentProcessId())
  var made = adopt(createNamedPipeW(unsafeAddr name[0], PIPE_ACCESS_INBOUND,
                                    PIPE_TYPE_BYTE or PIPE_WAIT, 1, 512, 512, 0, nil))
  if made.isErr: return uint32(failedCode(made.error))
  let pipe = move(made.get)
  faultTrace fault, state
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

proc withFaults*(ep: Endpoint): Endpoint =
  ## `ep` itself when its spelling carries no run-time fault; otherwise a
  ## decorator that shares its facts (one value, so none can be dropped) and
  ## injects the faults. It overrides only what it intercepts; the base
  ## methods' defaults forward the rest (t_faultmethods.nim).
  let fs = parseFaults(ep.spelling) * runtimeFaults
  if fs == {}: return ep
  result = FaultEndpoint(faults: fs)
  result.decorate(ep)

method newIo*(e: FaultEndpoint): Result[Io, WinddError] =
  ## A ".hang." source's record is an ordinary transfer record whose event
  ## (`wake`) no transfer is ever issued against: a read that never completes
  ## by itself. Only cancel signals the event, and finish then reports the
  ## abort the way CancelIoEx does.
  if fHang notin e.faults:
    return e.inner.newIo()         # a decorator never subclasses Io
  newWin32Io(e.role, e.spelling)

method newIo*(e: FaultEndpoint; q: Completions): Result[Io, WinddError] =
  ## A ".hang." source's record of a queue is a plain record: `pend` counts its
  ## never-issued read, and only cancel releases it (`post`).
  if fHang notin e.faults:
    return e.inner.newIo(q)
  Result[Io, WinddError].ok(Io().attach(q))

method start*(e: FaultEndpoint; io: Io; rq: Xfer): Started =
  if fHang in e.faults:
    io.arm(rq)
    faultTrace "hang", "pending"
    return (if io.queue != nil: io.pend() else: stPending)
  e.inner.start(io, rq)

method poll*(e: FaultEndpoint; io: Io): bool =
  if fHang in e.faults: return io.state != ioPending
  e.inner.poll(io)

method cancel*(e: FaultEndpoint; io: Io) =
  if fHang in e.faults:
    if io.queue != nil:
      if io.state == ioPending:
        # Nothing was issued, so the abort is the outcome the cancel releases.
        # No finish follows on a queue (the backstop completes, never finishes), so
        # the cancel is what says the drain reached this slot.
        faultTrace "hang", "cancelled"
        io.settle(IoResult.err(inContext(errOperationAborted, opRead, e.role, io.off,
                                         e.spelling)))
        io.queue.post(io)
    elif io.state == ioPending: discard setEvent(EventHandle(io.wake))
    return
  e.inner.cancel(io)

method finish*(e: FaultEndpoint; io: Io): Result[int, WinddError] =
  if fHang in e.faults:
    if io.state == ioSettled: return io.res
    if io.queue == nil: discard waitForSingleObject(io.wake, INFINITE)
    # What says the drain reached this slot: nothing else watches a record whose
    # transfer never existed.
    faultTrace "hang", "finished"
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
    faultTrace "indexdefect", "raising"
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
    faultTrace "overflowdefect", "wrapped to " & $overflowedSum(e.spelling)
  e.inner.flush()

proc faultHooks*(stop: StopSignal): OpenHooks =
  ## The real hooks, with the open-time faults of the spelling laid over them.
  ## `stop` is what a ".stall." wait ends on.
  let real = realHooks()
  var swapped = false
  OpenHooks(
    beforeOpen: proc (spelling: string; role: Role) =
      real.beforeOpen(spelling, role)
      let fs = parseFaults(spelling)
      if fStall in fs:
        faultTrace "stall", "pending"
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
        Result[void, Cause].err(systemCause(Win32Code(blockInSyncCall("blockopen", "pending"))))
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
          faultTrace "hangprobe", "pending"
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
          systemCause(Win32Code(blockInSyncCall("blockunit", "pending"))))
      if fUnitFail in fs: return Result[void, Cause].err(systemCause(errInvalidParameter))
      if fAssertDefect in fs: doAssert spelling.len == 0, "fault assertdefect"
      result = real.storage(spelling, h, storage)
      if result.isOk and fUnitZero in fs: storage.logicalBytesPerSector = 0)

proc faultAlloc*(dst: string): BufAlloc =
  ## The engine's buffer allocator, failing as VirtualAlloc does under a commit
  ## limit when the target's spelling says so.
  if fAllocFail in parseFaults(dst):
    return proc (size: int): AllocResult = AllocResult.err(systemCause(errNotEnoughMemory))
  newAlignedBuf

proc faultQueue*(dst: string): Result[Win32Completions, WinddError] =
  ## The session's completion port, failing as CreateIoCompletionPort does when
  ## the target's spelling says so (RFC-0003 s12).
  if fPortFail in parseFaults(dst):
    return Result[Win32Completions, WinddError].err(
      inContext(systemCause(errNotEnoughMemory), opAlloc, rSrc, 0, "", "creating the completion port"))
  newWin32Completions()
