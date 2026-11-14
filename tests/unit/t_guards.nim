## RFC-0002 s2a gate: the guard, one pure decision over the target, the source
## place, the system facts and the flags. Every finite input dimension is run
## through `verdict` against an oracle written as the RFC's ordered list of
## ifs; a pairwise table states the priority order readably; `guard`'s pin and
## place checks and the words of every kind are held. Nothing is read from the
## system.

import std/[monotimes, options, sets, strutils, times, unittest]
import vendor/results
import windd/[errors, guard, inventory, openinfo, printable, refusal, sysfacts]
import ../support/guarddisk

# ---- builders ---------------------------------------------------------------

const
  devA = "\\Device\\HarddiskVolume5"     # on the target
  devB = "\\Device\\HarddiskVolume6"     # on the target, the second volume
  devX = "\\Device\\HarddiskVolume9"     # on some other disk
  cdDev = "\\Device\\CdRom0"
  floppyDev = "\\Device\\Floppy0"
  noVols: array[0, VolumeInfo] = []
  target = 3

proc vol(guid, device: string; extents: openArray[(int, int64, int64)];
         problem = ""): VolumeInfo =
  result = VolumeInfo(guidPath: "\\\\?\\Volume{" & guid & "}\\", device: device,
                      problem: printable(problem))
  for e in extents: result.extents.add (disk: e[0], off: e[1], len: e[2])

func onTarget(guid, device: string): VolumeInfo = vol(guid, device, [(target, 0'i64, 10'i64)])

const
  rawPin = DiskPin(identity: DiskIdentity(kind: dikRaw), serial: "SN", size: 100)
  otherPin = DiskPin(identity: DiskIdentity(kind: dikRaw), serial: "SN", size: 200)

proc cleanDisk(): DiskInfo =
  ## A USB stick with one volume, every fact read: the base that passes.
  DiskInfo(number: target, bus: btUsb, removable: false, volumes: @[onTarget("a", devA)],
           pin: some(rawPin), attrs: some(DiskAttrs()), writable: some(true), pool: some(pkNone))

proc readFacts(): SystemFacts =
  ## Every fact read, none on the target.
  SystemFacts(system: some(devX), boot: some(devX), pagefiles: some(@[devX]),
              dump: some(none(string)), host: some(newSeq[string]()))

func words(r: Refusal): string = render(r, spelled("SRCNAME", "disk:3"))

func refusalOf(v: GuardVerdict): Refusal = aboutSide(Why(kind: wGuard, guard: v), rDst)

# ---- the words --------------------------------------------------------------

