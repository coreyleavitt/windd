## Positional I/O on an overlapped Win32 handle, shared by the file and device
## endpoints.
##
## Every data handle is opened FILE_FLAG_OVERLAPPED and associated with a
## session's completion port. A data record has no event: its OVERLAPPED's hEvent
## is nil, and the port's packet is its completion. `start` re-arms the record
## and never blocks on the handle; `finish` reads the byte count from
## GetOverlappedResult without waiting; `cancel` is CancelIoEx. A foreign call
## (the open's probe, before the handle is attached) is no record: it is a
## `ForeignCall` with its own tagged event, waited on by stopwait.
##
## A record must not be destroyed while its transfer is pending: the kernel
## holds pointers into it and into the caller's buffer until the completion.
##
## A record made by `newIo(e, q)` belongs to a `Win32Completions` (RFC-0003
## D-port-lifetime, D-records, D-inline-status): its handle is associated with
## the queue's port, `start` decides settled-at-issue or pending from the call's
## own return, `reap` marks it completed from a dequeued packet, and `finish`
## reads the result with GetOverlappedResult(bWait=FALSE) and never waits.

include "warnings.inc"

import std/tables
import endpoint, stop, stopwait, win32, win32error, win32own, win32port, wincodes

{.push raises: [].}

type
  OvBox* = ref object
    ## The kernel's OVERLAPPED on its own heap cell, so a record can give it up
    ## (a tombstone) and take a fresh one while the kernel may still hold the old.
    ov: Overlapped

  Win32Io* = ref object of Io
    ## A pipeline record: always a record of a `Win32Completions`, on a handle
    ## associated under `mode`; the constructor fixes both.
    box: OvBox
    wq: Win32Completions     # its queue, typed (the base's is a `Completions`)
    mode: CompletionMode     # its handle's mode

  Win32Completions* = ref object of Completions
    ## The completion port, the record table and the tombstones. The table maps a
    ## record's key (its OVERLAPPED's address, or its own address for a record
    ## that has none) to the record: it keeps the record alive while the kernel
    ## holds it, and is how `reap` tells a record from a stranger.
    port: Owned[PortHandle]
    table: Table[uint, Io]
    tombs: Table[uint, OvBox]   # OVERLAPPEDs given up at issue; a packet for one is discarded
    want: ModeRequest           # mrAlwaysDequeue forces the fallback mode (tests)
    stray: bool                 # a packet the table never held: a Defect once nothing is outstanding
    closed: bool
    cell: ptr WakeCell          # the waker's env: the posted flag, outside the ORC heap
    stop: StopSignal            # the signal whose region holds the waker until `close` (also the base's `signal`)

proc ovp(w: Win32Io): ptr Overlapped {.inline.} = addr w.box.ov

# Foreign calls (RFC-0003 s8). A call on a handle attached to a completion port
# that is not pipeline I/O (a device query, the open probe, the pin re-reads)
# must post no packet the reaper would meet. The kernel skips the packet when the
# low bit of the OVERLAPPED's hEvent is set, so such a call carries its own event
# with that bit set; the object manager ignores the bit, so waiting on the tagged
# value waits on the event, and `wake` masks it off for the wait.

const eventTag = 1'u

func tagged*(e: EventHandle): EventHandle =
  EventHandle(cast[pointer](cast[uint](e) or eventTag))

func untagged*(e: EventHandle): EventHandle =
  EventHandle(cast[pointer](cast[uint](e) and not eventTag))

type
  ForeignCall* = object
    ## An OVERLAPPED whose hEvent is tagged, with the event it names. It owns the
    ## event and closes it when it goes; the address of `ov` is stable while this
    ## lives in one place (moved into its variable before `overlapped` is taken).
    ov: Overlapped
    ev: Owned[EventHandle]

proc foreignCall*(): Result[ForeignCall, Cause] =
  ## A fresh manual-reset event, tagged into a new OVERLAPPED.
  var made = adopt(createEventW(nil, 1, 0, nil))
  if made.isErr: return Result[ForeignCall, Cause].err(made.error)
  var f = ForeignCall(ev: move(made.get))
  f.ov.hEvent = tagged(borrow(f.ev))
  Result[ForeignCall, Cause].ok(move(f))

