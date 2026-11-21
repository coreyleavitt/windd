## The I/O half of the device-query module: DeviceIoControl and the questions
## every device consumer asks (sector size, the per-call transfer cap). The
## copy path (win32device) and `windd list` (win32inventory) share it; the
## decoding is devdesc.nim's and pure.

include "warnings.inc"

import std/options
import vendor/results
import devdesc, diskpin, endpoint, errors, layout, stop, stopwait, units, win32, win32error, win32handle
# win32io gives the call its tagged OVERLAPPED (`foreignCall`), and the `pending` and
# `wake` overloads that stopwait's generic awaitOrStop resolves where it is instantiated.
import win32io

{.push raises: [].}

type
  Called*[T] = Answer[Result[T, Cause]]
    ## A question put to a device: the answer, the stop, or the Cause of the
    ## failure, read at the call and never later. Nothing is stamped on it
    ## (no operation, no role): the caller says what it was doing.

proc ioctlFailure(stop: StopSignal; cause: Cause): Called[int] =
  ## One failed call, classified where it failed: cancelled while the stop is
  ## set is the stop's doing; anything else, 995 included, is the device's.
  if stop.aborted(cause): err(Stopped())
  else: ok(Result[int, Cause].err(cause))

proc awaitOverlapped*(h: WinFileHandle; ov: ptr Overlapped; stop: StopSignal;
                      returned: ptr DWORD): Called[int] =
  ## Wait for a pending overlapped operation on `h`, or for the stop to wake
  ## the wait. It has settled when the wait returns, so the OVERLAPPED and the
  ## buffers stay live until the kernel lets go and a caller may free them on
  ## return, and GetOverlappedResult only reads what it settled as. An operation
  ## that completes despite the cancel is a success, so the wait's answer is
  ## asked only of one that did not complete.
  let waited = awaitOrStop((h, ov), stop)
  if getOverlappedResult(h, ov, returned, 1) != 0:
    return ok(Result[int, Cause].ok(int(returned[])))
  let code = lastError()
  if waited.isErr: return err(Stopped())
  ioctlFailure(stop, systemCause(code))

proc ioctl(h: WinFileHandle; code: uint32; inBuf: pointer; inSize: int;
           outBuf: pointer; outSize: int; stop: StopSignal): Called[int] =
  ## DeviceIoControl: the bytes the driver returned, the stop, or why it failed.
  ## Private: the typed `call` and `callBytes` are the only ways in, so a code
  ## always arrives with its input and reply types.
  ## The call carries a foreign OVERLAPPED (its own event, hEvent tagged), so on a
  ## handle attached to a completion port it posts no packet (RFC-0003 s8).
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
  var made = foreignCall()
  if made.isErr: return ioctlFailure(stop, made.error)
  var fc = move(made.get)
  var returned: DWORD
  var done = false
  var failure = Win32Code(0)
  settling((h, fc.overlapped), true, (block:
      done = deviceIoControl(h, code, inBuf, DWORD(inSize), outBuf, DWORD(outSize),
                             addr returned, fc.overlapped) != 0
      if not done: failure = lastError()
      failure == errIoPending)):
    return awaitOverlapped(h, fc.overlapped, stop, addr returned)
  if done: ok(Result[int, Cause].ok(int(returned)))
  else: ioctlFailure(stop, systemCause(failure))

proc callWith[O](h: WinFileHandle; code: uint32; inBuf: pointer; inSize: int;
                 stop: StopSignal): Answer[Result[O, Cause]] =
  ## The one call path of a typed control code: the reply `O` is the buffer, its
  ## size is what the driver must fill, and fewer bytes is the reply truncated.
  ## The stop stays an answer and a failure keeps the Cause read at the call;
  ## the stop is converted to an error, if ever, by the caller's boundary.
  when O is void:
    let r = ?ioctl(h, code, inBuf, inSize, nil, 0, stop)
    if r.isErr: ok(Result[void, Cause].err(r.error))
    else: ok(Result[void, Cause].ok())
  else:
    var reply: O
    let r = ?ioctl(h, code, inBuf, inSize, addr reply, sizeof O, stop)
    if r.isErr: ok(Result[O, Cause].err(r.error))
    elif r.get < sizeof O: ok(Result[O, Cause].err(truncatedReply()))
    else: ok(Result[O, Cause].ok(reply))

proc call*[O: not ReplyBytes](h: WinFileHandle; c: Ioctl[void, O];
                              stop: StopSignal): Answer[Result[O, Cause]] =
  ## A fixed-size reply to a control code that takes no input.
  callWith[O](h, uint32(c), nil, 0, stop)

