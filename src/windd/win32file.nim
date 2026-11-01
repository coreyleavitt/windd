## The Win32 file endpoint: unbuffered, sector-aligned, positional I/O.
## The I/O itself is win32io's.

import std/options
import alignedbuf, devdesc, endpoint, interrupt, nobuf, openplan, probe, stop, stopwait, wide, win32,
       win32error, win32handle, win32io

export openplan

type
  Win32File* = ref object of OverlappedEndpoint
    ## A file on an overlapped handle. Everything it is lives in `facts`
    ## (mode, attrs and the buffered fallback included).

  OpenHooks* = object
    ## The three places where the filesystem can answer an open in a way the
    ## real calls cannot be made to in a test (a redirector that refuses
    ## FILE_FLAG_NO_BUFFERING, one that rejects the sector-size class). Each
    ## returns 0 to let the real call proceed, or the Win32 error code the
    ## filesystem "gave". `realHooks` is the only production value; the test
    ## build's faults.nim builds the others. Faults that happen after the open
    ## are not here: they decorate the finished endpoint.
    refuseOpen*: proc (spelling: string): uint32
      ## Before an unbuffered CreateFileW (a buffered open is never refused).
    refuseProbe*: proc (spelling: string): uint32
      ## Before the unbuffered probe's I/O, which happens before the endpoint
      ## exists and so cannot be a decorated I/O.
    storage*: proc (spelling: string; h: Handle; storage: var FileStorageInfo): uint32
      ## The FileStorageInfo query and the size it reports.
    beforeOpen*: proc (spelling: string; role: Role)
      ## Called immediately before each CreateFileW of a data handle: the
      ## window between the probe and the open, so a test can make the
      ## filesystem change in it deterministically.
    beforeProbe*: proc (spelling: string; h: Handle)
      ## Called on the open handle of a target seen empty, immediately before
      ## the write probe asks its size again: the window between `readInfo` and
      ## the probe, so a test can grow the file in it deterministically.
    probeHandle*: proc (spelling: string; h: Handle): Handle
      ## The handle the unbuffered probe's READ goes to: `h` itself, or (a test)
      ## another overlapped handle whose read stays pending until cancelled, so
      ## the wait on it can be shown to honour a stop. The caller owns the
      ## substitute.
    reprobe*: proc (path: string; role: Role; stop: StopSignal): Result[Probed, WinddError]
      ## The probe an open makes again to tell a dangling link from a leaf that
      ## appeared; a test makes it fail or stop.
    readback*: proc (spelling: string; info: var HandleInfo)
      ## After the open handle's size, attributes, mode and identity are read:
      ## a test replaces what a provider could not have answered (an identity
      ## no query can establish), which no filesystem of a container does.

proc realHooks*(): OpenHooks =
  OpenHooks(
    readback: proc (spelling: string; info: var HandleInfo) = discard,
    probeHandle: proc (spelling: string; h: Handle): Handle = h,
    reprobe: proc (path: string; role: Role; stop: StopSignal): Result[Probed, WinddError] =
      probe(path, role, stop),
    refuseOpen: proc (spelling: string): uint32 = 0,
    refuseProbe: proc (spelling: string): uint32 = 0,
    storage: proc (spelling: string; h: Handle; storage: var FileStorageInfo): uint32 =
      if getFileInformationByHandleEx(h, FileStorageInfoClass, addr storage,
                                      DWORD(sizeof storage)) == 0:
        getLastError()
      else: 0'u32,
    beforeOpen: proc (spelling: string; role: Role) = discard,
    beforeProbe: proc (spelling: string; h: Handle) = discard)

type
  FileOptions* = object
    ## How an open takes a refusal of unbuffered I/O.
    direct*: bool         ## iflag/oflag=direct: an unbuffered open the filesystem
                          ## refuses is the answer, not a reason to reopen buffered

  Buffering = enum
    bfUnbuffered    ## FILE_FLAG_NO_BUFFERING: the first open
    bfBuffered      ## the reopen after a filesystem refused the unbuffered one