proc overlapped*(f: var ForeignCall): ptr Overlapped = addr f.ov
  ## The OVERLAPPED to pass to the call.

proc event*(f: ForeignCall): EventHandle = borrow(f.ev)
  ## The event, unmasked, for a direct wait.

func readsToEnd*(kind: IoKind; code: Win32Code): bool =
  ## ERROR_HANDLE_EOF is a read past the end of the file: a 0-byte success. A
  ## write has no end to reach, so the same code on one is the failure it says.
  kind == ioRead and code == errHandleEof

proc dwordLen*(len: int): DWORD =
  ## The length ReadFile and WriteFile take. A transfer is at most `dwordBound`
  ## bytes (the file and device adapters' maxTransfer), which fits a DWORD; a
  ## length outside it is the caller's broken invariant, a Defect here and not
  ## a silent truncation.
  doAssert len >= 0 and int64(len) <= int64(high(uint32)),
    "a transfer length does not fit a DWORD: " & $len
  DWORD(len)

# The queue (RFC-0003 s7). It lives here and not in win32port.nim because its
# records are Win32Io (their OVERLAPPED is the table's key), and win32io.nim
# already imports what win32port.nim would have to import back.

const
  keyKernel* = 1'u    ## a packet the kernel posted for an associated handle's transfer
  keyPosted* = 2'u    ## a packet `post` made for a record whose result is already set

  reapBatch = 16

export keyWake

proc newWin32Io*(q: Win32Completions; mode: CompletionMode): Win32Io =
  ## A pipeline record of `q`, on a handle associated under `mode`: no event, a
  ## nil hEvent, and enrolled in the queue's table. Nothing else makes one.
  Win32Io(box: OvBox(), wq: q, mode: mode).attach(q)

func stopOf*(q: Win32Completions): StopSignal = q.stop
  ## The signal the queue was made with.

proc newWin32Completions*(stop: StopSignal): Result[Win32Completions, WinddError] =
  ## The session's port, bound to `stop`: its waker is registered on the signal's
  ## region here and cleared by `close`, so a stop wakes this queue's `reap` for
  ## exactly the queue's life and no caller orders arm and disarm. The signal needs
  ## a region and carries one waker (one queue per session). Failing to create the
  ## port is an open-class failure (exit 2).
  doAssert stop.hasRegion, "a completion queue needs a stop signal with a region for its waker"
  var p = newPort()
  if p.isErr:
    return Result[Win32Completions, WinddError].err(
      inContext(p.error, opAlloc, rSrc, 0, "", "creating the completion port"))
  let q = Win32Completions(port: move(p.get), stop: stop)
  q.bindSignal(stop.id)
  q.cell = newWakeCell(borrow(q.port))
  stop.setWaker(wakeEnv(q.cell), wakePost)
  Result[Win32Completions, WinddError].ok(q)

proc postWake*(q: Win32Completions) =
  ## One wake through the product's own poster, as the stop's handler makes it
  ## (test seam: a stale wake the next `reap` finds).
  wakePost(wakeEnv(q.cell))

proc forceMode*(q: Win32Completions; want: ModeRequest) =
  ## Test seam: the next handle attached to `q` is associated under `want`
  ## (mrAlwaysDequeue leaves the skip flags unset). Handles already attached keep
  ## their mode.
  q.want = want

func portHandle*(q: Win32Completions): PortHandle = borrow(q.port)
func tableSize*(q: Win32Completions): int = q.table.len
func tombstones*(q: Win32Completions): int = q.tombs.len
func closed*(q: Win32Completions): bool = q.closed

proc keyOf(io: Io): uint =
  ## What names a record in the table and in a posted packet.
  if io of Win32Io: uint(cast[int](ovp(Win32Io(io))))
  else: uint(cast[int](io))

method enroll*(q: Win32Completions; io: Io) {.raises: [], gcsafe.} =
  q.table[keyOf(io)] = io

method retire*(q: Win32Completions; io: Io) {.raises: [], gcsafe.} =
  q.table.del(keyOf(io))

method post*(q: Win32Completions; io: Io) {.raises: [], gcsafe.} =
  let r = win32port.post(borrow(q.port), keyPosted, cast[ptr Overlapped](keyOf(io)))
  doAssert r.isOk, "posting a record to the completion port failed"