suite "the words":
  test "the guard words are those the GUARD column prints, in priority order":
    check guardWord == [gkSystem: "system", gkBoot: "boot", gkPagefile: "pagefile",
                        gkDump: "dump", gkHost: "host", gkUnread: "unread", gkPool: "pool",
                        gkSpanned: "spanned", gkReadOnly: "read-only", gkOffline: "offline",
                        gkFixed: "fixed", gkOk: "ok"]
  test "every refusing verdict is worded, names its word and the target, and no two agree":
    var verdicts: seq[GuardVerdict]
    for each in GuardKind:
      let k = each
      case k
      of gkSystem .. gkHost:
        verdicts.add GuardVerdict(kind: k, hosts: {SystemRole(ord(k))})
      of gkUnread:
        verdicts.add GuardVerdict(kind: gkUnread, unread: Unread(kind: ukDisk))
        verdicts.add GuardVerdict(kind: gkUnread, unread: Unread(kind: ukVolume))
        for r in SystemRole:
          verdicts.add GuardVerdict(kind: gkUnread, unread: Unread(kind: ukFact, role: r))
        for w in What:
          verdicts.add GuardVerdict(kind: gkUnread, unread: Unread(kind: ukPlace, what: w))
      of gkPool, gkSpanned, gkReadOnly, gkOffline, gkFixed:
        verdicts.add GuardVerdict(kind: k)
      of gkOk: discard
    var seen: HashSet[string]
    for v in verdicts:
      let t = words(refusalOf(v))
      check "refused (" & guardWord[v.kind] & ")" in t
      check "disk:3" in t
      check "SRCNAME" notin t
      check t notin seen
      seen.incl t
  test "a verdict that hosts several roles names each, in role order":
    let t = words(refusalOf(GuardVerdict(kind: gkSystem, hosts: {srSystem, srPagefile, srHost})))
    check "system, pagefile and host volumes" in t
  test "the remedies are in the words":
    check "--allow-fixed" in words(refusalOf(GuardVerdict(kind: gkFixed)))
    check "--allow-fixed" in words(refusalOf(GuardVerdict(kind: gkPool)))
    check "IsReadOnly" in words(refusalOf(GuardVerdict(kind: gkReadOnly)))
    check "IsOffline" in words(refusalOf(GuardVerdict(kind: gkOffline)))
  test "an unread fact and an unread place name what was not read":
    check "pagefile" in words(refusalOf(GuardVerdict(kind: gkUnread,
                                        unread: Unread(kind: ukFact, role: srPagefile))))
    check "the trace file" in words(refusalOf(GuardVerdict(kind: gkUnread,
                                              unread: Unread(kind: ukPlace, what: whTrace))))
  test "an unread disk or volume names the item and its problem":
    var d = cleanDisk()
    d.problem = lit("querying the descriptor: x (error 1)")
    let dw = words(refusalOf(verdict(d, noVols, readFacts(), GuardFlags())))
    check "querying the descriptor: x (error 1)" in dw
    var np = cleanDisk()
    np.pin = none(DiskPin)
    check "pin" in words(refusalOf(verdict(np, noVols, readFacts(), GuardFlags())))
    let bad = vol("z", devX, [], problem = "opening volume: Access is denied (error 5)")
    let vw = words(refusalOf(verdict(cleanDisk(), [bad], readFacts(), GuardFlags())))
    check "vol:{z}" in vw
    check "opening volume: Access is denied (error 5)" in vw
    var dv = cleanDisk()
    dv.volumes = @[vol("y", "", [(target, 0'i64, 10'i64)])]
    let nw = words(refusalOf(verdict(dv, noVols, readFacts(), GuardFlags())))
    check "vol:{y}" in nw
    check "no device name" in nw
    let ws = words(volumeSet(cleanDisk(), [bad]).error)
    check "opening volume: Access is denied (error 5)" in ws
  test "an unread fact names its role":
    for r in SystemRole:
      var f = readFacts()
      case r
      of srSystem: f.system = none(string)
      of srBoot: f.boot = none(string)
      of srPagefile: f.pagefiles = none(seq[string])
      of srDump: f.dump = none(Option[string])
      of srHost: f.host = none(seq[string])
      check $r in words(refusalOf(verdict(cleanDisk(), noVols, f, GuardFlags())))
  test "hostile names in an unread item print without control runes":
    # The words print the item as given; `printable`, which the Printable type
    # requires, is where the system text becomes printable.
    let bad = vol("z", devX, [], problem = "x\x1b[2J\xe2\x80\xaeevil")
    let vw = words(refusalOf(verdict(cleanDisk(), [bad], readFacts(), GuardFlags())))
    check "\x1b" notin vw
    check "\xe2\x80\xae" notin vw
    check "x?[2J?evil" in vw
  test "a clearance verdict cannot be a refusal":
    expect AssertionDefect:
      discard refusalOf(GuardVerdict(kind: gkOk))

# ---- the oracle: the RFC-0002 s2a row as a list of ifs, in its order -----------
#
# Written apart from guard.nim on purpose: it never computes "the lowest member",
# it walks the row's bullets top to bottom and returns at the first that holds.

proc hostsDevice(t: DiskInfo; device: string): bool =
  if device.len == 0: return false
  for v in t.volumes:
    if v.device.len > 0 and cmpIgnoreCase(v.device, device) == 0: return true
  false

proc notDiskBacked(device: string): bool =
  let d = device.toLowerAscii
  d.startsWith("\\device\\cdrom") or d.startsWith("\\device\\floppy")

proc unreadV(u: Unread): GuardVerdict = GuardVerdict(kind: gkUnread, unread: u)

