## The elevation verdict: whether a run proceeds, must relaunch elevated, or is
## denied, decided from what the host answered. Pure: the token query, the
## session facts and the probes are the host's; this module only decides.

include "warnings.inc"
include "strict.inc"

import vendor/results
import role

{.push raises: [], tags: [], noSideEffect.}

type
  TokenState* = enum
    tkElevated
    tkLimited
    tkUnknown   ## the token query failed; proceeds as before the query existed
  Session* = enum
    seInteractive
    seNoConsole
    seNoDesktop
  Standing* = object
    ## What the host answers about this run.
    token*: TokenState
    session*: Session
    stdinConsole*: bool
    stderrConsole*: bool    ## stderr is a console: where the pre-launch notice goes
  ElevatePolicy* = enum
    epAsk
    epDeny      ## --no-elevate
  RunOrigin* = enum
    orUser
    orRelaunched
  Denied* = enum
    dnySwitch
    dnyNoConsole
    dnyNoDesktop
    dnyRelaunched
  SideNeed* = object
    device*, probeDenied*, opens*: bool
  ElevationKind* = enum
    evProceed
    evRelaunch
    evDenied
  ElevationVerdict* = object
    case kind*: ElevationKind
    of evProceed, evRelaunch: discard
    of evDenied:
      about*: Role
      why*: Denied

func elevatedOf*(t: TokenState): bool =
  ## The bool the list and inventory consumers keep taking; an unknown token is
  ## taken as elevated.
  t != tkLimited

func sessionOf*(stdinCon, stderrCon: bool; sessionId: uint32;
                winstaVisible: bool): Session =
  ## No console stream: no console. Else session 0 or an invisible window
  ## station: no desktop. A console stream implies a console.
  if not (stdinCon or stderrCon): seNoConsole
  elif sessionId == 0 or not winstaVisible: seNoDesktop
  else: seInteractive

func needs*(token: TokenState; src, dst: SideNeed): set[Role] =
  ## The sides that need administrator rights. A device target always does; a
  ## device source does when its probe was denied or it does not open.
  var res: set[Role] = {}
  if token != tkLimited: return res
  if dst.device: res.incl rDst
  if src.device and (src.probeDenied or not src.opens): res.incl rSrc
  res

func recourse*(origin: RunOrigin; policy: ElevatePolicy;
               session: Session): Result[void, Denied] =
  ## Whether this run may ask for elevation at all.
  if origin == orRelaunched: return err(dnyRelaunched)
  if policy == epDeny: return err(dnySwitch)
  case session
  of seNoConsole: err(dnyNoConsole)
  of seNoDesktop: err(dnyNoDesktop)
  of seInteractive: ok()

func aboutOf*(needs: set[Role]): Role =
  ## The side a denial is about: the target when it needs administrator rights,
  ## else the source.
  if rDst in needs: rDst else: rSrc

func elevation*(needs: set[Role]; token: TokenState;
                recourse: Result[void, Denied]): ElevationVerdict =
  ## Rows tried in order: an elevated or unknown token, or nothing needed,
  ## proceeds; else the recourse denies or the run relaunches.
  if token != tkLimited or needs == {}:
    return ElevationVerdict(kind: evProceed)
  if recourse.isErr:
    return ElevationVerdict(kind: evDenied, about: aboutOf(needs), why: recourse.error)
  ElevationVerdict(kind: evRelaunch)

func relaunchable*(token: TokenState; origin: RunOrigin; policy: ElevatePolicy;
                   session: Session): bool =
  ## What cli knows before the first probe: a relaunch is possible at all.
  token == tkLimited and recourse(origin, policy, session).isOk
