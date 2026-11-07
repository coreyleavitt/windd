## The Win32 file endpoint: unbuffered, sector-aligned, positional I/O.
## The I/O itself is win32io's.

include "warnings.inc"

import std/options
import alignedbuf, devdesc, endpoint, nobuf, openplan, probe, refusal, setback, stop, stopwait, units, wide, win32,
       win32error, win32handle, win32io, win32own

{.push raises: [].}

export openplan

type
  Win32File* = ref object of OverlappedEndpoint
    ## A file on an overlapped handle. Everything it is lives in `facts`
    ## (mode, attrs and the buffered fallback included).

const injectable* = defined(winddNobufSeam) or defined(winddUnitHooks)
  ## Whether an open can be handed the faults of a test: the seam exe
  ## (-d:winddNobufSeam) and a unit test (-d:winddUnitHooks, in the harness's
  ## unit flags). The release exe has neither, so its OpenHooks is empty and
  ## every call below is the real operation, inlined.

# ---- where a handle lives (RFC-0002 s3b) ----

proc growTo(buf: var seq[uint16]; need: int) =
  buf = newSeq[uint16](max(need, buf.len * 2))

proc finalNtPath(h: WinFileHandle): Option[string] =
  ## GetFinalPathNameByHandleW with VOLUME_NAME_NT: `\Device\HarddiskVolumeN\...`,
  ## the path the handle resolves to after every link.
  var buf = newSeq[uint16](512)
  for _ in 0 ..< 4:
    let n = int(getFinalPathNameByHandleW(h, addr buf[0], DWORD(buf.len),
                                          FILE_NAME_NORMALIZED or VOLUME_NAME_NT))
    if n == 0: return none(string)
    if n < buf.len: return some(fromWide(buf.toOpenArray(0, n - 1)))
    growTo(buf, n + 1)         # too small: n is the size needed, with the NUL
  none(string)

proc placeOfHandle*(h: WinFileHandle): Place =
  ## The volume device the open handle lives on; unread when the system does not
  ## say, or says a name with no device in it.
  let p = finalNtPath(h)
  if p.isNone: return Place(kind: spUnread)
  let dev = ntVolumeDevice(p.get)
  if dev.len == 0: Place(kind: spUnread) else: Place(kind: spFile, device: dev)

proc placeOfPath*(path: string): Place =
  ## Where a path lives (a directory included): a zero-access open with backup
  ## semantics, then the handle's place. A failed open is unread.
  if path.len == 0: return Place(kind: spUnread)
  let w = toWide(path)
  var opened = adopt(createFile(addr w[0], NO_ACCESS,
                                FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE,
                                OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS))
  if opened.isErr: return Place(kind: spUnread)
  placeOfHandle(borrow(opened.get))

proc currentDirectoryPlace*(): Place =
  ## Where the process's current directory lives.
  var buf = newSeq[uint16](260)
  for _ in 0 ..< 4:
    let n = int(getCurrentDirectoryW(DWORD(buf.len), addr buf[0]))
    if n == 0: return Place(kind: spUnread)
    if n < buf.len: return placeOfPath(fromWide(buf.toOpenArray(0, n - 1)))
    growTo(buf, n + 1)
  Place(kind: spUnread)

proc imagePlace*(): Place =
  ## Where windd.exe's own image lives.
  var buf = newSeq[uint16](260)
  for _ in 0 ..< 4:
    let n = int(getModuleFileNameW(nil, addr buf[0], DWORD(buf.len)))
    if n == 0: return Place(kind: spUnread)
    if n < buf.len: return placeOfPath(fromWide(buf.toOpenArray(0, n - 1)))
    growTo(buf, buf.len * 2 + 1)   # truncated: the size needed is not reported
  Place(kind: spUnread)

proc realStorage(spelling: string; h: WinFileHandle;
                 storage: var FileStorageInfo): Result[void, Cause] =
  let got = getInfoEx[FileStorageInfo](h)
  if got.isErr:
    Result[void, Cause].err(got.error)
  else:
    storage = got.get
    Result[void, Cause].ok()

