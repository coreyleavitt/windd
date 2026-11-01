## The I/O half of the device-query module: DeviceIoControl and the questions
## every device consumer asks (sector size, the per-call transfer cap). The
## copy path (win32device) and `windd list` (win32inventory) share it; the
## decoding is devdesc.nim's and pure.

include "warnings.inc"

import std/options
import vendor/results
import devdesc, endpoint, errors, stop, stopwait, win32, win32error, win32own
# Nothing here names win32io: it is imported for the `pending` and `wake` overloads
# that stopwait's generic awaitOrStop resolves where it is instantiated, which the
# compiler's unused-import check cannot see (t_devquery_fallbacks fails without it).
{.push warning[UnusedImport]: off.}
import win32io
{.pop.}

{.push raises: [].}

proc ioctlFailure(stop: StopSignal; cause: Cause): Asked[int] =
  ## One failed call, classified where it failed: cancelled while the stop is
  ## set is the stop's doing; anything else, 995 included, is the device's. The
  ## failure is open-class, carrying the Cause read at the call and never
  ## later; endpoint is the caller's to stamp (the queries are the device
  ## source's).
  if stop.aborted(cause): err(Stopped())
  else: failed(inContext(cause, opOpen, rSrc, 0))

proc awaitOverlapped*(h: WinFileHandle; ov: ptr Overlapped; stop: StopSignal;
                      returned: ptr DWORD): Asked[int] =
  ## Wait for a pending overlapped operation on `h`, or for the stop to wake
  ## the wait. It has settled when the wait returns, so the OVERLAPPED and the
  ## buffers stay live until the kernel lets go and a caller may free them on
  ## return, and GetOverlappedResult only reads what it settled as. An operation
  ## that completes despite the cancel is a success, so the wait's answer is
  ## asked only of one that did not complete.
  let waited = awaitOrStop((h, ov), stop)
  if getOverlappedResult(h, ov, returned, 1) != 0:
    return answered(int(returned[]))
  let code = lastError()
  if waited.isErr: return err(Stopped())
  ioctlFailure(stop, systemCause(code))

proc ioctl*(h: WinFileHandle; code: uint32; inBuf: pointer; inSize: int;
           outBuf: pointer; outSize: int; stop: StopSignal): Asked[int] =
  ## DeviceIoControl: the bytes the driver returned, the stop, or why it failed.
  ## Works on a synchronous handle (windd list's) and on an overlapped one
  ## (the copy path's data handles): the call always carries an OVERLAPPED with
  ## its own event, which a synchronous handle ignores, and an overlapped
  ## handle that answers ERROR_IO_PENDING is waited for here, stop-aware. The
  ## signal is a parameter, not read from the process: this module is shared
  ## with `windd list` and tests, and takes no dependency on the handler.
  ## A stop already set is the stop, before the call is issued.
  # Nothing is started after a stop: a device open runs a series of queries,
  # most of which complete at once and would never see the stop.
  if stop.stopped: return err(Stopped())
  let ev = adopt(createEventW(nil, 1, 0, nil))
  if ev.isErr: return ioctlFailure(stop, ev.error)
  var ov = Overlapped(hEvent: borrow(ev.get))
  var returned: DWORD
  var done = false
  var failure = Win32Code(0)
  settling((h, addr ov), true, (block:
      done = deviceIoControl(h, code, inBuf, DWORD(inSize), outBuf, DWORD(outSize),
                             addr returned, addr ov) != 0
      if not done: failure = lastError()
      failure == errIoPending)):
    return awaitOverlapped(h, addr ov, stop, addr returned)
  if done: answered(int(returned))
  else: ioctlFailure(stop, systemCause(failure))

proc queryProperty*(h: WinFileHandle; propertyId: uint32; buf: var openArray[byte];
                    stop: StopSignal): Asked[int] =
  ## IOCTL_STORAGE_QUERY_PROPERTY, standard query; the bytes returned.
  var q = StoragePropertyQuery(propertyId: propertyId, queryType: PropertyStandardQuery)
  ioctl(h, IOCTL_STORAGE_QUERY_PROPERTY, addr q, sizeof q, addr buf[0], buf.len, stop)

proc sectorSize*(h: WinFileHandle; stop: StopSignal): Answer[Option[int]] =
  ## StorageAccessAlignmentProperty's BytesPerLogicalSector; where the device
  ## (a USB bridge, or possibly a volume handle) does not answer, the drive
  ## geometry's BytesPerSector; last, the file system's logical sector size.
  var buf: array[64, byte]
  let q = ?queryProperty(h, StorageAccessAlignmentProperty, buf, stop)
  if q.isOk:
    let n = parseAccessAlignment(buf, q.get).logicalSector
    if n.isSome and isUnit(n.get): return ok(some(int(n.get)))
  var geo: array[256, byte]
  let g = ?ioctl(h, IOCTL_DISK_GET_DRIVE_GEOMETRY_EX, nil, 0, addr geo[0], geo.len, stop)
  if g.isOk:
    let n = parseGeometryEx(geo, g.get).bytesPerSector
    if n.isSome and isUnit(n.get): return ok(some(int(n.get)))
  var storage: FileStorageInfo
  let got = getFileInformationByHandleEx(h, FileStorageInfoClass, addr storage,
                                         DWORD(sizeof storage)) != 0
  if not got and stop.aborted(win32Cause(lastError())):
    return err(Stopped())
  if got and isUnit(storage.logicalBytesPerSector):
    return ok(some(int(storage.logicalBytesPerSector)))
  ok(none(int))

proc pageSize(): int =
  var info: array[64, byte]
  getSystemInfo(addr info[0])
  int(u32At(info, 4))

proc adapterMaxTransfer*(h: WinFileHandle; unit: int; stop: StopSignal): Answer[int] =
  ## The adapter's limits through StorageAdapterProperty; where it does not
  ## answer, or answers too short to hold a limit, that limit is unknown (the
  ## DWORD bound). The one place maxTransfer is computed: the copy path and
  ## `windd list` both call it.
  var adapter: array[64, byte]
  let q = ?queryProperty(h, StorageAdapterProperty, adapter, stop)
  let limits = if q.isOk: parseAdapterDescriptor(adapter, q.get) else: AdapterLimits()
  ok(deviceMaxTransfer(limits, pageSize(), unit))

# `windd list` is not interruptible: each question has a stop-less form, so no
# caller of these can see `Stopped`.

proc unstoppable[T](a: Answer[T]): T =
  doAssert a.isOk, "a question asked with no stop signal came back stopped"
  a.get

proc ioctl*(h: WinFileHandle; code: uint32; inBuf: pointer; inSize: int;
            outBuf: pointer; outSize: int): Result[int, WinddError] =
  unstoppable(ioctl(h, code, inBuf, inSize, outBuf, outSize, noStop()))

proc queryProperty*(h: WinFileHandle; propertyId: uint32;
                    buf: var openArray[byte]): Result[int, WinddError] =
  unstoppable(queryProperty(h, propertyId, buf, noStop()))

proc sectorSize*(h: WinFileHandle): Option[int] =
  unstoppable(sectorSize(h, noStop()))

proc adapterMaxTransfer*(h: WinFileHandle; unit: int): int =
  unstoppable(adapterMaxTransfer(h, unit, noStop()))
