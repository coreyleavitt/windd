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
## refuses every disk; an unread system volume, boot partition, pagefile list,
## dump or VHD host fact refuses every disk. The priority is `GuardKind`'s order: the verdict is the first
## member that fires.

include "warnings.inc"
include "strict.inc"

import std/[options, strutils]
import vendor/results
import devdesc, inventory, openinfo, operands, printable, probetypes, refusal, sysfacts

export probetypes.TargetKind

{.push raises: [], tags: [], noSideEffect.}

type
  GuardFlags* = object
    allowFixed*: bool   ## --allow-fixed: a fixed disk may be written (decision d1)

  ClearanceTarget* = object
    ## What a clearance is for, as a case value consumers `case` on: the whole
    ## disk (every volume on it is locked), or one volume of it (RFC-0002 s13a).
    ## Built by the private constructors below; a copy is a plain value.
    diskNo: int
      ## The disk's number, for both kinds: the write opens that disk, or the
      ## volume's disk. The one stored copy of the number: the constructors
      ## derive the clearance's row-set number from it; read it by `diskNumber`.
    case kind*: TargetKind
    of tkDisk: discard
    of tkVolume:
      member*: VolumeMember
        ## The one volume (the one member of `volumes`).
      extent*: VolumePin
        ## The extent the probe read of the volume, which the write handle must
        ## read back.

  ClearanceBody = object
    ## What a clearance holds: the row, the pin the probe read (which the write
    ## session compares with the write handle's), the volumes a write locks and
    ## what the target is.
    disk: DiskInfo
    pin: DiskPin
    volumes: VolumeSet
    target: ClearanceTarget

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

func mintDisk(disk: DiskInfo; pin: DiskPin; volumes: VolumeSet): Clearance =
  ## The constructor of a disk clearance; private. The rules.list init row's
  ## positive control.
  var vs = volumes
  vs.disk = disk.number   # the one number: a set of another disk cannot ride in
  Clearance(body: Cleared(ClearanceBody(disk: disk, pin: pin, volumes: vs,
                                        target: ClearanceTarget(diskNo: disk.number, kind: tkDisk))))

func mintVolume(disk: DiskInfo; pin: DiskPin; member: VolumeMember; extent: VolumePin): Clearance =
  ## The constructor of a volume clearance; private. Its volume set is the one
  ## member (RFC-0002 s13a).
  Clearance(body: Cleared(ClearanceBody(
    disk: disk, pin: pin, volumes: VolumeSet(disk: disk.number, members: @[member]),
    target: ClearanceTarget(diskNo: disk.number, kind: tkVolume, member: member, extent: extent))))

func diskNumber*(t: ClearanceTarget): int = t.diskNo

func diskNumber*(c: Clearance): int =
  ## The disk the clearance is for: the one stored number, read from its target.
  ClearanceBody(c.body).target.diskNo

func disk*(c: Clearance): lent DiskInfo = ClearanceBody(c.body).disk
func pin*(c: Clearance): DiskPin = ClearanceBody(c.body).pin
func volumes*(c: Clearance): lent VolumeSet = ClearanceBody(c.body).volumes
func target*(c: Clearance): ClearanceTarget =
  ## Whether the target is the whole disk or one volume of it, and for a volume
  ## its member and extent. Bind it to a local and `case` on its kind.
  ClearanceBody(c.body).target

func capacity*(c: Clearance): Extent =
  ## The bytes the target holds as the clearance knows them: the volume's extent
  ## for a volume target, else the pinned disk's size.
  let b = ClearanceBody(c.body)
  let t = b.target
  case t.kind
  of tkVolume: knownExtent(t.extent.len)
  of tkDisk: knownExtent(b.pin.size)

func unit*(c: Clearance): Unit =
  ## The target's unit as the clearance knows it: the disk's logical sector, 512
  ## when it did not say. The fallback can only under-refuse (no sector is
  ## smaller), so a size check over it never refuses a write that would fit.
  let d = ClearanceBody(c.body).disk
  if d.logicalSector.isSome: d.logicalSector.get else: Unit(512)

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
  if sys.host.isSome:
    for h in sys.host.get:
      if hostsDevice(t, h): result.incl srHost