proc realRefuse(spelling: string): Result[void, Cause] = Result[void, Cause].ok()
proc realBeforeOpen(spelling: string; role: Role) = discard
proc realBeforeProbe(spelling: string; h: WinFileHandle) = discard
proc realProbeHandle(spelling: string; h: WinFileHandle): WinFileHandle = h
proc realReprobe(path: string; role: Role; stop: StopSignal): Asked[Probed] =
  probeSteps(path, role, stop)
proc realReadback(spelling: string; info: var HandleInfo): Result[void, Cause] =
  Result[void, Cause].ok()
when injectable:
  type
    OpenHooks* = object
      ## The places where the filesystem can answer an open in a way the real
      ## calls cannot be made to in a test (a redirector that refuses
      ## FILE_FLAG_NO_BUFFERING, one that rejects the sector-size class). Each
      ## returns ok to let the real call proceed, or the Cause of the Win32 error
      ## the filesystem "gave". `realHooks` is the production value; the test
      ## build's faults.nim builds the others. Faults that happen after the open
      ## are not here: they decorate the finished endpoint. Without `injectable`
      ## this type is empty and the same names are the real operations.
      refuseOpen*: proc (spelling: string): Result[void, Cause]
        ## Before an unbuffered CreateFileW (a buffered open is never refused).
      refuseProbe*: proc (spelling: string): Result[void, Cause]
        ## Before the unbuffered probe's I/O, which happens before the endpoint
        ## exists and so cannot be a decorated I/O.
      storage*: proc (spelling: string; h: WinFileHandle;
                      storage: var FileStorageInfo): Result[void, Cause]
        ## The FileStorageInfo query and the size it reports.
      beforeOpen*: proc (spelling: string; role: Role)
        ## Called immediately before each CreateFileW of a data handle: the
        ## window between the probe and the open, so a test can make the
        ## filesystem change in it deterministically.
      beforeProbe*: proc (spelling: string; h: WinFileHandle)
        ## Called on the open handle of a target seen empty, immediately before
        ## the write probe asks its size again: the window between `readInfo` and
        ## the probe, so a test can grow the file in it deterministically.
      probeHandle*: proc (spelling: string; h: WinFileHandle): WinFileHandle
        ## The handle the unbuffered probe's READ goes to: `h` itself, or (a test)
        ## another overlapped handle whose read stays pending until cancelled, so
        ## the wait on it can be shown to honour a stop. The caller owns the
        ## substitute.
      reprobe*: proc (path: string; role: Role; stop: StopSignal): Asked[Probed]
        ## The probe an open makes again to tell a dangling link from a leaf that
        ## appeared; a test makes it fail or stop. It is the probe short of its
        ## exit, so the open's own exit stays the one conversion.
      readback*: proc (spelling: string; info: var HandleInfo): Result[void, Cause]
        ## After the open handle's size, attributes, mode and identity are read:
        ## a test replaces what a provider could not have answered (an identity
        ## no query can establish), which no filesystem of a container does. A
        ## failure is a query of the handle that failed, or that the stop
        ## aborted, once the file exists.

  proc realHooks*(): OpenHooks =
    OpenHooks(
      readback: realReadback, probeHandle: realProbeHandle, reprobe: realReprobe,
      refuseOpen: realRefuse, refuseProbe: realRefuse, storage: realStorage,
      beforeOpen: realBeforeOpen, beforeProbe: realBeforeProbe)
else:
  type
    OpenHooks* = object
      ## Empty: the release open has no injection point.

  proc realHooks*(): OpenHooks = OpenHooks()
  # Each wrapper is the shared real operation above, so a signature that drifts
  # from the record's field type fails to compile in one of the two flavours
  # (the record's field assignment above, or the call below).
  proc refuseOpen(hooks: OpenHooks; spelling: string): Result[void, Cause] {.inline.} =
    realRefuse(spelling)
  proc refuseProbe(hooks: OpenHooks; spelling: string): Result[void, Cause] {.inline.} =
    realRefuse(spelling)
  proc storage(hooks: OpenHooks; spelling: string; h: WinFileHandle;
               storage: var FileStorageInfo): Result[void, Cause] {.inline.} =
    realStorage(spelling, h, storage)
  proc beforeOpen(hooks: OpenHooks; spelling: string; role: Role) {.inline.} =
    realBeforeOpen(spelling, role)
  proc beforeProbe(hooks: OpenHooks; spelling: string; h: WinFileHandle) {.inline.} =
    realBeforeProbe(spelling, h)
  proc probeHandle(hooks: OpenHooks; spelling: string; h: WinFileHandle): WinFileHandle {.inline.} =
    realProbeHandle(spelling, h)
  proc reprobe(hooks: OpenHooks; path: string; role: Role; stop: StopSignal): Asked[Probed] {.inline.} =
    realReprobe(path, role, stop)
  proc readback(hooks: OpenHooks; spelling: string; info: var HandleInfo): Result[void, Cause] {.inline.} =
    realReadback(spelling, info)
