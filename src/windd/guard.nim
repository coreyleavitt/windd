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
    of tkDisk:
      locked: VolumeSet
        ## Every volume on the disk, which a write locks; read by `volumes`.
    of tkVolume:
      member*: VolumeMember
        ## The one volume, which is the whole of `volumes` for this target.
      extent*: VolumePin
        ## The extent the probe read of the volume, which the write handle must
        ## read back.

  ClearanceBody = object
    ## What a clearance holds: the row, the pin the probe read (which the write
    ## session compares with the write handle's) and what the target is, which
    ## also holds the volumes a write locks.
    disk: DiskInfo
    pin: DiskPin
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
  ## positive control. Its assert, that the set is of the clearance's own disk,
  ## holds by construction: `guard` builds the set from the same row.
  doAssert volumes.disk == disk.number, "a clearance's volume set is of its own disk"
  Clearance(body: Cleared(ClearanceBody(disk: disk, pin: pin,
    target: ClearanceTarget(diskNo: disk.number, kind: tkDisk, locked: volumes))))

func mintVolume(disk: DiskInfo; pin: DiskPin; volume: VolumeInfo; extent: VolumePin): Clearance =
  ## The constructor of a volume clearance; private. Its volume set is the one
  ## member, built from the joined volume (RFC-0002 s13a).
  let member = memberOf(volume)
  Clearance(body: Cleared(ClearanceBody(
    disk: disk, pin: pin,
    target: ClearanceTarget(diskNo: disk.number, kind: tkVolume, member: member, extent: extent))))

func diskNumber*(t: ClearanceTarget): int = t.diskNo

func diskNumber*(c: Clearance): int =
  ## The disk the clearance is for: the one stored number, read from its target.
  ClearanceBody(c.body).target.diskNo

func disk*(c: Clearance): lent DiskInfo = ClearanceBody(c.body).disk
func pin*(c: Clearance): DiskPin = ClearanceBody(c.body).pin
func oneVolume(disk: int; m: VolumeMember): VolumeSet =
  ## The set of exactly one volume: what a volume target locks and what a
  ## source is compared with (the one place that builds it).
  VolumeSet(disk: disk, members: @[m])

func volumes*(c: Clearance): VolumeSet =
  ## The volumes a write locks: every volume of the disk for a disk target, the
  ## one volume for a volume target (derived from its member, so the two cannot differ).
  let t = ClearanceBody(c.body).target
  case t.kind
  of tkDisk: t.locked
  of tkVolume: oneVolume(t.diskNo, t.member)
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
  if d.logicalSector.isSome: d.logicalSector.get else: defaultUnit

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

func unreadOf(t: DiskInfo; pinRead: bool; unmapped: openArray[VolumeInfo];
              sys: SystemFacts): Option[Unread] =
  ## What was not read that decides `t`: the disk's own facts, then its volumes
  ## (and any unmapped volume that could be on it), then the system's, in role
  ## order. None when everything that decides the disk was read. `pinRead` is
  ## whether a pin was read for the disk: the row's own, for the listing; the
  ## probe's, for the guard.
  if t.problem.len > 0: return some(Unread(kind: ukDisk, item: t.problem))
  if not pinRead: return some(Unread(kind: ukDisk, item: lit("its identity pin was not read")))
  if t.attrs.isNone: return some(Unread(kind: ukDisk, item: lit("its attributes were not read")))
  if writableUnread(t): return some(Unread(kind: ukDisk, item: lit("IS_WRITABLE was not read")))
  if t.pool.isNone: return some(Unread(kind: ukDisk, item: lit("its pool membership was not read")))
  let vu = volumesUnread(t, unmapped)
  if vu.isSome: return vu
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