func writableUnread(t: DiskInfo): bool =
  ## IS_WRITABLE was not read and nothing else already refuses the disk for it:
  ## a disk marked read-only or offline is refused as that either way, and an
  ## offline disk may answer the ioctl with an error that says nothing.
  t.writable.isNone and not (t.attrs.isSome and (t.attrs.get.readOnly or t.attrs.get.offline))

func unreadOf(t: DiskInfo; unmapped: openArray[VolumeInfo]; sys: SystemFacts): Option[Unread] =
  ## What was not read that decides `t`: the disk's own facts, then its volumes
  ## (and any unmapped volume that could be on it), then the system's, in role
  ## order. None when everything that decides the disk was read.
  if t.problem.len > 0: return some(Unread(kind: ukDisk, item: t.problem))
  if t.pin.isNone: return some(Unread(kind: ukDisk, item: lit("its identity pin was not read")))
  if t.attrs.isNone: return some(Unread(kind: ukDisk, item: lit("its attributes were not read")))
  if writableUnread(t): return some(Unread(kind: ukDisk, item: lit("IS_WRITABLE was not read")))
  if t.pool.isNone: return some(Unread(kind: ukDisk, item: lit("its pool membership was not read")))
  for v in t.volumes:
    if isUnread(v): return some(volumeUnread(v))
  for v in unmapped:
    if unmappedUnread(v): return some(volumeUnread(v))
  if sys.system.isNone: return some(Unread(kind: ukFact, role: srSystem))
  if sys.boot.isNone:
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
    if t.writable == some(false): return GuardVerdict(kind: gkReadOnly, protectedMedium: true)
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
  ok(mintDisk(t, probe, vs.get))

# ---- the probed target (RFC-0002 s9c, s13a) ----------------------------------------

func volumeAt(t: DiskInfo; extent: VolumePin): Option[VolumeInfo] =
  ## The one volume of `t` whose extents are exactly `extent`; none when there
  ## is no such volume or more than one claims it.
  var found = none(VolumeInfo)
  for v in t.volumes:
    if holdsExactly(v, extent):
      if found.isSome: return none(VolumeInfo)
      found = some(v)
  found

type GuardTarget = object
  ## The route's target as the guard takes it: the kind, and for a volume the
  ## extent the probe read, together.
  case kind: TargetKind
  of tkDisk: discard
  of tkVolume: extent: VolumePin

func guardTargetOf(probed: Probed; kind: TargetKind): Option[GuardTarget] =
  ## The route's kind with the probe's extent for a volume; none for a volume
  ## probe that read no extent.
  case kind
  of tkDisk: some(GuardTarget(kind: tkDisk))
  of tkVolume:
    if probed.extent.isNone: none(GuardTarget)
    else: some(GuardTarget(kind: tkVolume, extent: probed.extent.get))

const extentUnreadWords = "the target volume's extent was not read"

func rowFor(probed: Probed; disks: openArray[DiskInfo]; kind: TargetKind;
            gt: Option[GuardTarget]): DiskInfo =
  ## The inventory row the target's probe names: the disk whose number is the
  ## probe's, when the probe's device number is what the route claims (a whole
  ## disk's for `tkDisk`, `isWholeDisk`; a partition's for `tkVolume`,
  ## `isVolumeNumber`: a volume answers with its disk's number and must never be
  ## taken for the disk, nor a disk for a volume). A volume target's row must
  ## also hold the volume at the probe's extent, read. A probe with no device
  ## number, one of the other kind, one whose number has no row, or a volume
  ## probe with no extent or no volume at it, is an unread row: a `DiskInfo`
  ## with nothing read and a `problem`, which `verdict` refuses (`ukDisk`). A
  ## joined row whose probe read no pin has its pin cleared, so the guard
  ## refuses it as unread rather than comparing a pin nobody read.
  if probed.deviceNumber.isNone:
    return DiskInfo(problem: lit"the target's device number was not read")
  let dn = probed.deviceNumber.get
  let n = int(dn.deviceNumber)
  case kind
  of tkDisk:
    if not isWholeDisk(dn): return DiskInfo(number: n, problem: lit"the target is not a whole disk")
  of tkVolume:
    if not isVolumeNumber(dn): return DiskInfo(number: n, problem: lit"the target is not a volume")
  if gt.isNone: return DiskInfo(number: n, problem: lit(extentUnreadWords))
  let t = gt.get
  for d in disks:
    if d.number == n:
      result = d
      if probed.pin.isNone: result.pin = none(DiskPin)
      case t.kind
      of tkDisk: discard
      of tkVolume:
        if volumeAt(d, t.extent).isNone:
          return DiskInfo(number: n, problem: printable("the target volume was not found on disk " & $n))
      return
  DiskInfo(number: n, problem: printable("disk " & $n & " is not in the inventory"))

