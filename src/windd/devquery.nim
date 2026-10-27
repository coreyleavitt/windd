## The I/O half of the device-query module: DeviceIoControl and the questions
## every device consumer asks (sector size, the per-call transfer cap). The
## copy path (win32device) and `windd list` (win32inventory) share it; the
## decoding is devdesc.nim's and pure.

import std/options
import vendor/results
import devdesc, win32

type
  IoctlResult* = Result[int, uint32]
    ## DeviceIoControl: the bytes the driver returned, or the Win32 code it
    ## failed with, read at the call and never later.

proc ioctl*(h: Handle; code: uint32; inBuf: pointer; inSize: int;
           outBuf: pointer; outSize: int): IoctlResult =
  ## Works on a synchronous handle (windd list's) and on an overlapped one
  ## (the copy path's data handles): the call always carries an OVERLAPPED with
  ## its own event, which a synchronous handle ignores, and an overlapped
  ## handle that answers ERROR_IO_PENDING is waited for here.
  let ev = createEventW(nil, 1, 0, nil)
  if ev == nil: return IoctlResult.err(getLastError())
  defer: discard closeHandle(ev)
  var ov = Overlapped(hEvent: ev)
  var returned: DWORD
  if deviceIoControl(h, code, inBuf, DWORD(inSize), outBuf, DWORD(outSize),
                     addr returned, addr ov) != 0:
    return IoctlResult.ok(int(returned))
  let failed = getLastError()
  if failed != ERROR_IO_PENDING: return IoctlResult.err(failed)
  if getOverlappedResult(h, addr ov, addr returned, 1) != 0:
    IoctlResult.ok(int(returned))
  else:
    IoctlResult.err(getLastError())

proc queryProperty*(h: Handle; propertyId: uint32; buf: var openArray[byte]): IoctlResult =
  ## IOCTL_STORAGE_QUERY_PROPERTY, standard query; the bytes returned.
  var q = StoragePropertyQuery(propertyId: propertyId, queryType: PropertyStandardQuery)
  ioctl(h, IOCTL_STORAGE_QUERY_PROPERTY, addr q, sizeof q, addr buf[0], buf.len)

proc sectorSize*(h: Handle): Option[int] =
  ## StorageAccessAlignmentProperty's BytesPerLogicalSector; where the device
  ## (a USB bridge, or possibly a volume handle) does not answer, the drive
  ## geometry's BytesPerSector; last, the file system's logical sector size.
  var buf: array[64, byte]
  let q = queryProperty(h, StorageAccessAlignmentProperty, buf)
  if q.isOk:
    let n = parseAccessAlignment(buf, q.get).logicalSector
    if n.isSome and isUnit(n.get): return some(int(n.get))
  var geo: array[256, byte]
  let g = ioctl(h, IOCTL_DISK_GET_DRIVE_GEOMETRY_EX, nil, 0, addr geo[0], geo.len)
  if g.isOk:
    let n = parseGeometryEx(geo, g.get).bytesPerSector
    if n.isSome and isUnit(n.get): return some(int(n.get))
  var storage: FileStorageInfo
  if getFileInformationByHandleEx(h, FileStorageInfoClass, addr storage,
                                  DWORD(sizeof storage)) != 0 and
     isUnit(storage.logicalBytesPerSector):
    return some(int(storage.logicalBytesPerSector))
  none(int)

proc pageSize(): int =
  var info: array[64, byte]
  getSystemInfo(addr info[0])
  int(u32At(info, 4))

proc adapterMaxTransfer*(h: Handle; unit: int): int =
  ## The adapter's limits through StorageAdapterProperty; where it does not
  ## answer, or answers too short to hold a limit, that limit is unknown (the
  ## DWORD bound). The one place maxTransfer is computed: the copy path and
  ## `windd list` both call it.
  var adapter: array[64, byte]
  let q = queryProperty(h, StorageAdapterProperty, adapter)
  let limits = if q.isOk: parseAdapterDescriptor(adapter, q.get) else: AdapterLimits()
  deviceMaxTransfer(limits, pageSize(), unit)
