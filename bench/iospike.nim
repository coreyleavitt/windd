## iospike.exe: RFC-0003 spike s0's I/O engine prototypes. One program runs the
## same sequential stream through each completion model the io-model fork
## weighs, so bench\spike.ps1 can put them beside diskspd on one device:
##
##   sync     one thread, synchronous read then write, one buffer (RFC-0001's
##            shape: queue depth 1, nothing overlapped)
##   threads  a reader and a writer thread, synchronous I/O, a bounded ring
##            (option C); each side has queue depth 1
##   events   one thread, OVERLAPPED with a manual-reset event per buffer,
##            WaitForMultipleObjects, then a poll of the others (option A;
##            RFC-0001's primitive at depth)
##   iocp     one thread, an I/O completion port dequeued in batches with
##            GetQueuedCompletionStatusEx, FILE_SKIP_COMPLETION_PORT_ON_SUCCESS
##            and FILE_SKIP_SET_EVENT_ON_HANDLE (option B)
##   ioring   one thread, IoRing with registered handles and buffers
##            (Windows 11 22H2+ for writes; resolved at run time from
##            KernelBase, so the build needs no SDK support)
##
## It is a bench fixture, never part of windd: it shares no code with src so
## that an engine change cannot move a spike figure, and it declares the few
## Win32 calls it makes itself.
##
##   iospike.exe --version
##   iospike.exe --model M --src S --dst D --bs N [--qd N] [--qdr N] [--qdw N]
##               [--seconds S] [--warmup S] [--src-bytes N] [--dst-bytes N]
##               [--dst-state extend|eof|vdl|rewrite] [--write-through] [--eager]
##               [--bytes N]
##
## S is a file path, \\.\PhysicalDriveN, or `zero` (no reads: write-only).
## D is a file path, \\.\PhysicalDriveN, or `null` (no writes: read-only).
## A file source must exist. The stream is sequential: block k is read at
## (k*bs) mod src-region and written at (k*bs) mod dst-region; a region is the
## endpoint's size (a device's length, a file's size, or --dst-bytes for a
## file target) floored to bs. Writes are issued in source order unless
## --eager, which issues each as soon as its read completes.
##
## The run lasts --warmup + --seconds (or until --bytes are moved, whichever is
## first); only the window after the warmup is measured. One JSON line on
## stdout: the measured MB/s (10^6 bytes), the completions and process CPU
## cycles in the window, and `wrapped` when the target region was rewritten.
## A file target is prepared per --dst-state before the clock starts: extend
## (created empty; every write extends it), eof (end of file set to the region,
## valid data length 0), vdl (eof plus SetFileValidData, which needs the
## SeManageVolumePrivilege an elevated process holds), rewrite (filled to the
## region first, so every write lands inside the valid data).
##
## Exit 0 with the line; 1 on an I/O or setup failure (the message on stderr);
## 2 on a usage error; 3 when the model is not supported here (ioring on an
## older Windows), so the bench can skip the cell.

import std/[dynlib, json, monotimes, os, parseopt, strutils, times, typedthreads]

const winddVersion {.strdefine.} = "0.0.0-unknown"

# ---- Win32 ----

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
  OverlappedEntry {.pure.} = object
    key: uint
    ov: ptr Overlapped
    internal: uint
    bytes: DWORD
  TokenPrivileges {.pure.} = object
    count: DWORD
    luidLow: DWORD
    luidHigh: int32
    attrs: DWORD

const
  k32 = "kernel32.dll"
  adv = "advapi32.dll"
  GENERIC_READ = 0x80000000'u32
  GENERIC_WRITE = 0x40000000'u32
  FILE_SHARE_READ = 1'u32
  FILE_SHARE_WRITE = 2'u32
  OPEN_EXISTING = 3'u32
  CREATE_ALWAYS = 2'u32
  OPEN_ALWAYS = 4'u32
  FILE_FLAG_NO_BUFFERING = 0x20000000'u32
  FILE_FLAG_OVERLAPPED = 0x40000000'u32
  FILE_FLAG_WRITE_THROUGH = 0x80000000'u32
  ERROR_IO_PENDING = 997'u32
  MEM_COMMIT = 0x1000'u32
  MEM_RESERVE = 0x2000'u32
  PAGE_READWRITE = 4'u32
  IOCTL_DISK_GET_LENGTH_INFO = 0x0007405C'u32
  FILE_SKIP_COMPLETION_PORT_ON_SUCCESS = 1'u8
  FILE_SKIP_SET_EVENT_ON_HANDLE = 2'u8
  INFINITE = 0xFFFFFFFF'u32
  WAIT_FAILED = 0xFFFFFFFF'u32
  STATUS_PENDING = 0x103'u
  TOKEN_ADJUST_PRIVILEGES = 0x20'u32
  TOKEN_QUERY = 8'u32
  SE_PRIVILEGE_ENABLED = 2'u32
  FILE_BEGIN = 0'u32

let INVALID_HANDLE_VALUE = cast[Handle](-1)

proc createFileW(name: WideCString; access, share: DWORD; sa: pointer;
                 disposition, flags: DWORD; tmpl: Handle): Handle
  {.importc: "CreateFileW", stdcall, dynlib: k32.}
proc readFile(h: Handle; buf: pointer; n: DWORD; got: ptr DWORD; ov: ptr Overlapped): BOOL
  {.importc: "ReadFile", stdcall, dynlib: k32.}
proc writeFile(h: Handle; buf: pointer; n: DWORD; put: ptr DWORD; ov: ptr Overlapped): BOOL
  {.importc: "WriteFile", stdcall, dynlib: k32.}
