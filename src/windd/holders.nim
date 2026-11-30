## Who holds a volume windd could not lock (RFC-0002 s14, decision d2): the
## system handle table, walked best effort, after the lock schedule is exhausted
## and outside its budget. The protocol is the one the s14 spike measured
## (handoff, "s14 spike"):
##
## 1. NtQuerySystemInformation(SystemExtendedHandleInformation), grown until it
##    fits, with slack, since the table grows between the length call and the
##    next one.
## 2. The File type index is read off windd's own probe handle in that snapshot
##    (its pid and handle value), so no type structure is decoded.
## 3. The File entries are grouped by pid; each pid but `skipPid` is opened with
##    PROCESS_DUP_HANDLE | PROCESS_QUERY_LIMITED_INFORMATION. A pid that refuses
##    is uninspectable and named from SystemProcessInformation; one that has
##    exited since the snapshot holds nothing.
## 4. A worker thread duplicates each handle, asks GetFileType, and names only
##    FILE_TYPE_DISK with NtQueryObject(ObjectNameInformation): the name query
##    blocks for as long as a synchronous I/O is in flight on the handle (a pipe
##    in ConnectNamedPipe, a directory in ReadDirectoryChangesW), GetFileType
##    never does. A name on a member device (`onVolume`) is a match.
## 5. The worker publishes its progress; when it stalls for `stallMs` the caller
##    abandons it (it stays blocked in the kernel until the process exits, with
##    its duplicate) and starts another at the next handle: one handoff per hang.
##
## Threads under ORC: nothing garbage-collected crosses to a worker. The items,
## the devices and the match slots are shared allocations of plain data; a worker
## writes a match's name into memory it takes with allocShared and marks the slot
## ready with a release store, and the caller reads the ready slots after every
## worker is done or abandoned. When any worker was abandoned the shared block is
## leaked on purpose: the worker may wake later and touch it (it exits at its next
## item, having seen `abandoned`), and the walk runs once, right before exit 2.

include "warnings.inc"

import std/[algorithm, atomics, typedthreads]
import vendor/results
import counter, holderwords, stop, wide, win32, win32error, win32own, wincodes

{.push raises: [].}

const
  stallMs* = 200'u64
    ## A worker that has not moved to its next handle in this long is abandoned.
    ## The slowest honest name in the spike's 6.5k was 15 ms.
  walkBudgetMs* = 10_000'u64
    ## The whole walk's budget. A worker is abandoned after `stallMs` of no
    ## progress, but a table of hostile handles can stall one worker after
    ## another; past this the walk ends with what it has, `outOfTime` set.
  pollMs = 5'u32
  snapshotStart = 1 shl 20
  snapshotSlack = 64 * 1024
  snapshotTries = 8
  nameBufferStart = 1024
  nameBufferMax = 64 * 1024
  imageUnits = 1024

type
  Item = object            ## one File handle of an openable process
    process: pointer       ## the raw OpenedProcess, held by `findHolders` for the walk
    pid: uint32
    handle: uint           ## the table's HandleValue

  Device = object          ## a member's NT device as UTF-16, what `onVolume` compares
    units: ptr UncheckedArray[uint16]
    len: int

  Match = object           ## items[i]'s slot is matches[i]: no shared cursor to agree on
    units: int
    name: ptr UncheckedArray[uint16]   ## taken by the worker with allocShared
    ready: Atomic[bool]                ## set last, with release; read with acquire

  Walk = object            ## shared by the caller and every worker: plain data only
    items: ptr UncheckedArray[Item]
    count: int
    devices: ptr UncheckedArray[Device]
    deviceCount: int
    matches: ptr UncheckedArray[Match]   ## `count` slots, one per item
    visited, named: Atomic[int]          ## the report's counters

  Gen = object             ## one worker's run over items[start ..< count]
    walk: ptr Walk
    start: int
    progress: Atomic[int]      ## the item the worker is on; `count` when done
    abandoned: Atomic[bool]    ## the caller has moved on: exit at the next item

var abandonedProcesses: seq[Owned[OpenedProcess]]
  ## The process handles of a walk that left a worker behind, never closed: see
  ## the end of `findHolders`. Only the walk's own thread touches it.

# ---- the worker ----

