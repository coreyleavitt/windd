## The system facts (RFC-0002 s1b): which volumes the running system lives on,
## and the decoders that find them. Pure: win32system.nim makes the calls, this
## module owns the type (so the guard can import it without an I/O module) and
## reads the bytes the calls return.
##
## Every fact is an NT volume device name (`\Device\HarddiskVolume3`), never a
## drive letter or a disk number. An `Option` that is `none` is a fact that
## could not be read, never one that is absent: "no pagefile" is
## `some(@[])` and so is "not booted from a VHD"; "no dedicated dump" is
## `some(none(string))`. The guard refuses the disks an unread fact could be
## about.

include "warnings.inc"
include "strict.inc"

import std/[options, strutils]
from std/unicode import Rune, `$`
import layout, win32types

{.push raises: [], tags: [], noSideEffect.}

type
  SystemRole* = enum
    srSystem = "system", srBoot = "boot", srPagefile = "pagefile", srDump = "dump",
    srHost = "host"

  SystemFacts* = object
    system*: Option[string]           ## the Windows volume (hiberfil.sys and swapfile.sys live here)
    boot*: Option[string]             ## the firmware system partition
    pagefiles*: Option[seq[string]]   ## the volumes holding a pagefile; @[] is none
    dump*: Option[Option[string]]     ## the DedicatedDumpFile volume; some(none) is no dedicated dump
    host*: Option[seq[string]]        ## the volumes holding the booted VHD chain; @[] is not VHD-booted

# ---- UTF-16 ----

