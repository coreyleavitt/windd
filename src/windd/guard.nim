## The guard (RFC-0002 s2a): one pure decision over the target's inventory row,
## the probe's pin, where the run's handles live, the system facts and the
## flags. `verdict` is the classification `windd list`'s GUARD column and the
## guard share, so the column and the refusal cannot drift; `guard` adds the pin
## compare and the source places and mints the `Clearance` a device write plan
## needs. Pure: nothing here opens a handle.
##
## It fails closed: a fact that was not read refuses every disk it could be
## about. An unread descriptor, attributes or partition table refuses the disk;
## an unread volume device, or an unmapped volume that could still be on a disk,
## refuses every disk; an unread system volume, pagefile list, dump or VHD host
## fact refuses every disk; an unread boot partition refuses the system
## volume's disk. The priority is `GuardKind`'s order: the verdict is the first
## member that fires.

include "warnings.inc"
include "strict.inc"

import std/[options, strutils]
import vendor/results
import devdesc, inventory, openinfo, operands, probetypes, refusal, sysfacts

{.push raises: [], tags: [], noSideEffect.}

type
  GuardFlags* = object
    allowFixed*: bool   ## --allow-fixed: a fixed disk may be written (decision d1)

  ClearanceBody = object
    ## What a clearance holds: the row, the pin the probe read (which the write
    ## session compares with the write handle's) and the volumes a write locks.
    disk: DiskInfo
    pin: DiskPin
    volumes: VolumeSet

  Cleared = distinct ClearanceBody
    ## The body behind a distinct type. The compiler holds a field of a distinct
    ## type as one `requiresInit` must see initialized; it does not hold a plain
    ## object field whose type carries a case object (DiskPin's identity), and a
    ## `requiresInit` object mixing the two kinds cannot sit in a `Result`'s err
    ## branch (Nim 2.2.10). One distinct field keeps the type mintable here only.

  HostKind = range[gkSystem .. gkHost]

type Clearance* {.requiresInit.} = object
  ## A target the guard cleared. The field is private and the type is
  ## `requiresInit`, so a clearance is minted by `mint` here and nowhere else
  ## (a default one does not compile; rules.list's init row holds it); it is
  ## read through the accessors below. Declared on its own line, as that row reads it.
  body: Cleared

static:
  # The first GuardKind members are one per SystemRole, in its order, so a role's
  # kind is `GuardKind(ord(role))` and the words agree.
  for r in SystemRole:
    doAssert guardWord[GuardKind(ord(r))] == $r, "GuardKind and SystemRole have drifted apart"

func mint(disk: DiskInfo; pin: DiskPin; volumes: VolumeSet): Clearance =
  ## The one constructor; private. The rules.list init row's positive control.
  Clearance(body: Cleared(ClearanceBody(disk: disk, pin: pin, volumes: volumes)))

func disk*(c: Clearance): lent DiskInfo = ClearanceBody(c.body).disk
func pin*(c: Clearance): DiskPin = ClearanceBody(c.body).pin
func volumes*(c: Clearance): lent VolumeSet = ClearanceBody(c.body).volumes

func hostsDevice(t: DiskInfo; device: string): bool =
  ## Whether a volume of `t` is `device` (object names compare without case; an
  ## unread device matches nothing).
  if device.len == 0: return false
  for v in t.volumes:
    if v.device.len > 0 and cmpIgnoreCase(v.device, device) == 0: return true
  false

func hostsOf(t: DiskInfo; sys: SystemFacts): set[SystemRole] =
  ## The roles whose (read) volume lives on `t`.
  result = {}
  if sys.system.isSome and hostsDevice(t, sys.system.get): result.incl srSystem
  if sys.boot.isSome and hostsDevice(t, sys.boot.get): result.incl srBoot
  if sys.pagefiles.isSome:
    for p in sys.pagefiles.get:
      if hostsDevice(t, p): result.incl srPagefile
  if sys.dump.isSome and sys.dump.get.isSome and hostsDevice(t, sys.dump.get.get):
    result.incl srDump
  if sys.host.isSome and sys.host.get.isSome and hostsDevice(t, sys.host.get.get):
    result.incl srHost