proc getOverlappedResult(h: Handle; ov: ptr Overlapped; n: ptr DWORD; wait: BOOL): BOOL
  {.importc: "GetOverlappedResult", stdcall, dynlib: k32.}
proc createEventW(sa: pointer; manual, initial: BOOL; name: pointer): Handle
  {.importc: "CreateEventW", stdcall, dynlib: k32.}
proc waitForMultipleObjects(n: DWORD; hs: ptr Handle; all: BOOL; ms: DWORD): DWORD
  {.importc: "WaitForMultipleObjects", stdcall, dynlib: k32.}
proc waitForSingleObject(h: Handle; ms: DWORD): DWORD
  {.importc: "WaitForSingleObject", stdcall, dynlib: k32.}
proc createIoCompletionPort(file, port: Handle; key: uint; threads: DWORD): Handle
  {.importc: "CreateIoCompletionPort", stdcall, dynlib: k32.}
proc getQueuedCompletionStatusEx(port: Handle; entries: ptr OverlappedEntry; n: uint32;
                                 removed: ptr uint32; ms: DWORD; alertable: BOOL): BOOL
  {.importc: "GetQueuedCompletionStatusEx", stdcall, dynlib: k32.}
proc setFileCompletionNotificationModes(h: Handle; flags: uint8): BOOL
  {.importc: "SetFileCompletionNotificationModes", stdcall, dynlib: k32.}
proc closeHandle(h: Handle): BOOL {.importc: "CloseHandle", stdcall, dynlib: k32.}
proc getLastError(): DWORD {.importc: "GetLastError", stdcall, dynlib: k32.}
proc virtualAlloc(address: pointer; size: uint; kind, protect: DWORD): pointer
  {.importc: "VirtualAlloc", stdcall, dynlib: k32.}
proc getFileSizeEx(h: Handle; size: ptr int64): BOOL {.importc: "GetFileSizeEx", stdcall, dynlib: k32.}
proc deviceIoControl(h: Handle; code: DWORD; inb: pointer; inn: DWORD; outb: pointer;
                     outn: DWORD; ret: ptr DWORD; ov: ptr Overlapped): BOOL
  {.importc: "DeviceIoControl", stdcall, dynlib: k32.}
proc setFilePointerEx(h: Handle; dist: int64; newPos: ptr int64; meth: DWORD): BOOL
  {.importc: "SetFilePointerEx", stdcall, dynlib: k32.}
proc setEndOfFile(h: Handle): BOOL {.importc: "SetEndOfFile", stdcall, dynlib: k32.}
proc setFileValidData(h: Handle; len: int64): BOOL {.importc: "SetFileValidData", stdcall, dynlib: k32.}
proc getCurrentProcess(): Handle {.importc: "GetCurrentProcess", stdcall, dynlib: k32.}
proc queryProcessCycleTime(h: Handle; cycles: ptr uint64): BOOL
  {.importc: "QueryProcessCycleTime", stdcall, dynlib: k32.}
proc createSemaphoreW(sa: pointer; initial, maximum: int32; name: pointer): Handle
  {.importc: "CreateSemaphoreW", stdcall, dynlib: k32.}
proc releaseSemaphore(h: Handle; n: int32; prev: ptr int32): BOOL
  {.importc: "ReleaseSemaphore", stdcall, dynlib: k32.}
proc openProcessToken(p: Handle; access: DWORD; tok: ptr Handle): BOOL
  {.importc: "OpenProcessToken", stdcall, dynlib: adv.}
proc lookupPrivilegeValueW(sys: pointer; name: WideCString; luid: pointer): BOOL
  {.importc: "LookupPrivilegeValueW", stdcall, dynlib: adv.}
proc adjustTokenPrivileges(tok: Handle; disableAll: BOOL; newState: ptr TokenPrivileges;
                           len: DWORD; prev: pointer; retLen: pointer): BOOL
  {.importc: "AdjustTokenPrivileges", stdcall, dynlib: adv.}

# ---- IoRing, resolved at run time ----

type
  HIoRing = pointer
  IoRingCaps {.pure.} = object
    maxVersion: int32
    maxSq: uint32
    maxCq: uint32
    features: uint32
  IoRingCreateFlags {.pure.} = object
    required: uint32
    advisory: uint32
  IoRingHandleRef {.pure.} = object
    kind: uint32           # 0 raw, 1 registered
    pad: uint32
    value: uint            # HANDLE, or the registered index in the low 32 bits
  IoRingBufferRef {.pure.} = object
    kind: uint32
    pad: uint32
    value: uint            # address, or (offset shl 32) or index when registered
  IoRingBufferInfo {.pure.} = object
    address: pointer
    length: uint32
    pad: uint32
  IoRingCqe {.pure.} = object
    userData: uint
    result: int32
    pad: uint32
    information: uint

  FnQueryCaps = proc (caps: ptr IoRingCaps): int32 {.stdcall.}
  FnIsOpSupported = proc (ring: HIoRing; op: int32): BOOL {.stdcall.}
  FnCreate = proc (version: int32; flags: IoRingCreateFlags; sq, cq: uint32;
                   ring: ptr HIoRing): int32 {.stdcall.}
  FnClose = proc (ring: HIoRing): int32 {.stdcall.}
  FnSubmit = proc (ring: HIoRing; waitOps, ms: uint32; submitted: ptr uint32): int32 {.stdcall.}
  FnPop = proc (ring: HIoRing; cqe: ptr IoRingCqe): int32 {.stdcall.}
  FnRead = proc (ring: HIoRing; file: IoRingHandleRef; data: IoRingBufferRef; n: uint32;
                 offset: uint64; userData: uint; sqeFlags: int32): int32 {.stdcall.}
  FnWrite = proc (ring: HIoRing; file: IoRingHandleRef; data: IoRingBufferRef; n: uint32;
                  offset: uint64; writeFlags: int32; userData: uint; sqeFlags: int32): int32 {.stdcall.}
  FnRegHandles = proc (ring: HIoRing; count: uint32; handles: ptr Handle; userData: uint): int32 {.stdcall.}
  FnRegBuffers = proc (ring: HIoRing; count: uint32; bufs: ptr IoRingBufferInfo; userData: uint): int32 {.stdcall.}

  IoRingApi = object
    queryCaps: FnQueryCaps
    isOpSupported: FnIsOpSupported
    create: FnCreate
    close: FnClose
    submit: FnSubmit
    pop: FnPop
    read: FnRead
    write: FnWrite
    regHandles: FnRegHandles
    regBuffers: FnRegBuffers