# The variable-length replies are a second family beside `call`, with the marker
# `ReplyBytes` for the reply type: the caller's buffer is the reply, so what is
# asked of the driver is the buffer's length and what comes back is the count.
# The code still carries its input type, so the pairing is checked as it is for
# `call`; `I = void` is a code that takes none.

proc bytesAt(buf: openArray[byte]): pointer =
  ## The address the driver is given for a reply buffer: nil for an empty one,
  ## which has no first element to take the address of.
  if buf.len == 0: nil else: unsafeAddr buf[0]

proc callBytes*(h: WinFileHandle; c: Ioctl[void, ReplyBytes]; buf: var openArray[byte];
                stop: StopSignal): Called[int] =
  ioctl(h, uint32(c), nil, 0, bytesAt(buf), buf.len, stop)

proc callBytes*[I: not void](h: WinFileHandle; c: Ioctl[I, ReplyBytes]; input: I;
                             buf: var openArray[byte]; stop: StopSignal): Called[int] =
  var arg = input
  ioctl(h, uint32(c), addr arg, sizeof I, bytesAt(buf), buf.len, stop)

const ioctlQueryProperty = Ioctl[StoragePropertyQuery, ReplyBytes](IOCTL_STORAGE_QUERY_PROPERTY)

proc queryProperty*(h: WinFileHandle; p: static StorageProperty; buf: var openArray[byte];
                    stop: StopSignal): Called[PropertyReply(p)] =
  ## IOCTL_STORAGE_QUERY_PROPERTY, standard query, for `p`: the reply parsed by
  ## `p`'s own decoder. The id and the decoder are chosen by the one argument.
  let n = ?callBytes(h, ioctlQueryProperty,
                     StoragePropertyQuery(propertyId: uint32(p), queryType: PropertyStandardQuery),
                     buf, stop)
  type Reply = PropertyReply(p)
  if n.isErr: return ok(Result[Reply, Cause].err(n.error))
  ok(Result[Reply, Cause].ok(parseProperty(p, buf, n.get)))

proc sectorSize*(h: WinFileHandle; stop: StopSignal): Answer[Option[Unit]] =
  ## StorageAccessAlignmentProperty's BytesPerLogicalSector; where the device
  ## (a USB bridge, or possibly a volume handle) does not answer, the drive
  ## geometry's BytesPerSector; last, the file system's logical sector size.
  var buf: array[64, byte]
  let q = ?queryProperty(h, spAccessAlignment, buf, stop)
  if q.isOk:
    let n = q.get.logicalSector
    if n.isSome:
      let u = toUnit(n.get)
      if u.isSome: return ok(u)
  var geo: array[256, byte]
  let g = ?callBytes(h, ioctlDriveGeometryEx, geo, stop)
  if g.isOk:
    let n = parseGeometryEx(geo, g.get).bytesPerSector
    if n.isSome:
      let u = toUnit(n.get)
      if u.isSome: return ok(u)
  let storage = getInfoEx[FileStorageInfo](h)
  if storage.isErr and stop.aborted(storage.error):
    return err(Stopped())
  if storage.isOk:
    let u = toUnit(storage.get.logicalBytesPerSector)
    if u.isSome: return ok(u)
  ok(none(Unit))

proc pageSize*(): int =
  ## SYSTEM_INFO's dwPageSize. The buffer is larger than the 48 bytes the call
  ## writes, so the declared head is always inside it.
  var info: array[64, byte]
  getSystemInfo(addr info[0])
  if not present(info.len, SystemInfoRaw, pageSize): return 0
  int(read(info, SystemInfoRaw, pageSize))

proc adapterMaxTransfer*(h: WinFileHandle; unit: Unit; stop: StopSignal): Answer[int] =
  ## The adapter's limits through StorageAdapterProperty; where it does not
  ## answer, or answers too short to hold a limit, that limit is unknown (the
  ## DWORD bound). The one place maxTransfer is computed: the copy path and
  ## `windd list` both call it.
  var adapter: array[64, byte]
  let q = ?queryProperty(h, spAdapter, adapter, stop)
  let limits = if q.isOk: q.get else: AdapterLimits()
  ok(deviceMaxTransfer(limits, pageSize(), unit))

# `windd list` is not interruptible: each question has a stop-less form, so no
# caller of these can see `Stopped`.

proc unstoppable[T](a: Answer[T]): T =
  doAssert a.isOk, "a question asked with no stop signal came back stopped"
  a.get

proc callBytes*(h: WinFileHandle; c: Ioctl[void, ReplyBytes];
                buf: var openArray[byte]): Result[int, Cause] =
  unstoppable(callBytes(h, c, buf, noStop()))

