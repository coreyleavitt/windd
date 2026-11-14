## The disk inventory model and its renderer (RFC-0001 Listing). Pure: the
## producer (win32inventory.enumerate) fills these types, render turns them
## into text, and nothing here opens a handle.
##
## Layout, chosen so that what a person pastes into `if=` is always intact:
##
##   * One header line, then one line per disk, each disk followed by one
##     indented line per volume extent that lives on it.
##   * The disk lines are an aligned table: column widths are computed from
##     the rows (and the header), numbers right-aligned, text left-aligned,
##     two spaces between columns. Columns, in order: DISK (the pasteable
##     `disk:N`), SIZE (IEC, as the copy summary prints it), BYTES (exact),
##     BUS, REM (yes/no), LOG and PHYS (logical and physical sector bytes),
##     MAXXFER (the adapter's largest single transfer, IEC), GUARD (the word
##     the write guard gives the disk with no source and no flags: system,
##     boot, pagefile, dump, host, unread, pool, spanned, read-only, offline,
##     fixed (needs --allow-fixed) or ok; it sits ahead of the free text so
##     clipping keeps it), then the free text VENDOR, PRODUCT, SERIAL ("-"
##     when empty).
##   * The volume lines are `  vol:SPELLING  off N  len N` (numbers aligned
##     over all volumes), then `  spanned with disk(s) A,B` when the volume
##     has extents on other disks, then its mount points, comma separated
##     ("-" for none). The first drive-letter mount point gives `vol:X`; a
##     volume with none is spelled `vol:{GUID}`, which the spelling layer
##     maps to the bare `\\?\Volume{GUID}` device name. The `\\?\Volume{GUID}\`
##     form that FindFirstVolume returns ends in a backslash and would open the
##     file system root, not the volume, so it is never printed as a spelling.
##   * Fitting a width: when the table is wider, the free-text columns shrink
##     first (widest first, to 4 characters, the last one replaced by `~`).
##     If a line is still too wide it is cut at the width with a trailing `~`.
##     A line is never wrapped, and a cut never reaches into the spelling at
##     the start of the line; the spelling is printed whole even when it is
##     wider than the width.
##
## Nothing enumerated is dropped. A disk or volume whose query failed is still
## listed with the failing step, rendered like every other error:
##
##   * a disk with a problem keeps its `disk:N` row (unknown fields are "-")
##     followed by an indented `  ! <step>: <reason> (error N)` line;
##   * a volume that could not be mapped to a disk, or is not on one, goes in a
##     trailing `volumes not mapped to a disk:` section: its spelling, mount
##     points, then the problem or `not on a disk`;
##   * a disk interface that could not be opened, which has no number, goes in
##     a trailing `disk interfaces that could not be read:` section.
##
## A volume that spans several disks is listed under each disk it touches,
## each time with only that disk's extents; the other disks are named in the
## `spanned with` marker.
##
## Mapping a volume that cannot be opened. The extents ioctl needs a handle
## on the volume, and a volume device can refuse even the zero-access open: a
## CreateFile with no access still asks for SYNCHRONIZE | FILE_READ_ATTRIBUTES,
## checked by the I/O manager against the volume device's security descriptor,
## and the volumes of a VHD an administrator attached carry the image file's
## ACL (AttachVirtualDisk with no descriptor), which grants a standard user
## nothing. The object namespace still says where such a volume is: its
## `\??\Volume{GUID}` link names its device object (`\Device\HarddiskVolumeN`)
## and each `\Device\HarddiskN\PartitionM` link names the device object of
## the volume on that partition, whose offset and length the disk's partition
## table gives. `extentsByPartition` is that join; the producer reads the
## links and the tables (disks open for a standard user). It covers basic
## volumes; a volume no partition link names stays unmapped with its reason,
## which includes whatever the fallback itself could not read
## (`refusedProblem`) and, for an access denial, the elevation hint.

include "warnings.inc"
include "strict.inc"

import std/[algorithm, options, sequtils, strutils]
from std/unicode import runeLen, runeSubStr
import vendor/results
import diskpin, errors, openinfo, printable, refusal, summary, units

export diskpin
export printable  # `$` on the Printable fields must resolve wherever the records are seen

{.push raises: [], tags: [], noSideEffect.}