const
  ioringOpRead = 1'i32            # IORING_OP_READ
  ioringOpRegisterFiles = 2'i32   # IORING_OP_REGISTER_FILES
  ioringOpRegisterBuffers = 3'i32 # IORING_OP_REGISTER_BUFFERS
  ioringOpWrite = 5'i32           # IORING_OP_WRITE (IORING_VERSION_3, 22H2)

proc loadIoRing(): (bool, IoRingApi, string) =
  let lib = loadLib("kernelbase.dll")
  if lib.isNil: return (false, IoRingApi(), "kernelbase.dll not loaded")
  var api: IoRingApi
  template need(field, name: untyped) =
    let p = lib.symAddr(name)
    if p.isNil: return (false, api, name & " not exported")
    api.field = cast[typeof(api.field)](p)
  need(queryCaps, "QueryIoRingCapabilities")
  need(isOpSupported, "IsIoRingOpSupported")
  need(create, "CreateIoRing")
  need(close, "CloseIoRing")
  need(submit, "SubmitIoRing")
  need(pop, "PopIoRingCompletion")
  need(read, "BuildIoRingReadFile")
  # Writes arrived with IORING_VERSION_3 (22H2); a read-only run works without.
  api.write = cast[FnWrite](lib.symAddr("BuildIoRingWriteFile"))
  need(regHandles, "BuildIoRingRegisterFileHandles")
  need(regBuffers, "BuildIoRingRegisterBuffers")
  (true, api, "")

# ---- the run ----

type
  Model = enum mSync = "sync", mThreads = "threads", mEvents = "events", mIocp = "iocp", mIoring = "ioring"
  DstState = enum dsExtend = "extend", dsEof = "eof", dsVdl = "vdl", dsRewrite = "rewrite"
  Usage = object of CatchableError
  Unsupported = object of CatchableError
  Failed = object of CatchableError

  Config = object
    model: Model
    src, dst: string
    bs: int
    qdr, qdw: int
    seconds, warmup: float
    srcBytes, dstBytes, maxBytes: int64
    dstState: DstState
    writeThrough, eager: bool

  Window = object
    ## The measured window: what completed between the end of the warmup and
    ## the stop. A run that ends on --bytes first is measured from its start.
    started, warmAt, stopAt: MonoTime
    warmed, stopped: bool
    warmBytes, stopBytes, warmIos, stopIos: int64
    warmCycles, stopCycles: uint64
    warmTime, stopTime: MonoTime

proc fail(msg: string) {.noreturn.} = raise newException(Failed, msg)

proc cycles(): uint64 =
  discard queryProcessCycleTime(getCurrentProcess(), addr result)

proc check(ok: BOOL; what: string) =
  if ok == 0: fail(what & " failed: error " & $getLastError())

proc isDevice(p: string): bool = p.startsWith("\\\\.\\") or p.startsWith("\\\\?\\")
proc readOnly(cfg: Config): bool = cfg.dst == "null"
proc writeOnly(cfg: Config): bool = cfg.src == "zero"

proc newWindow(cfg: Config): Window =
  result.started = getMonoTime()
  result.warmAt = result.started + initDuration(milliseconds = int64(cfg.warmup * 1000))
  result.stopAt = result.warmAt + initDuration(milliseconds = int64(cfg.seconds * 1000))

proc tick(w: var Window; bytes, ios: int64): bool =
  ## After each completion batch: records the window's edges; true once the
  ## run should stop beginning blocks.
  let now = getMonoTime()
  if not w.warmed and now >= w.warmAt:
    w.warmed = true
    (w.warmBytes, w.warmIos, w.warmCycles, w.warmTime) = (bytes, ios, cycles(), now)
  if not w.stopped and now >= w.stopAt:
    w.stopped = true
    (w.stopBytes, w.stopIos, w.stopCycles, w.stopTime) = (bytes, ios, cycles(), now)
  w.stopped