method collect*(q: Win32Completions; into: var openArray[Io]): int {.raises: [], gcsafe.} =
  ## Blocks until a record is released or a wake arrives. A kernel packet is a
  ## tombstone's (discarded) or a record's (returned); a posted packet is
  ## a record whose result is set; a wake counts nowhere. A packet the table never
  ## held is recorded and is a Defect once nothing is outstanding.
  if into.len == 0: return 0
  var es: array[reapBatch, OverlappedEntry]
  let room = min(es.len, into.len)
  var woke = false
  var strayNow = false
  while true:
    let got = win32port.reap(borrow(q.port), es.toOpenArray(0, room - 1), INFINITE)
    doAssert got.isOk, "dequeuing from the completion port failed"
    for i in 0 ..< got.get:
      let k = uint(cast[int](es[i].ov))
      case es[i].key
      of keyWake:
        woke = true
        wakeReaped(q.cell)
      of keyKernel, keyPosted:
        if es[i].key == keyKernel and q.tombs.hasKey(k):
          q.tombs.del(k)
        elif q.table.hasKey(k):
          let io = q.table.getOrDefault(k)
          into[result] = io
          inc result
        else:
          q.stray = true
          strayNow = true
      else:
        q.stray = true
        strayNow = true
    # A batch that held a stray and nothing else returns empty: `reap`'s audit
    # (the one caller) then decides whether it is a Defect (nothing outstanding)
    # or a stale packet to wait past, instead of blocking here with nothing owed.
    if result > 0 or woke or strayNow: return

method audit*(q: Win32Completions) {.raises: [], gcsafe.} =
  doAssert not (q.stray and q.outstanding == 0),
    "a completion packet for an OVERLAPPED the record table does not hold"

method close*(q: Win32Completions) {.raises: [], gcsafe.} =
  if q.closed: return
  q.stop.clearWaker()              # under the region's lock: no wake is running past this
  procCall close(Completions(q))
  q.tombs.clear()
  q.table.clear()
  q.port = Owned[PortHandle]()     # closes the port
  freeWakeCell(q.cell)
  q.cell = nil
  q.closed = true

proc tombstone(q: Win32Completions; w: Win32Io) =
  ## The record's OVERLAPPED is settled at issue but the kernel may still post a
  ## packet for it: the box goes to the tombstones and the record takes a fresh
  ## one (a fresh OvBox: a data record's hEvent is nil).
  q.table.del(keyOf(w))
  q.tombs[keyOf(w)] = w.box
  w.box = OvBox()
  q.enroll(w)

# Issue, settle, cancel.

proc opOf(kind: IoKind): IoOp = (if kind == ioRead: opRead else: opWrite)