const bufferedUnit = 512
  ## The unit of a buffered handle whose filesystem gave no usable one. A
  ## buffered handle has no alignment requirement (RFC-0001 Endpoints, "Files":
  ## the unit is the handle's logical sector size, which only unbuffered I/O
  ## makes load-bearing), so the value is a convention, and 512 is the one that
  ## keeps bs= / --transfer-size= multiples, the merge arithmetic and the
  ## `unit=` trace field the same as for every other endpoint: the smallest
  ## logical sector any device reports, and a power of two.

proc fileUnit(h: Handle; role: Role; spelling: string;
              hooks: OpenHooks): Result[int, WinddError] =
  ## FileStorageInfo.LogicalBytesPerSector, validated like a device's unit
  ## (`isUnit`: a power of two from 512 to 64 KiB). A filesystem that rejects
  ## the query class, or reports a size no I/O could be aligned to, has given
  ## no usable unit; the error carries a code `fallsBack` accepts, since that
  ## is a refusal of the unbuffered path and not a windd bug.
  var storage: FileStorageInfo
  let code = hooks.storage(spelling, h, storage)
  if code != 0:
    return err(win32Error(opOpen, role, 0, code, spelling, "querying the sector size"))
  if not isUnit(storage.logicalBytesPerSector):
    return err(WinddError(op: opOpen, role: role, endpoint: spelling,
                          code: errorInvalidParameter,
                          msg: "the file system reported an unusable sector size (" &
                               $storage.logicalBytesPerSector & ")"))
  ok(int(storage.logicalBytesPerSector))

type
  OpenFailure = object
    ## A failed open step: the error, and the phase it happened in, which is
    ## what `fallsBack` needs to tell a filesystem's refusal of unbuffered I/O
    ## from a failure the buffered reopen would meet again.
    err: WinddError
    phase: OpenPhase
    opened: Option[FileIdentity]
      ## What the handle that failed was, once it had been read: the pin for a
      ## reopen of what this run created (none while unread).
    created: bool
      ## The handle that failed had created the file (CREATE_NEW succeeded).

  OpenStep[T] = Result[T, OpenFailure]

  OpenError* = object
    ## A failed target open: the error, and whether a handle of this open had
    ## created the file before it failed, in either of the two opens (an
    ## unbuffered one that created it and was then refused, whose buffered
    ## reopen then failed, still created it). It is how a stopped open can say
    ## that an empty target was left behind.
    err*: WinddError
    created*: bool

proc refusal(e: WinddError; phase: OpenPhase): OpenFailure =
  OpenFailure(err: e, phase: phase)

proc fatal(e: WinddError): OpenFailure =
  ## Not a refusal of unbuffered I/O: phTransfer is never absorbed.
  OpenFailure(err: e, phase: phTransfer)

proc changed(role: Role; why = ""): OpenFailure =
  ## The target is not what the probe saw: a refusal, nothing was written.
  fatal(WinddError(kind: ekTargetChanged, op: opOpen, role: role, msg: why))

proc danglingLink(role: Role; spelling: string): OpenFailure =
  ## The leaf the probe saw absent is a link to nothing: not a race, and not
  ## something to create through (that would create the link's target).
  fatal(WinddError(kind: ekTargetRefused, op: opOpen, role: role, endpoint: spelling,
                   msg: "the target is a symbolic link or junction whose target " &
                        "does not exist; windd does not create a file through a link"))

proc settle(v: Verdict; role: Role; spelling: string): OpenStep[void] =
  ## A verdict, in the failure it reports.
  case v.kind
  of vAccept: ok()
  of vChanged: err(changed(role))
  of vDangling: err(danglingLink(role, spelling))
  of vStreamOnLink:
    err(fatal(WinddError(kind: ekTargetRefused, op: opOpen, role: role, endpoint: spelling,
                         msg: "the target names a new stream of a symbolic link or junction; " &
                              "windd does not create a stream on a link")))
  of vReadOnly:
    err(refusal(WinddError(op: opOpen, role: role, endpoint: spelling,
                           code: v.code, msg: "the file is read-only"), phOpen))
  of vFailed:
    err(refusal(win32Error(opOpen, role, 0, v.code, spelling), phOpen))   # a file open never carries the elevation hint

