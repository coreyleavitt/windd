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
##     MAXXFER (the adapter's largest single transfer, IEC), then the free
##     text VENDOR, PRODUCT, SERIAL ("-" when empty).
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
## A volume that spans several disks is listed under each disk it touches,
## each time with only that disk's extents; the other disks are named in the
## `spanned with` marker.

import std/[algorithm, strutils]
import summary

type
  BusType* = enum
    btUnknown, btScsi, btAtapi, btAta, btFirewire, btSsa, btFibre, btUsb, btRaid,
    btIscsi, btSas, btSata, btSd, btMmc, btVirtual, btFileBackedVirtual, btSpaces,
    btNvme, btScm, btUfs
      ## STORAGE_BUS_TYPE, in the numeric order of the Windows enum, so the
      ## producer converts with `BusType(value)` where the value is in range.

  VolumeInfo* = object
    guidPath*: string                    ## \\?\Volume{GUID}\ as FindFirstVolumeW gives it
    mountPoints*: seq[string]            ## E:\ and folder mounts, as the OS reports them
    extents*: seq[tuple[disk: int, off, len: int64]]

  DiskInfo* = object
    number*: int
    vendor*, product*, serial*: string
    size*: int64
    bus*: BusType
    removable*: bool
    logicalSector*, physicalSector*, maxTransfer*: int
    volumes*: seq[VolumeInfo]

proc busName*(b: BusType): string =
  case b
  of btUnknown: "Unknown"
  of btScsi: "SCSI"
  of btAtapi: "ATAPI"
  of btAta: "ATA"
  of btFirewire: "1394"
  of btSsa: "SSA"
  of btFibre: "Fibre"
  of btUsb: "USB"
  of btRaid: "RAID"
  of btIscsi: "iSCSI"
  of btSas: "SAS"
  of btSata: "SATA"
  of btSd: "SD"
  of btMmc: "MMC"
  of btVirtual: "Virtual"
  of btFileBackedVirtual: "FileVirt"
  of btSpaces: "Spaces"
  of btNvme: "NVMe"
  of btScm: "SCM"
  of btUfs: "UFS"

proc diskSpelling*(d: DiskInfo): string = "disk:" & $d.number

proc volumeGuid(v: VolumeInfo): string =
  ## "{GUID}" out of \\?\Volume{GUID}\ (empty when the path has another shape).
  let a = v.guidPath.find('{')
  let b = v.guidPath.rfind('}')
  if a >= 0 and b > a: v.guidPath[a .. b] else: ""

proc volumeSpelling*(v: VolumeInfo): string =
  for m in v.mountPoints:
    if m.len == 3 and m[0] in Letters and m[1] == ':' and m[2] == '\\':
      return "vol:" & m[0].toUpperAscii
  let g = volumeGuid(v)
  if g.len > 0:
    "vol:" & g
  else:
    v.guidPath

proc clean(s: string): string =
  ## One printable line of ASCII-ish text; "-" when there is nothing.
  result = s.strip
  for c in result.mitems:
    if c < ' ' or c == '\x7f': c = '?'
  if result.len == 0: result = "-"

proc cut(s: string; w: int): string =
  ## s within w characters, the last one a `~` when something was dropped.
  if s.len <= w:
    s
  elif w <= 0:
    ""
  else:
    s[0 ..< w - 1] & "~"

proc numOrDash(n: int): string =
  if n > 0: $n else: "-"

proc sizeText(n: int64): string = humanIec(n)

const
  flexFirst = 8      # VENDOR, PRODUCT, SERIAL are columns 8..10
  flexMin = 4
  colSep = "  "
  indent = "  "

type Align = enum aLeft, aRight

const aligns = [aLeft, aRight, aRight, aLeft, aLeft, aRight, aRight, aRight,
                aLeft, aLeft, aLeft]
const headers = ["DISK", "SIZE", "BYTES", "BUS", "REM", "LOG", "PHYS", "MAXXFER",
                 "VENDOR", "PRODUCT", "SERIAL"]

proc cell(s: string; w: int; a: Align): string =
  let t = cut(s, w)
  if a == aRight:
    align(t, w)
  else:
    alignLeft(t, w)

proc diskCells(d: DiskInfo): array[11, string] =
  [diskSpelling(d), sizeText(d.size), $d.size, busName(d.bus),
   (if d.removable: "yes" else: "no"), numOrDash(d.logicalSector),
   numOrDash(d.physicalSector),
   (if d.maxTransfer > 0: sizeText(d.maxTransfer) else: "-"),
   clean(d.vendor), clean(d.product), clean(d.serial)]

proc clip(line: string; width, keep: int): string =
  ## Cuts a line that is wider than `width` and marks the cut, but never
  ## inside its first `keep` characters (the spelling) or the space after it.
  if width <= 0 or line.len <= width: return line
  let at = max(width - 1, keep + 1)   # the character after the spelling is a space
  if at >= line.len:
    line
  else:
    line[0 ..< at] & "~"

proc extentsOn(v: VolumeInfo; disk: int): seq[tuple[off, len: int64]] =
  for e in v.extents:
    if e.disk == disk: result.add (e.off, e.len)

proc otherDisks(v: VolumeInfo; disk: int): seq[int] =
  for e in v.extents:
    if e.disk != disk and e.disk notin result: result.add e.disk
  result.sort()

proc render*(disks: seq[DiskInfo]; width: int): string =
  if disks.len == 0: return "no disks found\n"

  # ---- disk table ----
  var rows: seq[array[11, string]]
  for d in disks: rows.add diskCells(d)
  var w: array[11, int]
  for c in 0 .. 10:
    w[c] = headers[c].len
    for r in rows: w[c] = max(w[c], r[c].len)
  proc total(): int =
    for c in 0 .. 10: result += w[c]
    result += colSep.len * 10
  while width > 0 and total() > width:
    var widest = -1
    for c in flexFirst .. 10:
      if w[c] > flexMin and (widest < 0 or w[c] > w[widest]): widest = c
    if widest < 0: break
    dec w[widest]
  proc line(cells: openArray[string]): string =
    var parts: seq[string]
    for c in 0 .. 10: parts.add cell(cells[c], w[c], aligns[c])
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
    for v in d.volumes:
      let spell = volumeSpelling(v)
      let others = otherDisks(v, d.number)
      var mounts = v.mountPoints.join(", ")
      if mounts.len == 0: mounts = "-"
      for e in extentsOn(v, d.number):
        var l = indent & alignLeft(spell, volW) & colSep &
                "off " & align($e.off, offW) & colSep & "len " & align($e.len, lenW)
        if others.len > 0:
          l.add colSep & "spanned with disk" & (if others.len > 1: "s " else: " ") &
                others.join(",")
        l.add colSep & mounts
        result.add clip(l, width, indent.len + spell.len) & "\n"