proc nameOf(h: WinFileHandle; units: var ptr UncheckedArray[uint16]; n: var int): bool =
  ## The handle's NT name, copied into shared memory the caller frees. False for
  ## a handle with no name, a failed query or a name past `nameBufferMax`.
  var size = nameBufferStart
  while true:
    let buf = allocShared(size)
    var returned: uint32
    let st = ntQueryObject(h, objectNameInformationClass, buf, uint32(size), addr returned)
    if st == STATUS_INFO_LENGTH_MISMATCH or st == STATUS_BUFFER_OVERFLOW or
       st == STATUS_BUFFER_TOO_SMALL:
      deallocShared(buf)
      let want = int(returned)
      size = if want > size: want else: size * 2
      if size > nameBufferMax: return false
      continue
    if ntFailed(st):
      deallocShared(buf)
      return false
    let us = cast[ptr ObjectNameInformation](buf).name
    n = int(us.length) div 2
    if us.buffer == nil or n == 0:
      deallocShared(buf)
      return false
    units = cast[ptr UncheckedArray[uint16]](allocShared(n * 2))
    copyMem(units, us.buffer, n * 2)
    deallocShared(buf)
    return true

proc onMember(w: ptr Walk; units: ptr UncheckedArray[uint16]; n: int): bool =
  for d in 0 ..< w.deviceCount:
    if onVolume(toOpenArray(units, 0, n - 1),
                toOpenArray(w.devices[d].units, 0, w.devices[d].len - 1)):
      return true
  false

proc publish(w: ptr Walk; item: int; units: ptr UncheckedArray[uint16]; n: int) =
  let m = addr w.matches[item]
  m.units = n
  m.name = units
  m.ready.store(true, moRelease)

proc work(g: ptr Gen) {.thread.} =
  let w = g.walk
  var i = g.start
  while i < w.count and not g.abandoned.load(moAcquire):
    g.progress.store(i, moRelease)
    bump(w.visited)      # counter.nim's, not fetchAdd: the module doc says why
    let it = w.items[i]
    var dup: WinFileHandle
    if duplicateForeignHandle(OpenedProcess(it.process), it.handle, addr dup, 0,
                              DUPLICATE_SAME_ACCESS) != 0:
      # Owned for this iteration; the owner of a duplicate whose name query never
      # returns is the one destructor that never runs (win32own.nim says so).
      let owned = adopt(dup)
      if owned.isOk and getFileType(borrow(owned.get)) == FILE_TYPE_DISK:
        var units: ptr UncheckedArray[uint16]
        var n: int
        if nameOf(borrow(owned.get), units, n):
          bump(w.named)
          if onMember(w, units, n): publish(w, i, units, n)
          else: deallocShared(units)
    inc i
  g.progress.store(w.count, moRelease)

# ---- the caller's half ----

const errorNotAllAssigned = 1300'u32   # ERROR_NOT_ALL_ASSIGNED

proc enableDebugPrivilege*(): bool =
  ## SeDebugPrivilege, which an elevated token holds disabled: enabled, every
  ## process but the protected ones opens. True only when the token now has it
  ## enabled: AdjustTokenPrivileges succeeds with ERROR_NOT_ALL_ASSIGNED when the
  ## token does not hold the privilege, and that is read here, so a caller can say
  ## whether a refusal that follows was for want of it. A failure changes only
  ## which processes open (the holder walk reports the rest as uninspectable).
  var raw: TokenHandle
  if openProcessToken(getCurrentProcess(), TOKEN_ADJUST_PRIVILEGES or TOKEN_QUERY, addr raw) == 0:
    return false
  let token = adopt(raw)
  if token.isErr: return false
  var luid: Luid
  let name = toWide("SeDebugPrivilege")
  if lookupPrivilegeValueW(nil, unsafeAddr name[0], addr luid) == 0: return false
  var tp = TokenPrivileges(privilegeCount: 1,
                           privileges: [LuidAndAttributes(luid: luid, attributes: SE_PRIVILEGE_ENABLED)])
  if adjustTokenPrivileges(borrow(token.get), 0, addr tp, DWORD(sizeof(TokenPrivileges)),
                           nil, nil) == 0:
    return false
  # the last error is read at once: it is the answer, not a leftover
  getLastErrorRaw() != errorNotAllAssigned
proc grown(cls: int32; size: var int): pointer =
  ## A system information class into shared memory, grown until it fits; nil
  ## when it will not. `size` comes back as the bytes the reply was given.
  for attempt in 0 ..< snapshotTries:
    let buf = allocShared(size)
    var returned: uint32
    let st = ntQuerySystemInformation(cls, buf, uint32(size), addr returned)
    if st == STATUS_INFO_LENGTH_MISMATCH:
      deallocShared(buf)
      size = max(size * 2, int(returned) + snapshotSlack)
      continue
    if ntFailed(st):
      deallocShared(buf)
      return nil
    return buf
  nil