proc openHandle(path, spelling: string; plan: OpenPlan; buffering: Buffering;
                hooks: OpenHooks; stop: StopSignal): OpenStep[Handle] =
  ## Step 1: CreateFileW and what its failure means, in the order `next` asks. A
  ## failure is phOpen: the only step whose failure the filesystem's refusal can
  ## be.
  let w = toWide(path)
  var h = invalidHandleValue
  var facts = OpenFacts(streamFile: streamBase(path))
  hooks.beforeOpen(spelling, plan.role)
  while true:
    let step = next(plan, facts)
    case step.kind
    of sVerdict:
      ? settle(step.verdict, plan.role, spelling)
      return ok(h)
    of sNeed:
      case step.need
      of nBaseAttrs:
        let bw = toWide(facts.streamFile.get)
        facts.baseAttrs = some(getFileAttributesW(addr bw[0]))
      of nOpen:
        let refused = if buffering == bfBuffered: 0'u32 else: hooks.refuseOpen(spelling)
        if refused != 0:
          facts.outcome = some(failed(refused, attempted = false))
        else:
          h = createFileW(addr w[0], plan.access, plan.share, nil, plan.createDisposition,
                          openFlags(plan, buffering == bfBuffered), nil)
          facts.outcome = some(if h != invalidHandleValue: opened()
                               else: failed(getLastError(), attempted = true))
      of nLeafAttrs:
        facts.leafAttrs = some(getFileAttributesW(addr w[0]))
      of nReprobe:
        let again = hooks.reprobe(path, plan.role, stop)
        if again.isErr: return err(fatal(again.error))   # a stop, or what failed
        facts.reprobed = some(again.get.kind)

proc verifyIsFile(h: Handle; role: Role; stop: StopSignal): OpenStep[void] =
  ## Step 2, targets: the handle about to be trusted with a write is classified
  ## again, and must still be a file.
  let now = reclassify(h, role, stop)
  if now.isErr: return err(fatal(now.error))
  if now.get.kind != okFile:
    return err(changed(role))
  ok()

proc readInfo(h: Handle; role: Role; spelling: string;
              stop: StopSignal): OpenStep[HandleInfo] =
  ## Step 3: size, attributes, mode and identity, each asked once. They do not
  ## depend on how the handle buffers, so a failure is a plain open failure the
  ## buffered reopen would meet again.
  let info = queryHandleInfo(h, role, spelling, hkFileObject, stop)
  if info.isErr: return err(fatal(info.error))
  ok(info.get)

proc chooseUnit(h: Handle; role: Role; spelling: string;
                buffered: bool; hooks: OpenHooks): OpenStep[int] =
  ## Step 5: the handle's unit. No usable one means the unbuffered path cannot
  ## be established on this filesystem: the same class of refusal as a failed
  ## open or probe, so the buffered reopen may absorb it (the file exists now;
  ## phProbe reopens it as it is). A buffered handle needs no alignment, so it
  ## does not depend on the query that failed, and bufferedUnit stands.
  let q = fileUnit(h, role, spelling, hooks)
  if q.isOk: return ok(q.get)
  if buffered: return ok(bufferedUnit)
  err(refusal(q.error, phProbe))