type
  BusType* = enum
    ## STORAGE_BUS_TYPE, in the numeric order of the Windows enum, so the
    ## producer converts with `BusType(value)` where the value is in range.
    ## Each member's string is its word in the BUS column.
    btUnknown = "Unknown", btScsi = "SCSI", btAtapi = "ATAPI", btAta = "ATA",
    btFirewire = "1394", btSsa = "SSA", btFibre = "Fibre", btUsb = "USB",
    btRaid = "RAID", btIscsi = "iSCSI", btSas = "SAS", btSata = "SATA",
    btSd = "SD", btMmc = "MMC", btVirtual = "Virtual",
    btFileBackedVirtual = "FileVirt", btSpaces = "Spaces", btNvme = "NVMe",
    btScm = "SCM", btUfs = "UFS"

  VolumeInfo* = object
    ## Where system text enters: `guidPath` and `device` are identities (opened,
    ## compared with the system's other names) and stay byte-exact, shown only
    ## through `volumeSpelling` / `memberWord`; `mountPoints` and `problem` are
    ## display-only and typed `Printable`, so the producer cannot fill them with
    ## raw system text.
    guidPath*: string                    ## \\?\Volume{GUID}\ as FindFirstVolumeW gives it
    mountPoints*: seq[Printable]         ## E:\ and folder mounts, as the OS reports them
    extents*: seq[tuple[disk: int, off, len: int64]]
    device*: string                      ## the volume's NT device name, `\Device\HarddiskVolumeN` (QueryDosDeviceW of its link); "" = unread
    problem*: Printable                  ## the failing step, rendered ("" when none)

  Unreadable* = object
    ## A disk interface the device tree names but that could not be opened or
    ## queried, so there is no disk number to list it under.
    name*: Printable                     ## the interface path
    problem*: Printable

  ListFailure* = object
    ## Why `windd list` could not enumerate at all (the device tree or the
    ## volume list). Not a copy error: a listing has no source, target,
    ## offset or role, so it has its own type and rendering.
    step*: string                        ## what was being done
    cause*: Cause                        ## the Win32 code and the system's text ("" if none)

  Inventory* = object
    disks*: seq[DiskInfo]
    unmapped*: seq[VolumeInfo]           ## volumes with no known disk (failed or not on a disk)
    unreadable*: seq[Unreadable]

  DiskAttrs* = object
    ## GET_DISK_ATTRIBUTES, the two flags a write is refused on.
    readOnly*, offline*: bool

  PoolKind* = enum
    ## Whether a disk is owned by a volume manager that spreads volumes over disks
    ## behind the file system's back. Decoded from the partition types, so a member
    ## shows no volume of its own.
    pkNone      ## not a member
    pkLdm       ## a Windows dynamic disk (LDM)
    pkSpaces    ## a Storage Spaces pool member

  DiskInfo* = object
    number*: int
    vendor*, product*, serial*: Printable   ## display-only; the pin keeps the byte-exact serial
    size*: int64
    bus*: BusType
    removable*: bool
    logicalSector*, physicalSector*: Option[Unit]   ## none when the device did not say
    maxTransfer*: Option[TransferLimit]            ## the adapter's largest transfer; none when not read
    volumes*: seq[VolumeInfo]
    pin*: Option[DiskPin]                ## none when the layout, descriptor or size was not read
    attrs*: Option[DiskAttrs]            ## none when the attributes were not read (never "false")
    writable*: Option[bool]              ## IOCTL_DISK_IS_WRITABLE: some(false) is a write-protected medium; none when not read (never "true")
    pool*: Option[PoolKind]              ## none when the layout was not read (never "pkNone")
    problem*: Printable                  ## the failing step, rendered ("" when none)

  PartitionEntry* = object
    ## One used entry of a disk's partition table, with the device object its
    ## `\Device\HarddiskN\PartitionM` link names ("" when the link is missing
    ## or could not be read: an entry that maps no volume).
    disk*, number*: int
    off*, len*: int64
    device*: string

func unreadableOf*(name, problem: string): Unreadable =
  Unreadable(name: printable(name), problem: printable(problem))

func partitionLinkName*(disk, number: int): string =
  ## The object manager link of partition `number` on disk `disk`.
  "\\Device\\Harddisk" & $disk & "\\Partition" & $number

