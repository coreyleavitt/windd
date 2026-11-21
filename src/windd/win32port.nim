## The Windows completion port (RFC-0003 D-port-lifetime, D-records,
## D-inline-status): create a port, associate a handle with it and say which
## completion mode took, reap a batch of packets, post one under a key.
##
## No record table, demux or settle here: the Completions object built on top of
## this (a later slice) owns those. This module is the four kernel calls and the
## mode decision, so a test can drive the kernel's behavior directly.
##
## Association is permanent: a handle belongs to one port for its life, and a
## second association (to another port, or to the same one again) is the kernel's
## to refuse, which `associate` reports as the failure it is. Whether the same
## port twice is idempotent is the caller's record to hold, not this module's.

include "warnings.inc"

import std/atomics
import vendor/results
import errors, win32, win32error, win32own, wincodes

{.push raises: [].}

type
  CompletionMode* = enum
    ## What a handle's inline successes do once it is associated.
    cmSkip            ## FILE_SKIP_COMPLETION_PORT_ON_SUCCESS took: an inline success posts no packet
    cmAlwaysDequeue   ## the flags are not set (or did not take): every completion posts a packet

  ModeRequest* = enum
    mrAuto            ## ask for skip-on-success, and fall back to always-dequeue if it fails
    mrAlwaysDequeue   ## leave the flags unset (a test forces the fallback arm)

proc newPort*(): Result[Owned[PortHandle], Cause] =
  ## A port with no handles associated. The concurrency value 0 is "as many
  ## threads as processors", which a single reaper does not use.
  adopt(createIoCompletionPort(invalidHandleValue, PortHandle(nil), 0, 0))

proc associate*(port: PortHandle; h: WinFileHandle; key: uint;
                want = mrAuto): Result[CompletionMode, Cause] =
  ## Associate `h` with `port` under `key`, and set the skip flags unless
  ## `want` forces always-dequeue. The mode is read from the flags call's own
  ## result (D-port-lifetime): a failure there is the always-dequeue fallback,
  ## never an error, because the association itself holds.
  if createIoCompletionPort(pointer(h), port, key, 0).pointer == nil:
    return Result[CompletionMode, Cause].err(lastCause())
  if want == mrAlwaysDequeue:
    return Result[CompletionMode, Cause].ok(cmAlwaysDequeue)
  let flags = FILE_SKIP_COMPLETION_PORT_ON_SUCCESS or FILE_SKIP_SET_EVENT_ON_HANDLE
  if setFileCompletionNotificationModes(h, flags) != 0:
    Result[CompletionMode, Cause].ok(cmSkip)
  else:
    Result[CompletionMode, Cause].ok(cmAlwaysDequeue)

proc reap*(port: PortHandle; into: var openArray[OverlappedEntry];
           timeoutMs: DWORD): Result[int, Cause] =
  ## Dequeue up to `into.len` packets, waiting at most `timeoutMs` for the first
  ## (0 polls, INFINITE waits). The count is 0 on a timeout. A packet for a failed
  ## transfer is still a packet: its status is in the entry's `internal`.
  if into.len == 0:
    return Result[int, Cause].ok(0)
  var removed: uint32
  if getQueuedCompletionStatusEx(port, addr into[0], uint32(into.len), addr removed,
                                 timeoutMs, 0) != 0:
    return Result[int, Cause].ok(int(removed))
  let code = lastError()
  if code == Win32Code(WAIT_TIMEOUT):
    return Result[int, Cause].ok(0)
  Result[int, Cause].err(systemCause(code))

proc post*(port: PortHandle; key: uint; ov: ptr Overlapped): Result[void, Cause] =
  ## Enqueue a packet carrying `key` and `ov` (nil for a wake with no record).
  if postQueuedCompletionStatus(port, 0, key, ov) == 0:
    return Result[void, Cause].err(lastCause())
  Result[void, Cause].ok()

# The wake (RFC-0003 D-waker). The stop's handler runs on a thread the system
# made, so what it is handed is no ref: `env` is the address of a cell allocated
# outside the heap the collector counts, freed only after the region's waker is
# cleared (clearWaker takes the lock the handler holds while it calls).

const keyWake* = 3'u
  ## A wake: lpOverlapped is nil, and no record is behind it.

type WakeCell* = object
  port: PortHandle         # borrowed: the port outlives the cell's registration
  posted: Atomic[bool]     # a wake packet is queued and not yet reaped

proc newWakeCell*(port: PortHandle): ptr WakeCell =
  result = cast[ptr WakeCell](allocShared0(sizeof(WakeCell)))
  result.port = port

proc freeWakeCell*(c: ptr WakeCell) =
  if c != nil: deallocShared(c)

proc wakeEnv*(c: ptr WakeCell): int = cast[int](c)

proc wakeReaped*(c: ptr WakeCell) =
  ## `reap` dequeued the wake: the next wake posts again.
  c.posted.store(false)

proc wakePost*(env: int) {.nimcall, raises: [], gcsafe.} =
  ## The Waker for a port. At most one wake packet is queued: the handler's
  ## 50 ms re-posts find the flag set until `reap` clears it. A failed post
  ## clears the flag, so the next round retries.
  let c = cast[ptr WakeCell](env)
  if not c.posted.exchange(true):
    if postQueuedCompletionStatus(c.port, 0, keyWake, nil) == 0:
      c.posted.store(false)