func classify(t: DiskInfo; pinRead: bool; unmapped: openArray[VolumeInfo]; sys: SystemFacts;
              flags: GuardFlags; probeSpans = false): GuardVerdict =
  ## The classification of `t`: the first `GuardKind` that fires, in the RFC's
  ## order (system, boot, pagefile, dump, host; unread; pool; spanned;
  ## read-only; offline; fixed; ok), over a pin that was read or not: the
  ## guard asks for both the row's pin and the probe's. `probeSpans`: the probe
  ## read that the target volume itself has several extents, which is spanned
  ## whether or not the row shows it.
  let hosts = hostsOf(t, sys)
  for r in SystemRole:
    if r in hosts:
      let k = HostKind(GuardKind(ord(r)))
      return GuardVerdict(kind: k, hosts: hosts)
  let u = unreadOf(t, pinRead, unmapped, sys)
  if u.isSome: return GuardVerdict(kind: gkUnread, unread: u.get)
  if t.pool.isSome and t.pool.get != pkNone: return GuardVerdict(kind: gkPool)
  if probeSpans or spansAny(t): return GuardVerdict(kind: gkSpanned)
  if t.attrs.isSome:
    if t.attrs.get.readOnly: return GuardVerdict(kind: gkReadOnly)
    if t.writable == some(false): return GuardVerdict(kind: gkReadOnly, protectedMedium: true)
    if t.attrs.get.offline: return GuardVerdict(kind: gkOffline)
  if not fixedPasses(t, flags): return GuardVerdict(kind: gkFixed)
  GuardVerdict(kind: gkOk)

func verdict*(t: DiskInfo; unmapped: openArray[VolumeInfo]; sys: SystemFacts;
              flags: GuardFlags): GuardVerdict =
  ## The classification of `t` over its own row's pin. `windd list` calls it with
  ## default flags.
  classify(t, t.pin.isSome, unmapped, sys, flags)

func guardWords*(disks: openArray[DiskInfo]; unmapped: openArray[VolumeInfo];
                 sys: SystemFacts): seq[string] =
  ## The GUARD column: one word per disk, `windd list`'s own verdict (default
  ## flags) in the inventory's order.
  result = @[]
  for d in disks:
    result.add guardWord[verdict(d, unmapped, sys, GuardFlags()).kind]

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

const extentUnreadWords = "the target volume's extent was not read"

type
  JoinKind = enum
    jkDisk     ## the whole disk's row, or an unread row (a `problem` and nothing
               ## read, which every verdict refuses): the clearance is the disk's
    jkVolume   ## the row holding the one volume at `extent`
    jkSpanned  ## the row of a volume the probe found to have several extents: the
               ## verdict refuses it as spanned, so it is never cleared

  Joined = object
    ## The route's target joined to its inventory row, decided once: a volume
    ## target's volume and extent exist only in the arm that read one and found
    ## its volume, so the clearance can be narrowed only where there is one.
    row: DiskInfo
    case kind: JoinKind
    of jkDisk, jkSpanned: discard
    of jkVolume:
      volume: VolumeInfo
      extent: VolumePin

func unreadRow(n: int; why: Printable): Joined =
  ## A row with nothing read and a problem: the verdict refuses it (`ukDisk`)
  ## only because the problem is not empty, so it must be.
  doAssert why.len > 0, "an unread row names its problem"
  Joined(kind: jkDisk, row: DiskInfo(number: n, problem: why))

func join(probed: Probed; disks: openArray[DiskInfo]; kind: TargetKind): Joined =
  ## The inventory row the target's probe names: the disk whose number is the
  ## probe's, when the probe's device number is what the route claims (a whole
  ## disk's for `tkDisk`, `isWholeDisk`; a partition's for `tkVolume`,
  ## `isVolumeNumber`: a volume answers with its disk's number and must never be
  ## taken for the disk, nor a disk for a volume). A volume target's row must
  ## also hold the volume at the probe's extent, read. A probe with no device
  ## number, one of the other kind, one whose number has no row, or a volume
  ## probe with no extent or no volume at it, is an unread row (a `jkDisk` with nothing read): a
  ## `DiskInfo` with nothing read and a `problem`, which `verdict` refuses
  ## (`ukDisk`). The row is the inventory's, unedited: whether the probe read a
  ## pin is `guard`'s to judge.
  if probed.deviceNumber.isNone:
    return unreadRow(0, lit"the target's device number was not read")
  let dn = probed.deviceNumber.get
  let n = int(dn.deviceNumber)
  case kind
  of tkDisk:
    if not isWholeDisk(dn): return unreadRow(n, lit"the target is not a whole disk")
  of tkVolume:
    if not isVolumeNumber(dn): return unreadRow(n, lit"the target is not a volume")
    if probed.extent.isNone: return unreadRow(n, lit(extentUnreadWords))
  for d in disks:
    if d.number == n:
      case kind
      of tkDisk: return Joined(kind: jkDisk, row: d)
      of tkVolume:
        let read = probed.extent.get
        case read.kind
        of peSpanned: return Joined(kind: jkSpanned, row: d)
        of peOne:
          let v = volumeAt(d, read.pin)
          if v.isNone:
            return unreadRow(n, printable("the target volume was not found on disk " & $n))
          return Joined(kind: jkVolume, row: d, volume: v.get, extent: read.pin)
  unreadRow(n, printable("disk " & $n & " is not in the inventory"))