func unreadOf(t: DiskInfo; unmapped: openArray[VolumeInfo]; sys: SystemFacts): Option[Unread] =
  ## What was not read that decides `t`: the disk's own facts, then its volumes
  ## (and any unmapped volume that could be on it), then the system's, in role
  ## order. None when everything that decides the disk was read.
  if t.problem.len > 0 or t.pin.isNone or t.attrs.isNone or t.pool.isNone:
    return some(Unread(kind: ukDisk))
  for v in t.volumes:
    if v.device.len == 0 or v.problem.len > 0: return some(Unread(kind: ukVolume))
  for v in unmapped:
    if unmappedUnread(v): return some(Unread(kind: ukVolume))
  if sys.system.isNone: return some(Unread(kind: ukFact, role: srSystem))
  if sys.boot.isNone and hostsDevice(t, sys.system.get):
    return some(Unread(kind: ukFact, role: srBoot))
  if sys.pagefiles.isNone: return some(Unread(kind: ukFact, role: srPagefile))
  if sys.dump.isNone: return some(Unread(kind: ukFact, role: srDump))
  if sys.host.isNone: return some(Unread(kind: ukFact, role: srHost))
  none(Unread)

func fixedPasses(t: DiskInfo; flags: GuardFlags): bool =
  ## d1: removable media, USB and SD pass; every other bus is fixed and needs
  ## --allow-fixed.
  t.removable or t.bus in {btUsb, btSd} or flags.allowFixed

func verdict*(t: DiskInfo; unmapped: openArray[VolumeInfo]; sys: SystemFacts;
              flags: GuardFlags): GuardVerdict =
  ## The classification of `t`: the first `GuardKind` that fires, in the RFC's
  ## order (system, boot, pagefile, dump, host; unread; pool; spanned;
  ## read-only; offline; fixed; ok). `windd list` calls it with default flags.
  let hosts = hostsOf(t, sys)
  for r in SystemRole:
    if r in hosts:
      let k = HostKind(GuardKind(ord(r)))
      return GuardVerdict(kind: k, hosts: hosts)
  let u = unreadOf(t, unmapped, sys)
  if u.isSome: return GuardVerdict(kind: gkUnread, unread: u.get)
  if t.pool.isSome and t.pool.get != pkNone: return GuardVerdict(kind: gkPool)
  for v in t.volumes:
    if spansOtherDisks(v, t.number): return GuardVerdict(kind: gkSpanned)
  if t.attrs.isSome:
    if t.attrs.get.readOnly: return GuardVerdict(kind: gkReadOnly)
    if t.attrs.get.offline: return GuardVerdict(kind: gkOffline)
  if not fixedPasses(t, flags): return GuardVerdict(kind: gkFixed)
  GuardVerdict(kind: gkOk)

func refused(why: Why): Result[Clearance, Refusal] = err(aboutSide(why, rDst))

func guard*(t: DiskInfo; unmapped: openArray[VolumeInfo]; probe: DiskPin; src: SourcePlace;
            sys: SystemFacts; flags: GuardFlags): Result[Clearance, Refusal] =
  ## The one decision before a device write: refused, in this order, when the
  ## probe's pin is not the row's (`wTargetChanged`), when a handle of the run
  ## lives on the target (`wSourceOnTarget`), when a place was not read
  ## (unread), then by `verdict`. A row with no pin falls through to the
  ## verdict, which refuses it as unread. The clearance carries the probe's pin.
  if t.pin.isSome and t.pin.get != probe: return refused(Why(kind: wTargetChanged))
  let vs = volumeSet(t, unmapped)
  if vs.isOk:
    let hit = sourceOnTarget(src, vs.get)
    if hit.isSome: return refused(Why(kind: wSourceOnTarget, what: hit.get))
  for w in What:
    if src[w].kind == spUnread:
      return refused(Why(kind: wGuard, guard: GuardVerdict(kind: gkUnread,
                                                          unread: Unread(kind: ukPlace, what: w))))
  let v = verdict(t, unmapped, sys, flags)
  if v.kind != gkOk: return refused(Why(kind: wGuard, guard: v))
  # The verdict fires on every reason volumeSet refuses, so this is never taken;
  # it is kept so a drift between the two fails closed.
  if vs.isErr: return err(vs.error)
  ok(mint(t, probe, vs.get))

# ---- the probed target (RFC-0002 s9c) --------------------------------------------

