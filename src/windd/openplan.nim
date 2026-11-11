## The decision of how a file endpoint is opened, apart from opening it
## (RFC-0001 Endpoints, "Opening"). Pure: no handle, so the whole matrix (role x
## conv= disposition x what the probe saw) is a table test, and so is the open
## itself: `next` says what to ask, in what order, and what the answers mean.
## win32file makes the calls.

include "warnings.inc"
include "strict.inc"

import std/[options, strutils]
import vendor/results
import errors, guard, identity, inventory, openinfo, plan, probetypes, refusal, win32types

{.push raises: [], tags: [], noSideEffect.}

type
  ExpectKind* = enum
    exNothing       ## a source, or conv=excl of a probed file: nothing to hold it to
    exPinned        ## OPEN_EXISTING of a probed file: a leaf not found has been
                    ## removed, and the handle must turn out to be that very file
    exNoLeaf        ## CREATE_NEW where the probe saw nothing: a leaf there now has
                    ## appeared (a link at it is told apart by the reprobe)
    exLeafAppeared  ## OPEN_EXISTING where the probe saw nothing: any handle is a
                    ## leaf that has appeared

  Expect* = object
    case kind*: ExpectKind
    of exNothing, exNoLeaf, exLeafAppeared: discard
    of exPinned:
      id*: FileIdentity

  OpenPlan* = object
    role*: Role
    access*: Access
    share*: ShareMode
    createDisposition*: Disposition
    flags*: OpenFlags
      ## The flags independent of buffering and write-through, which `openFlags`
      ## adds. FILE_FLAG_OPEN_REPARSE_POINT is set for every creating target
      ## open: CREATE_NEW through a dangling link would create the link's
      ## target, so the name itself must collide instead.
    writeThrough*: bool    ## oflag=sync/dsync
    expect*: Expect

  NeedKind* = enum
    nBaseAttrs    ## the attributes of the file that holds a named stream
    nOpen         ## CreateFileW, or the hook that refuses it
    nLeafAttrs    ## the attributes of the leaf itself
    nReprobe      ## the probe again: a dangling link, or a leaf that appeared?

  LeafAsk* = object
    ## The failure of an open whose leaf is looked at, held whole: the one value
    ## the ask carries and `afterLeaf` reads back, so the cause and whether the
    ## open ran cannot come from two different opens.
    cause*: Cause
    attempted*: bool       ## whether that open really ran

  Need* = object
    ## What the open asks of the filesystem next. An ask carries what its answer
    ## is read with, so no answer exists before the one it depends on.
    case kind*: NeedKind
    of nBaseAttrs:
      file*: string          ## the file that holds the stream, whose attributes are wanted
    of nOpen, nReprobe: discard
    of nLeafAttrs:
      leaf*: LeafAsk         ## the failure of the open this is asked after

  OpenOutcome* = object
    case succeeded*: bool
    of true: discard
    of false:
      cause*: Cause
        ## Read once where the call failed, with the system's text; the verdict
        ## and the error it becomes carry this one, not a code to look up again.
      attempted*: bool
        ## CreateFileW really ran. False for a `refuseOpen` hook, whose code says
        ## nothing about the leaf: the seam's `.swap.` and `.nobuf.` path relies
        ## on that for which open reports a change.

  VerdictKind* = enum
    vAccept
    vChanged        ## not what the probe saw
    vDangling       ## the leaf the probe saw absent is a link to nothing
    vStreamOnLink   ## a new stream named through a link
    vReadOnly       ## access denied on a read-only target: a phOpen failure, not a target refusal
    vFailed         ## the open's own failure

  Verdict* = object
    case kind*: VerdictKind
    of vAccept, vChanged, vDangling, vStreamOnLink, vReadOnly: discard
    of vFailed:
      cause*: Cause

  StepKind* = enum sNeed, sVerdict

  Step* = object
    case kind*: StepKind
    of sNeed: need*: Need
    of sVerdict: verdict*: Verdict

func streamBase*(path: string): Option[string] =
  ## For a path whose last component names a stream (`dir\f:s`), the path of
  ## the file that holds it (`dir\f`); none for an ordinary path. The drive's
  ## colon is never in the last component of the prefixed paths this is given.
  let lead = max(path.rfind('\\'), path.rfind('/'))
  let colon = path.find(':', lead + 1)
  if colon <= lead + 1: none(string)          # no colon, or a leaf that starts with one
  else: some(path[0 ..< colon])

const baseFlags = FILE_ATTRIBUTE_NORMAL or FILE_FLAG_OVERLAPPED

func sourcePlan*(): OpenPlan =
  OpenPlan(role: rSrc, access: GENERIC_READ,
           share: FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE,
           createDisposition: OPEN_EXISTING, flags: baseFlags)