type
  FileOptions* = object
    ## How an open takes a refusal of unbuffered I/O.
    direct*: bool         ## iflag/oflag=direct: an unbuffered open the filesystem
                          ## refuses is the answer, not a reason to reopen buffered

  Buffering = enum
    bfUnbuffered    ## FILE_FLAG_NO_BUFFERING: the first open
    bfBuffered      ## the reopen after a filesystem refused the unbuffered one

const bufferedUnit = Unit(512)
  ## The unit of a buffered handle whose filesystem gave no usable one. A
  ## buffered handle has no alignment requirement (RFC-0001 Endpoints, "Files":
  ## the unit is the handle's logical sector size, which only unbuffered I/O
  ## makes load-bearing), so the value is a convention, and 512 is the one that
  ## keeps bs= / --transfer-size= multiples, the merge arithmetic and the
  ## `unit=` trace field the same as for every other endpoint: the smallest
  ## logical sector any device reports, and a power of two.

proc fileUnit(h: WinFileHandle; role: Role; spelling: string;
              hooks: OpenHooks): Result[Unit, WinddError] =
  ## FileStorageInfo.LogicalBytesPerSector, validated like a device's unit
  ## (`toUnit`: a power of two from 512 to 64 KiB). A filesystem that rejects
  ## the query class, or reports a size no I/O could be aligned to, has given
  ## no usable unit; the error carries a code `fallsBack` accepts, since that
  ## is a refusal of the unbuffered path and not a windd bug.
  var sizes: FileStorageInfo
  let asked = hooks.storage(spelling, h, sizes)
  if asked.isErr:
    return err(inContext(asked.error, opOpen, role, 0, spelling,
                         "querying the sector size"))
  let unit = toUnit(sizes.logicalBytesPerSector)
  if unit.isNone:
    return err(WinddError(op: opOpen, role: role, endpoint: spelling,
                          cause: win32Cause(errInvalidParameter,
                                            "the file system reported an unusable sector size (" &
                                            $sizes.logicalBytesPerSector & ")")))
  ok(unit.get)

type
  OpenFailureKind = enum
    ofRefused   ## windd will not open this target: no call failed, nothing to fall back from
    ofFailed    ## a call failed

  OpenFailure = object
    ## Not a WinddError: the open driver's own step result (phase, pin and the
    ## refusal arm are for the driver; no error consumer wants them).
    ## A failed open step. Of a call that failed: the error, and the phase it
    ## happened in, which is what `fallsBack` needs to tell a filesystem's refusal
    ## of unbuffered I/O from a failure the buffered reopen would meet again.
    case kind: OpenFailureKind
    of ofRefused:
      refusal: Refusal    ## what `Setback.refusal` carries
    of ofFailed:
      err: WinddError
      phase: OpenPhase
      opened: Option[FileIdentity]
        ## What the handle that failed was, once it had been read: the pin for a
        ## reopen of what this run created (none while unread).

  OpenStep[T] = Answer[Result[T, OpenFailure]]
    ## One step of the open: the stop travels beside a failure, not as one.

proc atPhase(e: WinddError; phase: OpenPhase): OpenFailure =
  OpenFailure(kind: ofFailed, err: e, phase: phase)

proc fatal(e: WinddError): OpenFailure =
  ## Not a refusal of unbuffered I/O: phTransfer is never absorbed.
  atPhase(e, phTransfer)

proc refused(why: Why): OpenFailure =
  ## windd refuses the target, for the reason given: nothing was written. Every
  ## refusal is of a target. The reasons given (`targetPlan`'s) all name the
  ## target operand, never one of the unsided kinds `aboutSide` refuses.
  OpenFailure(kind: ofRefused, refusal: aboutSide(why, rDst))