proc queryProperty*(h: WinFileHandle; p: static StorageProperty;
                    buf: var openArray[byte]): Result[PropertyReply(p), Cause] =
  unstoppable(queryProperty(h, p, buf, noStop()))

proc call*[O: not ReplyBytes](h: WinFileHandle; c: Ioctl[void, O]): Result[O, Cause] =
  unstoppable(call(h, c, noStop()))

proc sectorSize*(h: WinFileHandle): Option[Unit] =
  unstoppable(sectorSize(h, noStop()))

proc adapterMaxTransfer*(h: WinFileHandle; unit: Unit): int =
  unstoppable(adapterMaxTransfer(h, unit, noStop()))

const ioctlDriveLayoutEx = Ioctl[void, ReplyBytes](IOCTL_DISK_GET_DRIVE_LAYOUT_EX)

proc readDiskPin*(h: WinFileHandle; stop: StopSignal): Called[DiskPin] =
  ## The three parts of the pin, read as describeDisk reads them (s1a): the
  ## length from DISK_GEOMETRY_EX, the serial from the device descriptor and the
  ## identity from the partition table. All three are FILE_ANY_ACCESS, so the
  ## zero-access probe handle and the write handle both ask it. A part that was
  ## not read is the failure, never a pin that happens to compare unequal.
  var geo: array[256, byte]
  let g = ?callBytes(h, ioctlDriveGeometryEx, geo, stop)
  if g.isErr: return failed(g.error)
  let size = parseGeometryEx(geo, g.get).diskSize
  if size.isNone: return failed(truncatedReply())
  var desc: array[2048, byte]
  let dq = ?queryProperty(h, spDevice, desc, stop)
  if dq.isErr: return failed(dq.error)
  if dq.get.isNone: return failed(truncatedReply())
  let layout = readLayout(proc (b: var seq[byte]): Result[int, Cause] {.raises: [], tags: [].} =
    callBytes(h, ioctlDriveLayoutEx, b))
  if layout.isErr: return failed(layout.error)
  if layout.get.identity.isNone:
    return failed(ownCause("the partition table names no disk identity"))
  answered(DiskPin(identity: layout.get.identity.get, serial: dq.get.get.serial, size: size.get))

proc readVolumeExtent*(h: WinFileHandle; stop: StopSignal): Called[ProbedExtent] =
  ## A volume's extent (RFC-0002 s13a): the one extent
  ## IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS reports on its handle, FILE_ANY_ACCESS,
  ## so the zero-access probe handle and the write handle both ask it, or that
  ## the volume has several (`peSpanned`: the driver answers ERROR_MORE_DATA to
  ## the one-extent buffer and still reports the count). A short reply or any
  ## other count is the failure, never a pin that happens to compare unequal.
  var buf: array[8 + 24, byte]
  let r = ?callBytes(h, ioctlVolumeDiskExtents, buf, stop)
  let span = spannedCount(buf, r)
  if span.isSome: return answered(ProbedExtent(kind: peSpanned, count: span.get))
  if r.isErr: return failed(r.error)
  let ex = parseDiskExtents(buf, r.get)
  if ex.isNone: return failed(truncatedReply())
  let why = notOneExtent(ex.get)
  if why.isSome: return failed(why.get)
  let e = ex.get.extents[0]
  answered(ProbedExtent(kind: peOne, pin: VolumePin(disk: e.disk, off: e.off, len: e.len)))

proc readVolumePin*(h: WinFileHandle; stop: StopSignal): Called[VolumePin] =
  ## The write session's read of the same: the one extent, or the failure. A
  ## volume that has become spanned is no volume the confirmation was for.
  let x = ?readVolumeExtent(h, stop)
  if x.isErr: return failed(x.error)
  let e = x.get
  case e.kind
  of peOne: answered(e.pin)
  of peSpanned: failed(ownCause(spannedWords(e.count)))

# An established endpoint's data handle (RFC-0003 s9) asks the same questions through
# its own type. These are foreign calls (a tagged OVERLAPPED of their own), which is
# why they may take the data handle; the file-object waits of win32handle may not.

proc call*[O: not ReplyBytes](h: DataHandle; c: Ioctl[void, O];
                              stop: StopSignal): Answer[Result[O, Cause]] =
  call(raw(h), c, stop)

proc call*[O: not ReplyBytes](h: DataHandle; c: Ioctl[void, O]): Result[O, Cause] =
  call(raw(h), c)

proc readDiskPin*(h: DataHandle; stop: StopSignal): Called[DiskPin] =
  readDiskPin(raw(h), stop)

proc readVolumePin*(h: DataHandle; stop: StopSignal): Called[VolumePin] =
  readVolumePin(raw(h), stop)