proc processNames(): seq[(uint32, string)] =
  ## Every process's pid and ImageName from SystemProcessInformation, which needs
  ## no handle to the process; Idle and System have no name there.
  var size = 1 shl 18
  let buf = grown(systemProcessInformationClass, size)
  if buf == nil: return
  let base = cast[uint](buf)
  var off = 0
  while off + sizeof(SystemProcessInformationHead) <= size:
    let head = cast[ptr SystemProcessInformationHead](base + uint(off))
    let pid = uint32(cast[uint](head.uniqueProcessId))
    var name = ""
    let p = cast[uint](head.imageName.buffer)
    let bytes = int(head.imageName.length)
    if p >= base and p + uint(bytes) <= base + uint(size) and bytes >= 2:
      name = fromWide(toOpenArray(cast[ptr UncheckedArray[uint16]](p), 0, bytes div 2 - 1))
    result.add (pid, name)
    if head.nextEntryOffset == 0: break
    off += int(head.nextEntryOffset)
  deallocShared(buf)

proc imageOf(p: OpenedProcess): string =
  var buf = newSeq[uint16](imageUnits)
  var n = DWORD(imageUnits)
  if queryFullProcessImageNameW(p, 0, addr buf[0], addr n) == 0: return ""
  fromWide(toOpenArray(buf, 0, int(n) - 1))

proc freeWalk(w: ptr Walk) =
  for d in 0 ..< w.deviceCount: deallocShared(w.devices[d].units)
  deallocShared(w.devices)
  deallocShared(w.items)
  deallocShared(w.matches)
  deallocShared(w)

proc sharedWalk(items: seq[Item]; devices: openArray[string]): ptr Walk =
  result = createShared(Walk)
  result.count = items.len
  result.items = cast[ptr UncheckedArray[Item]](allocShared(items.len * sizeof(Item)))
  copyMem(result.items, unsafeAddr items[0], items.len * sizeof(Item))
  result.matches = cast[ptr UncheckedArray[Match]](allocShared0(items.len * sizeof(Match)))
  result.deviceCount = devices.len
  result.devices = cast[ptr UncheckedArray[Device]](allocShared0(max(devices.len, 1) * sizeof(Device)))
  for d in 0 ..< devices.len:
    let w = toWide(devices[d])          # NUL-terminated; the terminator is not compared
    let n = w.len - 1
    result.devices[d].len = n
    result.devices[d].units = cast[ptr UncheckedArray[uint16]](allocShared(max(n, 1) * 2))
    if n > 0: copyMem(result.devices[d].units, unsafeAddr w[0], n * 2)

proc startWorker(g: ptr Gen): ptr Thread[ptr Gen] =
  ## nil when the system refused a thread; nothing is then leaked.
  result = createShared(Thread[ptr Gen])
  try:
    createThread(result[], work, g)
  except CatchableError:
    deallocShared(result)
    result = nil

proc runWorkers(w: ptr Walk; stop: StopSignal; budgetMs: uint64; report: var HoldersReport): bool =
  ## Every item, by as many workers as stalls demand, within `budgetMs` in all.
  ## True when every worker finished and was joined, so the shared block may be
  ## freed.
  var leaked = false
  var next = 0
  let deadline = getTickCount64() + budgetMs
  while next < w.count and not stop.stopped:
    if getTickCount64() >= deadline:
      report.outOfTime = true
      break
    let g = createShared(Gen)
    g.walk = w
    g.start = next
    g.progress.store(next)
    let th = startWorker(g)
    if th == nil:
      deallocShared(g)
      break
    var last = -1
    var since = getTickCount64()
    while true:
      if not running(th[]):
        joinThread(th[])
        deallocShared(th)
        deallocShared(g)
        next = w.count
        break
      let p = g.progress.load(moAcquire)
      let now = getTickCount64()
      if p != last:
        last = p
        since = now
      elif p < w.count and now - since >= stallMs:
        # A worker past its last item is only exiting: it is waited for, not
        # counted as stalled, since nothing it has left can block.
        g.abandoned.store(true, moRelease)
        inc report.stalled
        leaked = true
        next = p + 1
        break
      if p < w.count and now >= deadline:
        g.abandoned.store(true, moRelease)
        report.outOfTime = true
        leaked = true
        next = w.count
        break
      if stop.stopped:
        g.abandoned.store(true, moRelease)
        leaked = true
        next = w.count
        break
      sleepMs(pollMs)
  not leaked

