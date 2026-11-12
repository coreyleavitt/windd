## The decisions of a device write session (RFC-0002 s8b) on data: the step-2
## pin and extent comparisons, the step-5 re-enumeration check and the words the
## session says. Pure: nothing is opened; the session's wiring of these is
## t_device_write_session's.

import std/[options, strutils, unittest]
import windd/[diskpin, errors, guard, holderwords, inventory, outcome, printable, trace, writecheck]
import ../support/confirmed

const volB = "\\\\?\\Volume{b}\\"

suite "the step-2 identity checks":
  test "the pin matches only the cleared one, for a disk and a volume clearance":
    let disk = confirmedDisk(3).clearance
    let vol = confirmedVolumeTarget(3).clearance
    var other = confirmedPin
    other.serial = "OTHER"
    var resized = confirmedPin
    resized.size += 512
    var mbr = confirmedPin
    mbr.identity = DiskIdentity(kind: dikMbr, signature: 1)
    for c in [disk, vol]:
      check diskPinMatches(confirmedPin, c)
      check not diskPinMatches(other, c)
      check not diskPinMatches(resized, c)
      check not diskPinMatches(mbr, c)

  test "the extent matches only the cleared one; a disk clearance has none to match":
    let vol = confirmedVolumeTarget(3).clearance
    let t = vol.target
    check t.kind == tkVolume
    case t.kind
    of tkVolume:
      check volumeExtentMatches(confirmedExtent, t.extent)
      for moved in [VolumePin(disk: 4, off: confirmedExtent.off, len: confirmedExtent.len),
                    VolumePin(disk: 3, off: confirmedExtent.off + 1, len: confirmedExtent.len),
                    VolumePin(disk: 3, off: confirmedExtent.off, len: confirmedExtent.len - 1)]:
        check not volumeExtentMatches(moved, t.extent)
    of tkDisk: discard
    let d = confirmedDisk(3).clearance.target
    check d.kind == tkDisk   # a disk clearance has no extent: the type holds none

suite "the re-enumeration check":
  test "a disk target: the GUID set, exactly; a volume target: the confirmed GUID at the confirmed extent":
    let disk = confirmedDisk(3).clearance
    let vol = confirmedVolumeTarget(3).clearance
    proc v(g: string; off: int64): VolumeInfo =
      VolumeInfo(guidPath: g, extents: @[(disk: 3, off: off, len: confirmedExtent.len)])
    let at = confirmedExtent.off
    check stillConfirmed([v(confirmedVolume, at)], disk)
    check not stillConfirmed([v(confirmedVolume, at), v(volB, 0)], disk)
    check not stillConfirmed([], disk)
    check stillConfirmed([v(confirmedVolume, at)], vol)
    check stillConfirmed([v(volB, 0), v(confirmedVolume, at)], vol)
    check not stillConfirmed([v(confirmedVolume, at + 1)], vol)
    check not stillConfirmed([v(volB, at)], vol)
    check not stillConfirmed([], vol)

suite "the words":
  test "the update-failed warning claims a good write and flush only after one":
    let c = ownCause("boom")
    let ok = Finished(outcome: Outcome(ending: Ending(kind: ekEnded)), updateFailed: some(c))
    check writtenAndFlushed(ok)
    check updateFailedLine(3, c, true).startsWith("warning: disk 3 was written and flushed, but Windows did not re-read its partition table (")
    var failedFlush = ok
    failedFlush.flush = some(WinddError(op: opFlush, role: rDst, endpoint: "disk:3", cause: c))
    var stopped = ok
    stopped.outcome.ending = Ending(kind: ekStopped)
    for f in [failedFlush, stopped]:
      check not writtenAndFlushed(f)
    let line = updateFailedLine(3, c, false)
    check line.startsWith("warning: Windows did not re-read disk 3's partition table (")
    check "replug" in line
    check "written" notin line and "flushed" notin line

  test "the locked line names letters, or the GUID path of a member without one; empty for no member":
    var s = VolumeSet(disk: 2)
    check lockedLine(s) == ""
    s.members.add VolumeMember(guidPath: confirmedVolume, device: "\\Device\\HarddiskVolume5", letter: some('E'))
    s.members.add VolumeMember(guidPath: volB, device: "\\Device\\HarddiskVolume6", letter: some('F'))
    check lockedLine(s) == "locked and dismounted E:, F: on disk 2"
    s.members.add VolumeMember(guidPath: "\\\\?\\Volume{c}\\", device: "\\Device\\HarddiskVolume7")
    check lockedLine(s) == "locked and dismounted E:, F:, \\\\?\\Volume{c}\\ on disk 2"

  test "the holders hint follows the code and names the busy member; the trace event counts the report":
    let busy = VolumeMember(guidPath: confirmedVolume, device: "\\Device\\HarddiskVolume5",
                            letter: some('E'))
    let r = HoldersReport(visited: 7)
    let e = WinddError(op: opLock, role: rDst, endpoint: "vol:E", cause: ownCause("denied"))
    let h = withHolders(e, busy, r)
    check $h.cause == $e.cause and h.hint == inUseWords(lit("E:"), r)
    let ev = holdersEvent(busy, r)
    check ev.kind == teHolders and ev.holdersVol == confirmedVolume and ev.visited == 7 and
          ev.found == 0