type
  WriteTarget = object
    ## What a confirmation was for, as its clearance's kind says: the disk by
    ## number, and for a volume also its GUID path. One place; `disk` and
    ## `volume` below read it.
    disk: int
    case kind: ClearanceKind
    of ckDisk: discard
    of ckVolume: guidPath: string

  DevicePlanFields = object
    plan: OpenPlan
    target: Option[WriteTarget]   ## none for a read

  DevicePlanBody = distinct DevicePlanFields
    ## Behind a distinct type, as guard.nim's Cleared: the compiler holds a
    ## distinct field as one `requiresInit` must see initialized, a plain object
    ## field it does not.

type DevicePlan* {.requiresInit.} = object
  ## The open plan of a device, the only plan win32device opens. `requiresInit`
  ## and the private body mean a DevicePlan is made by `devicePlan` and
  ## `deviceWritePlan` here and nowhere else, and the second takes a
  ## `Confirmed`. So the one device open with GENERIC_WRITE comes from a
  ## confirmation. The claim is about the device open plan: an `OpenPlan` is a
  ## plain value (a file target's is built freely), and `Endpoint.init` is
  ## exported.
  body: DevicePlanBody

func plan*(d: DevicePlan): lent OpenPlan = DevicePlanFields(d.body).plan

func disk*(d: DevicePlan): Option[int] =
  ## The disk the confirmation was for; none for a read.
  let t = DevicePlanFields(d.body).target
  if t.isSome: some(t.get.disk) else: none(int)

func volume*(d: DevicePlan): Option[string] =
  ## The GUID path (`\\?\Volume{G}\`) of the volume the confirmation was for
  ## (RFC-0002 s13a): the write opens that volume, on `disk`, and locks it on
  ## the handle it writes through. None for a disk target or a read.
  let t = DevicePlanFields(d.body).target
  if t.isNone: return none(string)
  let w = t.get
  case w.kind
  of ckVolume: some(w.guidPath)
  of ckDisk: none(string)

func devicePlan*(): DevicePlan =
  ## A disk, volume or CD-ROM read as a source: shares read and write, not
  ## delete, as a device has no name to remove. The device is never buffered, so
  ## its caller asks `openFlags` with buffered = false.
  DevicePlan(body: DevicePlanBody(DevicePlanFields(plan: OpenPlan(role: rSrc, access: GENERIC_READ,
    share: FILE_SHARE_READ or FILE_SHARE_WRITE,
    createDisposition: OPEN_EXISTING, flags: baseFlags))))

func deviceWritePlan*(c: Confirmed; writeThrough = false): DevicePlan =
  ## A confirmed disk, or one confirmed volume of it, opened for write with read
  ## and write access. A disk is shared for read only: the volume stack holds no
  ## file objects on PhysicalDriveN, so the open succeeds while volumes are
  ## mounted, and on a disk with no volumes the sharing violation is what keeps
  ## a second writer out. A volume is shared for read and write (RFC-0002 s14,
  ## host run 1): while the file system has files open on it, an open that
  ## excludes writers fails with a sharing violation before the lock is ever
  ## tried; the exclusion of a volume target is FSCTL_LOCK_VOLUME on this very
  ## handle (devicewrite step 4, before the copy), which a lock that never
  ## succeeds leaves with nothing written. The volume arm (s13a) names the
  ## volume by its GUID path, the identity the clearance holds, not by the
  ## letter the user typed, which can move. No write-through is forced;
  ## `writeThrough` is the user's oflag=sync, which the caller that read the
  ## flags passes in.
  let c0 = c.clearance
  let target = case c0.kind
    of ckVolume: WriteTarget(disk: c0.disk.number, kind: ckVolume, guidPath: c0.member.guidPath)
    of ckDisk: WriteTarget(disk: c0.disk.number, kind: ckDisk)
  let share = case c0.kind
    of ckVolume: FILE_SHARE_READ or FILE_SHARE_WRITE
    of ckDisk: FILE_SHARE_READ
  DevicePlan(body: DevicePlanBody(DevicePlanFields(
    plan: OpenPlan(role: rDst, access: GENERIC_READ or GENERIC_WRITE,
                   share: share, createDisposition: OPEN_EXISTING,
                   flags: baseFlags, writeThrough: writeThrough),
    target: some(target))))

func probePlan*(role: Role): OpenPlan =
  ## The classifying open: no access, so it cannot write; backup semantics, so a
  ## directory opens; shared with everyone. No overlapped and no attribute word:
  ## it issues no transfer, and its caller asks `openFlags` with buffered = true,
  ## which adds nothing.
  OpenPlan(role: role, access: NO_ACCESS,
           share: FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE,
           createDisposition: OPEN_EXISTING, flags: FILE_FLAG_BACKUP_SEMANTICS)

