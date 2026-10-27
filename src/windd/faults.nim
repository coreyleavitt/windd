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

import std/[os, strutils]
import alignedbuf, endpoint, nobuf, win32, win32error, win32file, win32io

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
    fStall = ".stall."        ## the target's open waits (stallMs) first: a pre-copy phase a test can interrupt, with no blocked call to cancel
    fHang = ".hang."            ## every read stays pending until cancelled (a source that never answers)

  FaultSpec* = set[Fault]

func allMarkers(): array[Fault, string] =
  for f in Fault: result[f] = $f

const
  markers* = allMarkers()
    ## Every marker, derived from the enum, for tests that must cover all.
  runtimeFaults = {fMidFail, fIoRef, fFlushFail, fHang}
  stallMs = 3000
  errIoDevice = 1117'u32
  errNotEnoughMemory = 8'u32

proc parseFaults*(spelling: string): FaultSpec =
  for f in Fault:
    if $f in spelling: result.incl f

type FaultEndpoint* = ref object of Endpoint
  inner: Endpoint
  faults: FaultSpec
  buffered: bool

proc withFaults*(ep: Endpoint): Endpoint =
  ## `ep` itself when its spelling carries no run-time fault; otherwise a
  ## decorator that forwards everything and injects them.
  let fs = parseFaults(ep.spelling) * runtimeFaults
  if fs == {}: return ep
  let d = FaultEndpoint(inner: ep, faults: fs, buffered: ep.describe().buffered)
  d.copyFacts(ep)
  d

type HangIo = ref object of Io
  ## The record of a ".hang." source: a read that never completes by itself.
  ## `ev` is its wake; only cancel signals it, and finish then reports the
  ## abort the way CancelIoEx does.
  ev: OsHandle

method newIo*(e: FaultEndpoint): Result[Io, WinddError] =
  if fHang notin e.faults:
    return e.inner.newIo()         # a decorator never subclasses Io
  let ev = createEventW(nil, 1, 0, nil)
  if ev == nil:
    return Result[Io, WinddError].err(
      win32Error(opAlloc, e.role, 0, getLastError(), e.spelling, "creating the transfer event"))
  let h = HangIo(ev: OsHandle(h: ev))
  h.wake = Waitable(ev)
  Result[Io, WinddError].ok(Io(h))

method start*(e: FaultEndpoint; io: Io; kind: IoKind; off: int64; len: int;
              buf: ptr UncheckedArray[byte]): Started =
  if fHang in e.faults:
    io.arm(kind, off, len, buf)
    return stPending
  e.inner.start(io, kind, off, len, buf)

method poll*(e: FaultEndpoint; io: Io): bool =
  if fHang in e.faults: return io.state != ioPending
  e.inner.poll(io)

method cancel*(e: FaultEndpoint; io: Io) =
  if fHang in e.faults:
    if io.state == ioPending: discard setEvent(HangIo(io).ev.h)
    return
  e.inner.cancel(io)

method finish*(e: FaultEndpoint; io: Io): Result[int, WinddError] =
  if fHang in e.faults:
    if io.state == ioSettled: return io.res
    discard waitForSingleObject(HangIo(io).ev.h, INFINITE)
    return io.settle(IoResult.err(win32Error(opRead, e.role, io.off, ERROR_OPERATION_ABORTED,
                                             e.spelling)))
  # The transfer completes first so its resources are released; its outcome is
  # then replaced. A refusal past the first transfer has the shape of an
  # alignment bug, which must stay exit 3; ".ioref." refuses every transfer of
  # an unbuffered handle.
  let real = e.inner.finish(io)
  if (fIoRef in e.faults and not e.buffered) or (fMidFail in e.faults and io.off > 0):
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
  e.inner.flush()

method describe*(e: FaultEndpoint): OpenInfo =
  e.inner.describe()

proc faultHooks*(): OpenHooks =
  ## The real hooks, with the open-time faults of the spelling laid over them.
  let real = realHooks()
  OpenHooks(
    beforeOpen: proc (spelling: string; role: Role) =
      real.beforeOpen(spelling, role)
      if role == rDst and fStall in parseFaults(spelling): sleep(stallMs),
    refuseOpen: proc (spelling: string): uint32 =
      if fNoBuf in parseFaults(spelling): errorInvalidParameter else: real.refuseOpen(spelling),
    refuseProbe: proc (spelling: string): uint32 =
      if {fProbeFail, fIoRef} * parseFaults(spelling) != {}: errorInvalidParameter
      else: real.refuseProbe(spelling),
    storage: proc (spelling: string; h: Handle; storage: var FileStorageInfo): uint32 =
      let fs = parseFaults(spelling)
      if fUnitFail in fs: return errorInvalidParameter
      result = real.storage(spelling, h, storage)
      if result == 0 and fUnitZero in fs: storage.logicalBytesPerSector = 0)

proc faultAlloc*(dst: string): BufAlloc =
  ## The engine's buffer allocator, failing as VirtualAlloc does under a commit
  ## limit when the target's spelling says so.
  if fAllocFail in parseFaults(dst):
    return proc (size: int): AllocResult = AllocResult.err(errNotEnoughMemory)
  newAlignedBuf
