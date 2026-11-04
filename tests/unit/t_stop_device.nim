## R3c (F78): the stop plumbing of the device queries, against real pending
## requests. FSCTL_REQUEST_OPLOCK (a read-caching oplock request on an
## overlapped file handle) is a DeviceIoControl that pends until another open
## breaks the oplock, so `devquery.ioctl` and `win32handle.settled` (whose
## pending Nt query cannot be made on demand; the oplock request carries the
## same OVERLAPPED/IO_STATUS_BLOCK layout and signals the file object the same
## way) can be driven with a request the test controls. (The FSCTL_PIPE_*
## codes cannot: DeviceIoControl routes any code whose device type is not
## FILE_DEVICE_FILE_SYSTEM to the device-control path, where a pipe answers
## ERROR_INVALID_FUNCTION.) `openDevice` is driven on the elevated
## container's \\.\C:.
##
## Each pending call runs on its own thread with a bound: a stop that is not
## honoured leaves the call blocked, and the test then breaks the oplock to
## release it and fails, rather than hanging the suite.

import std/[atomics, os, unittest]
import vendor/results
import windd/[devquery, endpoint, setback, stop, stopwait, wide, win32, win32device, win32error, win32handle,
               wincodes]
import ../support/[scratch, teststop]

const
  boundMs = 15000'u32
  stoppedMark = -2                     # what `outcome` holds for a call that answered `Stopped`
  oplockLevelRead = 1'u32
  requestFlag = 1'u32                  # REQUEST_OPLOCK_INPUT_FLAG_REQUEST: wait for a break

type
  What = enum wIoctl, wSettled

  Run = object
    what: What
    file: WinFileHandle
    stop: StopSignal
    done: EventHandle
    ready: EventHandle            # set once the request is pending (settled only)
    outcome: Atomic[int]          # stoppedMark; ioctl: ok = 0, failed = 1; settled: the status; -1: not pending
    thread: Thread[ptr Run]

proc requestOplock(h: WinFileHandle; ov: ptr Overlapped): bool =
  ## Issue the oplock request; true when it is pending.
  var input: array[12, byte]
  input[0] = 1                                   # StructureVersion
  input[2] = 12                                  # StructureLength
  input[4] = byte(oplockLevelRead)               # RequestedOplockLevel
  input[8] = byte(requestFlag)                   # Flags
  var output: array[24, byte]
  var n: DWORD
  deviceIoControl(h, FSCTL_REQUEST_OPLOCK, addr input[0], 12, addr output[0], 24,
                  addr n, ov) == 0 and lastError() == errIoPending

proc runMain(r: ptr Run) {.thread.} =
  case r.what
  of wIoctl:
    var input: array[12, byte]
    input[0] = 1
    input[2] = 12
    input[4] = byte(oplockLevelRead)
    input[8] = byte(requestFlag)
    var output: array[24, byte]
    discard setEvent(r.ready)
    let res = callBytes(r.file, fsctlRequestOplock, input, output, r.stop)
    r.outcome.store(if res.isErr: stoppedMark elif res.get.isOk: 0 else: 1)
  of wSettled:
    var ov = Overlapped()                      # no event: the file object is signalled
    if not requestOplock(r.file, addr ov):
      r.outcome.store(-1)
      discard setEvent(r.ready)
      discard setEvent(r.done)
      return
    discard setEvent(r.ready)
    let st = settled(r.file, cast[ptr IoStatusBlock](addr ov)[], STATUS_PENDING, r.stop)
    r.outcome.store(if st.isErr: stoppedMark else: int(st.get))
  discard setEvent(r.done)

proc scratchFile(name: string): seq[uint16] =
  let dir = getTempDir() / "windd-r3c"
  createDir(dir)
  writeFile(dir / name, newString(4096))
  toWide(dir / name)

proc openForOplock(path: seq[uint16]): WinFileHandle =
  createFile(unsafeAddr path[0], GENERIC_READ,
             FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE, OPEN_EXISTING,
             FILE_ATTRIBUTE_NORMAL or FILE_FLAG_OVERLAPPED)

proc runBounded(what: What; name: string; ts: TestStop; outcome: var int): bool =
  ## True when the call came back within the bound on its own (the stop ended
  ## it). The stop is triggered once the call is blocked in its wait on the
  ## pending request (stopwait.mkWait).
  var r: Run
  let path = scratchFile(name)
  r.file = openForOplock(path)
  doAssert pointer(r.file) != invalidHandleValue
  r.what = what
  r.stop = ts.sig
  r.done = createEventW(nil, 1, 0, nil)
  let entered = marks[mkWait].load()
  r.ready = createEventW(nil, 1, 0, nil)
  createThread(r.thread, runMain, addr r)
  doAssert waitForSingleObject(waitable(r.ready), boundMs) == WAIT_OBJECT_0
  # Triggered only once the thread is in `awaitOrStop`'s blocking wait on the
  # request (mkWait), so the stop ends a wait that was pending, not one it beat.
  let t0 = getTickCount64()
  while marks[mkWait].load() <= entered and waitForSingleObject(waitable(r.done), 0) != WAIT_OBJECT_0:
    doAssert getTickCount64() - t0 < uint64(boundMs), "the thread never reached its wait"
    sleep(1)
  ts.trigger()
  result = waitForSingleObject(waitable(r.done), boundMs) == WAIT_OBJECT_0
  if not result:
    discard cancelIoEx(r.file, nil)             # release a call the stop did not
    discard waitForSingleObject(waitable(r.done), boundMs)
  joinThread(r.thread)
  outcome = r.outcome.load()
  discard closeHandle(r.file)
  for ev in [r.done, r.ready]: discard closeHandle(ev)

suite "devquery.ioctl on a pending request":
  test "a stop ends a pending DeviceIoControl as the stop":
    let ts = newTestStop()
    var outcome: int
    check runBounded(wIoctl, "ioctl.bin", ts, outcome)
    check outcome == stoppedMark

suite "win32handle.settled on a pending request":
  test "a stop cancels the pending request, settles it, and answers the stop":
    let ts = newTestStop()
    var outcome: int
    check runBounded(wSettled, "settled.bin", ts, outcome)
    check outcome == stoppedMark                 # -1 would be: never pending

  test "a request someone else cancels settles as cancelled, and is no stop without one":
    let path = scratchFile("settled2.bin")
    let h = openForOplock(path)
    check pointer(h) != invalidHandleValue
    var ov = Overlapped()
    check requestOplock(h, addr ov)
    discard cancelIoEx(h, nil)
    let ts = newTestStop()                       # never triggered
    let st = settled(h, cast[ptr IoStatusBlock](addr ov)[], STATUS_PENDING, ts.sig)
    check st.get == STATUS_CANCELLED
    discard closeHandle(h)

suite "openDevice with a stop":
  test "a stop already set aborts the open of \\\\.\\C: with sbStopped":
    let ts = newTestStop()
    ts.trigger()
    let d = openDevice("\\\\.\\C:", "\\\\.\\C:", stop = ts.sig)
    check d.isErr
    if d.isErr:
      check d.error.kind == sbStopped

  test "without a stop the same open succeeds":
    check openDevice("\\\\.\\C:", "\\\\.\\C:", stop = noStop()).isOk

# The scratch directory does not outlive the run.
removeTree(getTempDir() / "windd-r3c")