func writePlan(create: bool; expect: Expect; writeThrough: bool): OpenPlan =
  OpenPlan(role: rDst, access: GENERIC_READ or GENERIC_WRITE,
           share: FILE_SHARE_READ,
           createDisposition: if create: CREATE_NEW else: OPEN_EXISTING,
           flags: baseFlags or (if create: FILE_FLAG_OPEN_REPARSE_POINT else: NO_FLAGS),
           writeThrough: writeThrough, expect: expect)

func targetPlan*(disposition: TargetDisposition; pin: TargetPin;
                 writeThrough: bool): Result[OpenPlan, Why] =
  ## The plan, or the reason windd refuses this target. Nothing changed, so
  ## the refusal of an unidentified file is not "target changed".
  ## A target is never truncated and is opened as the probe saw it: absent
  ## means created (CREATE_NEW, so anything that has appeared since is
  ## refused, not adopted), a file means opened as it is (OPEN_EXISTING, so a
  ## deletion since is refused, not undone, and the handle must be that very
  ## file). `disposition` only adds conv=excl and conv=nocreat to that.
  ## A file the probe could not identify cannot be checked to be the file it
  ## saw, so every open that would adopt it is refused; conv=excl never adopts
  ## (CREATE_NEW collides with the file, which is the RFC's exit 2), so it
  ## needs no identity.
  if pin.seen == pkUnidentified and disposition != tdCreateNew:
    return err(Why(kind: wIdentityUnreadable))
  let create = case disposition
    of tdAlways: pin.seen == pkAbsent
    of tdCreateNew: true
    of tdExisting: false
  let expect = case pin.seen
    of pkIdentified:
      # A creating open (conv=excl) adopts nothing: it makes the file or collides
      # with one, so there is no probed file for the handle to turn out to be. (A
      # pin here would call a file this very open created "target changed" when
      # the probed one was deleted in between, and leave it behind empty.)
      if create: Expect(kind: exNothing) else: Expect(kind: exPinned, id: pin.id)
    of pkUnidentified:
      Expect(kind: exNothing)       # conv=excl only: nothing to compare, nothing to adopt
    of pkAbsent:
      if create: Expect(kind: exNoLeaf) else: Expect(kind: exLeafAppeared)
  ok(writePlan(create, expect, writeThrough))

func reopenPinned*(plan: OpenPlan; id: FileIdentity): OpenPlan =
  ## The buffered reopen after the open-time probe was refused: the file as it
  ## now is, whatever disposition asked for, held to the handle this run opened.
  writePlan(false, Expect(kind: exPinned, id: id), plan.writeThrough)

func openFlags*(plan: OpenPlan; buffered: bool): OpenFlags =
  plan.flags or (if buffered: NO_FLAGS else: FILE_FLAG_NO_BUFFERING) or
    (if plan.writeThrough: FILE_FLAG_WRITE_THROUGH else: NO_FLAGS)

func opened*(): OpenOutcome = OpenOutcome(succeeded: true)

func failed*(cause: Cause; attempted: bool): OpenOutcome =
  OpenOutcome(succeeded: false, cause: cause, attempted: attempted)

const noAttributes = 0xFFFFFFFF'u32   ## GetFileAttributesW: nothing answers at that name

func has(attrs, bit: uint32): bool =
  attrs != noAttributes and (attrs and bit) != 0

func asks(n: Need): Step = Step(kind: sNeed, need: n)

func says(k: range[vAccept .. vReadOnly]): Step =
  Step(kind: sVerdict, verdict: Verdict(kind: k))

func start*(plan: OpenPlan; path: string): Step =
  ## The open's first ask. The open is a chain: `start`, then each answer's
  ## function (`afterBase`, `afterOpen`, `afterLeaf`, `afterReprobe`) gives the
  ## next ask or the verdict, so the decisions and their order are all here and
  ## win32file only makes the calls, each at most once.
  ## Which answer function reads which ask is the driver's exhaustive `case` over
  ## `Need.kind` (the compiler holds that every ask is answered, not which
  ## function answers it); the state an answer needs is carried by the ask itself.
  ## A new stream named through a link (`of=link:s`): the creating open does not
  ## follow a reparse point at the leaf, so it would make the stream on the link
  ## object itself, where an existing `link:s` is followed to the file the link
  ## names. Asked about, and refused, before anything is created.
  if plan.expect.kind == exNoLeaf:
    let holder = streamBase(path)
    if holder.isSome: return asks(Need(kind: nBaseAttrs, file: holder.get))
  asks(Need(kind: nOpen))

