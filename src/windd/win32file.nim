## The Win32 file endpoint: unbuffered, sector-aligned, positional I/O.
## The I/O itself is win32io's.

include "warnings.inc"

import std/options
import alignedbuf, devdesc, endpoint, nobuf, openplan, probe, setback, stop, stopwait, wide, win32,
       win32error, win32handle, win32io, win32own

{.push raises: [].}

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
    storage*: proc (spelling: string; h: WinFileHandle; storage: var FileStorageInfo): uint32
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
    readback*: proc (spelling: string; info: var HandleInfo): uint32
      ## After the open handle's size, attributes, mode and identity are read:
      ## a test replaces what a provider could not have answered (an identity
      ## no query can establish), which no filesystem of a container does. A
      ## nonzero code is a query of the handle that failed, or that the stop
      ## aborted, once the file exists.

proc realHooks*(): OpenHooks =
  OpenHooks(
    readback: proc (spelling: string; info: var HandleInfo): uint32 = 0,
    probeHandle: proc (spelling: string; h: WinFileHandle): WinFileHandle = h,
    reprobe: proc (path: string; role: Role; stop: StopSignal): Asked[Probed] =
      probeSteps(path, role, stop),
    refuseOpen: proc (spelling: string): uint32 = 0,
    refuseProbe: proc (spelling: string): uint32 = 0,
    storage: proc (spelling: string; h: WinFileHandle; storage: var FileStorageInfo): uint32 =
      if getFileInformationByHandleEx(h, FileStorageInfoClass, addr storage,
                                      DWORD(sizeof storage)) == 0:
        uint32(lastError())
      else: 0'u32,
    beforeOpen: proc (spelling: string; role: Role) = discard,
    beforeProbe: proc (spelling: string; h: WinFileHandle) = discard)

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

proc fileUnit(h: WinFileHandle; role: Role; spelling: string;
              hooks: OpenHooks): Result[int, WinddError] =
  ## FileStorageInfo.LogicalBytesPerSector, validated like a device's unit
  ## (`isUnit`: a power of two from 512 to 64 KiB). A filesystem that rejects
  ## the query class, or reports a size no I/O could be aligned to, has given
  ## no usable unit; the error carries a code `fallsBack` accepts, since that
  ## is a refusal of the unbuffered path and not a windd bug.
  var storage: FileStorageInfo
  let code = hooks.storage(spelling, h, storage)
  if code != 0:
    return err(inContext(Win32Code(code), opOpen, role, 0, spelling,
                         "querying the sector size"))
  if not isUnit(storage.logicalBytesPerSector):
    return err(WinddError(op: opOpen, role: role, endpoint: spelling,
                          cause: win32Cause(errInvalidParameter,
                                            "the file system reported an unusable sector size (" &
                                            $storage.logicalBytesPerSector & ")")))
  ok(int(storage.logicalBytesPerSector))

type
  OpenFailureKind = enum
    ofRefused   ## windd will not open this target: no call failed, nothing to fall back from
    ofFailed    ## a call failed

  OpenFailure = object
    ## A failed open step. Of a call that failed: the error, and the phase it
    ## happened in, which is what `fallsBack` needs to tell a filesystem's refusal
    ## of unbuffered I/O from a failure the buffered reopen would meet again.
    case kind: OpenFailureKind
    of ofRefused:
      text: string    ## the line `Setback.text` carries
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

proc refused(spelling, why: string): OpenFailure =
  ## windd refuses the target, for the reason given: nothing was written. Every
  ## refusal is of a target, and the line is the one an open failure would print.
  OpenFailure(kind: ofRefused,
              text: $WinddError(op: opOpen, role: rDst, endpoint: spelling, cause: ownCause(why)))

proc changed(spelling: string): OpenFailure =
  ## The target is not what the probe saw: a refusal, nothing was written.
  OpenFailure(kind: ofRefused, text: "target changed while opening: " & spelling)

