## RFC-0002 s1b gate: the system facts (the system, boot, pagefile, dump and VHD
## host volumes, each an NT volume device name). The decoders are pure and are
## tested on hand-built images that follow the x64 SDK layouts byte for byte:
## SYSTEM_PAGEFILE_INFORMATION (NextEntryOffset @0, TotalSize @4, TotalInUse @8,
## PeakUsage @12, PageFileName UNICODE_STRING @16 {Length @16, MaximumLength @18,
## Buffer @24}; 32 bytes, the name follows) and STORAGE_DEPENDENCY_INFO (Version
## @0, NumberEntries @4, TYPE_2 entries of 64 bytes at @8, HostVolumeName @40
## within the entry). Both carry absolute pointers into the reply, so the
## decoders take the address the reply lives at. The last suite calls the real
## system in the container.

import std/[options, strutils, unittest]
import windd/[sysfacts, win32system]

proc put16(b: var seq[byte]; off: int; v: uint16) =
  b[off] = byte(v and 0xFF)
  b[off + 1] = byte(v shr 8)

proc put32(b: var seq[byte]; off: int; v: uint32) =
  for i in 0 ..< 4: b[off + i] = byte((v shr (8 * i)) and 0xFF)

proc put64(b: var seq[byte]; off: int; v: uint64) =
  put32(b, off, uint32(v and 0xFFFFFFFF'u64))
  put32(b, off + 4, uint32(v shr 32))

proc wide(s: string; nul = false): seq[byte] =
  for c in s:
    result.add byte(c)
    result.add 0'u8
  if nul: result.add [0'u8, 0'u8]

const base = 0x1000_0000'u64

proc pagefileImage(names: openArray[string]): seq[byte] =
  ## One SYSTEM_PAGEFILE_INFORMATION per name, each followed by its name (not
  ## NUL-terminated), NextEntryOffset chaining, 0 on the last.
  var at = 0
  for i, n in names:
    let w = wide(n)
    let size = 32 + w.len
    result.setLen(at + size)
    put32(result, at + 0, if i == names.high: 0'u32 else: uint32(size))
    put32(result, at + 4, 262144)
    put16(result, at + 16, uint16(w.len))
    put16(result, at + 18, uint16(w.len))
    put64(result, at + 24, base + uint64(at + 32))
    for j in 0 ..< w.len: result[at + 32 + j] = w[j]
    at += size

proc dependencyImage(hosts: openArray[string]; version = 2'u32): seq[byte] =
  var strAt = 8 + 64 * hosts.len
  result.setLen(strAt)
  put32(result, 0, version)
  put32(result, 4, uint32(hosts.len))
  for i, h in hosts:
    let w = wide(h, nul = true)
    put32(result, 8 + 64 * i + 28, 1)                         # AncestorLevel
    put64(result, 8 + 64 * i + 40, base + uint64(strAt))      # HostVolumeName
    result.add w
    strAt += w.len

suite "utf-16 text":
  test "REG_SZ is read up to its NUL":
    check parseRegSz(wide("\\Device\\HarddiskVolume1", nul = true)) == "\\Device\\HarddiskVolume1"
    check parseRegSz(wide("abc")) == "abc"            # a value with no NUL
    check parseRegSz(wide("ab", nul = true) & wide("junk")) == "ab"
  test "REG_MULTI_SZ splits at NULs and ends at the empty string":
    check parseMultiSz(wide("a", true) & wide("bc", true) & @[0'u8, 0]) == @["a", "bc"]
    check parseMultiSz(wide("a", true) & wide("bc", true)) == @["a", "bc"]   # no final NUL
    check parseMultiSz(@[0'u8, 0]).len == 0
    check parseMultiSz(newSeq[byte]()).len == 0
  test "a surrogate pair is one character, an odd trailing byte is dropped":
    check parseRegSz(@[0x3D'u8, 0xD8, 0x00, 0xDE]) == "\xF0\x9F\x98\x80"
    check parseRegSz(wide("ab") & @[0x41'u8]) == "ab"

suite "path forms":
  test "the NT prefix is stripped":
    check winPath("\\??\\C:\\pagefile.sys") == "C:\\pagefile.sys"
    check winPath("C:\\pagefile.sys") == "C:\\pagefile.sys"
  test "a volume-GUID NT path becomes the Win32 volume path":
    check winPath("\\??\\Volume{11111111-2222-3333-4444-555555555555}\\pagefile.sys") ==
      "\\\\?\\Volume{11111111-2222-3333-4444-555555555555}\\pagefile.sys"
  test "the Volume{ word matches without case, in a pagefile entry and a path":
    const g = "11111111-2222-3333-4444-555555555555"
    check winPath("\\??\\volume{" & g & "}\\pagefile.sys") ==
      "\\\\?\\Volume{" & g & "}\\pagefile.sys"
    check winPath("\\??\\VOLUME{" & g & "}\\pagefile.sys") ==
      "\\\\?\\Volume{" & g & "}\\pagefile.sys"
    check resolvablePath("\\\\?\\volume{" & g & "}\\pagefile.sys")
    check resolvablePath("\\\\?\\VOLUME{" & g & "}\\x")
    check not resolvablePath("\\\\?\\volume{x\\pagefile.sys")
  test "only a drive-absolute or volume-GUID path is resolvable":
    check resolvablePath("C:\\pagefile.sys")
    check resolvablePath("d:\\x\\dump.sys")
    check resolvablePath("\\\\?\\Volume{11111111-2222-3333-4444-555555555555}\\pagefile.sys")
    check not resolvablePath("Volume{11111111-2222-3333-4444-555555555555}\\pagefile.sys")
    check not resolvablePath("pagefile.sys")
    check not resolvablePath("C:pagefile.sys")                    # drive-relative
    check not resolvablePath("\\pagefile.sys")                    # current-drive rooted
    check not resolvablePath("\\\\server\\share\\pagefile.sys")
    check not resolvablePath("\\\\?\\GLOBALROOT\\Device\\HarddiskVolume3\\pagefile.sys")
    check not resolvablePath("\\\\?\\Volume{x\\pagefile.sys")      # no closing brace
    check not resolvablePath("")
  test "a PagingFiles entry is its path, without the sizes":
    check pagingPath("?:\\pagefile.sys") == "?:\\pagefile.sys"
    check pagingPath("D:\\pagefile.sys 0 0") == "D:\\pagefile.sys"
    check pagingPath("D:\\my dir\\pagefile.sys 1024 2048") == "D:\\my dir\\pagefile.sys"
    check pagingPath("  D:\\pagefile.sys  0  0 ") == "D:\\pagefile.sys"
  test "'?:' means the system volume":
    check onSystemVolume("?:\\pagefile.sys")
    check not onSystemVolume("C:\\pagefile.sys")

suite "the live pagefile list":
  test "no bytes is no pagefile, which is a read fact":
    check parsePageFileInfo(@[], 0, base) == some(newSeq[string]())
  test "one entry":
    let b = pagefileImage(["\\??\\C:\\pagefile.sys"])
    check parsePageFileInfo(b, b.len, base) == some(@["C:\\pagefile.sys"])
  test "entries are chained by NextEntryOffset":
    let b = pagefileImage(["\\??\\C:\\pagefile.sys", "\\??\\D:\\pagefile.sys"])
    check parsePageFileInfo(b, b.len, base) == some(@["C:\\pagefile.sys", "D:\\pagefile.sys"])
  test "a short or inconsistent reply is unread, never an empty list":
    let b = pagefileImage(["\\??\\C:\\pagefile.sys"])
    check parsePageFileInfo(b, 20, base).isNone                  # header not whole
    check parsePageFileInfo(b, b.len - 2, base).isNone           # name cut
    var wrongBase = parsePageFileInfo(b, b.len, base + 4)        # pointer off the entry
    check wrongBase.isNone
    var loop = b
    put32(loop, 0, 16)                                           # next entry inside this one
    check parsePageFileInfo(loop, loop.len, base).isNone
  test "the byte count bounds the read, not the buffer":
    let b = pagefileImage(["\\??\\C:\\pagefile.sys"])
    check parsePageFileInfo(b & newSeq[byte](64), b.len, base) == some(@["C:\\pagefile.sys"])

suite "the VHD host volumes":
  test "HostVolumeName of each entry":
    let hv = "\\\\?\\Volume{11111111-2222-3333-4444-555555555555}\\"
    let b = dependencyImage([hv])
    check parseHostVolumes(b, b.len, base) == some(@[hv])
  test "no entries is no host":
    let b = dependencyImage([])
    check parseHostVolumes(b, b.len, base) == some(newSeq[string]())
  test "entries that name nothing are unread, not no host":
    let b = dependencyImage(["", ""])
    check parseHostVolumes(b, b.len, base).isNone
  test "one entry naming nothing among named ones makes the fact unread":
    let hv = "\\\\?\\Volume{11111111-2222-3333-4444-555555555555}\\"
    let b = dependencyImage([hv, ""])
    check parseHostVolumes(b, b.len, base).isNone
    let c = dependencyImage(["", hv])
    check parseHostVolumes(c, c.len, base).isNone
  test "a version 1 reply, a short one or a stray pointer is unread":
    let hv = "\\\\?\\Volume{11111111-2222-3333-4444-555555555555}\\"
    let b = dependencyImage([hv])
    check parseHostVolumes(dependencyImage([hv], 1), b.len, base).isNone
    check parseHostVolumes(b, 7, base).isNone
    check parseHostVolumes(b, 8 + 63, base).isNone
    check parseHostVolumes(b, b.len, base + 8).isNone

suite "the trace words":
  test "each fact is its devices, none, or unread":
    check factWords(SystemFacts()) ==
      "system=unread boot=unread pagefiles=unread dump=unread host=unread"
    let f = SystemFacts(system: some("\\Device\\HarddiskVolume3"),
                        boot: some("\\Device\\HarddiskVolume1"),
                        pagefiles: some(@["\\Device\\HarddiskVolume3", "\\Device\\HarddiskVolume4"]),
                        dump: some(none(string)), host: some(newSeq[string]()))
    check factWords(f) == "system=\\Device\\HarddiskVolume3 boot=\\Device\\HarddiskVolume1 " &
      "pagefiles=\\Device\\HarddiskVolume3|\\Device\\HarddiskVolume4 dump=none host=none"
    check factWords(SystemFacts(pagefiles: some(newSeq[string]()))).contains("pagefiles=none ")
    check factWords(SystemFacts(host: some(@["\\Device\\HarddiskVolume5", "\\Device\\HarddiskVolume6"]))).endsWith(
      "host=\\Device\\HarddiskVolume5|\\Device\\HarddiskVolume6")
    check factWords(SystemFacts(host: some(newSeq[string]()))).endsWith("host=none")
    check factWords(SystemFacts(dump: some(some("\\Device\\HarddiskVolume9")))).contains(
      "dump=\\Device\\HarddiskVolume9 ")

suite "the real system (container)":
  # Asserted: the Windows volume is found and is an NT device name. Every other
  # fact is read or unread and the call returns; which one depends on the
  # machine (a container may have no SystemPartition value, no firmware boot
  # device, or a pagefile list the host answers differently), so none is
  # pinned. Any device a fact does name starts with \Device\.
  test "the system volume is found, every other fact is read or unread":
    let f = readSystemFacts()
    check f.system.isSome
    check f.system.get.startsWith("\\Device\\")
    if f.boot.isSome: check f.boot.get.startsWith("\\Device\\")
    if f.pagefiles.isSome:
      for p in f.pagefiles.get: check p.startsWith("\\Device\\")
    if f.dump.isSome and f.dump.get.isSome: check f.dump.get.get.startsWith("\\Device\\")
    if f.host.isSome:
      for h in f.host.get: check h.startsWith("\\Device\\")
    check factWords(f).startsWith("system=\\Device\\")
  test "it is the same answer twice":
    check readSystemFacts() == readSystemFacts()