proc oracle(t: DiskInfo; unmapped: seq[VolumeInfo]; sys: SystemFacts;
            flags: GuardFlags): GuardVerdict =
  var roles: set[SystemRole] = {}
  if sys.system.isSome and hostsDevice(t, sys.system.get): roles.incl srSystem
  if sys.boot.isSome and hostsDevice(t, sys.boot.get): roles.incl srBoot
  if sys.pagefiles.isSome:
    for p in sys.pagefiles.get:
      if hostsDevice(t, p): roles.incl srPagefile
  if sys.dump.isSome and sys.dump.get.isSome and hostsDevice(t, sys.dump.get.get):
    roles.incl srDump
  if sys.host.isSome:
    for h in sys.host.get:
      if hostsDevice(t, h): roles.incl srHost
  # a disk hosting the system, boot, pagefile, dump or VHD host volume
  if srSystem in roles: return GuardVerdict(kind: gkSystem, hosts: roles)
  if srBoot in roles: return GuardVerdict(kind: gkBoot, hosts: roles)
  if srPagefile in roles: return GuardVerdict(kind: gkPagefile, hosts: roles)
  if srDump in roles: return GuardVerdict(kind: gkDump, hosts: roles)
  if srHost in roles: return GuardVerdict(kind: gkHost, hosts: roles)
  # an unread fact that decides it: the disk's own, its volumes', then the system's
  let refusedAnyway = t.attrs.isSome and (t.attrs.get.readOnly or t.attrs.get.offline)
  if t.problem.len > 0 or t.pin.isNone or t.attrs.isNone or t.pool.isNone or
     (t.writable.isNone and not refusedAnyway):
    return unreadV(Unread(kind: ukDisk))
  for v in t.volumes:
    if v.device.len == 0 or v.problem.len > 0: return unreadV(Unread(kind: ukVolume))
  for v in unmapped:
    if v.problem.len > 0 and not notDiskBacked(v.device): return unreadV(Unread(kind: ukVolume))
  if sys.system.isNone: return unreadV(Unread(kind: ukFact, role: srSystem))
  if sys.boot.isNone:
    return unreadV(Unread(kind: ukFact, role: srBoot))
  if sys.pagefiles.isNone: return unreadV(Unread(kind: ukFact, role: srPagefile))
  if sys.dump.isNone: return unreadV(Unread(kind: ukFact, role: srDump))
  if sys.host.isNone: return unreadV(Unread(kind: ukFact, role: srHost))
  # a pool member or dynamic disk, which no flag overrides
  if t.pool.get != pkNone: return GuardVerdict(kind: gkPool)
  # a volume with extents on another disk
  for v in t.volumes:
    for e in v.extents:
      if e.disk != t.number: return GuardVerdict(kind: gkSpanned)
  # read-only, offline
  if t.attrs.get.readOnly: return GuardVerdict(kind: gkReadOnly)
  if t.writable == some(false): return GuardVerdict(kind: gkReadOnly, protectedMedium: true)
  if t.attrs.get.offline: return GuardVerdict(kind: gkOffline)
  # a fixed disk without --allow-fixed (d1: removable media, USB and SD pass)
  let passes = t.removable or t.bus == btUsb or t.bus == btSd
  if not passes and not flags.allowFixed: return GuardVerdict(kind: gkFixed)
  GuardVerdict(kind: gkOk)

proc same(a, b: GuardVerdict): bool =
  if a.kind != b.kind: return false
  case a.kind
  of gkSystem .. gkHost: a.hosts == b.hosts
  of gkUnread:
    if a.unread.kind != b.unread.kind: return false
    case a.unread.kind
    of ukFact: a.unread.role == b.unread.role
    of ukPlace: a.unread.what == b.unread.what
    of ukDisk, ukVolume: true
  of gkReadOnly: a.protectedMedium == b.protectedMedium
  of gkPool, gkSpanned, gkOffline, gkFixed, gkOk: true

proc text(v: GuardVerdict): string =
  result = guardWord[v.kind]
  case v.kind
  of gkSystem .. gkHost: result.add " " & $v.hosts
  of gkUnread:
    result.add " " & $v.unread.kind
    case v.unread.kind
    of ukFact: result.add " " & $v.unread.role
    of ukPlace: result.add " " & $v.unread.what
    of ukDisk, ukVolume: discard
  of gkReadOnly: result.add (if v.protectedMedium: " medium" else: " attribute")
  else: discard

