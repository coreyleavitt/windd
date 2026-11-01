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

import std/[atomics, os, strutils]
import alignedbuf, endpoint, interrupt, nobuf, stop, tracewriter, wide, win32, win32error, win32file, win32io

type
  Fault* = enum
    fNoBuf = ".nobuf."          ## the unbuffered open is refused (87)
    fProbeFail = ".probefail."  ## the open-time probe I/O is refused (87)
    fMidFail = ".midfail."      ## a transfer past offset 0 fails (87)
    fIoRef = ".ioref."          ## the open succeeds; the probe and every unbuffered transfer give 87 (s23)
    fFlushFail = ".flushfail."  ## a target's final flush fails with ERROR_IO_DEVICE (s27)
    fAllocFail = ".allocfail."  ## the transfer buffers fail as under a commit limit (8)
    fUnitFail = ".unitfail."    ## the FileStorageInfo query is rejected (87)
    fUnitZero = ".unitzero."    ## FileStorageInfo reports a logical sector size of 0
    fStall = ".stall."        ## an open (either side's) waits (stallMs) first, announcing it: a pre-copy phase a test can interrupt, with no blocked call to cancel
    fBlockUnit = ".blockunit." ## the sector-size query, after the handle exists (a target is already created), blocks in a synchronous Win32 call only CancelSynchronousIo ends; its error is the query's
    fHang = ".hang."            ## every read stays pending until cancelled (a source that never answers)
    fBlockOpen = ".blockopen."  ## the target's open blocks in a synchronous Win32 call nothing completes; only CancelSynchronousIo ends it, and its error is the open's

    fSwap = ".swap."            ## immediately before the target's data open (once) the file at the target is moved aside to <spelling>.swapped (if there is one) and a new one holding "THEIRS" put in its place: an existing target changes identity, an absent one appears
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
  errIoDevice = 1117'u32
  errNotEnoughMemory = 8'u32

proc faultTrace(line: string) {.raises: [].} =
  ## A fault announcing that it is in effect, appended to WINDD_TRACE: the
  ## positive signal an e2e test waits for instead of sleeping.
  try:
    let path = getEnv("WINDD_TRACE")
    if path.len == 0 or traceTargetRefused(path): return
    var f: File
    if open(f, path, fmAppend):
      f.writeLine line
      f.close()
  except IOError, OSError: discard

proc blockInSyncCall(announce: string): uint32 =
  ## ConnectNamedPipe, synchronous, on a private pipe no client ever opens:
  ## the call returns only when something cancels it, and its error (995 when
  ## CancelSynchronousIo did) is the result, as a refused open's code.
  let name = toWide(r"\\.\pipe\windd-blockopen-" & $getCurrentProcessId())
  let pipe = createNamedPipeW(unsafeAddr name[0], PIPE_ACCESS_INBOUND,
                              PIPE_TYPE_BYTE or PIPE_WAIT, 1, 512, 512, 0, nil)
  if pipe == invalidHandleValue: return getLastError()
  defer: discard closeHandle(pipe)
  faultTrace announce
  if connectNamedPipe(pipe, nil) != 0: return errorInvalidParameter   # cannot happen: no client
  getLastError()

var hungPipes: Atomic[int]

proc hungReadHandle*(): Handle =
  ## The client end of a private pipe nobody writes to, opened overlapped: a
  ## read on it stays pending until cancelled. The server end stays open for
  ## the life of the process (the seam exe and the tests exit shortly), and the
  ## caller owns the returned handle.
  let n = hungPipes.fetchAdd(1)
  let name = toWide(r"\\.\pipe\windd-hangprobe-" & $getCurrentProcessId() & "-" & $n)
  let server = createNamedPipeW(unsafeAddr name[0], PIPE_ACCESS_OUTBOUND,
                                PIPE_TYPE_BYTE or PIPE_WAIT, 1, 512, 512, 0, nil)
  if server == invalidHandleValue: return invalidHandleValue
  createFileW(unsafeAddr name[0], GENERIC_READ, 0, nil, OPEN_EXISTING,
              FILE_ATTRIBUTE_NORMAL or FILE_FLAG_OVERLAPPED, nil)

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
  inner: Endpoint
  faults: FaultSpec
  indexDefectSpent: bool

proc withFaults*(ep: Endpoint): Endpoint =
  ## `ep` itself when its spelling carries no run-time fault; otherwise a
  ## decorator that shares its facts (one value, so none can be dropped),
  ## forwards every I/O method and injects the faults. The methods it must
  ## forward are `baseMethods` (endpoint.nim); t_faultmethods.nim pins them.
  let fs = parseFaults(ep.spelling) * runtimeFaults
  if fs == {}: return ep
  FaultEndpoint(inner: ep, faults: fs, facts: ep.facts)

method newIo*(e: FaultEndpoint): Result[Io, WinddError] =
  ## A ".hang." source's record is an ordinary transfer record whose event
  ## (`wake`) no transfer is ever issued against: a read that never completes
  ## by itself. Only cancel signals the event, and finish then reports the
  ## abort the way CancelIoEx does.
  if fHang notin e.faults:
    return e.inner.newIo()         # a decorator never subclasses Io
  newWin32Io(e.role, e.spelling)

