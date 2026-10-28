## The I/O half of the device-query module: DeviceIoControl and the questions
## every device consumer asks (sector size, the per-call transfer cap). The
## copy path (win32device) and `windd list` (win32inventory) share it; the
## decoding is devdesc.nim's and pure.

import std/options
import vendor/results
import devdesc, endpoint, errors, stop, win32, win32error, win32io

type
  IoctlResult* = Result[int, WinddError]
    ## DeviceIoControl: the bytes the driver returned, or why it did not. The
    ## error is an open-class `ekIo` carrying the Win32 code read at the call
    ## and never later, or `ekStopped` when the stop aborted the call. Role and
    ## endpoint are the caller's to stamp (the queries are the device source's).

proc ioctlFailure(stop: StopSignal; code: uint32): WinddError =
  ## One failed call, classified where it failed: cancelled while the stop is
  ## set is the stop's doing; anything else, 995 included, is the device's.
  if stop.cancelledByStop(code): stoppedAt(opOpen, rSrc)
  else: win32Error(opOpen, rSrc, 0, code)

proc awaitOverlapped*(h: Handle; ov: ptr Overlapped; stop: StopSignal;
                      returned: ptr DWORD): IoctlResult =
  ## Wait for a pending overlapped operation on `h`, or for the stop to wake
  ## the wait. A stop cancels the operation and still waits for it
  ## (GetOverlappedResult with wait): the OVERLAPPED and the buffers stay live
  ## until the kernel lets go, so a caller may free them on return. An
  ## operation that completes despite the cancel is a success; one the cancel
  ## aborted reports ERROR_OPERATION_ABORTED, which the caller maps to an
  ## ekStopped error. A wait the OS refuses falls through to the blocking
  ## GetOverlappedResult, as the engine's does.
  if stop.hasWake:
    let wakes = [Waitable(ov.hEvent), stop.waitable]
    if waitAny(wakes, INFINITE) == 1:
      discard cancelIoEx(h, ov)
  if getOverlappedResult(h, ov, returned, 1) != 0:
    IoctlResult.ok(int(returned[]))
  else:
    IoctlResult.err(ioctlFailure(stop, getLastError()))

proc ioctl*(h: Handle; code: uint32; inBuf: pointer; inSize: int;
           outBuf: pointer; outSize: int; stop: StopSignal): IoctlResult =
  ## Works on a synchronous handle (windd list's) and on an overlapped one
  ## (the copy path's data handles): the call always carries an OVERLAPPED with
  ## its own event, which a synchronous handle ignores, and an overlapped
  ## handle that answers ERROR_IO_PENDING is waited for here, stop-aware. The
  ## signal is a parameter, not read from the process: this module is shared
  ## with `windd list` and tests, and takes no dependency on the handler.
  ## A stop already set is an ekStopped error before the call is issued.
  # Nothing is started after a stop: a device open runs a series of queries,
  # most of which complete at once and would never see the stop.
  if stop.stopped: return IoctlResult.err(stoppedAt(opOpen, rSrc))
  let ev = createEventW(nil, 1, 0, nil)
  if ev == nil: return IoctlResult.err(ioctlFailure(stop, getLastError()))
  defer: discard closeHandle(ev)
  var ov = Overlapped(hEvent: ev)
  var returned: DWORD
  if deviceIoControl(h, code, inBuf, DWORD(inSize), outBuf, DWORD(outSize),
                     addr returned, addr ov) != 0:
    return IoctlResult.ok(int(returned))
  let failed = getLastError()
  if failed != ERROR_IO_PENDING: return IoctlResult.err(ioctlFailure(stop, failed))
  awaitOverlapped(h, addr ov, stop, addr returned)

proc queryProperty*(h: Handle; propertyId: uint32; buf: var openArray[byte];
                    stop: StopSignal): IoctlResult =
  ## IOCTL_STORAGE_QUERY_PROPERTY, standard query; the bytes returned.
  var q = StoragePropertyQuery(propertyId: propertyId, queryType: PropertyStandardQuery)
  ioctl(h, IOCTL_STORAGE_QUERY_PROPERTY, addr q, sizeof q, addr buf[0], buf.len, stop)

type
  Answer*[T] = Result[T, WinddError]
    ## A device question: the answer, or the stop that interrupted it. A
    ## question the device simply does not answer is an answer (none, or the
    ## documented fallback), never an error.

proc sectorSize*(h: Handle; stop: StopSignal): Answer[Option[int]] =
  ## StorageAccessAlignmentProperty's BytesPerLogicalSector; where the device
  ## (a USB bridge, or possibly a volume handle) does not answer, the drive
  ## geometry's BytesPerSector; last, the file system's logical sector size.
  var buf: array[64, byte]
  let q = queryProperty(h, StorageAccessAlignmentProperty, buf, stop)
  if q.isErr and q.error.kind == ekStopped: return Answer[Option[int]].err(q.error)
  if q.isOk:
    let n = parseAccessAlignment(buf, q.get).logicalSector
    if n.isSome and isUnit(n.get): return Answer[Option[int]].ok(some(int(n.get)))
  var geo: array[256, byte]
  let g = ioctl(h, IOCTL_DISK_GET_DRIVE_GEOMETRY_EX, nil, 0, addr geo[0], geo.len, stop)
  if g.isErr and g.error.kind == ekStopped: return Answer[Option[int]].err(g.error)
  if g.isOk:
    let n = parseGeometryEx(geo, g.get).bytesPerSector
    if n.isSome and isUnit(n.get): return Answer[Option[int]].ok(some(int(n.get)))
  var storage: FileStorageInfo
  let got = getFileInformationByHandleEx(h, FileStorageInfoClass, addr storage,
                                         DWORD(sizeof storage)) != 0
  if not got and stop.cancelledByStop(getLastError()):
    return Answer[Option[int]].err(stoppedAt(opOpen, rSrc))
  if got and isUnit(storage.logicalBytesPerSector):
    return Answer[Option[int]].ok(some(int(storage.logicalBytesPerSector)))
  Answer[Option[int]].ok(none(int))

proc pageSize(): int =
  var info: array[64, byte]
  getSystemInfo(addr info[0])
  int(u32At(info, 4))

proc adapterMaxTransfer*(h: Handle; unit: int; stop: StopSignal): Answer[int] =
  ## The adapter's limits through StorageAdapterProperty; where it does not
  ## answer, or answers too short to hold a limit, that limit is unknown (the
  ## DWORD bound). The one place maxTransfer is computed: the copy path and
  ## `windd list` both call it.
  var adapter: array[64, byte]
  let q = queryProperty(h, StorageAdapterProperty, adapter, stop)
  if q.isErr and q.error.kind == ekStopped: return Answer[int].err(q.error)
  let limits = if q.isOk: parseAdapterDescriptor(adapter, q.get) else: AdapterLimits()
  Answer[int].ok(deviceMaxTransfer(limits, pageSize(), unit))