# ---- every combination --------------------------------------------------------

type
  DiskShape = enum dsRead, dsProblem, dsNoPin
  Fixedness = enum fxRemovable, fxUsb, fxSd, fxSata
  VolShape = enum vsNone, vsOne, vsNoDevice, vsProblem, vsSpanned, vsTwo
  Fact3 = enum f3Unread, f3Target, f3Other                 # system, boot
  FactPf = enum pfUnread, pfEmpty, pfTarget                # pagefiles (the target is devB, after devX)
  FactN = enum fnUnread, fnAbsent, fnTarget                # dump
  FactH = enum fhUnread, fhEmpty, fhTarget                 # host (the target is devA, after devX)
  UnmappedShape = enum umNone, umProblem, umNoProblem, umCdProblem

proc volumesOf(s: VolShape): seq[VolumeInfo] =
  case s
  of vsNone: @[]
  of vsOne: @[onTarget("a", devA)]
  of vsNoDevice: @[vol("a", "", [(target, 0'i64, 10'i64)])]
  of vsProblem: @[vol("a", devA, [(target, 0'i64, 10'i64)], problem = "reading mount points")]
  of vsSpanned: @[vol("a", devA, [(target, 0'i64, 10'i64), (4, 0'i64, 10'i64)])]
  of vsTwo: @[onTarget("a", devA), onTarget("b", devB)]

proc diskOf(shape: DiskShape; attrs: Option[DiskAttrs]; writable: Option[bool];
            pool: Option[PoolKind]; fx: Fixedness; vols: VolShape): DiskInfo =
  result = DiskInfo(number: target, volumes: volumesOf(vols), attrs: attrs, writable: writable,
                    pool: pool, pin: some(rawPin))
  case shape
  of dsRead: discard
  of dsProblem: result.problem = lit("querying the descriptor: x (error 1)")
  of dsNoPin: result.pin = none(DiskPin)
  case fx
  of fxRemovable: (result.removable = true; result.bus = btSata)
  of fxUsb: result.bus = btUsb
  of fxSd: result.bus = btSd
  of fxSata: result.bus = btSata

proc f3(f: Fact3): Option[string] =
  case f
  of f3Unread: none(string)
  of f3Target: some(devA)
  of f3Other: some(devX)

proc fpf(f: FactPf): Option[seq[string]] =
  case f
  of pfUnread: none(seq[string])
  of pfEmpty: some(newSeq[string]())
  of pfTarget: some(@[devX, devB])

proc fn(f: FactN): Option[Option[string]] =
  case f
  of fnUnread: none(Option[string])
  of fnAbsent: some(none(string))
  of fnTarget: some(some(devA))

proc fh(f: FactH): Option[seq[string]] =
  case f
  of fhUnread: none(seq[string])
  of fhEmpty: some(newSeq[string]())
  of fhTarget: some(@[devX, devA])

proc unmappedOf(s: UnmappedShape): seq[VolumeInfo] =
  case s
  of umNone: @[]
  of umProblem: @[vol("z", devX, [], problem = "opening volume: Access is denied (error 5)")]
  of umNoProblem: @[vol("z", devX, [])]
  of umCdProblem: @[vol("z", cdDev, [], problem = "reading extents: x (error 1)")]

# Both attributes at once is the pairwise table's (read-only beats offline); a
# pagefile list naming only another disk is the target arm's first entry.
const attrsArms = [none(DiskAttrs), some(DiskAttrs()), some(DiskAttrs(readOnly: true)),
                   some(DiskAttrs(offline: true))]
const writableArms = [none(bool), some(true), some(false)]
const poolArms = [none(PoolKind), some(pkNone), some(pkLdm), some(pkSpaces)]