proc probeUnbuffered(h: Handle; role: Role; spelling: string; size: int64;
                     unit: int; hooks: OpenHooks; stop: StopSignal): OpenStep[void] =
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
  let pbr = newAlignedBuf(unit)    # VirtualAlloc: zeroed
  if pbr.isErr:
    return err(fatal(win32Error(opOpen, role, 0, pbr.error, spelling,
                                "allocating the probe buffer")))
  let pb = pbr.get
  var probeWrite = size == 0
  if probeWrite:
    hooks.beforeProbe(spelling, h)
    var now: int64
    if getFileSizeEx(h, addr now) == 0:
      return err(fatal(win32Error(opOpen, role, 0, getLastError(), spelling)))
    probeWrite = now == 0
  # The unit of zeros and its restoring set-end are one step: a stop must not
  # cut the restore short and leave the target non-empty (the cancel is held
  # off for as long as this scope lasts).
  if probeWrite: enterNonCancellable()
  defer:
    if probeWrite: leaveNonCancellable()
  let iop = newWin32Io(role, spelling)
  if iop.isErr: return err(fatal(iop.error))
  let io = iop.get
  # Decided before any I/O, so a refused write probe leaves nothing behind.
  var code = hooks.refuseProbe(spelling)
  if code == 0:
    let ph = if probeWrite: h else: hooks.probeHandle(spelling, h)
    # The write probe is shielded (never cancelled); the read probe waits on
    # the stop too, and a read the stop cancelled is the stop. A read that
    # completed before the stop is its result.
    let op = overlappedOp(ph, io)
    settling(op, not probeWrite,
             startWin32Io(ph, role, spelling, io, if probeWrite: ioWrite else: ioRead,
                          0, unit, pb.data) == stPending):
      if probeWrite: discard finishWin32Io(ph, role, spelling, io)
      else: discard awaitOrStop(op, stop)
    let r = finishWin32Io(ph, role, spelling, io)
    if r.isErr:
      if stop.cancelledByStop(r.error.code):
        return err(fatal(stoppedAt(role, spelling)))
      code = r.error.code
  if code != 0:
    return err(refusal(win32Error(if probeWrite: opWrite else: opRead, role, 0, code,
                                  spelling), phProbe))
  if probeWrite:
    var eof = FileEndOfFileInfo(endOfFile: 0)
    if setFileInformationByHandle(h, FileEndOfFileInfoClass, addr eof,
                                  DWORD(sizeof eof)) == 0:
      return err(fatal(win32Error(opOpen, role, 0, getLastError(), spelling,
                                  "could not restore the empty target after the write probe")))
  ok()