proc settle(v: Verdict; role: Role; spelling: string): OpenStep[void] =
  ## A verdict, in the failure it reports.
  case v.kind
  of vAccept: answered()
  of vChanged: failed(changed(spelling))
  of vDangling:
    # The leaf the probe saw absent is a link to nothing: not a race, and not
    # something to create through (that would create the link's target).
    failed(refused(spelling, "the target is a symbolic link or junction whose target " &
                             "does not exist; windd does not create a file through a link"))
  of vStreamOnLink:
    failed(refused(spelling, "the target names a new stream of a symbolic link or " &
                             "junction; windd does not create a stream on a link"))
  of vReadOnly:
    failed(atPhase(WinddError(op: opOpen, role: role, endpoint: spelling,
                              cause: win32Cause(v.code, "the file is read-only")), phOpen))
  of vFailed:
    failed(atPhase(inContext(v.code, opOpen, role, 0, spelling), phOpen))   # a file open never carries the elevation hint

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
  var facts = OpenFacts(streamFile: streamBase(path))
  hooks.beforeOpen(spelling, plan.role)
  while true:
    let step = next(plan, facts)
    case step.kind
    of sVerdict:
      through(settle(step.verdict, plan.role, spelling))
      return answered()
    of sNeed:
      case step.need
      of nBaseAttrs:
        let bw = toWide(facts.streamFile.get)
        facts.baseAttrs = some(getFileAttributesW(addr bw[0]))
      of nOpen:
        let refused = if buffering == bfBuffered: 0'u32 else: hooks.refuseOpen(spelling)
        if refused != 0:
          facts.outcome = some(failed(Win32Code(refused), attempted = false))
        else:
          var made = adopt(createFileW(addr w[0], plan.access, plan.share, nil,
                                       plan.createDisposition,
                                       openFlags(plan, buffering == bfBuffered), nil))
          if made.isOk:
            owner = move(made.get)
            facts.outcome = some(opened())
          else:
            facts.outcome = some(failed(failedCode(made.error), attempted = true))
      of nLeafAttrs:
        facts.leafAttrs = some(getFileAttributesW(addr w[0]))
      of nReprobe:
        let again = ?hooks.reprobe(path, plan.role, stop)
        if again.isErr: return failed(fatal(again.error))
        facts.reprobed = some(again.get.kind)

proc verifyIsFile(h: WinFileHandle; role: Role; spelling: string; stop: StopSignal): OpenStep[void] =
  ## Step 2, targets: the handle about to be trusted with a write is classified
  ## again, and must still be a file.
  let now = ?reclassify(h, role, stop)
  if now.isErr: return failed(fatal(now.error))
  if now.get.kind != okFile:
    return failed(changed(spelling))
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
                buffered: bool; hooks: OpenHooks): Result[int, OpenFailure] =
  ## Step 5: the handle's unit. No usable one means the unbuffered path cannot
  ## be established on this filesystem: the same class of refusal as a failed
  ## open or probe, so the buffered reopen may absorb it (the file exists now;
  ## phProbe reopens it as it is). A buffered handle needs no alignment, so it
  ## does not depend on the query that failed, and bufferedUnit stands.
  let q = fileUnit(h, role, spelling, hooks)
  if q.isOk: return ok(q.get)
  if buffered: return ok(bufferedUnit)
  err(atPhase(q.error, phProbe))

proc issueProbe(h: WinFileHandle; kind: IoKind; role: Role; spelling: string; unit: int;
                buf: ptr UncheckedArray[byte]; hooks: OpenHooks;
                stop: StopSignal): OpenStep[void] =
  ## The probe's one transfer, waited for on `stop`: a transfer the stop cancelled
  ## is the stop, and one that completed, before the stop or despite its cancel,
  ## is its result. A failure is the filesystem's refusal.
  let iop = newWin32Io(role, spelling)
  if iop.isErr: return failed(fatal(iop.error))
  let io = iop.get
  # Decided before any I/O, so a refused write probe leaves nothing behind.
  var code = hooks.refuseProbe(spelling)
  if code == 0:
    let ph = if kind == ioWrite: h else: hooks.probeHandle(spelling, h)
    let op = overlappedOp(ph, io)
    var waited = Answer[void].ok()
    settling(op, kind == ioRead,
             startWin32Io(ph, role, spelling, io, kind, 0, unit, buf) == stPending):
      waited = awaitOrStop(op, stop)
    let r = finishWin32Io(ph, role, spelling, io)
    if r.isErr:
      if waited.isErr or stop.aborted(r.error.cause):
        return err(Stopped())
      return failed(atPhase(r.error, phProbe))
  if code != 0:
    return failed(atPhase(inContext(Win32Code(code), if kind == ioWrite: opWrite else: opRead,
                                    role, 0, spelling), phProbe))
  answered()