proc findHoldersWithin*(devices: openArray[string]; stop: StopSignal; skipPid: uint32;
                          budgetMs: uint64): HoldersReport =
  ## The processes holding File handles on any of `devices` (NT volume devices,
  ## `\Device\HarddiskVolumeN`), each with its image and the handles' NT names;
  ## the processes that could not be opened; the handles abandoned mid-name. The
  ## process `skipPid` is left out (windd's own: its handles are the write's; 0,
  ## the Idle process, leaves nothing out). A stop, or `budgetMs` spent, ends
  ## the walk early with what it has (`outOfTime` for the budget). Never an error: `snapshotOk` false is the honest answer when the
  ## table could not be read, and the words then fall back.
  result = HoldersReport()
  discard enableDebugPrivilege()
  # The probe: a File object of our own, found in the snapshot by pid and value,
  # gives the File type index of this boot.
  let probeName = toWide("NUL")
  let probe = adopt(createFile(unsafeAddr probeName[0], GENERIC_READ,
                               FILE_SHARE_READ or FILE_SHARE_WRITE, OPEN_EXISTING, NO_FLAGS))
  if probe.isErr: return
  var size = snapshotStart
  let snap = grown(systemExtendedHandleInformationClass, size)
  if snap == nil: return
  let header = cast[ptr SystemHandleInformationEx](snap)
  let entries = cast[ptr UncheckedArray[SystemHandleTableEntryInfoEx]](
    cast[uint](snap) + uint(sizeof(SystemHandleInformationEx)))
  let n = min(int(header.numberOfHandles),
              (size - sizeof(SystemHandleInformationEx)) div sizeof(SystemHandleTableEntryInfoEx))
  let me = uint(currentProcessId())
  let probeValue = cast[uint](borrow(probe.get))
  var fileType = -1
  for i in 0 ..< n:
    if entries[i].uniqueProcessId == me and entries[i].handleValue == probeValue:
      fileType = int(entries[i].objectTypeIndex)
      break
  if fileType < 0:
    deallocShared(snap)
    return
  result.snapshotOk = true
  var files: seq[(uint32, uint)]
  for i in 0 ..< n:
    if int(entries[i].objectTypeIndex) == fileType and entries[i].uniqueProcessId != uint(skipPid) and
       entries[i].uniqueProcessId <= uint(high(uint32)):
      files.add (uint32(entries[i].uniqueProcessId), entries[i].handleValue)
  deallocShared(snap)
  sort(files)
  # One open per pid; its handle is held here for the whole walk.
  var procs: seq[Owned[OpenedProcess]]
  var items: seq[Item]
  var denied: seq[uint32]
  var i = 0
  while i < files.len:
    let pid = files[i][0]
    var j = i
    while j < files.len and files[j][0] == pid: inc j
    var opened = adopt(openProcess(PROCESS_DUP_HANDLE or PROCESS_QUERY_LIMITED_INFORMATION, 0, pid))
    if opened.isErr:
      # ERROR_INVALID_PARAMETER: the process exited since the snapshot and holds nothing.
      if failedCode(opened.error) != errInvalidParameter: denied.add pid
    else:
      let raw = borrow(opened.get)
      for k in i ..< j: items.add Item(process: pointer(raw), pid: pid, handle: files[k][1])
      procs.add move(opened.get)
    i = j
  if denied.len > 0:
    let names = processNames()
    for pid in denied:
      var image = ""
      for (p, name) in names:
        if p == pid:
          image = name
          break
      result.uninspectable.add uninspectableOf(pid, image)
  if items.len == 0: return
  let w = sharedWalk(items, devices)
  let clean = runWorkers(w, stop, budgetMs, result)
  result.visited = w.visited.load(moAcquire)
  result.named = w.named.load(moAcquire)
  for s in 0 ..< w.count:
    let m = addr w.matches[s]
    if not m.ready.load(moAcquire): continue
    let name = fromWide(toOpenArray(m.name, 0, m.units - 1))
    let it = w.items[s]
    var found = false
    for h in result.holders.mitems:
      if h.pid == it.pid:
        h.addPath name
        found = true
        break
    if not found:
      result.holders.add holderOf(it.pid, imageOf(OpenedProcess(it.process)), name)
    if clean: deallocShared(m.name)
  if clean: freeWalk(w)
  else:
    # An abandoned worker may still duplicate from its process handle after this
    # returns; closing it would let the kernel hand the same value to some other
    # object. The handles stay open until the process exits, as the duplicates do.
    for p in procs.mitems: abandonedProcesses.add move(p)

proc findHolders*(devices: openArray[string]; stop: StopSignal; skipPid: uint32): HoldersReport =
  ## `findHoldersWithin` the product's budget.
  findHoldersWithin(devices, stop, skipPid, walkBudgetMs)