func refused(why: Why): Result[Clearance, Refusal] = err(aboutSide(why, rDst))

func guard(j: Joined; unmapped: openArray[VolumeInfo]; probe: Option[DiskPin];
           src: SourcePlace; sys: SystemFacts; flags: GuardFlags): Result[Clearance, Refusal] =
  ## The one decision before a device write, over the joined target: refused, in
  ## this order, when the probe's pin is not the row's (`wTargetChanged`), when a
  ## handle of the run lives on the target (`wSourceOnTarget`), when a place was
  ## not read (unread), then by the verdict. A probe that read no pin (`none`)
  ## compares nothing and is judged as a disk whose pin was not read, which the
  ## verdict refuses as unread, so a clearance always carries a pin the probe
  ## read. A row with no pin falls through the same way.
  ## Every refusal of the disk applies to a volume on it, but a source on the
  ## target is the target's own: a volume target is hit by a file on that volume
  ## (or a handle on the disk itself), not by a file on a sibling volume that the
  ## write neither locks nor touches. Private: `guardTarget` is the entry.
  let t = j.row
  if probe.isSome and t.pin.isSome and t.pin.get != probe.get:
    return refused(Why(kind: wTargetChanged))
  let vs = volumeSet(t, unmapped)
  if vs.isOk:
    let written =
      case j.kind
      of jkVolume: oneVolume(vs.get.disk, memberOf(j.volume))
      of jkDisk, jkSpanned: vs.get
    let hit = sourceOnTarget(src, written)
    if hit.isSome: return refused(Why(kind: wSourceOnTarget, what: hit.get))
  for w in What:
    if src[w].kind == spUnread:
      return refused(Why(kind: wGuard, guard: GuardVerdict(kind: gkUnread,
                                                          unread: Unread(kind: ukPlace, what: w))))
  let v = classify(t, t.pin.isSome and probe.isSome, unmapped, sys, flags,
                   probeSpans = j.kind == jkSpanned)
  if v.kind != gkOk: return refused(Why(kind: wGuard, guard: v))
  # By construction the verdict above fires on every reason volumeSet refuses
  # and on a probe that read no pin, so those are not here. A spanned probe is
  # refused by the verdict too (`probeSpans`); its arm answers the same word, so
  # the case is total without an assert that contradicts it.
  case j.kind
  of jkSpanned: refused(Why(kind: wGuard, guard: GuardVerdict(kind: gkSpanned)))
  of jkDisk:
    doAssert vs.isOk and probe.isSome, "an ok verdict has a volume set and a probe pin"
    ok(mintDisk(t, probe.get, vs.get))
  of jkVolume:
    doAssert probe.isSome, "an ok verdict has a probe pin"
    ok(mintVolume(t, probe.get, j.volume, j.extent))

func guardTarget*(probed: Probed; disks: openArray[DiskInfo]; unmapped: openArray[VolumeInfo];
                  src: SourcePlace; sys: SystemFacts; flags: GuardFlags; kind: TargetKind
                  ): Result[Clearance, Refusal] =
  ## The guard over the target as the probe read it: the target joined to its
  ## row (`join`), then `guard` with the probe's pin, over the whole disk
  ## whichever the route (every refusal of the disk applies to a volume on it);
  ## a volume join comes out as a clearance narrowed to that one volume. A probe
  ## with no pin reaches `guard` as `none`, which refuses it as unread.
  ## An unread join (including a volume probe with no extent) reaches `guard` as
  ## a row with a `problem`, which every verdict refuses, and a volume the probe
  ## found spanned is refused as that: no clearance comes of either.
  guard(join(probed, disks, kind), unmapped, probed.pin, src, sys, flags)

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

const weakPinNote = "note: this disk has no serial and no partition table, so it cannot be " &
                    "told from another disk of the same size\n"

func promptText*(c: Clearance; width: int): string =
  ## The disk's list block with its volumes, then the instruction. The block
  ## says "ok", the word of the verdict a clearance exists for. A disk whose pin
  ## is weak (`isWeak`) says so between the block and the instruction, so the
  ## user knows the identity check cannot tell it from a same-sized disk.
  let note = if c.pin.isWeak: weakPinNote else: ""
  render(@[c.disk], width, [guardWord[gkOk]]) & note & "Type " & token(c) & " to write " &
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