suite "every combination":
  test "verdict agrees with the oracle on every tuple":
    var facts: seq[SystemFacts]
    for s in Fact3:
      for b in Fact3:
        for p in FactPf:
          for d in FactN:
            for h in FactH:
              facts.add SystemFacts(system: f3(s), boot: f3(b), pagefiles: fpf(p), dump: fn(d),
                                    host: fh(h))
    var unmappeds: seq[seq[VolumeInfo]]
    for u in UnmappedShape: unmappeds.add unmappedOf(u)
    var disks: seq[DiskInfo]
    for shape in DiskShape:
      for attrs in attrsArms:
        for writable in writableArms:
          for pool in poolArms:
            for fx in Fixedness:
              for vols in VolShape:
                disks.add diskOf(shape, attrs, writable, pool, fx, vols)
    var tuples = 0
    var mismatches = 0
    var first = ""
    var kinds: set[GuardKind] = {}
    let started = getMonoTime()
    for t in disks:
      for um in unmappeds:
        for sys in facts:
          for allow in [false, true]:
            let flags = GuardFlags(allowFixed: allow)
            let got = verdict(t, um, sys, flags)
            let want = oracle(t, um, sys, flags)
            inc tuples
            kinds.incl got.kind
            if not same(got, want):
              inc mismatches
              if first.len == 0:
                first = "verdict " & text(got) & " but oracle " & text(want) &
                        " for disk " & $t & " unmapped " & $um & " facts " & factWords(sys) &
                        " allowFixed=" & $allow
    let took = getMonoTime() - started
    echo "  ", tuples, " tuples in ", took.inMilliseconds, " ms (", disks.len, " disks x ",
         unmappeds.len, " unmapped x ", facts.len, " fact sets x 2 flags)"
    if first.len > 0: echo "  first mismatch: ", first
    check mismatches == 0
    check kinds == {GuardKind.low .. GuardKind.high}
  test "a verdict of ok implies the volume set exists, over every volume and unmapped shape":
    for vols in VolShape:
      for um in UnmappedShape:
        let t = diskOf(dsRead, some(DiskAttrs()), some(true), some(pkNone), fxUsb, vols)
        let v = verdict(t, unmappedOf(um), readFacts(), GuardFlags())
        if volumeSet(t, unmappedOf(um)).isErr: check v.kind != gkOk
        if v.kind == gkOk: check volumeSet(t, unmappedOf(um)).isOk
  test "every bus but USB and SD is fixed; removable media passes on any bus":
    for b in BusType:
      var t = cleanDisk()
      t.bus = b
      t.removable = false
      let want = if b in {btUsb, btSd}: gkOk else: gkFixed
      check verdict(t, noVols, readFacts(), GuardFlags()).kind == want
      check verdict(t, noVols, readFacts(), GuardFlags(allowFixed: true)).kind == gkOk
      t.removable = true
      check verdict(t, noVols, readFacts(), GuardFlags()).kind == gkOk
  test "an unmapped volume on an optical or floppy device never refuses, one with no device does":
    let t = cleanDisk()
    for dev in [cdDev, floppyDev, cdDev.toUpperAscii, "\\Device\\CdRom12"]:
      check verdict(t, [vol("z", dev, [], problem = "x")], readFacts(), GuardFlags()).kind == gkOk
    check verdict(t, [vol("z", "", [], problem = "x")], readFacts(), GuardFlags()).kind == gkUnread
    check verdict(t, [vol("z", devX, [], problem = "x")], readFacts(), GuardFlags()).kind == gkUnread
    check volumeSet(t, [vol("z", cdDev, [], problem = "x")]).isOk
    check volumeSet(t, [vol("z", "", [], problem = "x")]).isErr
  test "the hosts set names every role the disk hosts, matched without case":
    var t = cleanDisk()
    t.volumes.add onTarget("b", devB)
    let sys = SystemFacts(system: some(devX), boot: some(devA.toUpperAscii),
                          pagefiles: some(@[devX, devB.toLowerAscii]),
                          dump: some(some(devA)), host: some(newSeq[string]()))
    let v = verdict(t, noVols, sys, GuardFlags())
    check v.kind == gkBoot
    check v.hosts == {srBoot, srPagefile, srDump}
  test "a disk under any one of several VHD host volumes is a host":
    let t = cleanDisk()
    let sys = SystemFacts(system: some(devX), boot: some(devX), pagefiles: some(@[devX]),
                          dump: some(none(string)), host: some(@[devX, devA.toLowerAscii]))
    let v = verdict(t, noVols, sys, GuardFlags())
    check v.kind == gkHost
    check v.hosts == {srHost}

