## cancelprobe.exe: RFC-0003 s10's measurement. How long CancelIoEx takes on an
## in-flight 16 MiB overlapped write to a USB stick: the time from the
## CancelIoEx call to the write's completion being reaped (D-stop-kind).
##
## A bench fixture, never part of windd: it shares no code with src and
## declares the few Win32 calls it makes itself.
##
##   cancelprobe.exe --version
##   cancelprobe.exe --disk N [--volume \\.\Volume{guid}]... [--repeats 5]
##                   [--cancel-after-ms 200] [--size 16M] [--offset 64M]
##
## Like windd's device-write path it locks and dismounts every --volume given
## (the stick's volumes; the caller lists them), keeps the locks for the whole
## run, then opens \\.\PhysicalDriveN overlapped and unbuffered (the engine's
## flags) and, per repeat: issues one --size write at --offset, waits
## --cancel-after-ms (so the write is mid-flight at a stick's 10 MB/s), calls
## CancelIoEx and waits for the completion. The bytes it writes are a fixed
## pattern at --offset, which lands inside the first volume when one exists, so
## the partition table survives; the volume's contents do not. It does not
## judge the disk number: the caller (bench\session.ps1) has already picked a
## USB disk that is neither system nor boot.
##
## One line per repeat on stdout, key=value:
##   repeat=1 cancel_ms=200 cancel_us=12345 result=aborted bytes=4194304
## cancel_us is CancelIoEx's call to the reaped completion; result is aborted
## (ERROR_OPERATION_ABORTED), completed (the write finished before the cancel:
## the repeat measures nothing, raise --size or lower --cancel-after-ms) or
## error=N. Then one line:
##   summary repeats=5 aborted=5 median_us=12000 max_us=15000
## Exit 0 when every repeat ran, 1 on a setup failure (message on stderr), 2 on
## a usage error.

import std/[algorithm, monotimes, os, parseopt, strutils, times]

const winddVersion {.strdefine.} = "0.0.0-unknown"

type
  Handle = pointer
  DWORD = uint32
  BOOL = int32
  Overlapped {.pure.} = object
    internal: uint
    internalHigh: uint
    offset: DWORD
    offsetHigh: DWORD
    hEvent: Handle

const
  k32 = "kernel32.dll"
  GENERIC_READ = 0x80000000'u32
  GENERIC_WRITE = 0x40000000'u32
  FILE_SHARE_READ = 1'u32
  FILE_SHARE_WRITE = 2'u32
  OPEN_EXISTING = 3'u32
  FILE_FLAG_NO_BUFFERING = 0x20000000'u32
  FILE_FLAG_OVERLAPPED = 0x40000000'u32
  ERROR_IO_PENDING = 997'u32
  ERROR_OPERATION_ABORTED = 995'u32
  MEM_COMMIT = 0x1000'u32
  MEM_RESERVE = 0x2000'u32
  PAGE_READWRITE = 4'u32
  FSCTL_LOCK_VOLUME = 0x00090018'u32
  FSCTL_DISMOUNT_VOLUME = 0x00090020'u32
  INFINITE = 0xFFFFFFFF'u32

let INVALID_HANDLE_VALUE = cast[Handle](-1)

proc createFileW(name: WideCString; access, share: DWORD; sa: pointer;
                 disposition, flags: DWORD; tmpl: Handle): Handle
  {.importc: "CreateFileW", stdcall, dynlib: k32.}
proc writeFile(h: Handle; buf: pointer; n: DWORD; put: ptr DWORD; ov: ptr Overlapped): BOOL
  {.importc: "WriteFile", stdcall, dynlib: k32.}
proc getOverlappedResult(h: Handle; ov: ptr Overlapped; n: ptr DWORD; wait: BOOL): BOOL
  {.importc: "GetOverlappedResult", stdcall, dynlib: k32.}
proc cancelIoEx(h: Handle; ov: ptr Overlapped): BOOL
  {.importc: "CancelIoEx", stdcall, dynlib: k32.}
proc createEventW(sa: pointer; manual, initial: BOOL; name: pointer): Handle
  {.importc: "CreateEventW", stdcall, dynlib: k32.}
proc waitForSingleObject(h: Handle; ms: DWORD): DWORD
  {.importc: "WaitForSingleObject", stdcall, dynlib: k32.}
proc closeHandle(h: Handle): BOOL {.importc: "CloseHandle", stdcall, dynlib: k32.}
proc getLastError(): DWORD {.importc: "GetLastError", stdcall, dynlib: k32.}
proc virtualAlloc(address: pointer; size: uint; kind, protect: DWORD): pointer
  {.importc: "VirtualAlloc", stdcall, dynlib: k32.}
proc deviceIoControl(h: Handle; code: DWORD; inb: pointer; inn: DWORD; outb: pointer;
                     outn: DWORD; ret: ptr DWORD; ov: ptr Overlapped): BOOL
  {.importc: "DeviceIoControl", stdcall, dynlib: k32.}

type
  Failed = object of CatchableError
  Usage = object of CatchableError

proc fail(msg: string) {.noreturn.} = raise newException(Failed, msg)

proc parseSize(s: string): int64 =
  var n = s
  var mul = 1'i64
  if n.len > 0 and n[^1] in {'K', 'M', 'G'}:
    mul = case n[^1]
      of 'K': 1'i64 shl 10
      of 'M': 1'i64 shl 20
      else: 1'i64 shl 30
    n.setLen(n.len - 1)
  try: result = parseBiggestInt(n) * mul
  except ValueError: raise newException(Usage, "'" & s & "' is not a size")