proc adopt(h: Handle; spelling: string; plan: OpenPlan; buffered: bool;
           bufferedWhy: string; madeBefore: bool; hooks: OpenHooks;
           stop: StopSignal): OpenStep[Win32File] =
  ## Steps 2 to 6 on a handle that exists. The handle is owned from here, so
  ## any step's failure closes it; the endpoint is made once, at the end, with
  ## all its facts. `bufferedWhy` is the refusal behind a buffered reopen;
  ## `madeBefore` is that the first open of a reopen made the file.
  let role = plan.role
  var owned = OsHandle(h: h)
  if role == rDst: ? verifyIsFile(h, role, stop)
  var hi = ?readInfo(h, role, spelling, stop)
  hooks.readback(spelling, hi)
  ? settle(afterInfo(plan, hi.identity), role, spelling)     # step 4
  # From here the handle is known, so a refusal carries what it was: the pin
  # for the buffered reopen of what this run opened or created.
  let opened = if hi.identity.kind == idKnown: some(hi.identity.file)
               else: none(FileIdentity)
  let size = hi.size.get
  let uq = chooseUnit(h, role, spelling, buffered, hooks)
  if uq.isErr:
    var e = uq.error
    e.opened = opened
    return err(e)
  let unit = uq.get
  if not buffered and (size > 0 or role == rDst):
    let pr = probeUnbuffered(h, role, spelling, size, unit, hooks, stop)
    if pr.isErr:
      var e = pr.error
      e.opened = opened
      return err(e)
  # ReadFile and WriteFile take the length as a DWORD, so one call can move
  # at most 0xFFFFFFFF bytes; the largest multiple of the unit within that.
  let f = Win32File(fh: move owned)
  f.init(OpenInfo(
    role: role, spelling: spelling, kind: ekFile,
    geo: Geometry(length: some(size), unit: unit,
                  maxTransfer: int(0xFFFFFFFF'u32 div uint32(unit)) * unit),
    caps: if role == rSrc: {cRead} else: {cRead, cWrite, cResize},
    identity: hi.identity, mode: hi.mode, attrs: hi.attrs,
    buffered: buffered, bufferedWhy: bufferedWhy,
    created: madeBefore or plan.createDisposition == CREATE_NEW))
  ok(f)

proc openOnce(path, spelling: string; plan: OpenPlan;
              buffering: Buffering; bufferedWhy: string; madeBefore: bool;
              hooks: OpenHooks; stop: StopSignal): OpenStep[Win32File] =
  ## Step 1, then the rest. A failure after the handle exists says whether the
  ## handle had created the file.
  let h = ?openHandle(path, spelling, plan, buffering, hooks, stop)
  let r = adopt(h, spelling, plan, buffering == bfBuffered, bufferedWhy,
                madeBefore, hooks, stop)
  if r.isOk: return r
  var f = r.error
  f.created = plan.createDisposition == CREATE_NEW
  err(f)

proc openSteps(path, spelling: string; plan: OpenPlan; opts: FileOptions;
               hooks: OpenHooks; stop: StopSignal): Result[Win32File, OpenError] =
  ## Unbuffered first. Only a refusal at the open or at the open-time probe,
  ## with the codes `fallsBack` accepts, reopens the same file buffered; any
  ## other failure is the caller's.
  let role = plan.role
  let first = openOnce(path, spelling, plan, bfUnbuffered, "", false, hooks, stop)
  if first.isOk: return ok(first.get)
  let refused = first.error
  let madeIt = refused.created
  if not fallsBack(refused.err.code, refused.phase):
    return err(OpenError(err: refused.err, created: madeIt))
  if opts.direct:
    # iflag=direct / oflag=direct: the refusal is the answer (GNU fails an
    # O_DIRECT open the filesystem refuses). Nothing was written.
    var e = refused.err
    e.op = opOpen
    e.endpoint = spelling
    e.msg = directRefusal(role, e.msg)
    return err(OpenError(err: e, created: madeIt))
  # The probe failed after the open created or found the file: reopen it as
  # it now is, whatever disposition asked for, and pinned to the identity of
  # the handle this run opened, so a swap between the two opens is still a
  # changed target. (An open that was itself refused made nothing: it repeats
  # as it was.)
  var again = plan
  if refused.phase == phProbe and role == rDst:
    if refused.opened.isNone:
      var e = identityUnreadable("the file's identity could not be read, so " &
                                 "it cannot be checked on the buffered reopen")
      e.endpoint = spelling
      return err(OpenError(created: madeIt, err: e))
    again = reopenPinned(plan, refused.opened.get)
  let second = openOnce(path, spelling, again, bfBuffered, refused.err.msg,
                        madeIt, hooks, stop)
  if second.isErr: return err(OpenError(err: second.error.err, created: madeIt))
  ok(second.get)

proc openPlanned(path, spelling: string; plan: OpenPlan; opts: FileOptions;
                 hooks: OpenHooks; stop: StopSignal): Result[Win32File, OpenError] =
  ## The open steps, with a call the stop cancelled coming back as an
  ## ekStopped error (`observed`, the pre-copy region's one conversion).
  let r = openSteps(path, spelling, plan, opts, hooks, stop)
  if r.isOk: return ok(r.get)
  err(OpenError(err: stop.observed(r.error.err), created: r.error.created))

proc openSourceFile*(path, spelling: string; stop: StopSignal;
                     opts = FileOptions(); hooks = realHooks()
                    ): Result[Win32File, WinddError] =
  let r = openPlanned(path, spelling, sourcePlan(), opts, hooks, stop)
  if r.isOk: return ok(r.get)
  err(r.error.err)      # a source open creates nothing

proc openTargetFile*(path, spelling: string; pin: TargetPin; stop: StopSignal;
                     disposition = tdAlways; writeThrough = false; opts = FileOptions();
                     hooks = realHooks()): Result[Win32File, OpenError] =
  ## `pin` is what the probe saw (admission's route); it has no default, so a
  ## target is never opened as if nothing were known of it. A file the probe
  ## could not identify is refused here (ekTargetRefused) unless conv=excl.
  let plan = targetPlan(disposition, pin, writeThrough)
  if plan.isErr:
    var e = plan.error
    e.endpoint = spelling
    return err(OpenError(err: e))      # refused before any handle exists
  openPlanned(path, spelling, plan.get, opts, hooks, stop)

method setEof*(e: Win32File; n: int64): Result[void, WinddError] =
  var info = FileEndOfFileInfo(endOfFile: n)
  if setFileInformationByHandle(e.fh.h, FileEndOfFileInfoClass, addr info,
                                DWORD(sizeof info)) == 0:
    return VoidResult.err(win32Error(opSetEof, e.role, n, getLastError(), e.spelling))
  VoidResult.ok()

method flush*(e: Win32File): Result[void, WinddError] =
  if flushFileBuffers(e.fh.h) == 0:
    return VoidResult.err(win32Error(opFlush, e.role, 0, getLastError(), e.spelling))
  VoidResult.ok()