proc changed(): OpenFailure =
  ## The target is not what the probe saw: a refusal, nothing was written.
  refused(Why(kind: wTargetChanged))

proc settle(v: Verdict; role: Role; spelling: string): OpenStep[void] =
  ## A verdict, in the failure it reports.
  case v.kind
  of vAccept: answered()
  of vChanged: failed(changed())
  of vDangling:
    # The leaf the probe saw absent is a link to nothing: not a race, and not
    # something to create through (that would create the link's target).
    failed(refused(Why(kind: wDanglingLink)))
  of vStreamOnLink:
    failed(refused(Why(kind: wStreamOnLink)))
  of vReadOnly:
    failed(atPhase(WinddError(op: opOpen, role: role, endpoint: spelling,
                              cause: win32Cause(errAccessDenied, "the file is read-only")), phOpen))
  of vFailed:
    failed(atPhase(inContext(v.cause, opOpen, role, 0, spelling), phOpen))   # a file open never carries the elevation hint

proc carrying(f: OpenFailure; opened: Option[FileIdentity]): OpenFailure =
  ## A failure, with what its handle was. A refusal needs no pin: it never reopens.
  result = f
  case result.kind
  of ofFailed: result.opened = opened
  of ofRefused: discard

proc openHandle(path, spelling: string; plan: OpenPlan; buffering: Buffering;
                hooks: OpenHooks; stop: StopSignal;
                owner: var Owned[WinFileHandle]): OpenStep[void] =
  ## Step 1: CreateFileW and what its failure means, in the order `next` asks. A
  ## failure is phOpen: the only step whose failure the filesystem's refusal can
  ## be. On an answer, `owner` holds the handle.
  let w = toWide(path)
  hooks.beforeOpen(spelling, plan.role)
  var step = start(plan, path)
  while true:
    case step.kind
    of sVerdict:
      through(settle(step.verdict, plan.role, spelling))
      return answered()
    of sNeed:
      let ask = step.need
      case ask.kind
      of nBaseAttrs:
        let bw = toWide(ask.file)
        step = afterBase(getFileAttributesW(addr bw[0]))
      of nOpen:
        let refused = if buffering == bfBuffered: Result[void, Cause].ok()
                      else: hooks.refuseOpen(spelling)
        if refused.isErr:
          step = afterOpen(plan, failed(refused.error, attempted = false))
        else:
          var made = adopt(createFile(addr w[0], plan.access, plan.share, plan.createDisposition,
                                       openFlags(plan, buffering == bfBuffered)))
          if made.isOk:
            owner = move(made.get)
            step = afterOpen(plan, opened())
          else:
            step = afterOpen(plan, failed(made.error, attempted = true))
      of nLeafAttrs:
        step = afterLeaf(plan, ask.leaf, getFileAttributesW(addr w[0]))
      of nReprobe:
        let again = ?hooks.reprobe(path, plan.role, stop)
        if again.isErr: return failed(fatal(again.error))
        through(settle(afterReprobe(again.get.kind), plan.role, spelling))
        return answered()

proc verifyIsFile(h: WinFileHandle; role: Role; spelling: string; stop: StopSignal): OpenStep[void] =
  ## Step 2, targets: the handle about to be trusted with a write is classified
  ## again, and must still be a file. "File" here is what the OS answers: a raw
  ## disk, volume or partition handle has no file name and no standard
  ## information. No further query separates a raw device from a file on the
  ## same handle: the device type and GetFileType say disk for both, so a
  ## second check of that kind would add no evidence.
  let now = ?reclassify(h, role, stop)
  if now.isErr: return failed(fatal(now.error))
  if now.get.kind != obFile:
    return failed(changed())
  answered()

proc readInfo(h: WinFileHandle; role: Role; spelling: string;
              stop: StopSignal): OpenStep[HandleInfo] =
  ## Step 3: size, attributes, mode and identity, each asked once. They do not
  ## depend on how the handle buffers, so a failure is a plain open failure the
  ## buffered reopen would meet again.
  let info = ?queryHandleInfo(h, role, spelling, hkFileObject, stop)
  if info.isErr: return failed(fatal(info.error))
  answered(info.get)