proc issueOverlapped(h: WinFileHandle; ov: ptr Overlapped; kind: IoKind; off: int64;
                     buf: ptr UncheckedArray[byte]; len: int): Win32Code =
  ## The one issue of an overlapped transfer, for a pipeline record and a foreign
  ## call alike: the OVERLAPPED is re-armed (position set, the kernel's status
  ## words cleared, the event kept) and the call made. 0 is a call that completed
  ## at issue, `errIoPending` the kernel holding it, anything else a refusal.
  ov.internal = 0
  ov.internalHigh = 0
  ov.offset = uint32(off and 0xFFFFFFFF'i64)
  ov.offsetHigh = uint32(off shr 32)
  let done =
    if kind == ioRead: readFile(h, buf, dwordLen(len), nil, ov)
    else: writeFile(h, buf, dwordLen(len), nil, ov)
  if done != 0: Win32Code(0) else: lastError()

proc refusedResult(kind: IoKind; code: Win32Code; role: Role; off: int64;
                   spelling: string): IoResult =
  ## What a call refused with `code` settled as: end of file is a 0-byte read.
  if readsToEnd(kind, code): IoResult.ok(0)
  else: IoResult.err(inContext(code, opOf(kind), role, off, spelling))

proc completedResult(h: WinFileHandle; ov: ptr Overlapped; kind: IoKind; role: Role;
                     off: int64; spelling: string): IoResult =
  ## The outcome of a transfer the kernel has let go of, read without waiting.
  var n: DWORD
  var code = Win32Code(0)
  if getOverlappedResult(h, ov, addr n, 0) == 0:
    code = lastError()
    doAssert code != errIoIncomplete, "a result asked of a transfer that is still pending"
  if readsToEnd(kind, code): return IoResult.ok(0)
  if code != Win32Code(0):
    return IoResult.err(inContext(code, opOf(kind), role, off, spelling))
  IoResult.ok(int(n))

proc settleRefused*(role: Role; spelling: string; io: Win32Io;
                    code: Win32Code; internal: uint): Started =
  ## A transfer call returned FALSE with something other than ERROR_IO_PENDING:
  ## settled at issue, from the call's own `code`. A refused call never writes
  ## the IOSB, so `internal` still saying STATUS_PENDING means no packet will
  ## come. Anything else in it (a warning such as STATUS_BUFFER_OVERFLOW, or any
  ## status the kernel wrote) is a call whose packet nobody can predict, so the
  ## record's OVERLAPPED is given up to the tombstones (D-inline-status).
  io.settle(refusedResult(io.kind, code, role, io.off, spelling))
  if internal != uint(uint32(STATUS_PENDING)):
    io.wq.tombstone(io)
  stDone(io)

proc startWin32Io*(h: WinFileHandle; role: Role; spelling: string; io: Win32Io;
                   rq: Xfer): Started =
  ## Re-arm the record (new offset, length, buffer and kind) and issue the transfer.
  io.arm(rq)
  let code = issueOverlapped(h, ovp(io), rq.kind, rq.off, rq.buf, rq.len)
  if code == Win32Code(0):
    # Completed at issue. In skip mode no packet follows; in always-dequeue mode
    # one does, and the record pends for it.
    if io.mode == cmAlwaysDequeue: return io.pend()
    return stDone(io)                  # finish reads the count
  if code == errIoPending: return io.pend()
  settleRefused(role, spelling, io, code, ovp(io).internal)

proc finishWin32Io*(h: WinFileHandle; role: Role; spelling: string; io: Win32Io): Result[int, WinddError] =
  if io.state == ioSettled: return io.res
  # No record waits: it is finished only after its reap or an inline completion,
  # so the transfer is over and the call returns at once.
  io.settle(completedResult(h, ovp(io), io.kind, role, io.off, spelling))

proc cancelWin32Io*(h: WinFileHandle; io: Win32Io) =
  ## Ask the kernel to abandon the transfer; the record still needs its finish
  ## (which then reports ERROR_OPERATION_ABORTED, unless it had already
  ## completed). Total: it never raises. A CancelIoEx failure (ERROR_NOT_FOUND
  ## because the transfer completed first, or anything else) needs no record of
  ## its own: the transfer is simply not aborted, and its reap releases it and
  ## `finish` settles it as it would for any pending record. (A bad handle makes
  ## GetOverlappedResult fail at once, which finish reports.)
  if io.state != ioPending: return
  discard cancelIoEx(h, ovp(io))

# The open's probe: one foreign transfer, on a `ForeignCall` and no record, waited
# for by stopwait through the adapter below. Asked only of an operation the OS
# holds (`settling`): a call refused before the kernel took it can leave
# `internal` saying pending for good.

proc issueForeign*(h: WinFileHandle; f: var ForeignCall; kind: IoKind;
                   buf: ptr UncheckedArray[byte]; len: int): Win32Code =
  ## Issue the probe's transfer at offset 0: 0 completed at issue, `errIoPending`
  ## held by the kernel, anything else a refusal (for `foreignResult`).
  issueOverlapped(h, overlapped(f), kind, 0, buf, len)

proc foreignResult*(h: WinFileHandle; f: var ForeignCall; kind: IoKind; issued: Win32Code;
                    role: Role; spelling: string): IoResult =
  ## The probe's outcome once it is over (completed at issue, or its wait ended):
  ## a refused call is its own `issued` code, anything else is read from the OVERLAPPED.
  if issued != Win32Code(0) and issued != errIoPending:
    return refusedResult(kind, issued, role, 0, spelling)
  completedResult(h, overlapped(f), kind, role, 0, spelling)

proc foreignOp*(h: WinFileHandle; f: var ForeignCall): (WinFileHandle, ptr Overlapped) =
  ## The probe's transfer on `h`, as the wait sees it.
  (h, overlapped(f))

# The stop-aware wait adapter, shared by the probe and the device queries.

proc pending*(p: (WinFileHandle, ptr Overlapped)): bool =
  p[1].internal == uint(uint32(STATUS_PENDING))

proc wake*(p: (WinFileHandle, ptr Overlapped)): Waitable = waitable(untagged(p[1].hEvent))

proc cancel*(p: (WinFileHandle, ptr Overlapped)) = discard cancelIoEx(p[0], p[1])

proc settle*(p: (WinFileHandle, ptr Overlapped)): Settled =
  var n: DWORD
  if getOverlappedResult(p[0], p[1], addr n, 1) != 0: sdOk
  elif lastError() == errOperationAborted: sdCancelled
  else: sdFailed

type
  OverlappedEndpoint* = ref object of Endpoint
    ## An endpoint that is one overlapped Win32 handle: it owns the handle and
    ## implements the transfer methods once, over the procs above. Win32File
    ## and Win32Device inherit it and add only what they are.
    fh: Owned[WinFileHandle]     # private: outside this module the handle exists only as a DataHandle
    attached: Win32Completions   # the queue this handle is associated with: the kernel
                                 # refuses a second association, even to the same port, so
                                 # this (not a table of handle values, which the OS reuses)
                                 # is what makes newIo(e, q) idempotent
    mode: CompletionMode

proc adoptHandle*(e: OverlappedEndpoint; owner: sink Owned[WinFileHandle]) =
  ## Where a handle becomes the endpoint's: from here on it is seen only as a
  ## `DataHandle` (`dataOf`), which no file-object wait accepts.
  e.fh = owner

proc dataOf*(e: OverlappedEndpoint): DataHandle =
  ## The endpoint's data handle, borrowed; the invalid value once released.
  dataHandle(borrow(e.fh))

proc releaseHandle*(e: OverlappedEndpoint) =
  ## Close the handle now: the owner is replaced by an empty one. The endpoint stays.
  e.fh = Owned[WinFileHandle]()

proc attachTo(e: OverlappedEndpoint; q: Win32Completions): Result[CompletionMode, WinddError] =
  ## The first call on a handle associates it with `q`'s port and records the mode
  ## that took; the same queue again is that mode; a handle on another queue (or
  ## one the kernel refuses) is an open-class failure.
  if e.attached == q: return Result[CompletionMode, WinddError].ok(e.mode)
  let refusal =
    if e.attached != nil: Result[CompletionMode, Cause].err(systemCause(errInvalidParameter))
    else: associate(borrow(q.port), borrow(e.fh), keyKernel, q.want)
  if refusal.isErr:
    return Result[CompletionMode, WinddError].err(
      inContext(refusal.error, opOpen, e.role, 0, e.spelling, "associating with the completion port"))
  e.attached = q
  e.mode = refusal.get
  Result[CompletionMode, WinddError].ok(e.mode)

method newIo*(e: OverlappedEndpoint; q: Completions): Result[Io, WinddError] =
  doAssert q of Win32Completions, "an overlapped endpoint's records need the Win32 completion queue"
  let wq = Win32Completions(q)
  let mode = e.attachTo(wq)
  if mode.isErr: return Result[Io, WinddError].err(mode.error)
  Result[Io, WinddError].ok(Io(newWin32Io(wq, mode.get)))

method start*(e: OverlappedEndpoint; io: Io; rq: Xfer): Started =
  startWin32Io(borrow(e.fh), e.role, e.spelling, Win32Io(io), rq)

method finish*(e: OverlappedEndpoint; io: Io): Result[int, WinddError] =
  finishWin32Io(borrow(e.fh), e.role, e.spelling, Win32Io(io))

method cancel*(e: OverlappedEndpoint; io: Io) =
  cancelWin32Io(borrow(e.fh), Win32Io(io))

method mode*(e: OverlappedEndpoint): CompletionMode =
  ## The completion mode its handle took (cmNone until a record of a queue exists).
  e.mode