# ---- the priority order, pairwise ---------------------------------------------

type Scene = object
  t: DiskInfo
  unmapped: seq[VolumeInfo]
  sys: SystemFacts
  flags: GuardFlags

proc clean(): Scene = Scene(t: cleanDisk(), sys: readFacts())

proc fire(s: var Scene; k: GuardKind) =
  ## Makes `k` hold in `s`, touching nothing another kind reads.
  case k
  of gkSystem: s.sys.system = some(devA)
  of gkBoot: s.sys.boot = some(devA)
  of gkPagefile: s.sys.pagefiles = some(@[devA])
  of gkDump: s.sys.dump = some(some(devA))
  of gkHost: s.sys.host = some(@[devX, devA])
  of gkUnread: s.t.problem = lit("x")
  of gkPool: s.t.pool = some(pkSpaces)
  of gkSpanned: s.t.volumes[0].extents.add (disk: 4, off: 0'i64, len: 10'i64)
  of gkReadOnly: s.t.attrs = some(DiskAttrs(readOnly: true, offline: s.t.attrs.get.offline))
  of gkOffline: s.t.attrs = some(DiskAttrs(readOnly: s.t.attrs.get.readOnly, offline: true))
  of gkFixed: s.t.bus = btSata
  of gkOk: discard

proc kindOf(s: Scene): GuardKind = verdict(s.t, s.unmapped, s.sys, s.flags).kind

suite "the priority order":
  test "the clean scene is ok, and each kind alone is reached":
    check kindOf(clean()) == gkOk
    for k in GuardKind:
      var s = clean()
      s.fire(k)
      check kindOf(s) == k
  test "each kind beats every kind after it":
    for i in GuardKind:
      for j in GuardKind:
        if i >= j or j == gkOk: continue
        var s = clean()
        s.fire(j)
        s.fire(i)
        check kindOf(s) == i
  test "the order is the RFC row's":
    var all: seq[GuardKind]
    for k in GuardKind: all.add k
    check all == @[gkSystem, gkBoot, gkPagefile, gkDump, gkHost, gkUnread, gkPool, gkSpanned,
                   gkReadOnly, gkOffline, gkFixed, gkOk]
  test "a write-protected medium is read-only, the attribute names itself first, and unread refuses":
    var s = clean()
    s.t.writable = some(false)
    let v = verdict(s.t, s.unmapped, s.sys, s.flags)
    check v.kind == gkReadOnly
    check v.protectedMedium
    s.t.attrs = some(DiskAttrs(readOnly: true))
    check not verdict(s.t, s.unmapped, s.sys, s.flags).protectedMedium
    var u = clean()
    u.t.writable = none(bool)
    check verdict(u.t, u.unmapped, u.sys, u.flags).kind == gkUnread
    u.t.attrs = some(DiskAttrs(offline: true))
    check verdict(u.t, u.unmapped, u.sys, u.flags).kind == gkOffline
  test "the two read-only sources are worded apart, both under the refused (read-only) head":
    let a = words(refusalOf(GuardVerdict(kind: gkReadOnly)))
    let m = words(refusalOf(GuardVerdict(kind: gkReadOnly, protectedMedium: true)))
    check a.startsWith("refused (read-only): ") and m.startsWith("refused (read-only): ")
    check "marked read-only" in a and "write-protected" notin a
    check "write-protected" in m and "marked read-only" notin m
    check a != m
  test "--allow-fixed clears a fixed disk and nothing else":
    var s = clean()
    s.fire(gkFixed)
    s.flags.allowFixed = true
    check kindOf(s) == gkOk
    for k in [gkPool, gkReadOnly, gkOffline, gkSpanned, gkUnread, gkSystem]:
      var p = clean()
      p.fire(gkFixed)
      p.fire(k)
      p.flags.allowFixed = true
      check kindOf(p) == k
  test "an unread boot refuses every disk, including one hosting neither system nor boot":
    var s = clean()
    s.sys.boot = none(string)
    check kindOf(s) == gkUnread
    s.sys.system = some(devA)
    check kindOf(s) == gkSystem       # hosting the system outranks the unread boot
    var other = clean()
    other.sys.boot = none(string)
    other.sys.system = some(devX)
    check kindOf(other) == gkUnread
    check "no disk can be cleared" in words(refusalOf(verdict(other.t, other.unmapped, other.sys, other.flags)))