proc finish(w: var Window; bytes, ios: int64) =
  if not w.warmed:
    w.warmed = true
    (w.warmBytes, w.warmIos, w.warmCycles, w.warmTime) = (0'i64, 0'i64, 0'u64, w.started)
  if not w.stopped:
    w.stopped = true
    (w.stopBytes, w.stopIos, w.stopCycles, w.stopTime) = (bytes, ios, cycles(), getMonoTime())

proc openEndpoint(path: string; write: bool; cfg: Config; overlapped: bool;
                  disposition = OPEN_EXISTING): Handle =
  var flags = FILE_FLAG_NO_BUFFERING
  if overlapped: flags = flags or FILE_FLAG_OVERLAPPED
  if write and cfg.writeThrough: flags = flags or FILE_FLAG_WRITE_THROUGH
  let access = if write: GENERIC_READ or GENERIC_WRITE else: GENERIC_READ
  result = createFileW(newWideCString(path), access, FILE_SHARE_READ or FILE_SHARE_WRITE, nil,
                       disposition, flags, nil)
  if result == INVALID_HANDLE_VALUE:
    fail("open " & path & " failed: error " & $getLastError())

proc endpointLength(h: Handle; path: string): int64 =
  if isDevice(path):
    var ret: DWORD
    check(deviceIoControl(h, IOCTL_DISK_GET_LENGTH_INFO, nil, 0, addr result, 8, addr ret, nil),
          "IOCTL_DISK_GET_LENGTH_INFO on " & path)
  else:
    check(getFileSizeEx(h, addr result), "GetFileSizeEx on " & path)

proc enableManageVolume() =
  var tok: Handle
  check(openProcessToken(getCurrentProcess(), TOKEN_ADJUST_PRIVILEGES or TOKEN_QUERY, addr tok),
        "OpenProcessToken")
  var tp = TokenPrivileges(count: 1, attrs: SE_PRIVILEGE_ENABLED)
  check(lookupPrivilegeValueW(nil, newWideCString("SeManageVolumePrivilege"), addr tp.luidLow),
        "LookupPrivilegeValueW")
  let ok = adjustTokenPrivileges(tok, 0, addr tp, 0, nil, nil)
  let e = getLastError()        # ERROR_NOT_ALL_ASSIGNED (1300) when the token lacks it
  discard closeHandle(tok)
  if ok == 0 or e != 0: fail("SeManageVolumePrivilege not held (error " & $e & "); run elevated")

proc allocBuffers(n, bs: int): ptr UncheckedArray[byte] =
  ## Page-aligned (VirtualAlloc), so every unbuffered transfer is aligned.
  let p = virtualAlloc(nil, uint(n * bs), MEM_COMMIT or MEM_RESERVE, PAGE_READWRITE)
  if p.isNil: fail("VirtualAlloc of " & $(n * bs) & " bytes failed")
  result = cast[ptr UncheckedArray[byte]](p)
  for i in 0 ..< n * bs: result[i] = byte((i * 131 + 7) and 0xFF)

proc setOffset(ov: var Overlapped; off: int64) =
  ## Rearms an OVERLAPPED for `off`, keeping its event.
  ov.internal = 0
  ov.internalHigh = 0
  ov.offset = DWORD(off and 0xFFFFFFFF)
  ov.offsetHigh = DWORD(off shr 32)

proc prepareTarget(cfg: Config; region: int64) =
  ## A file target's state before the clock starts (see the header).
  case cfg.dstState
  of dsExtend:
    discard closeHandle(openEndpoint(cfg.dst, true, cfg, false, CREATE_ALWAYS))
  of dsEof, dsVdl:
    # NTFS checks the privilege when the handle is opened, not at
    # SetFileValidData: it must be enabled before the open.
    if cfg.dstState == dsVdl: enableManageVolume()
    let h = openEndpoint(cfg.dst, true, cfg, false, CREATE_ALWAYS)
    check(setFilePointerEx(h, region, nil, FILE_BEGIN), "SetFilePointerEx")
    check(setEndOfFile(h), "SetEndOfFile")
    if cfg.dstState == dsVdl:
      if setFileValidData(h, region) == 0:
        let e = getLastError()
        fail(if e == 1314: "SetFileValidData: SeManageVolumePrivilege not held (error 1314); run elevated"
             else: "SetFileValidData failed: error " & $e)
    discard closeHandle(h)
  of dsRewrite:
    let h = openEndpoint(cfg.dst, true, cfg, false, OPEN_ALWAYS)
    var size: int64
    check(getFileSizeEx(h, addr size), "GetFileSizeEx")
    if size < region:
      # Filled from the start in 4 MiB blocks; SetEndOfFile trims the last.
      let blk = 4 shl 20
      let buf = allocBuffers(1, blk)
      var pos = 0'i64
      while pos < region:
        var ov: Overlapped
        setOffset(ov, pos)
        var put: DWORD
        check(writeFile(h, buf, DWORD(blk), addr put, addr ov), "prefill WriteFile")
        pos += blk
    check(setFilePointerEx(h, region, nil, FILE_BEGIN), "SetFilePointerEx")
    check(setEndOfFile(h), "SetEndOfFile")
    discard closeHandle(h)

# ---- the ring (events, iocp, ioring) ----

type
  BufState = enum bFree, bReading, bFull, bWriting
  Buf = object
    ov: Overlapped
    state: BufState
    seq: int64
    inline: bool             # iocp: completed at issue, so no packet is queued
    event: Handle            # events only
  Done = object
    idx: int
    write: bool
    bytes: int
    error: uint32
  Ring = object
    cfg: Config
    n: int
    mem: ptr UncheckedArray[byte]
    bufs: seq[Buf]
    order: seq[int]          # order[seq mod n]: the buffer holding block `seq`
    src, dst: Handle
    srcRegion, dstRegion: int64
    readsOut, writesOut: int
    nextWrite: int64
    counted, ios: int64      # bytes and completions on the counted side
    wrapped: bool
    port: Handle
    api: IoRingApi
    ring: HIoRing

proc bufAddr(r: Ring; i: int): pointer = addr r.mem[i * r.cfg.bs]

proc indexOf(r: Ring; ov: ptr Overlapped): int =
  ## The buffer an OVERLAPPED belongs to: `ov` is a Buf's first field.
  (cast[int](ov) - cast[int](unsafeAddr r.bufs[0].ov)) div sizeof(Buf)

proc issue(r: var Ring; i: int; write: bool) =
  let bs = r.cfg.bs
  let pos = r.bufs[i].seq * bs
  let off = if write: pos mod r.dstRegion else: pos mod r.srcRegion
  if write and pos >= r.dstRegion: r.wrapped = true
  r.bufs[i].state = if write: bWriting else: bReading
  if write: inc r.writesOut else: inc r.readsOut
  case r.cfg.model
  of mEvents, mIocp:
    setOffset(r.bufs[i].ov, off)
    r.bufs[i].inline = false
    let h = if write: r.dst else: r.src
    let ok = if write: writeFile(h, r.bufAddr(i), DWORD(bs), nil, addr r.bufs[i].ov)
             else: readFile(h, r.bufAddr(i), DWORD(bs), nil, addr r.bufs[i].ov)
    if ok == 0:
      let e = getLastError()
      if e != ERROR_IO_PENDING:
        fail((if write: "WriteFile" else: "ReadFile") & " at " & $off & " failed: error " & $e)
    elif r.cfg.model == mIocp:
      # Skip-on-success: an immediate success queues no packet. (events: the
      # event is still set, so the wait reaps it.)
      r.bufs[i].inline = true
  of mIoring:
    # Registered handles are [src, dst] less the absent side.
    let fileRef = IoRingHandleRef(kind: 1, value: uint(if write and not r.cfg.writeOnly: 1 else: 0))
    let bufRef = IoRingBufferRef(kind: 1, value: uint(i))   # registered buffer i, offset 0
    let ud = uint(i * 2 + ord(write))
    let hr = if write: r.api.write(r.ring, fileRef, bufRef, uint32(bs), uint64(off), 0, ud, 0)
             else: r.api.read(r.ring, fileRef, bufRef, uint32(bs), uint64(off), ud, 0)
    if hr < 0: fail("BuildIoRing" & (if write: "Write" else: "Read") & "File: hr 0x" & toHex(hr))
  else: discard

proc reap(r: var Ring; done: var seq[Done]) =
  ## Blocks until at least one I/O completes; appends every completion seen.
  done.setLen(0)
  case r.cfg.model
  of mEvents:
    var hs: array[64, Handle]
    var idx: array[64, int]
    var m = 0
    for i in 0 ..< r.n:
      if r.bufs[i].state in {bReading, bWriting}:
        hs[m] = r.bufs[i].event
        idx[m] = i
        inc m
    let w = waitForMultipleObjects(DWORD(m), addr hs[0], 0, INFINITE)
    if w >= DWORD(m): fail("WaitForMultipleObjects returned " & $w & ", error " & $getLastError())
    # The woken one, then every other that has completed: the wait reports
    # the lowest signalled index only.
    for k in 0 ..< m:
      let i = idx[k]
      if k != int(w) and r.bufs[i].ov.internal == STATUS_PENDING: continue
      let write = r.bufs[i].state == bWriting
      var n: DWORD
      let ok = getOverlappedResult(if write: r.dst else: r.src, addr r.bufs[i].ov, addr n, 0)
      done.add Done(idx: i, write: write, bytes: int(n), error: if ok == 0: getLastError() else: 0'u32)
  of mIocp:
    for i in 0 ..< r.n:
      if r.bufs[i].inline and r.bufs[i].state in {bReading, bWriting}:
        r.bufs[i].inline = false
        done.add Done(idx: i, write: r.bufs[i].state == bWriting, bytes: int(r.bufs[i].ov.internalHigh))
    if done.len > 0: return
    var entries: array[64, OverlappedEntry]
    var removed: uint32
    check(getQueuedCompletionStatusEx(r.port, addr entries[0], uint32(entries.len), addr removed,
                                      INFINITE, 0), "GetQueuedCompletionStatusEx")
    for k in 0 ..< int(removed):
      let i = r.indexOf(entries[k].ov)
      let st = entries[k].ov.internal          # the NTSTATUS
      done.add Done(idx: i, write: r.bufs[i].state == bWriting, bytes: int(entries[k].bytes),
                    error: uint32(st and 0xFFFFFFFF'u))
  of mIoring:
    var submitted: uint32
    let hr = r.api.submit(r.ring, 1, INFINITE, addr submitted)
    if hr < 0: fail("SubmitIoRing: hr 0x" & toHex(hr))
    var cqe: IoRingCqe
    while r.api.pop(r.ring, addr cqe) == 0:     # S_FALSE (1): the queue is empty
      done.add Done(idx: int(cqe.userData div 2), write: (cqe.userData and 1) == 1,
                    bytes: int(cqe.information),
                    error: if cqe.result < 0: cast[uint32](cqe.result) else: 0'u32)
  else: discard

proc setupRing(r: var Ring) =
  let cfg = r.cfg
  r.n = if cfg.readOnly: cfg.qdr elif cfg.writeOnly: cfg.qdw else: cfg.qdr + cfg.qdw + 1
  if r.n > 63: raise newException(Usage, "the ring holds at most 63 buffers (qdr + qdw + 1)")
  r.mem = allocBuffers(r.n, cfg.bs)
  r.bufs = newSeq[Buf](r.n)
  r.order = newSeq[int](r.n)
  case cfg.model
  of mEvents:
    for b in r.bufs.mitems:
      b.event = createEventW(nil, 1, 0, nil)
      if b.event.isNil: fail("CreateEventW: error " & $getLastError())
      b.ov.hEvent = b.event
  of mIocp:
    r.port = createIoCompletionPort(INVALID_HANDLE_VALUE, nil, 0, 1)
    if r.port.isNil: fail("CreateIoCompletionPort: error " & $getLastError())
    for h in [r.src, r.dst]:
      if h.isNil: continue
      if createIoCompletionPort(h, r.port, 0, 0).isNil:
        fail("associating a handle with the port: error " & $getLastError())
      check(setFileCompletionNotificationModes(h, FILE_SKIP_COMPLETION_PORT_ON_SUCCESS or
                                                   FILE_SKIP_SET_EVENT_ON_HANDLE),
            "SetFileCompletionNotificationModes")
  of mIoring:
    let (ok, api, why) = loadIoRing()
    if not ok: raise newException(Unsupported, "IoRing: " & why)
    r.api = api
    var caps: IoRingCaps
    if api.queryCaps(addr caps) < 0: raise newException(Unsupported, "QueryIoRingCapabilities failed")
    if (caps.features and 1) != 0:
      raise newException(Unsupported, "IoRing is emulated in user mode here (IORING_FEATURE_UM_EMULATION)")
    let hr = api.create(caps.maxVersion, IoRingCreateFlags(), 64, 128, addr r.ring)
    if hr < 0: raise newException(Unsupported, "CreateIoRing: hr 0x" & toHex(hr))
    for op in [ioringOpRead, ioringOpRegisterFiles, ioringOpRegisterBuffers]:
      if api.isOpSupported(r.ring, op) == 0:
        raise newException(Unsupported, "IoRing op " & $op & " unsupported")
    if not cfg.readOnly and (api.write.isNil or api.isOpSupported(r.ring, ioringOpWrite) == 0):
      raise newException(Unsupported, "IoRing writes unsupported (they need Windows 11 22H2+)")
    var handles: seq[Handle]
    if not cfg.writeOnly: handles.add r.src
    if not cfg.readOnly: handles.add r.dst
    var infos = newSeq[IoRingBufferInfo](r.n)
    for i in 0 ..< r.n: infos[i] = IoRingBufferInfo(address: r.bufAddr(i), length: uint32(cfg.bs))
    if api.regHandles(r.ring, uint32(handles.len), addr handles[0], 0) < 0 or
       api.regBuffers(r.ring, uint32(r.n), addr infos[0], 0) < 0:
      fail("IoRing registration could not be built")
    var submitted: uint32
    if api.submit(r.ring, 2, INFINITE, addr submitted) < 0: fail("IoRing registration submit failed")
    var cqe: IoRingCqe
    var got = 0
    while got < 2 and api.pop(r.ring, addr cqe) == 0:
      if cqe.result < 0: fail("IoRing registration: hr 0x" & toHex(cqe.result))
      inc got
    if got < 2: fail("IoRing registration did not complete")
  else: discard

proc runRing(cfg: Config; src, dst: Handle; srcRegion, dstRegion: int64; w: var Window): bool =
  var r = Ring(cfg: cfg, src: src, dst: dst, srcRegion: srcRegion, dstRegion: dstRegion)
  r.setupRing()
  var done: seq[Done]
  var stopping = false
  let maxBlocks = if cfg.maxBytes > 0: cfg.maxBytes div cfg.bs else: high(int64)
  var started = 0'i64
  w = newWindow(cfg)
  while true:
    # Begin blocks: a read into each free buffer (write-only: fill it).
    if not stopping:
      for i in 0 ..< r.n:
        if started >= maxBlocks: break
        if r.bufs[i].state != bFree: continue
        if not cfg.writeOnly and r.readsOut >= cfg.qdr: break
        r.bufs[i].seq = started
        r.order[int(started mod r.n)] = i
        inc started
        if cfg.writeOnly: r.bufs[i].state = bFull
        else: r.issue(i, false)
    # Writes: in source order, or (--eager) any full buffer.
    if not cfg.readOnly:
      if cfg.eager:
        for i in 0 ..< r.n:
          if r.writesOut >= cfg.qdw: break
          if r.bufs[i].state == bFull: r.issue(i, true)
      else:
        while r.writesOut < cfg.qdw and r.nextWrite < started:
          let i = r.order[int(r.nextWrite mod r.n)]
          if r.bufs[i].state != bFull: break
          r.issue(i, true)
          inc r.nextWrite
    # Nothing in flight after issuing: stopped, or every block is done.
    if r.readsOut + r.writesOut == 0: break
    r.reap(done)
    for d in done:
      let b = r.bufs[d.idx].seq
      if d.error != 0:
        fail((if d.write: "write" else: "read") & " of block " & $b & " failed: status 0x" & toHex(d.error))
      if d.bytes != cfg.bs:
        fail((if d.write: "write" else: "read") & " of block " & $b & " moved " & $d.bytes &
             " of " & $cfg.bs & " bytes")
      if d.write:
        dec r.writesOut
        r.bufs[d.idx].state = bFree
        r.counted += d.bytes
        inc r.ios
      else:
        dec r.readsOut
        if cfg.readOnly:
          r.bufs[d.idx].state = bFree
          r.counted += d.bytes
          inc r.ios
        else:
          r.bufs[d.idx].state = bFull
    if not stopping and w.tick(r.counted, r.ios): stopping = true
  w.finish(r.counted, r.ios)
  r.wrapped

# ---- sync and threads ----

proc syncIo(h: Handle; write: bool; buf: pointer; bs: int; off: int64): bool =
  var ov: Overlapped
  setOffset(ov, off)
  var n: DWORD
  let ok = if write: writeFile(h, buf, DWORD(bs), addr n, addr ov)
           else: readFile(h, buf, DWORD(bs), addr n, addr ov)
  ok != 0 and int(n) == bs

proc runSync(cfg: Config; src, dst: Handle; srcRegion, dstRegion: int64; w: var Window): bool =
  ## One thread, one buffer, read then write: RFC-0001's shape.
  let mem = allocBuffers(1, cfg.bs)
  let maxBlocks = if cfg.maxBytes > 0: cfg.maxBytes div cfg.bs else: high(int64)
  var k, counted, ios = 0'i64
  w = newWindow(cfg)
  while k < maxBlocks:
    if not cfg.writeOnly and not syncIo(src, false, mem, cfg.bs, (k * cfg.bs) mod srcRegion):
      fail("read of block " & $k & " failed: error " & $getLastError())
    if not cfg.readOnly:
      if k * cfg.bs >= dstRegion: result = true
      if not syncIo(dst, true, mem, cfg.bs, (k * cfg.bs) mod dstRegion):
        fail("write of block " & $k & " failed: error " & $getLastError())
    counted += cfg.bs
    inc ios
    inc k
    if w.tick(counted, ios): break
  w.finish(counted, ios)

type
  ThreadCtx = object
    cfg: Config
    src, dst: Handle
    srcRegion, dstRegion: int64
    mem: ptr UncheckedArray[byte]
    n: int
    lens: ptr UncheckedArray[int]
    semFree, semFull: Handle
    stop: bool
    counted, ios: int
    wrapped: bool
    error: array[256, char]

proc setError(c: ptr ThreadCtx; msg: string) =
  if c.error[0] != '\0': return
  for i in 0 ..< min(msg.len, c.error.len - 1): c.error[i] = msg[i]

proc readerMain(c: ptr ThreadCtx) {.thread.} =
  let bs = c.cfg.bs
  let maxBlocks = if c.cfg.maxBytes > 0: c.cfg.maxBytes div bs else: high(int64)
  var k = 0'i64
  while k < maxBlocks and not atomicLoadN(addr c.stop, ATOMIC_ACQUIRE):
    discard waitForSingleObject(c.semFree, INFINITE)
    let slot = int(k mod c.n)
    if not syncIo(c.src, false, addr c.mem[slot * bs], bs, (k * bs) mod c.srcRegion):
      c.setError("read of block " & $k & " failed: error " & $getLastError())
      c.lens[slot] = -1
      discard releaseSemaphore(c.semFull, 1, nil)
      return
    c.lens[slot] = bs
    discard releaseSemaphore(c.semFull, 1, nil)
    inc k
  # The end of the stream takes a slot like a block, so it never overwrites
  # one the writer has not drained.
  discard waitForSingleObject(c.semFree, INFINITE)
  c.lens[int(k mod c.n)] = 0
  discard releaseSemaphore(c.semFull, 1, nil)

proc writerMain(c: ptr ThreadCtx) {.thread.} =
  let bs = c.cfg.bs
  var k = 0'i64
  while true:
    discard waitForSingleObject(c.semFull, INFINITE)
    let slot = int(k mod c.n)
    if c.lens[slot] <= 0: return
    if k * bs >= c.dstRegion: c.wrapped = true
    if not syncIo(c.dst, true, addr c.mem[slot * bs], bs, (k * bs) mod c.dstRegion):
      c.setError("write of block " & $k & " failed: error " & $getLastError())
      atomicStoreN(addr c.stop, true, ATOMIC_RELEASE)
      discard releaseSemaphore(c.semFree, int32(c.n), nil)   # unblock the reader
      return
    atomicInc(c.counted, bs)
    atomicInc(c.ios)
    discard releaseSemaphore(c.semFree, 1, nil)
    inc k

proc runThreads(cfg: Config; src, dst: Handle; srcRegion, dstRegion: int64; w: var Window): bool =
  ## A reader and a writer thread, synchronous I/O, a ring of qdr + qdw buffers.
  if cfg.readOnly or cfg.writeOnly:
    raise newException(Usage, "threads needs both a source and a target (sync covers one side)")
  let c = cast[ptr ThreadCtx](allocShared0(sizeof(ThreadCtx)))
  (c.cfg, c.src, c.dst, c.srcRegion, c.dstRegion) = (cfg, src, dst, srcRegion, dstRegion)
  c.n = max(2, cfg.qdr + cfg.qdw)
  c.mem = allocBuffers(c.n, cfg.bs)
  c.lens = cast[ptr UncheckedArray[int]](allocShared0(sizeof(int) * c.n))
  c.semFree = createSemaphoreW(nil, int32(c.n), high(int32), nil)
  c.semFull = createSemaphoreW(nil, 0, high(int32), nil)
  var tr, tw: Thread[ptr ThreadCtx]
  w = newWindow(cfg)
  createThread(tr, readerMain, c)
  createThread(tw, writerMain, c)
  while true:
    sleep(1)
    let done = not tw.running
    if w.tick(atomicLoadN(addr c.counted, ATOMIC_ACQUIRE), atomicLoadN(addr c.ios, ATOMIC_ACQUIRE)) or done:
      break
  w.finish(atomicLoadN(addr c.counted, ATOMIC_ACQUIRE), atomicLoadN(addr c.ios, ATOMIC_ACQUIRE))
  atomicStoreN(addr c.stop, true, ATOMIC_RELEASE)
  joinThread(tw)
  joinThread(tr)
  if c.error[0] != '\0': fail($cast[cstring](addr c.error[0]))
  c.wrapped

# ---- main ----

proc parseSize(s: string): int64 =
  ## Plain bytes or a K/M/G binary suffix: the bench passes no other form.
  let t = s.strip
  if t.len == 0: raise newException(Usage, "empty size")
  var mul = 1'i64
  var digits = t
  case t[^1]
  of 'K', 'k': (mul, digits) = (1'i64 shl 10, t[0 ..< ^1])
  of 'M', 'm': (mul, digits) = (1'i64 shl 20, t[0 ..< ^1])
  of 'G', 'g': (mul, digits) = (1'i64 shl 30, t[0 ..< ^1])
  else: discard
  try: parseBiggestInt(digits) * mul
  except ValueError: raise newException(Usage, "bad size: " & s)

proc parseArgs(): Config =
  result = Config(bs: 1 shl 20, qdr: 1, qdw: 1, seconds: 5, warmup: 1, dstState: dsRewrite)
  var gotModel, gotSrc, gotDst = false
  var qd = -1
  # Naming the flag-only options lets every other take its value as the next word.
  var p = initOptParser(commandLineParams(), longNoVal = @["write-through", "eager"])
  for kind, key, val in p.getopt():
    if kind != cmdLongOption: raise newException(Usage, "unexpected argument: " & key)
    try:
      case key
      of "model": (result.model, gotModel) = (parseEnum[Model](val), true)
      of "src": (result.src, gotSrc) = (val, true)
      of "dst": (result.dst, gotDst) = (val, true)
      of "bs": result.bs = int(parseSize(val))
      of "qd": qd = parseInt(val)
      of "qdr": result.qdr = parseInt(val)
      of "qdw": result.qdw = parseInt(val)
      of "seconds": result.seconds = parseFloat(val)
      of "warmup": result.warmup = parseFloat(val)
      of "src-bytes": result.srcBytes = parseSize(val)
      of "dst-bytes": result.dstBytes = parseSize(val)
      of "bytes": result.maxBytes = parseSize(val)
      of "dst-state": result.dstState = parseEnum[DstState](val)
      of "write-through": result.writeThrough = true
      of "eager": result.eager = true
      else: raise newException(Usage, "unknown option --" & key)
    except ValueError:
      raise newException(Usage, "bad value for --" & key & ": " & val)
  if not (gotModel and gotSrc and gotDst): raise newException(Usage, "--model, --src and --dst are required")
  if qd > 0: (result.qdr, result.qdw) = (qd, qd)
  if result.bs <= 0 or result.bs mod 4096 != 0: raise newException(Usage, "--bs must be a positive multiple of 4096")
  if result.qdr < 1 or result.qdw < 1: raise newException(Usage, "queue depths must be at least 1")
  if result.writeOnly and result.readOnly: raise newException(Usage, "zero to null moves nothing")

proc main(): int =
  if commandLineParams() == @["--version"]:
    echo "iospike " & winddVersion
    return 0
  try:
    let cfg = parseArgs()
    let overlapped = cfg.model in {mEvents, mIocp, mIoring}
    var src, dst: Handle
    var srcRegion, dstRegion = 0'i64
    if not cfg.writeOnly:
      src = openEndpoint(cfg.src, false, cfg, overlapped)
      srcRegion = endpointLength(src, cfg.src)
      if cfg.srcBytes > 0: srcRegion = min(srcRegion, cfg.srcBytes)
      srcRegion -= srcRegion mod cfg.bs
      if srcRegion <= 0: fail("the source region is smaller than one block")
    if not cfg.readOnly:
      if isDevice(cfg.dst):
        dst = openEndpoint(cfg.dst, true, cfg, overlapped)
        dstRegion = endpointLength(dst, cfg.dst)
        if cfg.dstBytes > 0: dstRegion = min(dstRegion, cfg.dstBytes)
      else:
        if cfg.dstBytes <= 0: raise newException(Usage, "a file target needs --dst-bytes")
        dstRegion = cfg.dstBytes - cfg.dstBytes mod cfg.bs
        prepareTarget(cfg, dstRegion)
        dst = openEndpoint(cfg.dst, true, cfg, overlapped)
      dstRegion -= dstRegion mod cfg.bs
      if dstRegion <= 0: fail("the target region is smaller than one block")
    var w: Window
    let wrapped = case cfg.model
      of mSync: runSync(cfg, src, dst, srcRegion, dstRegion, w)
      of mThreads: runThreads(cfg, src, dst, srcRegion, dstRegion, w)
      else: runRing(cfg, src, dst, srcRegion, dstRegion, w)
    let bytes = w.stopBytes - w.warmBytes
    let ios = w.stopIos - w.warmIos
    let secs = float(inNanoseconds(w.stopTime - w.warmTime)) / 1e9
    let cyc = float(w.stopCycles) - float(w.warmCycles)
    echo $(%*{
      "model": $cfg.model, "src": cfg.src, "dst": cfg.dst, "bs": cfg.bs,
      "qdr": cfg.qdr, "qdw": cfg.qdw, "eager": cfg.eager, "write_through": cfg.writeThrough,
      "dst_state": (if cfg.readOnly or isDevice(cfg.dst): "" else: $cfg.dstState),
      "seconds": secs, "bytes": bytes, "ios": ios,
      "mbps": (if secs > 0: float(bytes) / secs / 1e6 else: 0.0),
      "cycles_per_io": (if ios > 0: cyc / float(ios) else: 0.0),
      "wrapped": wrapped})
    0
  except Usage as e:
    stderr.writeLine "iospike: " & e.msg
    2
  except Unsupported as e:
    stderr.writeLine "iospike: unsupported: " & e.msg
    3
  except Failed as e:
    stderr.writeLine "iospike: " & e.msg
    1

quit main()