func decodeUtf16(b: openArray[byte]; first, count: int): string =
  ## `count` bytes of UTF-16LE from `first`; an odd trailing byte and a lone
  ## surrogate are dropped.
  result = ""
  var units = newSeq[uint16]()
  var i = first
  let stop = first + (count div 2) * 2
  while i < stop:
    units.add uint16(b[i]) or (uint16(b[i + 1]) shl 8)
    i += 2
  var k = 0
  while k < units.len:
    let u = uint32(units[k])
    if u in 0xD800'u32 .. 0xDBFF'u32:
      if k + 1 < units.len and uint32(units[k + 1]) in 0xDC00'u32 .. 0xDFFF'u32:
        result.add $Rune(int(0x10000'u32 + ((u - 0xD800'u32) shl 10) + (uint32(units[k + 1]) - 0xDC00'u32)))
        inc k
    elif u notin 0xDC00'u32 .. 0xDFFF'u32:
      result.add $Rune(int(u))
    inc k

func parseRegSz*(b: openArray[byte]): string =
  ## A REG_SZ value: the text up to the first NUL (or all of it, for a value
  ## stored without one).
  var n = 0
  while n + 1 < b.len and (b[n] != 0 or b[n + 1] != 0): n += 2
  decodeUtf16(b, 0, n)

func parseMultiSz*(b: openArray[byte]): seq[string] =
  ## A REG_MULTI_SZ value: the strings up to the first empty one (or the end).
  result = @[]
  var start = 0
  var i = 0
  while i + 1 < b.len:
    if b[i] == 0 and b[i + 1] == 0:
      if i == start: return
      result.add decodeUtf16(b, start, i - start)
      start = i + 2
    i += 2
  if b.len - start >= 2: result.add decodeUtf16(b, start, b.len - start)

# ---- path forms ----

func startsWithNoCase(s, prefix: string): bool =
  ## Object and path names compare without case, so a `volume{` entry names the
  ## same volume as `Volume{`.
  s.len >= prefix.len and cmpIgnoreCase(s[0 ..< prefix.len], prefix) == 0

func winPath*(p: string): string =
  ## The Win32 spelling of an NT path: `\??\C:\x` is `C:\x`, and
  ## `\??\Volume{GUID}\x` is `\\?\Volume{GUID}\x` (stripped, it would be a
  ## relative path). The `Volume{` word matches without case and is written in
  ## its usual spelling.
  const nt = "\\??\\Volume{"
  if p.startsWithNoCase(nt): "\\\\?\\Volume{" & p[nt.len .. ^1]
  elif p.startsWith("\\??\\"): p[4 .. ^1]
  else: p

func resolvablePath*(p: string): bool =
  ## Whether a Win32 path names its volume by itself: `X:\...` or
  ## `\\?\Volume{...}\...`. Any other shape (relative, drive-relative, rooted,
  ## UNC, GLOBALROOT) would be resolved against the current directory or not
  ## at all, so no volume may be read from it.
  if p.len >= 3 and p[0] in Letters and p[1] == ':' and p[2] == '\\': return true
  const head = "\\\\?\\Volume{"
  if p.startsWithNoCase(head):
    let close = p.find('}', head.len)
    return close > head.len and close + 1 < p.len and p[close + 1] == '\\'
  false

func pagingPath*(entry: string): string =
  ## The path of a PagingFiles entry. The entry is `path initial maximum`
  ## (`D:\pagefile.sys 0 0`), and the path may hold spaces, so the trailing
  ## numeric words are dropped, not the first word kept.
  var words = entry.splitWhitespace
  var dropped = 0
  while words.len > 1 and dropped < 2 and words[^1].allCharsInSet(Digits):
    discard words.pop
    inc dropped
  words.join(" ")

func onSystemVolume*(path: string): bool =
  ## `?:\pagefile.sys` is the system-managed pagefile on the system volume.
  path.startsWith("?:")

# ---- the replies ----

func validBytes(b: openArray[byte]; returned: int): int = max(0, min(b.len, returned))

func pointedString(b: openArray[byte]; n: int; p: uint64; base: uint64;
                   least, length: int): Option[string] =
  ## The `length` bytes of UTF-16 an absolute pointer `p` in a reply that
  ## starts at address `base` names, if they lie wholly in the first `n` bytes
  ## and not before `least`. `length` < 0 means NUL-terminated.
  if p < base: return none(string)
  let off64 = p - base
  if off64 < uint64(least) or off64 > uint64(n): return none(string)
  let off = int(off64)
  if length >= 0:
    if length > n - off: return none(string)
    return some(decodeUtf16(b, off, length))
  var e = off
  while e + 1 < n and (b[e] != 0 or b[e + 1] != 0): e += 2
  if e + 1 >= n: return none(string)      # no terminator inside the reply
  some(decodeUtf16(b, off, e - off))

func parsePageFileInfo*(b: openArray[byte]; returned: int; base: uint64): Option[seq[string]] =
  ## SystemPageFileInformation: a chain of SYSTEM_PAGEFILE_INFORMATION, each
  ## followed by its name, whose Buffer is an absolute pointer into the reply
  ## (`base` is where the reply lives). Names come back as Win32 paths. No bytes
  ## is no pagefile; a reply that does not hold together is none (unread), never
  ## a shorter list.
  let n = validBytes(b, returned)
  if n == 0: return some(newSeq[string]())
  var names = newSeq[string]()
  var at = 0
  for _ in 0 .. n div sizeof(SystemPagefileInformation):
    if at < 0 or n - at < sizeof(SystemPagefileInformation): return none(seq[string])
    let rest = @(b.toOpenArray(at, at + sizeof(SystemPagefileInformation) - 1))
    let len = int(read(rest, SystemPagefileInformation, pageFileName).length)
    let ptrv = cast[uint64](read(rest, SystemPagefileInformation, pageFileName).buffer)
    let name = pointedString(b, n, ptrv, base, at + sizeof(SystemPagefileInformation), len)
    if name.isNone: return none(seq[string])
    names.add winPath(name.get)
    let next = int(read(rest, SystemPagefileInformation, nextEntryOffset))
    if next == 0: return some(names)
    if next < sizeof(SystemPagefileInformation) or next > n - at: return none(seq[string])
    at += next
  none(seq[string])

func parseHostVolumes*(b: openArray[byte]; returned: int; base: uint64): Option[seq[string]] =
  ## STORAGE_DEPENDENCY_INFO version 2: the HostVolumeName of each entry
  ## (`\\?\Volume{GUID}\`), NUL-terminated strings the entries point at inside
  ## the reply. None unless the header says version 2 and every entry and
  ## string lies in the bytes returned, and None if any entry names no volume
  ## (its disk would go unguarded).
  let n = validBytes(b, returned)
  if not present(n, StorageDependencyInfo, numberEntries): return none(seq[string])
  if read(b, StorageDependencyInfo, version) != STORAGE_DEPENDENCY_INFO_VERSION_2:
    return none(seq[string])
  let count = int(read(b, StorageDependencyInfo, numberEntries))
  let entriesAt = sizeof(StorageDependencyInfo)
  if count < 0 or count > (n - entriesAt) div sizeof(StorageDependencyEntry2):
    return none(seq[string])
  var hosts = newSeq[string]()
  for i in 0 ..< count:
    let at = entriesAt + i * sizeof(StorageDependencyEntry2)
    let rest = @(b.toOpenArray(at, at + sizeof(StorageDependencyEntry2) - 1))
    let p = cast[uint64](read(rest, StorageDependencyEntry2, hostVolumeName))
    let name = pointedString(b, n, p, base, entriesAt + count * sizeof(StorageDependencyEntry2), -1)
    if name.isNone: return none(seq[string])
    if name.get.len == 0: return none(seq[string])    # an entry that names no volume: its disk is unguarded, so the fact is unread
    hosts.add name.get
  some(hosts)

# ---- the trace words ----

func devices(v: seq[string]): string =
  if v.len == 0: "none" else: v.join("|")

func factWords*(f: SystemFacts): string =
  ## `system=<device|unread> boot=... pagefiles=<d1|d2|none|unread> dump=...
  ## host=...`: the body of the `system` trace line. A device is never the
  ## word `none` or `unread`.
  func one(v: Option[string]): string = (if v.isSome: v.get else: "unread")
  func nested(v: Option[Option[string]]): string =
    if v.isNone: "unread" elif v.get.isNone: "none" else: v.get.get
  "system=" & one(f.system) & " boot=" & one(f.boot) & " pagefiles=" &
    (if f.pagefiles.isSome: devices(f.pagefiles.get) else: "unread") &
    " dump=" & nested(f.dump) & " host=" & (if f.host.isSome: devices(f.host.get) else: "unread")