proc probeRead(h: WinFileHandle; role: Role; spelling: string; unit: int;
               buf: ptr UncheckedArray[byte]; hooks: OpenHooks;
               stop: StopSignal): OpenStep[void] =
  ## Read the unit back. Reading writes nothing, so a stop may end it.
  issueProbe(h, ioRead, role, spelling, unit, buf, hooks, stop)

proc probeWrite(h: WinFileHandle; role: Role; spelling: string; unit: int;
                buf: ptr UncheckedArray[byte]; hooks: OpenHooks;
                stop: StopSignal): OpenStep[void] =
  ## Write the unit of zeros, then setEof(0) on the same handle. The two are one
  ## step: a stop must not cut the restore short and leave the target non-empty,
  ## so the shield lasts for all of it.
  stop.shielded(quiet):
    through(issueProbe(h, ioWrite, role, spelling, unit, buf, hooks, quiet))
    var eof = FileEndOfFileInfo(endOfFile: 0)
    if setFileInformationByHandle(h, FileEndOfFileInfoClass, addr eof,
                                  DWORD(sizeof eof)) == 0:
      return failed(fatal(inContext(lastError(), opOpen, role, 0, spelling,
                                    "could not restore the empty target after the write probe")))
    return answered()

proc probeUnbuffered(h: WinFileHandle; role: Role; spelling: string; size: int64;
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
  if rb != 0:
    if stop.aborted(win32Cause(Win32Code(rb))): return err(Stopped())
    return failed(fatal(inContext(Win32Code(rb), opOpen, role, 0, spelling)))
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
  # ReadFile and WriteFile take the length as a DWORD, so one call can move
  # at most 0xFFFFFFFF bytes; the largest multiple of the unit within that.
  let f = Win32File(fh: move owner)
  f.init(OpenInfo(
    role: role, spelling: spelling, kind: ekFile,
    geo: Geometry(length: some(size), unit: unit,
                  maxTransfer: int(0xFFFFFFFF'u32 div uint32(unit)) * unit),
    caps: if role == rSrc: {cRead} else: {cRead, cWrite, cResize},
    identity: hi.identity, mode: hi.mode, attrs: hi.attrs,
    buffered: buffered, bufferedWhy: bufferedWhy,
    created: madeBefore or plan.createDisposition == CREATE_NEW))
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
    e.op = opOpen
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
      return failed(refused(spelling, "the file's identity could not be read, so " &
                                      "it cannot be checked on the buffered reopen"))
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
  of ofRefused: err(Setback(created: made, kind: sbRefused, text: failure.text))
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
    return err(Setback(kind: sbRefused, text: refused(spelling, plan.error).text))
  openPlanned(path, spelling, plan.get, opts, hooks, stop)

method setEof*(e: Win32File; n: int64): Result[void, WinddError] =
  var info = FileEndOfFileInfo(endOfFile: n)
  if setFileInformationByHandle(borrow(e.fh), FileEndOfFileInfoClass, addr info,
                                DWORD(sizeof info)) == 0:
    return VoidResult.err(inContext(lastError(), opSetEof, e.role, n, e.spelling))
  VoidResult.ok()

method flush*(e: Win32File): Result[void, WinddError] =
  if flushFileBuffers(borrow(e.fh)) == 0:
    return VoidResult.err(inContext(lastError(), opFlush, e.role, 0, e.spelling))
  VoidResult.ok()