func afterBase*(attrs: uint32): Step =
  ## The attributes of the file that holds the stream: a link there refuses.
  if attrs.has(FILE_ATTRIBUTE_REPARSE_POINT): says(vStreamOnLink)
  else: asks(Need(kind: nOpen))

func failedStep(cause: Cause): Step =
  Step(kind: sVerdict, verdict: Verdict(kind: vFailed, cause: cause))

func afterOpen*(plan: OpenPlan; outcome: OpenOutcome): Step =
  ## What the open's outcome means: a handle is accepted at once (its checks come
  ## after), a failure may need the leaf looked at.
  case outcome.succeeded
  of true: says(vAccept)
  of false:
    let cause = outcome.cause
    if outcome.attempted:
      case plan.expect.kind
      of exNoLeaf:
        # Whatever code a leaf that was absent at the probe and is not now gives
        # (a directory or junction refuses a create with access denied, a file or
        # a symlink with "exists"), its being there is the answer.
        return asks(Need(kind: nLeafAttrs, leaf: LeafAsk(cause: cause, attempted: true)))
      of exPinned:
        if cause.isWin32(errFileNotFound) or cause.isWin32(errPathNotFound):
          return says(vChanged)
      of exNothing, exLeafAppeared: discard
    if plan.role == rDst and cause.isWin32(errAccessDenied):
      # Say what is wrong rather than "access denied", which suggests elevation.
      return asks(Need(kind: nLeafAttrs, leaf: LeafAsk(cause: cause, attempted: outcome.attempted)))
    failedStep(cause)

func afterLeaf*(plan: OpenPlan; ask: LeafAsk; attrs: uint32): Step =
  ## The leaf's attributes, read once, for the failure of the open the ask
  ## carries.
  let cause = ask.cause
  if ask.attempted and plan.expect.kind == exNoLeaf and
     (cause.isWin32(errFileExists) or cause.isWin32(errAlreadyExists) or attrs != noAttributes):
    # A link the probe followed to nothing is not a leaf that appeared.
    if attrs.has(FILE_ATTRIBUTE_REPARSE_POINT): return asks(Need(kind: nReprobe))
    return says(vChanged)
  if plan.role == rDst and cause.isWin32(errAccessDenied) and attrs.has(FILE_ATTRIBUTE_READONLY):
    return says(vReadOnly)
  failedStep(cause)

func afterReprobe*(kind: ObjectKind): Verdict =
  ## A link at the leaf: one that leads to nothing is dangling, any other
  ## answer is a leaf that appeared.
  if kind == obAbsent: Verdict(kind: vDangling) else: Verdict(kind: vChanged)

func afterInfo*(plan: OpenPlan; identity: Identity): Verdict =
  ## The checks on a handle, once it is known to be a file and its information
  ## has been read (those failures come first).
  case plan.expect.kind
  of exNothing, exNoLeaf: Verdict(kind: vAccept)
  of exLeafAppeared: Verdict(kind: vChanged)   # opened at all: it has appeared since
  of exPinned:
    # "The very file the probe saw": sameFile, not exact equality. The probe and
    # the handle are two opens of one path, but a provider may answer the
    # identity query differently for them (FileIdInfo for one, the 64-bit index
    # for the other); sameFile is exact for ids of one source and compares only
    # what both sources can say across sources, and it includes the stream. The
    # handle follows links, so this is also what sees a symlink or junction
    # swapped in at the leaf.
    case identity.kind
    of idKnown:
      if sameFile(identity.file, plan.expect.id): Verdict(kind: vAccept)
      else: Verdict(kind: vChanged)
    of idNotApplicable, idUnverifiable: Verdict(kind: vChanged)

func sizeCheck*(c: Clearance; req: PlanRequest; src: EndpointInfo): Result[void, Refusal] =
  ## The refusal `plan` will make at session step 3, asked before the prompt
  ## (RFC-0002 Phase order: nobody types a token for a copy that is then
  ## refused). It is `plan` itself, over the target as the clearance knows it:
  ## the volume's extent length for a volume target, else the pinned disk size,
  ## at the disk's logical sector (512 when it did not say, which can only
  ## under-refuse). A source of unknown length (a stream) is not checked here:
  ## ok, and step 3 stays the check, and the backstop for a target that changed.
  if src.geo.length.kind != bkBytes: return ok()
  let size = case c.kind
             of ckVolume: c.extent.len
             of ckDisk: c.pin.size
  let unit = if c.disk.logicalSector.isSome: c.disk.logicalSector.get else: Unit(512)
  let dst = EndpointInfo(geo: Geometry(length: knownExtent(size), unit: unit,
                                       maxTransfer: TransferLimit(kind: bkOpen)),
                         caps: {cRead, cWrite})
  let planned = plan(req, src, dst)
  if planned.isErr: return err(planned.error)
  ok()
