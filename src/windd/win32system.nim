## The producer of the system facts (RFC-0002 s1b): the calls behind
## `readSystemFacts`. The type and the decoders are sysfacts.nim's and pure;
## this module only makes the calls. Nothing here needs elevation, and the only
## handle it opens (the system volume, for the VHD host query) is opened with
## no access.
##
## A fact that cannot be read is `none`, never absent (sysfacts.nim): a refused
## registry key, a failed call and a reply that does not hold together all give
## `none`, and the guard refuses the disks that fact could be about. An
## absent registry value is an answer where the value's absence means
## something (no DedicatedDumpFile is no dedicated dump), and `none` where it
## does not (no SystemPartition value sends the boot lookup to its fallback).
##
## Every fact is an NT volume device name. A path is mapped to its volume with
## GetVolumePathNameW and the volume's GUID name, never by its drive letter,
## so a folder mount and a letterless volume map the same way.

include "warnings.inc"

import std/[options, strutils]
import vendor/results
import inventory, sysfacts, wide, win32, win32inventory, win32own, wincodes

{.push raises: [].}

const
  errVirtdiskNotVirtualDisk = Win32Code(0xC03A0015'u32)  # the volume is not a VHD's
  pathUnits = 1024

# ---- volumes ----

proc trimmed(w: openArray[uint16]; n: int): string =
  fromWide(w.toOpenArray(0, max(0, min(n, w.len)) - 1))

proc volumeRoot(path: string): Option[string] =
  ## The mount point the Win32 path lies under (`C:\`, or a folder mount).
  let w = toWide(path)
  var buf = newSeq[uint16](pathUnits)
  if getVolumePathNameW(addr w[0], addr buf[0], DWORD(buf.len)) == 0: return none(string)
  var n = 0
  while n < buf.len and buf[n] != 0: inc n
  if n == 0: return none(string)
  some(trimmed(buf, n))

proc volumeGuidPath(root: string): Option[string] =
  ## `\\?\Volume{GUID}\` of the volume mounted at `root`.
  let w = toWide(root)
  var buf = newSeq[uint16](pathUnits)
  if getVolumeNameForVolumeMountPointW(addr w[0], addr buf[0], DWORD(buf.len)) == 0:
    return none(string)
  var n = 0
  while n < buf.len and buf[n] != 0: inc n
  if n == 0: return none(string)
  some(trimmed(buf, n))

proc deviceOfGuid(guidPath: string): Option[string] =
  ## The NT device (`\Device\HarddiskVolume3`) behind a volume GUID name, from
  ## its `\??\Volume{GUID}` link: no handle.
  let t = dosDeviceTarget(volumeLinkName(guidPath))
  if t.isErr or t.get.len == 0: return none(string)
  some(t.get)

proc deviceOfPath*(path: string): Option[string] =
  ## The NT device of the volume `path` lies on.
  let root = volumeRoot(path)
  if root.isNone: return none(string)
  let guid = volumeGuidPath(root.get)
  if guid.isNone: return none(string)
  deviceOfGuid(guid.get)

proc windowsDirectory(): Option[string] =
  var buf = newSeq[uint16](pathUnits)
  let n = int(getSystemWindowsDirectoryW(addr buf[0], DWORD(buf.len)))
  if n == 0 or n >= buf.len: return none(string)
  some(trimmed(buf, n))

# ---- the registry ----

type RegValue = Option[Option[seq[byte]]]
  ## none: unread. some(none): the value is absent.

proc regValue(subKey, name: string; flags: DWORD): RegValue =
  let key = toWide(subKey)
  let val = toWide(name)
  var size: DWORD
  for attempt in 0 ..< 4:
    # Sized first, then read; the value may grow between the two.
    let sized = regGetValueW(cast[pointer](HKEY_LOCAL_MACHINE), addr key[0], addr val[0],
                             flags, nil, nil, addr size)
    if sized == int32(errFileNotFound) or sized == int32(errPathNotFound):
      return some(none(seq[byte]))
    if sized != 0 and sized != int32(errMoreData): return none(Option[seq[byte]])
    var data = newSeq[byte](int(size) + 2)
    var got = DWORD(data.len)
    let r = regGetValueW(cast[pointer](HKEY_LOCAL_MACHINE), addr key[0], addr val[0],
                         flags, nil, addr data[0], addr got)
    if r == 0:
      data.setLen(int(got))
      return some(some(data))
    if r == int32(errFileNotFound) or r == int32(errPathNotFound):
      return some(none(seq[byte]))
    if r != int32(errMoreData): return none(Option[seq[byte]])
    size = got
  none(Option[seq[byte]])

const
  setupKey = "SYSTEM\\Setup"
  controlKey = "SYSTEM\\CurrentControlSet\\Control"
  memoryKey = "SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Memory Management"
  crashKey = "SYSTEM\\CurrentControlSet\\Control\\CrashControl"

# ---- the facts ----

proc systemVolume(): Option[string] =
  let dir = windowsDirectory()
  if dir.isNone: return none(string)
  deviceOfPath(dir.get & "\\")

proc bootVolume(): Option[string] =
  ## HKLM\SYSTEM\Setup\SystemPartition, which the kernel rewrites at every boot;
  ## else FirmwareBootDevice's ARC name through \ArcName and the partition link.
  let sp = regValue(setupKey, "SystemPartition", RRF_RT_REG_SZ)
  if sp.isSome and sp.get.isSome:
    let v = parseRegSz(sp.get.get)
    if v.len > 0: return some(v)
  let fb = regValue(controlKey, "FirmwareBootDevice", RRF_RT_REG_SZ)
  if fb.isNone or fb.get.isNone: return none(string)
  let arc = parseRegSz(fb.get.get)
  if arc.len == 0: return none(string)
  let part = symbolicLinkTarget("\\ArcName\\" & arc)      # \Device\Harddisk0\Partition1
  if part.isErr or part.get.len == 0: return none(string)
  let vol = symbolicLinkTarget(part.get)                  # \Device\HarddiskVolume1
  if vol.isErr or vol.get.len == 0: return none(string)
  some(vol.get)

proc livePagefiles(): Option[seq[string]] =
  ## SystemPageFileInformation, grown until it fits.
  var buf = newSeq[byte](4096)
  for attempt in 0 ..< 8:
    var returned: uint32
    let st = ntQuerySystemInformation(systemPageFileInformationClass, addr buf[0],
                                      uint32(buf.len), addr returned)
    if st == STATUS_INFO_LENGTH_MISMATCH:
      buf = newSeq[byte](max(buf.len * 2, int(returned) + 4096))
      continue
    if ntFailed(st): return none(seq[string])
    return parsePageFileInfo(buf, int(returned), cast[uint64](addr buf[0]))
  none(seq[string])

proc pagefilePaths(): Option[seq[string]] =
  ## The Win32 paths of the pagefiles: the live list, else ExistingPageFiles,
  ## else PagingFiles (where `?:` is the system volume).
  let live = livePagefiles()
  if live.isSome: return live
  let ex = regValue(memoryKey, "ExistingPageFiles", RRF_RT_REG_MULTI_SZ)
  if ex.isSome and ex.get.isSome:
    var paths: seq[string]
    for e in parseMultiSz(ex.get.get): paths.add winPath(e)
    return some(paths)
  let pf = regValue(memoryKey, "PagingFiles", RRF_RT_REG_MULTI_SZ)
  if pf.isNone: return none(seq[string])
  var paths: seq[string]
  if pf.get.isSome:
    for e in parseMultiSz(pf.get.get):
      let p = pagingPath(e)
      if p.len > 0: paths.add p
  some(paths)

proc pagefileVolumes(system: Option[string]): Option[seq[string]] =
  let paths = pagefilePaths()
  if paths.isNone: return none(seq[string])
  var devices: seq[string]
  for p in paths.get:
    var dev: Option[string]
    let w = winPath(p)
    if onSystemVolume(w): dev = system
    elif resolvablePath(w): dev = deviceOfPath(w)     # else it would resolve against the cwd: unread
    if dev.isNone: return none(seq[string])     # one unmapped file: the list is unread
    if dev.get notin devices: devices.add dev.get
  some(devices)

proc dumpVolume(): Option[Option[string]] =
  ## DedicatedDumpFile's volume. An absent or empty value is no dedicated dump.
  let v = regValue(crashKey, "DedicatedDumpFile", RRF_RT_REG_SZ)
  if v.isNone: return none(Option[string])
  if v.get.isNone: return some(none(string))
  let path = winPath(parseRegSz(v.get.get))
  if path.len == 0: return some(none(string))
  if not resolvablePath(path): return none(Option[string])
  let dev = deviceOfPath(path)
  if dev.isNone: return none(Option[string])
  some(dev)

proc chainHostDevices*(path: string): Option[seq[string]] =
  ## GetStorageDependencyInformation on the volume `path` lies on: not a VHD's
  ## volume is ERROR_VIRTDISK_NOT_VIRTUAL_DISK (no hosts); a VHD's names the
  ## volumes holding its files. That one reply names the hosts of a differencing
  ## chain's ancestors too is not documented; device_guard_e2e holds it on an
  ## attached two-volume chain through bin\chainhosts.exe (RFC-0002 review R2).
  ## Any other failure is unread, which refuses every disk.
  let root = volumeRoot(path)
  if root.isNone: return none(seq[string])
  let guid = volumeGuidPath(root.get)
  if guid.isNone: return none(seq[string])
  var name = guid.get
  name.removeSuffix('\\')
  let z = openZero(name)
  if z.isErr: return none(seq[string])
  var buf = newSeq[byte](4096)
  for attempt in 0 ..< 4:
    for i in 0 ..< buf.len: buf[i] = 0
    buf[0] = byte(STORAGE_DEPENDENCY_INFO_VERSION_2)     # Version, set by the caller
    var used: uint32
    let r = getStorageDependencyInformation(borrow(z.get), GET_STORAGE_DEPENDENCY_FLAG_HOST_VOLUMES,
                                            uint32(buf.len), addr buf[0], addr used)
    if Win32Code(r) == errVirtdiskNotVirtualDisk: return some(newSeq[string]())
    if Win32Code(r) == errMoreData or Win32Code(r) == errInsufficientBuffer:
      buf = newSeq[byte](max(buf.len * 2, int(used) + 4096))
      continue
    if r != 0: return none(seq[string])
    let hosts = parseHostVolumes(buf, int(used), cast[uint64](addr buf[0]))
    if hosts.isNone: return none(seq[string])
    var devs: seq[string]
    for g in hosts.get:
      let dev = deviceOfGuid(g)
      if dev.isNone: return none(seq[string])     # one unresolved host: the fact is unread
      if dev.get notin devs: devs.add dev.get
    return some(devs)
  none(seq[string])

proc hostVolumeDevices(): Option[seq[string]] =
  ## The volumes holding the VHD chain the system volume lies on, if it does.
  let dir = windowsDirectory()
  if dir.isNone: return none(seq[string])
  chainHostDevices(dir.get & "\\")

proc readSystemFacts*(): SystemFacts =
  ## Every fact, read now. Never raises and never refuses: what could not be
  ## read is `none`.
  result.system = systemVolume()
  result.boot = bootVolume()
  result.pagefiles = pagefileVolumes(result.system)
  result.dump = dumpVolume()
  result.host = hostVolumeDevices()