func targetRow*(probed: Probed; disks: openArray[DiskInfo]): DiskInfo =
  ## The inventory row the target's probe names: the disk whose number is the
  ## probe's, when the probe's device number is a whole disk's (`isWholeDisk`: a
  ## volume answers with its disk's number too, and must never be taken for the
  ## disk). A probe with no device number, one that is not a whole disk's, or one
  ## whose number has no row is an unread row: a `DiskInfo` with nothing read
  ## and a `problem`, which `verdict` refuses (`ukDisk`). A joined row whose
  ## probe read no pin has its pin cleared, so the guard refuses it as unread
  ## rather than comparing a pin nobody read.
  if probed.deviceNumber.isNone:
    return DiskInfo(problem: "the target's device number was not read")
  let dn = probed.deviceNumber.get
  if not isWholeDisk(dn):
    return DiskInfo(number: int(dn.deviceNumber),
                    problem: "the target is not a whole disk")
  let n = int(dn.deviceNumber)
  for d in disks:
    if d.number == n:
      result = d
      if probed.pin.isNone: result.pin = none(DiskPin)
      return
  DiskInfo(number: n, problem: "disk " & $n & " is not in the inventory")

func guardTarget*(probed: Probed; disks: openArray[DiskInfo]; unmapped: openArray[VolumeInfo];
                  src: SourcePlace; sys: SystemFacts; flags: GuardFlags
                  ): Result[Clearance, Refusal] =
  ## The guard over the target as the probe read it: `targetRow`, then `guard`
  ## with the probe's pin. A probe with no pin reaches `guard` with a row whose
  ## pin is cleared, so the pin it is given is never compared and no clearance
  ## is minted; it is refused as unread.
  guard(targetRow(probed, disks), unmapped, probed.pin.get(DiskPin()), src, sys, flags)

# ---- confirmation (RFC-0002 s5) -------------------------------------------------

type
  ConfirmHow* = enum
    chYes     ## --yes
    chTyped   ## the user typed the token

  ConfirmedBody = object
    c: Clearance
    how: ConfirmHow

  Confirmed0 = distinct ConfirmedBody
    ## The body behind a distinct type, for the reason `Cleared` is one: a
    ## `requiresInit` object whose fields mix kinds cannot sit in a `Result`.

type Confirmed* {.requiresInit.} = object
  ## A clearance the user confirmed (or waived with --yes). Minted by `answer`
  ## here and nowhere else; the device write plan takes one.
  body: Confirmed0

func mintConfirmed(c: Clearance; how: ConfirmHow): Confirmed =
  ## The one constructor of a Confirmed; private. The rules.list init row's positive control.
  Confirmed(body: Confirmed0(ConfirmedBody(c: c, how: how)))

func clearance*(x: Confirmed): lent Clearance = ConfirmedBody(x.body).c
func how*(x: Confirmed): ConfirmHow = ConfirmedBody(x.body).how

const tokenLen = 4

func token*(c: Clearance): string =
  ## What the user types: the last four characters of the SERIAL cell as
  ## `windd list` prints it (all of it when shorter), or the SIZE cell when the
  ## serial is unread ("-"). Cut from the unclipped cell `render` itself uses,
  ## so a narrow table that clips the serial does not change it.
  let serial = cellText(c.disk, dcSerial)
  if serial == "-": cellText(c.disk, dcSize)
  elif serial.len <= tokenLen: serial
  else: serial[serial.len - tokenLen .. ^1]

func promptText*(c: Clearance; width: int): string =
  ## The disk's list block with its volumes, then the instruction. The block
  ## says "ok", the word of the verdict a clearance exists for.
  render(@[c.disk], width, [guardWord[gkOk]]) & "Type " & token(c) & " to write disk " &
    $c.disk.number & ":\n"

func promptToStderr*(yes: bool; status: Option[Status]): bool =
  ## Whether the prompt block is printed without being answered: under --yes it
  ## goes to stderr, unless status=none. A typed confirmation always shows it.
  yes and status != some(stNone)

func fold(s: string): string =
  ## Trimmed, inner runs of whitespace as one space, without case.
  var parts: seq[string] = @[]
  for w in s.splitWhitespace: parts.add w
  parts.join(" ").toLowerAscii

func answer*(c: Clearance; yes: bool; typed: Option[string]): Result[Confirmed, Refusal] =
  ## --yes confirms. Otherwise `typed` is the console's line: none (no console)
  ## is `wNoTerminal`; some(s) must fold to the token's fold, else `wNotConfirmed`
  ## (an empty answer included).
  if yes:
    return ok(mintConfirmed(c, chYes))
  if typed.isNone: return err(aboutSide(Why(kind: wNoTerminal), rDst))
  let t = fold(typed.get)
  if t.len == 0 or t != fold(token(c)):
    return err(aboutSide(Why(kind: wNotConfirmed), rDst))
  ok(mintConfirmed(c, chTyped))