func volumeLinkName*(guidPath: string): string =
  ## The volume's `\??\` link as QueryDosDeviceW takes it: "Volume{GUID}" out
  ## of the `\\?\Volume{GUID}\` form FindFirstVolume returns or the bare
  ## `\\?\Volume{GUID}` device name.
  result = guidPath
  result.removeSuffix('\\')
  if result.startsWith("\\\\?\\") or result.startsWith("\\\\.\\"):
    result = result[4 .. ^1]

func extentsByPartition*(volumeDevice: string; parts: openArray[PartitionEntry]):
    seq[tuple[disk: int, off, len: int64]] =
  ## The extents of the volume whose device object is `volumeDevice`: every
  ## partition whose link names that device (object names compare without
  ## case). An empty name is unknown and matches nothing.
  result = @[]
  if volumeDevice.len == 0: return
  for p in parts:
    if p.device.len > 0 and cmpIgnoreCase(p.device, volumeDevice) == 0:
      result.add (disk: p.disk, off: p.off, len: p.len)

func diskSpelling*(d: DiskInfo): string = "disk:" & $d.number

func volumeGuid(v: VolumeInfo): string =
  ## "{GUID}" out of \\?\Volume{GUID}\ (empty when the path has another shape).
  let a = v.guidPath.find('{')
  let b = v.guidPath.rfind('}')
  if a >= 0 and b > a: v.guidPath[a .. b] else: ""

func volumeSpelling*(v: VolumeInfo): Printable =
  for mp in v.mountPoints:
    let m = $mp
    if m.len == 3 and m[0] in Letters and m[1] == ':' and m[2] == '\\':
      return printable("vol:" & m[0].toUpperAscii)
  let g = volumeGuid(v)
  if g.len > 0:
    printable("vol:" & g)
  else:
    printable(v.guidPath)

func clean(p: Printable): string =
  ## One printable line of ASCII text; "-" when there is nothing. The free-text
  ## columns come from the device's ANSI descriptor, so a byte above 0x7f is
  ## not UTF-8 and would print as an invalid sequence: it becomes `?`. Being
  ## pure ASCII afterwards is what lets `cut` and the column widths count bytes.
  result = ($p).strip
  for c in result.mitems:
    if c < ' ' or c >= '\x7f': c = '?'
  if result.len == 0: result = "-"

func cut(s: string; w: int): string =
  ## s (ASCII, see `clean`) within w characters, the last one a `~` when
  ## something was dropped.
  if s.len <= w:
    s
  elif w <= 0:
    ""
  else:
    s[0 ..< w - 1] & "~"

func sizeText(n: int64): string = humanIec(n)

func unitText(u: Option[Unit]): string =
  if u.isSome: $int(u.get) else: "-"

func limitText(t: Option[TransferLimit]): string =
  if t.isNone: return "-"
  let l = t.get
  case l.kind
  of bkBytes: sizeText(l.bytes)
  of bkOpen: "unlimited"

const
  flexFirst = 9      # VENDOR, PRODUCT, SERIAL are columns 9..11
  flexMin = 4
  colSep = "  "
  indent = "  "

func reason*(f: ListFailure): string =
  ## "enumerating volumes (FindFirstVolumeW): Access is denied (error 5)", also
  ## the text a disk or volume carries beside its row.
  stepFailed(f.step, f.cause)

func `$`*(f: ListFailure): string = "listing disks: " & reason(f)

func refusedProblem*(open: ListFailure; fallback: openArray[ListFailure];
                     hint: string): string =
  ## What an unmapped row says for a volume that refused the open: the refusal,
  ## then each failure of the mapping that was tried instead (in the order the
  ## producer read them, so the text is the same on every run), then the hint
  ## ("" when none applies). The fallback's failures are named so the row does
  ## not blame the open for what the fallback could not read.
  result = reason(open)
  for f in fallback:
    result.add "; " & reason(f)
  if hint.len > 0:
    result.add "; " & hint

func openProblem*(step: string; cause: Cause; hint: string): string =
  ## What a disk or an interface says when its own open was refused: the
  ## refusal, then the hint ("" when none applies), as an unmapped volume's
  ## row ends.
  refusedProblem(ListFailure(step: step, cause: cause), [], hint)