method start*(e: FaultEndpoint; io: Io; kind: IoKind; off: int64; len: int;
              buf: ptr UncheckedArray[byte]): Started =
  if fHang in e.faults:
    io.arm(kind, off, len, buf)
    faultTrace "fault hang pending"
    return stPending
  e.inner.start(io, kind, off, len, buf)

method poll*(e: FaultEndpoint; io: Io): bool =
  if fHang in e.faults: return io.state != ioPending
  e.inner.poll(io)

method cancel*(e: FaultEndpoint; io: Io) =
  if fHang in e.faults:
    if io.state == ioPending: discard setEvent(Handle(io.wake))
    return
  e.inner.cancel(io)

method finish*(e: FaultEndpoint; io: Io): Result[int, WinddError] =
  if fHang in e.faults:
    if io.state == ioSettled: return io.res
    discard waitForSingleObject(Handle(io.wake), INFINITE)
    # What says the drain reached this slot: nothing else watches a record whose
    # transfer never existed.
    faultTrace "fault hang finished"
    return io.settle(IoResult.err(win32Error(opRead, e.role, io.off, ERROR_OPERATION_ABORTED,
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
    faultTrace "fault indexdefect raising"
    discard indexPastEnd(e.spelling)
  if (fIoRef in e.faults and not e.facts.buffered) or (fMidFail in e.faults and io.off > 0):
    # The injected error becomes the record's outcome, so a second finish
    # returns it too (the Io contract).
    return io.settle(IoResult.err(win32Error(if io.kind == ioRead: opRead else: opWrite,
                                             e.role, io.off, errorInvalidParameter,
                                             e.spelling)))
  real

method setEof*(e: FaultEndpoint; n: int64): Result[void, WinddError] =
  e.inner.setEof(n)

method flush*(e: FaultEndpoint): Result[void, WinddError] =
  if fFlushFail in e.faults and e.role == rDst:
    return VoidResult.err(win32Error(opFlush, e.role, 0, errIoDevice, e.spelling))
  if fOverflowDefect in e.faults and e.role == rDst:
    # Printed so the sum is used; with --overflowChecks:off it wraps and the
    # flush goes on, which is how t_internal_error proves the cfg's line is live.
    faultTrace "fault overflowdefect wrapped to " & $overflowedSum(e.spelling)
  e.inner.flush()

proc faultHooks*(): OpenHooks =
  ## The real hooks, with the open-time faults of the spelling laid over them.
  let real = realHooks()
  var swapped = false
  OpenHooks(
    beforeOpen: proc (spelling: string; role: Role) =
      real.beforeOpen(spelling, role)
      let fs = parseFaults(spelling)
      if fStall in fs:
        faultTrace "fault stall pending"
        # Ends when the stop arrives, so a press cannot miss it by a margin; the
        # bound only keeps a run nobody interrupts from waiting forever.
        discard waitAny([stopSignal().waitable], stallBoundMs)
      if fSwap in fs and role == rDst and not swapped:
        swapped = true
        try:
          if fileExists(spelling): moveFile(spelling, spelling & ".swapped")
          writeFile(spelling, swapContent)
        except OSError, IOError: discard,
    refuseOpen: proc (spelling: string): uint32 =
      let fs = parseFaults(spelling)
      if fBlockOpen in fs: blockInSyncCall("fault blockopen pending")
      elif fNoBuf in fs: errorInvalidParameter
      else: real.refuseOpen(spelling),
    refuseProbe: proc (spelling: string): uint32 =
      if {fProbeFail, fIoRef} * parseFaults(spelling) != {}: errorInvalidParameter
      else: real.refuseProbe(spelling),
    probeHandle: proc (spelling: string; h: Handle): Handle =
      if fHangProbe in parseFaults(spelling):
        let hung = hungReadHandle()
        if hung != invalidHandleValue:
          faultTrace "fault hangprobe pending"
          return hung
      real.probeHandle(spelling, h),
    reprobe: real.reprobe,
    readback: real.readback,
    beforeProbe: real.beforeProbe,
    storage: proc (spelling: string; h: Handle; storage: var FileStorageInfo): uint32 =
      let fs = parseFaults(spelling)
      if fBlockUnit in fs: return blockInSyncCall("fault blockunit pending")
      if fUnitFail in fs: return errorInvalidParameter
      if fAssertDefect in fs: doAssert spelling.len == 0, "fault assertdefect"
      result = real.storage(spelling, h, storage)
      if result == 0 and fUnitZero in fs: storage.logicalBytesPerSector = 0)

proc faultAlloc*(dst: string): BufAlloc =
  ## The engine's buffer allocator, failing as VirtualAlloc does under a commit
  ## limit when the target's spelling says so.
  if fAllocFail in parseFaults(dst):
    return proc (size: int): AllocResult = AllocResult.err(errNotEnoughMemory)
  newAlignedBuf
