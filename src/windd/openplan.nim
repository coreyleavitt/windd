## The decision of how a file endpoint is opened, apart from opening it
## (RFC-0001 Endpoints, "Opening"). Pure: no handle, no path, so the whole
## matrix (role x conv= disposition x what the probe saw) is a table test.
## win32file executes the plan.

import std/[options, strutils]
import vendor/results
import endpoint, errors, probetypes, win32

type
  TargetDisposition* = enum
    tdAlways      ## the default and conv=notrunc
    tdCreateNew   ## conv=excl: an existing target fails
    tdExisting    ## conv=nocreat: an absent target fails

  PinKind* = enum
    pkAbsent        ## the probe found nothing at the leaf
    pkIdentified    ## the probe found a file and read its identity
    pkUnidentified  ## the probe found a file and could not read its identity

  TargetPin* = object
    ## What the probe saw of a target, narrowed to what the open can use.
    case seen*: PinKind
    of pkAbsent, pkUnidentified: discard
    of pkIdentified:
      id*: FileIdentity    ## the file the open must turn out to be

  OpenPlan* = object
    role*: Role
    access*, share*: uint32
    createDisposition*: uint32
    flags*: uint32
      ## The flags independent of buffering and write-through, which the open
      ## adds. FILE_FLAG_OPEN_REPARSE_POINT is set for every creating target
      ## open: CREATE_NEW through a dangling link would create the link's
      ## target, so the name itself must collide instead.
    expect*: Option[FileIdentity]
      ## The identity the opened handle must have; none for a source and for a
      ## target the probe saw absent.
    absentMeansChanged*: bool
      ## The open of a pinned file: a leaf that is not found has been removed.
    existsMeansChanged*: bool
      ## The creating open of a target the probe saw absent: a leaf that is
      ## there now has appeared (a link at it is told apart by the opener).
    openedMeansChanged*: bool
      ## OPEN_EXISTING of a target the probe saw absent: a handle at all
      ## means the leaf has appeared.

proc identityUnreadable*(why: string): WinddError =
  ## A file whose identity cannot be read cannot be checked to be the file the
  ## probe saw. Nothing changed, so it is a refusal and not "target changed"
  ## (exit 1, nothing was written). The caller stamps the endpoint.
  WinddError(kind: ekTargetRefused, op: opOpen, role: rDst, msg: why)

const targetNoIdentity = "the probe could not read the file's identity, " &
                         "so it cannot be checked to be the file the probe saw"

proc streamBase*(path: string): Option[string] =
  ## For a path whose last component names a stream (`dir\f:s`), the path of
  ## the file that holds it (`dir\f`); none for an ordinary path. The drive's
  ## colon is never in the last component of the prefixed paths this is given.
  let lead = max(path.rfind('\\'), path.rfind('/'))
  let colon = path.find(':', lead + 1)
  if colon <= lead + 1: none(string)          # no colon, or a leaf that starts with one
  else: some(path[0 ..< colon])

proc targetPin*(p: Probed): TargetPin =
  ## What the probe saw of a file target (kind okFile or okAbsent; admission
  ## has refused every other kind). Total: whether a file that could not be
  ## identified may be opened is the plan's decision, which knows the
  ## disposition.
  case p.kind
  of okAbsent: TargetPin(seen: pkAbsent)
  of okFile:
    if p.id.isSome: TargetPin(seen: pkIdentified, id: p.id.get)
    else: TargetPin(seen: pkUnidentified)
  else:
    raiseAssert "a file target is probed as a file or absent"

const baseFlags = FILE_ATTRIBUTE_NORMAL or FILE_FLAG_OVERLAPPED

proc sourcePlan*(): OpenPlan =
  OpenPlan(role: rSrc, access: GENERIC_READ,
           share: FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE,
           createDisposition: OPEN_EXISTING, flags: baseFlags)

proc targetPlan*(disposition: TargetDisposition; pin: TargetPin
                ): Result[OpenPlan, WinddError] =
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
    return err(identityUnreadable(targetNoIdentity))
  let create = case disposition
    of tdAlways: pin.seen == pkAbsent
    of tdCreateNew: true
    of tdExisting: false
  var plan = OpenPlan(role: rDst, access: GENERIC_READ or GENERIC_WRITE,
                      share: FILE_SHARE_READ,
                      createDisposition: if create: CREATE_NEW else: OPEN_EXISTING,
                      flags: baseFlags or (if create: FILE_FLAG_OPEN_REPARSE_POINT
                                           else: 0'u32))
  case pin.seen
  of pkIdentified:
    # A creating open (conv=excl) adopts nothing: it makes the file or collides
    # with one, so there is no probed file for the handle to turn out to be. (A
    # pin here would call a file this very open created "target changed" when
    # the probed one was deleted in between, and leave it behind empty.)
    if not create:
      plan.expect = some(pin.id)
      plan.absentMeansChanged = true
  of pkUnidentified:
    discard         # conv=excl only: nothing to compare, nothing to adopt
  of pkAbsent:
    plan.existsMeansChanged = create
    plan.openedMeansChanged = not create
  ok(plan)