type Align = enum aLeft, aRight

const aligns = [aLeft, aRight, aRight, aLeft, aLeft, aRight, aRight, aRight,
                aLeft, aLeft, aLeft, aLeft]
const headers = ["DISK", "SIZE", "BYTES", "BUS", "REM", "LOG", "PHYS", "MAXXFER",
                 "GUARD", "VENDOR", "PRODUCT", "SERIAL"]

func cell(s: string; w: int; a: Align): string =
  let t = cut(s, w)
  if a == aRight:
    align(t, w)
  else:
    alignLeft(t, w)

type DiskColumn* = enum
  ## The disk table's columns, in print order (`headers` and `aligns` follow it).
  dcDisk, dcSize, dcBytes, dcBus, dcRem, dcLog, dcPhys, dcMaxXfer, dcGuard,
  dcVendor, dcProduct, dcSerial

func cellText*(d: DiskInfo; c: DiskColumn; guard = ""): string =
  ## The unclipped text of one cell of `d`'s row, exactly as the table prints it
  ## before a narrow width cuts it. `render` builds its rows from this, so the
  ## confirmation token, cut from the SERIAL or SIZE cell here, is what the table
  ## shows.
  let known = d.size > 0 or d.problem.len == 0
  case c
  of dcDisk: diskSpelling(d)
  of dcSize: (if known: sizeText(d.size) else: "-")
  of dcBytes: (if known: $d.size else: "-")
  of dcBus: $d.bus
  of dcRem: (if d.removable: "yes" else: "no")
  of dcLog: unitText(d.logicalSector)
  of dcPhys: unitText(d.physicalSector)
  of dcMaxXfer: limitText(d.maxTransfer)
  of dcGuard: guard
  of dcVendor: clean(d.vendor)
  of dcProduct: clean(d.product)
  of dcSerial: clean(d.serial)

func diskCells(d: DiskInfo; guard: string): array[12, string] =
  result = default(array[12, string])
  for c in DiskColumn: result[ord(c)] = cellText(d, c, guard)

func clip(line: string; width, keep: int): string =
  ## Cuts a line that is wider than `width` and marks the cut, but never
  ## inside its first `keep` characters (the spelling) or the space after it.
  ## Characters are counted as code points, and a cut never lands inside a
  ## multi-byte sequence (a folder mount point can be any Unicode name).
  let chars = line.runeLen
  if width <= 0 or chars <= width: return line
  let at = max(width - 1, keep + 1)   # the character after the spelling is a space
  if at >= chars:
    line
  else:
    line.runeSubStr(0, at) & "~"

func spansOtherDisks*(v: VolumeInfo; disk: int): bool =
  ## Whether the volume has an extent on a disk other than `disk`.
  for e in v.extents:
    if e.disk != disk: return true
  false

type
  VolumeMember* = object
    ## One volume a write to the disk must lock (`VolumeRef` is spelling.nim's).
    guidPath*: string                    ## \\?\Volume{GUID}\
    device*: string                      ## the NT device name; never empty in a set
    letter*: Option[char]                ## its first drive-letter mount point

  VolumeSet* = object
    ## The volumes of one disk, in the inventory's order: what a write locks.
    disk*: int
    members*: seq[VolumeMember]

func oneVolume*(disk: int; m: VolumeMember): VolumeSet =
  ## The set of exactly one volume: what a volume target locks and what a
  ## source is compared with. The one builder of a one-member set (the whole-disk
  ## set is built member by member from the inventory).
  VolumeSet(disk: disk, members: @[m])

func memberWord*(m: VolumeMember): Printable =
  ## What a message calls a member: its drive letter (`E:`), or its GUID path
  ## when it has none, printable: the one way a member is shown.
  if m.letter.isSome: printable($m.letter.get & ":") else: printable(m.guidPath)

func driveLetter(v: VolumeInfo): Option[char] =
  for mp in v.mountPoints:
    let m = $mp
    if m.len in 2 .. 3 and m[1] == ':' and (m.len == 2 or m[2] == '\\') and m[0] in {'A' .. 'Z', 'a' .. 'z'}:
      return some(m[0].toUpperAscii)
  none(char)