# ---- guard: the pin, the places, the clearance --------------------------------

func fileAt(dev: string): Place = Place(kind: spFile, device: dev)
func diskAt(n: int): Place = Place(kind: spDisk, disk: n)
const nowhere = Place(kind: spNone)

proc places(src = nowhere; trace = nowhere; cwd = nowhere; image = nowhere): SourcePlace =
  [whSource: src, whTrace: trace, whCwd: cwd, whImage: image]

proc run(s: Scene; probe = rawPin; src = places()): Result[Clearance, Refusal] =
  guardDisk(s.t, s.unmapped, some(probe), src, s.sys, s.flags)

suite "guard":
  test "a clean scene with the probe's pin and every place elsewhere is cleared":
    let c = run(clean())
    check c.isOk
    check c.get.disk.number == target
    check c.get.pin == rawPin
    check c.get.volumes.disk == target
    check c.get.volumes.members.len == 1
    check c.get.volumes.members[0].device == devA
  test "the clearance carries the pin the probe read and the whole volume set":
    var s = clean()
    s.t.volumes.add onTarget("b", devB)
    let c = run(s)
    check c.isOk
    check c.get.volumes.guids == @["\\\\?\\Volume{a}\\", "\\\\?\\Volume{b}\\"]
  test "a probe pin that differs from the row's refuses first":
    var s = clean()
    s.fire(gkSystem)
    let r = run(s, probe = otherPin)
    check r.isErr
    check "target changed" in words(r.error)
  test "a row with no pin is unread, whatever the probe says":
    var s = clean()
    s.t.pin = none(DiskPin)
    let r = run(s)
    check r.isErr
    check guardWord[gkUnread] in words(r.error)
    check "descriptor" in words(r.error)
  test "a handle on the target refuses, naming the handle, ahead of the verdict":
    var s = clean()
    s.fire(gkSystem)
    for w in What:
      var p = places()
      p[w] = fileAt(devA)
      let r = run(s, src = p)
      check r.isErr
      check $w in words(r.error)
      check guardWord[gkSystem] notin words(r.error)
    check "the source" in words(run(s, src = places(src = diskAt(target))).error)
    check guardWord[gkSystem] in words(run(s, src = places(src = diskAt(2))).error)
  test "a hit is found by device without case, and the first What wins":
    let s = clean()
    check "the trace file" in words(run(s, src = places(trace = fileAt(devA.toUpperAscii))).error)
    check "the trace file" in words(run(s, src = places(trace = fileAt(devA), cwd = diskAt(target))).error)
  test "an unread place refuses as unread, after a hit and ahead of the verdict":
    var s = clean()
    s.fire(gkSystem)
    for w in What:
      var p = places()
      p[w] = Place(kind: spUnread)
      let r = run(s, src = p)
      check r.isErr
      check guardWord[gkUnread] in words(r.error)
      check $w in words(r.error)
    let both = run(s, src = places(src = Place(kind: spUnread), trace = fileAt(devA)))
    check "the trace file" in words(both.error)
    check guardWord[gkUnread] notin words(both.error)
    let r = run(clean(), src = default(SourcePlace))
    check r.isErr
    check "the source" in words(r.error)
  test "the verdict's refusal is the guard's, in its words":
    for k in GuardKind:
      if k == gkOk: continue
      var s = clean()
      s.fire(k)
      let r = run(s)
      check r.isErr
      check "refused (" & guardWord[k] & ")" in words(r.error)
  test "a disk with no volume set is refused, and its places cannot be checked":
    var s = clean()
    s.t.volumes[0].device = ""
    let r = run(s, src = places(src = fileAt(devA)))
    check r.isErr
    check guardWord[gkUnread] in words(r.error)
    var span = clean()
    span.fire(gkSpanned)
    check guardWord[gkSpanned] in words(run(span).error)
  test "--allow-fixed clears a fixed disk through guard":
    var s = clean()
    s.fire(gkFixed)
    check run(s).isErr
    s.flags.allowFixed = true
    check run(s).isOk