proc chooseUnit(h: WinFileHandle; role: Role; spelling: string;
                buffered: bool; hooks: OpenHooks): Result[Unit, OpenFailure] =
  ## Step 5: the handle's unit. No usable one means the unbuffered path cannot
  ## be established on this filesystem: the same class of refusal as a failed
  ## open or probe, so the buffered reopen may absorb it (the file exists now;
  ## phProbe reopens it as it is). A buffered handle needs no alignment, so it
  ## does not depend on the query that failed, and bufferedUnit stands.
  let q = fileUnit(h, role, spelling, hooks)
  if q.isOk: return ok(q.get)
  if buffered: return ok(bufferedUnit)
  err(atPhase(q.error, phProbe))

proc asOpenFailure(e: WinddError): WinddError =
  ## The probe runs inside the open, before any byte of the copy moves, so its
  ## failure is an open failure (exit 2) whichever way it transferred.
  result = e
  result.op = opOpen
  result.at = 0

proc issueProbe(h: WinFileHandle; kind: IoKind; role: Role; spelling: string; unit: Unit;
                buf: ptr UncheckedArray[byte]; hooks: OpenHooks;
                stop: StopSignal): OpenStep[void] =
  ## The probe's one transfer, waited for on `stop`: a transfer the stop cancelled
  ## is the stop, and one that completed, before the stop or despite its cancel,
  ## is its result. A failure is the filesystem's refusal.
  let iop = newWin32Io(role, spelling)
  if iop.isErr: return failed(fatal(iop.error))
  let io = iop.get
  # Decided before any I/O, so a refused write probe leaves nothing behind.
  let refused = hooks.refuseProbe(spelling)
  if refused.isOk:
    let ph = if kind == ioWrite: h else: hooks.probeHandle(spelling, h)
    let op = overlappedOp(ph, io)
    var waited = Answer[void].ok()
    settling(op, kind == ioRead,
             startWin32Io(ph, role, spelling, io, probeXfer(kind, int(unit), buf)) == stPending):
      waited = awaitOrStop(op, stop)
    let r = finishWin32Io(ph, role, spelling, io)
    if r.isErr:
      if waited.isErr or stop.aborted(r.error.cause):
        return err(Stopped())
      return failed(atPhase(asOpenFailure(r.error), phProbe))
  if refused.isErr:
    return failed(atPhase(inContext(refused.error, opOpen, role, 0, spelling), phProbe))
  answered()

proc probeRead(h: WinFileHandle; role: Role; spelling: string; unit: Unit;
               buf: ptr UncheckedArray[byte]; hooks: OpenHooks;
               stop: StopSignal): OpenStep[void] =
  ## Read the unit back. Reading writes nothing, so a stop may end it.
  issueProbe(h, ioRead, role, spelling, unit, buf, hooks, stop)

proc probeWrite(h: WinFileHandle; role: Role; spelling: string; unit: Unit;
                buf: ptr UncheckedArray[byte]; hooks: OpenHooks;
                stop: StopSignal): OpenStep[void] =
  ## Write the unit of zeros, then setEof(0) on the same handle. The two are one
  ## step: a stop must not cut the restore short and leave the target non-empty,
  ## so the shield lasts for all of it.
  stop.shielded(quiet):
    through(issueProbe(h, ioWrite, role, spelling, unit, buf, hooks, quiet))
    let restored = setInfoEx(h, FileEndOfFileInfo(endOfFile: 0))
    if restored.isErr:
      return failed(fatal(inContext(restored.error, opOpen, role, 0, spelling,
                                    "could not restore the empty target after the write probe")))
    return answered()