func memberOf*(v: VolumeInfo): VolumeMember =
  ## The member a write locks for volume `v`: the one way a member is built.
  VolumeMember(guidPath: v.guidPath, device: v.device, letter: driveLetter(v))

func guids*(s: VolumeSet): seq[string] =
  ## The members' GUID paths, sorted: what the re-check compares.
  result = @[]
  for m in s.members: result.add m.guidPath
  result.sort()

func holdsExactly*(v: VolumeInfo; e: VolumePin): bool =
  ## Whether the volume's one extent is `e` (disk, offset, length): the volume
  ## at that extent, as the target probe and the write re-check name it.
  v.extents == @[(disk: e.disk, off: e.off, len: e.len)]

func isUnread*(v: VolumeInfo): bool =
  ## Whether the volume was not read: it names no device, or a step failed.
  v.device.len == 0 or v.problem.len > 0

func unmappedUnread*(v: VolumeInfo): bool =
  ## Whether an unmapped volume refuses every disk: its extents were not read
  ## (a problem) and its device is not an optical or floppy drive's
  ## (`\Device\CdRom*`, `\Device\Floppy*`), which is never disk-backed. An
  ## unmapped volume with no problem is on no disk (a drive without media); one
  ## whose device was not read is refused, since it could be anywhere. The one
  ## predicate `volumeSet` and the guard's verdict share.
  if v.problem.len == 0: return false
  const notDisk = ["\\Device\\CdRom", "\\Device\\Floppy"]
  for prefix in notDisk:
    if v.device.len >= prefix.len and cmpIgnoreCase(v.device[0 ..< prefix.len], prefix) == 0:
      return false
  true

func volumeUnread*(v: VolumeInfo): Unread =
  ## The unread verdict's item for a volume: its spelling, then why it is unread
  ## (its problem, or that it names no device).
  let why = if v.problem.len > 0: v.problem else: lit("no device name")
  Unread(kind: ukVolume, item: volumeSpelling(v) & lit(": ") & why)

func volumesUnread*(d: DiskInfo; unmapped: openArray[VolumeInfo]): Option[Unread] =
  ## What was not read about the volumes that decide `d`: first a volume of the
  ## disk that is unread, then any unmapped volume that could still be on it
  ## (`unmappedUnread`). None when every one was read. The one check `volumeSet`
  ## and the guard's verdict share.
  for v in d.volumes:
    if isUnread(v): return some(volumeUnread(v))
  for v in unmapped:
    if unmappedUnread(v): return some(volumeUnread(v))
  none(Unread)

func spansAny*(d: DiskInfo): bool =
  ## Whether a volume of `d` has an extent on another disk. The one check
  ## `volumeSet` and the guard's verdict share.
  for v in d.volumes:
    if spansOtherDisks(v, d.number): return true
  false

func volumeSet*(d: DiskInfo; unmapped: openArray[VolumeInfo]): Result[VolumeSet, Refusal] =
  ## The volumes of `d`, or why there is no set. Refused as unread (about the
  ## target): a volume of the disk with no device name or a problem, and any
  ## unmapped volume with a problem (its extents could not be read, so it could
  ## be on any disk) unless its device is an optical or floppy drive's
  ## (`unmappedUnread`); then a volume of the disk with extents on another disk.
  ## An unmapped volume with no problem is on no disk (a drive without media).
  let u = volumesUnread(d, unmapped)
  if u.isSome:
    return err(Why(kind: wGuard, guard: GuardVerdict(kind: gkUnread,
               unread: u.get)).aboutSide(rDst))
  if spansAny(d):
    return err(Why(kind: wGuard, guard: GuardVerdict(kind: gkSpanned)).aboutSide(rDst))
  var s = VolumeSet(disk: d.number)
  for v in d.volumes:
    s.members.add memberOf(v)
  ok(s)

func extentsOn(v: VolumeInfo; disk: int): seq[tuple[off, len: int64]] =
  result = @[]
  for e in v.extents:
    if e.disk == disk: result.add (e.off, e.len)

func otherDisks(v: VolumeInfo; disk: int): seq[int] =
  result = @[]
  for e in v.extents:
    if e.disk != disk and e.disk notin result: result.add e.disk
  result.sort()