func narrowed(c: Clearance; extent: VolumePin): Result[Clearance, Refusal] =
  ## The clearance of the whole disk, narrowed to the volume at `extent`: the set
  ## of that one member (RFC-0002 s13a). `targetRow` has already held the row to
  ## have the volume, so no member is a drift between the row and its set, which
  ## fails closed as unread.
  let v = volumeAt(c.disk, extent)
  if v.isSome:
    for m in c.volumes.members:
      if m.guidPath == v.get.guidPath:
        return ok(mintVolume(c.disk, c.pin, m, extent))
  refused(Why(kind: wGuard, guard: GuardVerdict(kind: gkUnread, unread: Unread(kind: ukVolume,
    item: lit("the volume the target names is not among the disk's volumes")))))

func targetRow*(probed: Probed; disks: openArray[DiskInfo]; kind: TargetKind): DiskInfo =
  ## The inventory row the target's probe names (`rowFor`, over the route's
  ## `guardTargetOf`).
  rowFor(probed, disks, kind, guardTargetOf(probed, kind))

func guardTarget*(probed: Probed; disks: openArray[DiskInfo]; unmapped: openArray[VolumeInfo];
                  src: SourcePlace; sys: SystemFacts; flags: GuardFlags; kind: TargetKind
                  ): Result[Clearance, Refusal] =
  ## The guard over the target as the probe read it: `targetRow`, then `guard`
  ## with the probe's pin, over the whole disk whichever the route (every refusal
  ## of the disk applies to a volume on it), then for a volume the clearance
  ## narrowed to that one volume. A probe with no pin reaches `guard` with a row
  ## whose pin is cleared, so the pin it is given is never compared and no
  ## clearance is minted; it is refused as unread.
  ## The route's target is derived once (`guardTargetOf`): a volume probe with
  ## no extent makes the row unread, which `guard` refuses, and only a volume
  ## target, whose extent is not optional, can narrow the clearance.
  let gt = guardTargetOf(probed, kind)
  let cleared = guard(rowFor(probed, disks, kind, gt), unmapped, probed.pin.get(DiskPin()), src,
                      sys, flags)
  if cleared.isErr: return cleared
  if gt.isNone:
    # `guard` refused the unread row above; never the disk's clearance for a volume.
    return refused(Why(kind: wGuard, guard: GuardVerdict(kind: gkUnread,
                                                        unread: Unread(kind: ukDisk,
                                                          item: lit(extentUnreadWords)))))
  let t = gt.get
  case t.kind
  of tkDisk: cleared
  of tkVolume: narrowed(cleared.get, t.extent)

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

func targetWords*(c: Clearance): string =
  ## What the prompt says is written: `disk N`, or for a volume target
  ## `volume E: on disk N` (the GUID path when the volume has no letter). The
  ## token stays the disk's (d3): the volume is named, the disk is confirmed.
  let t = c.target
  case t.kind
  of tkVolume:
    let m = t.member
    "volume " & $memberWord(m) & " on disk " & $c.diskNumber
  of tkDisk: "disk " & $c.diskNumber

func promptText*(c: Clearance; width: int): string =
  ## The disk's list block with its volumes, then the instruction. The block
  ## says "ok", the word of the verdict a clearance exists for.
  render(@[c.disk], width, [guardWord[gkOk]]) & "Type " & token(c) & " to write " &
    targetWords(c) & ":\n"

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