proc probeUnbuffered(h: WinFileHandle; role: Role; spelling: string; size: int64;
                     unit: Unit; hooks: OpenHooks; stop: StopSignal): OpenStep[void] =
  ## Step 6: one unit, aligned, at offset 0. Alignment is right by construction
  ## here, so a failure is the filesystem's refusal and not a windd bug.
  ##  - size > 0 (a source, or a target with data): read the unit back. A
  ##    file shorter than a unit gives a short read at EOF, which is the
  ##    answer, not a failure. Reading writes nothing.
  ##  - size == 0, target only (new or empty; a source of size 0 is never
  ##    read, so it needs no probe), and still empty when the handle is asked
  ##    again, immediately before the write (the file may have grown since
  ##    `readInfo`, and zeros over its data would be lost; a grown file gets
  ##    the read probe instead): write one unit of zeros at offset 0,
  ##    then setEof(0) on the same handle. The target was empty and is empty
  ##    again, and this happens before planning and before any truncate the
  ##    plan asks for, so nothing the user wanted is lost (its modification
  ##    time may change). If setEof(0) fails the target may be left non-empty,
  ##    which is an open failure (exit 2) and never a silent success.
  let pbr = newAlignedBuf(int(unit))    # VirtualAlloc: zeroed
  if pbr.isErr:
    return failed(fatal(inContext(pbr.error, opOpen, role, 0, spelling,
                                  "allocating the probe buffer")))
  let pb = pbr.get
  if size == 0:
    hooks.beforeProbe(spelling, h)
    var now: int64
    if getFileSizeEx(h, addr now) == 0:
      return failed(fatal(inContext(lastError(), opOpen, role, 0, spelling)))
    if now == 0: return probeWrite(h, role, spelling, unit, pb.data, hooks, stop)
  probeRead(h, role, spelling, unit, pb.data, hooks, stop)

proc established(owner: sink Owned[WinFileHandle]; spelling: string; plan: OpenPlan;
                 buffered: bool; bufferedWhy: string; madeBefore: bool; hooks: OpenHooks;
                 stop: StopSignal): OpenStep[Win32File] =
  ## Steps 2 to 6 on a handle that exists. Any step's failure closes it, before a
  ## reopen can run; the endpoint is made once, at the end, with all its facts. `bufferedWhy` is the refusal behind a buffered reopen;
  ## `madeBefore` is that the first open of a reopen made the file.
  let role = plan.role
  let h = borrow(owner)
  if role == rDst: through(verifyIsFile(h, role, spelling, stop))
  var hi = through(readInfo(h, role, spelling, stop))
  let rb = hooks.readback(spelling, hi)
  if rb.isErr:
    if stop.aborted(rb.error): return err(Stopped())
    return failed(fatal(inContext(rb.error, opOpen, role, 0, spelling)))
  through(settle(afterInfo(plan, hi.identity), role, spelling))     # step 4
  # From here the handle is known, so a refusal carries what it was: the pin
  # for the buffered reopen of what this run opened or created.
  let opened = if hi.identity.kind == idKnown: some(hi.identity.file)
               else: none(FileIdentity)
  let size = hi.size.get
  let uq = chooseUnit(h, role, spelling, buffered, hooks)
  if uq.isErr: return failed(uq.error.carrying(opened))
  let unit = uq.get
  if not buffered and (size > 0 or role == rDst):
    let pr = ?probeUnbuffered(h, role, spelling, size, unit, hooks, stop)
    if pr.isErr: return failed(pr.error.carrying(opened))
  let f = Win32File(fh: move owner)
  f.init(OpenInfo(
    role: role, spelling: spelling, kind: ekFile,
    geo: Geometry(length: knownExtent(size), unit: unit,
                  maxTransfer: boundedBytes(dwordBound(unit))),
    caps: if role == rSrc: {cRead} else: {cRead, cWrite, cResize},
    identity: hi.identity, mode: hi.mode, attrs: hi.attrs,
    buffered: buffered, bufferedWhy: bufferedWhy,
    created: madeBefore or plan.createDisposition == CREATE_NEW,
    place: if role == rSrc: placeOfHandle(h) else: Place(kind: spNone)))
  answered(f)

proc openOnce(path, spelling: string; plan: OpenPlan;
              buffering: Buffering; bufferedWhy: string; madeBefore: bool;
              hooks: OpenHooks; stop: StopSignal; made: var bool): OpenStep[Win32File] =
  ## Step 1, then the rest. `made` says whether the handle created the file
  ## (CREATE_NEW succeeded), whichever way the rest then ends: a stop or a
  ## failure leaves the file there.
  var owner: Owned[WinFileHandle]
  through(openHandle(path, spelling, plan, buffering, hooks, stop, owner))
  made = plan.createDisposition == CREATE_NEW
  established(move owner, spelling, plan, buffering == bfBuffered, bufferedWhy, madeBefore, hooks, stop)