func render*(disks: seq[DiskInfo]; width: int; guards: openArray[string];
             unmapped: seq[VolumeInfo] = @[];
             unreadable: seq[Unreadable] = @[]): string =
  ## `guards` is the GUARD column, one word per disk in `disks`' order (the
  ## caller derives it from refusal.guardWord; inventory does not import guard).
  doAssert guards.len == disks.len, "one guard word per disk"
  proc trailing(): string =
    result = ""
    if unmapped.len > 0:
      result.add "\nvolumes not mapped to a disk:\n"
      for v in unmapped:
        var mounts = v.mountPoints.mapIt($it).join(", ")
        if mounts.len == 0: mounts = "-"
        let why = if v.problem.len > 0: $v.problem else: "not on a disk"
        let spell = $volumeSpelling(v)
        result.add clip(indent & spell & colSep & mounts & colSep & why,
                        width, indent.len + spell.len) & "\n"
    if unreadable.len > 0:
      result.add "\ndisk interfaces that could not be read:\n"
      for u in unreadable:
        result.add clip(indent & $u.name & colSep & $u.problem, width,
                        indent.len + u.name.len) & "\n"
  if disks.len == 0:
    return "no disks found\n" & trailing()

  # ---- disk table ----
  var rows: seq[array[12, string]] = @[]
  for i, d in disks: rows.add diskCells(d, guards[i])
  var w = default(array[12, int])
  for c in 0 .. 11:
    w[c] = headers[c].len
    for r in rows: w[c] = max(w[c], r[c].len)
  proc total(): int =
    result = 0
    for c in 0 .. 11: result += w[c]
    result += colSep.len * 11
  while width > 0 and total() > width:
    var widest = -1
    for c in flexFirst .. 11:
      if w[c] > flexMin and (widest < 0 or w[c] > w[widest]): widest = c
    if widest < 0: break
    dec w[widest]
  proc line(cells: openArray[string]): string =
    var parts: seq[string] = @[]
    for c in 0 .. 11: parts.add cell(cells[c], w[c], aligns[c])
    parts.join(colSep).strip(leading = false)

  var spellW = w[0]
  result = clip(line(headers), width, spellW) & "\n"

  # ---- volume lines: columns aligned over every volume ----
  var volW, offW, lenW = 0
  for d in disks:
    for v in d.volumes:
      volW = max(volW, volumeSpelling(v).len)
      for e in extentsOn(v, d.number):
        offW = max(offW, ($e.off).len)
        lenW = max(lenW, ($e.len).len)

  for i, d in disks:
    result.add clip(line(rows[i]), width, spellW) & "\n"
    if d.problem.len > 0:
      result.add clip(indent & "! " & $d.problem, width, indent.len) & "\n"
    for v in d.volumes:
      let spell = $volumeSpelling(v)
      let others = otherDisks(v, d.number)
      var mounts = v.mountPoints.mapIt($it).join(", ")
      if mounts.len == 0: mounts = "-"
      for e in extentsOn(v, d.number):
        var l = indent & alignLeft(spell, volW) & colSep &
                "off " & align($e.off, offW) & colSep & "len " & align($e.len, lenW)
        if others.len > 0:
          l.add colSep & "spanned with disk" & (if others.len > 1: "s " else: " ") &
                others.join(",")
        l.add colSep & mounts
        if v.problem.len > 0: l.add colSep & "! " & $v.problem
        result.add clip(l, width, indent.len + spell.len) & "\n"
  result.add trailing()

type SourcePlace* = array[What, Place]
  ## Where each handle of the run lives, keyed by what it is. The default is
  ## every place unread, which the guard refuses.

func sourceOnTarget*(src: SourcePlace; s: VolumeSet): Option[What] =
  ## The first handle (in `What` order) that lives on the target: a file on a
  ## member's device, or on the disk itself. An unread place is not a hit here;
  ## the guard refuses it as unread. Never keyed on a volume serial, which
  ## clones share.
  for w in What:
    let p = src[w]
    case p.kind
    of spFile:
      for m in s.members:
        if cmpIgnoreCase(p.device, m.device) == 0: return some(w)
    of spDisk:
      if p.disk == s.disk: return some(w)
    of spUnread, spNone: discard
  none(What)