proc lockVolume(path: string): Handle =
  let h = createFileW(newWideCString(path), GENERIC_READ or GENERIC_WRITE,
                      FILE_SHARE_READ or FILE_SHARE_WRITE, nil, OPEN_EXISTING, 0, nil)
  if h == INVALID_HANDLE_VALUE: fail("open " & path & " failed: error " & $getLastError())
  var ret: DWORD
  if deviceIoControl(h, FSCTL_LOCK_VOLUME, nil, 0, nil, 0, addr ret, nil) == 0:
    fail("lock " & path & " failed: error " & $getLastError())
  if deviceIoControl(h, FSCTL_DISMOUNT_VOLUME, nil, 0, nil, 0, addr ret, nil) == 0:
    fail("dismount " & path & " failed: error " & $getLastError())
  h

proc main(): int =
  if commandLineParams() == @["--version"]:
    echo "cancelprobe " & winddVersion
    return 0
  try:
    var disk = -1
    var volumes: seq[string]
    var repeats = 5
    var cancelMs = 200
    var size = 16'i64 shl 20
    var offset = 64'i64 shl 20
    var p = initOptParser(commandLineParams())
    while true:
      p.next()
      case p.kind
      of cmdEnd: break
      of cmdLongOption:
        try:
          case p.key
          of "disk": disk = parseInt(p.val)
          of "volume": volumes.add p.val
          of "repeats": repeats = parseInt(p.val)
          of "cancel-after-ms": cancelMs = parseInt(p.val)
          of "size": size = parseSize(p.val)
          of "offset": offset = parseSize(p.val)
          else: raise newException(Usage, "unknown option --" & p.key)
        except ValueError:
          raise newException(Usage, "bad value for --" & p.key)
      else: raise newException(Usage, "unexpected argument " & p.key)
    if disk < 0: raise newException(Usage, "--disk N is required")
    if repeats < 1 or cancelMs < 0:
      raise newException(Usage, "--repeats must be positive and --cancel-after-ms not negative")
    if size <= 0 or size mod 4096 != 0 or offset mod 4096 != 0 or size >= (1'i64 shl 31):
      raise newException(Usage, "--size and --offset must be sector-aligned, --size under 2 GiB")

    var locks: seq[Handle]
    for v in volumes: locks.add lockVolume(v)
    let path = "\\\\.\\PhysicalDrive" & $disk
    let h = createFileW(newWideCString(path), GENERIC_READ or GENERIC_WRITE,
                        FILE_SHARE_READ or FILE_SHARE_WRITE, nil, OPEN_EXISTING,
                        FILE_FLAG_NO_BUFFERING or FILE_FLAG_OVERLAPPED, nil)
    if h == INVALID_HANDLE_VALUE: fail("open " & path & " failed: error " & $getLastError())
    let buf = virtualAlloc(nil, uint(size), MEM_COMMIT or MEM_RESERVE, PAGE_READWRITE)
    if buf == nil: fail("VirtualAlloc of " & $size & " bytes failed")
    let bytes = cast[ptr UncheckedArray[byte]](buf)
    for i in 0 ..< int(size): bytes[i] = byte(i * 31 + 7)
    let ev = createEventW(nil, 1, 0, nil)
    if ev == nil: fail("CreateEventW failed")

    var micros: seq[int64]
    var aborted = 0
    for rep in 1 .. repeats:
      var ov: Overlapped
      ov.hEvent = ev
      ov.offset = DWORD(offset and 0xFFFFFFFF'i64)
      ov.offsetHigh = DWORD(offset shr 32)
      var put: DWORD
      if writeFile(h, buf, DWORD(size), addr put, addr ov) == 0 and getLastError() != ERROR_IO_PENDING:
        fail("WriteFile failed: error " & $getLastError())
      sleep(cancelMs)
      let t0 = getMonoTime()
      let cancelled = cancelIoEx(h, addr ov) != 0
      let cancelErr = getLastError()
      if waitForSingleObject(ev, INFINITE) != 0: fail("wait for the completion failed")
      let us = inMicroseconds(getMonoTime() - t0)
      var got: DWORD
      var result = ""
      if getOverlappedResult(h, addr ov, addr got, 0) != 0:
        result = "completed"
      else:
        let e = getLastError()
        if e == ERROR_OPERATION_ABORTED:
          result = "aborted"
          inc aborted
          micros.add us
        else: result = "error=" & $e
      echo "repeat=", rep, " cancel_ms=", cancelMs, " cancel_us=", us, " result=", result,
           " bytes=", got, (if cancelled: "" else: " cancel_err=" & $cancelErr)
    var sorted = micros
    sorted.sort()
    let med = if sorted.len == 0: 0'i64
              elif sorted.len mod 2 == 1: sorted[sorted.len div 2]
              else: (sorted[sorted.len div 2 - 1] + sorted[sorted.len div 2]) div 2
    echo "summary repeats=", repeats, " aborted=", aborted, " median_us=", med,
         " max_us=", (if sorted.len == 0: 0'i64 else: sorted[^1])
    discard closeHandle(h)
    for l in locks: discard closeHandle(l)
    0
  except Usage as e:
    stderr.writeLine "cancelprobe: " & e.msg
    2
  except Failed as e:
    stderr.writeLine "cancelprobe: " & e.msg
    1

quit main()