proc openSteps(path, spelling: string; plan: OpenPlan; opts: FileOptions;
               hooks: OpenHooks; stop: StopSignal; made: var bool): OpenStep[Win32File] =
  ## Unbuffered first. Only a filesystem's refusal at the open or at the
  ## open-time probe, with the codes `fallsBack` accepts, reopens the same file
  ## buffered; any other failure, and any refusal of the target, is the caller's.
  ## `made` is whether an open created the file, which stays true through a reopen
  ## that then fails: it is how a stopped open can say that an empty target was
  ## left behind.
  let role = plan.role
  let first = ?openOnce(path, spelling, plan, bfUnbuffered, "", false, hooks, stop, made)
  if first.isOk: return answered(first.get)
  let failure = first.error
  case failure.kind
  of ofRefused: return failed(failure)
  of ofFailed: discard
  if not fallsBack(failure.err.cause, failure.phase):
    return failed(failure)
  if opts.direct:
    # iflag=direct / oflag=direct: the refusal is the answer (GNU fails an
    # O_DIRECT open the filesystem refuses). Nothing was written.
    var e = failure.err
    e.endpoint = spelling
    e.cause.text = directRefusal(role, reason(e))
    e.context = ""
    return failed(fatal(e))
  # The probe failed after the open created or found the file: reopen it as
  # it now is, whatever disposition asked for, and pinned to the identity of
  # the handle this run opened, so a swap between the two opens is still a
  # changed target. (An open that was itself refused made nothing: it repeats
  # as it was.)
  var again = plan
  if failure.phase == phProbe and role == rDst:
    if failure.opened.isNone:
      return failed(refused(Why(kind: wReopenUnpinned)))
    again = reopenPinned(plan, failure.opened.get)
  var remade = false
  result = openOnce(path, spelling, again, bfBuffered, reason(failure.err),
                    made, hooks, stop, remade)
  made = made or remade     # a reopen that created the file leaves it there too

proc openPlanned(path, spelling: string; plan: OpenPlan; opts: FileOptions;
                 hooks: OpenHooks; stop: StopSignal): Result[Win32File, Setback] =
  ## The open steps, and the adapter's exit: a stop, a call the stop cancelled, or
  ## a refusal becomes the setback here and nowhere else.
  var made = false
  let r = openSteps(path, spelling, plan, opts, hooks, stop, made)
  if r.isErr: return err(Setback(created: made, kind: sbStopped))
  if r.get.isOk: return ok(r.get.get)
  let failure = r.get.error
  case failure.kind
  of ofRefused:
    err(Setback(created: made, kind: sbRefused, refusal: failure.refusal))
  of ofFailed: err(setbackOf(failure.err, stop, created = made))

proc openSourceFile*(path, spelling: string; stop: StopSignal;
                     opts = FileOptions(); hooks = realHooks()
                    ): Result[Win32File, Setback] =
  openPlanned(path, spelling, sourcePlan(), opts, hooks, stop)

proc openTargetFile*(path, spelling: string; pin: TargetPin; stop: StopSignal;
                     disposition = tdAlways; writeThrough = false; opts = FileOptions();
                     hooks = realHooks()): Result[Win32File, Setback] =
  ## `pin` is what the probe saw (admission's route); it has no default, so a
  ## target is never opened as if nothing were known of it. A file the probe
  ## could not identify is refused here (sbRefused) unless conv=excl.
  let plan = targetPlan(disposition, pin, writeThrough)
  if plan.isErr:
    # Refused before any handle exists.
    return err(Setback(kind: sbRefused, refusal: aboutSide(plan.error, rDst)))
  openPlanned(path, spelling, plan.get, opts, hooks, stop)

method setEof*(e: Win32File; n: int64): Result[void, WinddError] =
  let r = setInfoEx(borrow(e.fh), FileEndOfFileInfo(endOfFile: n))
  if r.isErr:
    return VoidResult.err(inContext(r.error, opSetEof, e.role, n, e.spelling))
  VoidResult.ok()

method flush*(e: Win32File): Result[void, WinddError] =
  if flushFileBuffers(borrow(e.fh)) == 0:
    return VoidResult.err(inContext(lastError(), opFlush, e.role, 0, e.spelling))
  VoidResult.ok()
