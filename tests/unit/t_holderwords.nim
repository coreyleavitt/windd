## RFC-0002 s14: the pure half of holder naming. The member-device boundary
## (HarddiskVolume4 is not HarddiskVolume40), over chars and over the UTF-16
## units the worker compares, and every shape of the words. Pure.

import std/[strutils, unittest]
from std/unicode import runeLen, validateUtf8
import windd/[holderwords, inventory, printable]

proc units(s: string): seq[uint16] =
  for c in s: result.add uint16(c)

const dev4 = "\\Device\\HarddiskVolume4"

suite "onVolume":
  test "the device itself and a path under it match":
    check onVolume(dev4, dev4)
    check onVolume(dev4 & "\\", dev4)
    check onVolume(dev4 & "\\dir\\held.bin", dev4)
  test "a longer volume number is another volume":
    check not onVolume("\\Device\\HarddiskVolume40", dev4)
    check not onVolume("\\Device\\HarddiskVolume40\\x", dev4)
    check not onVolume("\\Device\\HarddiskVolume4063\\x", dev4)
  test "a shorter name, another device and an empty device never match":
    check not onVolume("\\Device\\HarddiskVolume", dev4)
    check not onVolume("\\Device\\HarddiskVolume3\\x", dev4)
    check not onVolume("\\Device\\Mup\\server\\share", dev4)
    check not onVolume(dev4, "")
    check not onVolume("", dev4)
  test "ASCII case does not matter":
    check onVolume("\\DEVICE\\harddiskvolume4\\X", dev4)
  test "the same over UTF-16 units, as the worker compares":
    check onVolume(units(dev4 & "\\held.bin"), units(dev4))
    check not onVolume(units("\\Device\\HarddiskVolume40"), units(dev4))

proc holder(pid: uint32; image: string; paths: varargs[string]): Holder =
  ## Built the way the walk builds one: `holderOf`, then `addPath`.
  result = holderOf(pid, image, paths[0])
  for p in paths[1 .. ^1]: result.addPath p

suite "holdersWords":
  test "a failed snapshot is the Resource Monitor sentence":
    let w = holdersWords(lit("E:"), HoldersReport())
    check w == "windd could not read the system handle table; " &
               "see Resource Monitor > CPU > Associated Handles for E:"
  test "nothing found names the fallback, and who could not be asked":
    let r = HoldersReport(snapshotOk: true)
    check holdersWords(lit("E:"), r) == "no holder among the processes windd could inspect; " &
                                   "see Resource Monitor > CPU > Associated Handles for E:"
    var u = r
    u.uninspectable = @[Uninspectable(pid: 4, image: lit("System")),
                        Uninspectable(pid: 900, image: lit("MsMpEng.exe"))]
    check holdersWords(lit("E:"), u) == "no holder among the processes windd could inspect; " &
                                   "2 processes windd could not inspect (System, MsMpEng.exe); " &
                                   "see Resource Monitor > CPU > Associated Handles for E:"
  test "holders are the image file name, the pid and the paths":
    let r = HoldersReport(snapshotOk: true, holders: @[
      holder(51000, "C:\\Program Files\\PowerShell\\7\\pwsh.exe", dev4 & "\\held.bin"),
      holder(10004, "C:\\Windows\\explorer.exe", dev4, dev4)])
    check holdersWords(lit("E:"), r) ==
      "held by: pwsh.exe (51000) " & dev4 & "\\held.bin, explorer.exe (10004) " & dev4 & ", " & dev4
  test "the hint vBusy carries: the volume is in use, then the holders words":
    let r = HoldersReport(snapshotOk: true, holders: @[
      holder(51000, "C:\\Program Files\\PowerShell\\7\\pwsh.exe", dev4 & "\\held.bin")])
    check inUseWords(lit("E:"), r) == "E: is in use; held by: pwsh.exe (51000) " & dev4 & "\\held.bin"
    check inUseWords(lit("\\\\?\\Volume{c}\\"), HoldersReport()) ==
      "\\\\?\\Volume{c}\\ is in use; windd could not read the system handle table; " &
      "see Resource Monitor > CPU > Associated Handles for \\\\?\\Volume{c}\\"
  test "a process with no image path, many paths and many holders are capped":
    var r = HoldersReport(snapshotOk: true)
    r.holders.add holder(7, "", dev4 & "\\a", dev4 & "\\b", dev4 & "\\c", dev4 & "\\d")
    for i in 1 .. 6: r.holders.add holder(uint32(100 + i), "x\\p" & $i & ".exe", dev4)
    let w = holdersWords(lit("E:"), r)
    check w.startsWith("held by: ? (7) " & dev4 & "\\a, " & dev4 & "\\b +2 more, p1.exe (101) ")
    check w.contains("p4.exe (104) " & dev4 & " and 2 more")
    check not w.contains("p5.exe")
    check not w.contains("Resource Monitor")
  test "uninspectable names are distinct, in order, capped, with the count":
    var r = HoldersReport(snapshotOk: true, holders: @[holder(1, "a.exe", dev4)])
    for i in 1 .. 20: r.uninspectable.add Uninspectable(pid: uint32(i), image: lit("svchost.exe"))
    for n in ["System", "csrss.exe", "lsass.exe", "MsMpEng.exe", "dwm.exe"]:
      r.uninspectable.add Uninspectable(pid: 99, image: printable(n))
    r.uninspectable.add Uninspectable(pid: 5, image: lit(""))
    let w = holdersWords(lit("E:"), r)
    check w.endsWith("; 26 processes windd could not inspect (svchost.exe, System, csrss.exe, lsass.exe, ...)")
  test "one stalled handle is reported, in the singular":
    let r = HoldersReport(snapshotOk: true, holders: @[holder(1, "a.exe", dev4)], stalled: 1)
    check holdersWords(lit("E:"), r) == "held by: a.exe (1) " & dev4 & "; 1 handle could not be named in time"
    var two = r
    two.stalled = 2
    check holdersWords(lit("E:"), two).endsWith("; 2 handles could not be named in time")
  test "a walk that ran out of time says the rest was not inspected":
    let r = HoldersReport(snapshotOk: true, holders: @[holder(1, "a.exe", dev4)], outOfTime: true)
    check holdersWords(lit("E:"), r) ==
      "held by: a.exe (1) " & dev4 & "; the walk ran out of time, so more handles may be held"

suite "hostile names":
  const esc = "\x1b]0;pwned\x07\xe2\x80\xae\xc2\x9b"
  proc clean(s: string): bool =
    for c in s:
      if c < ' ' or c == '\x7f': return false
    "\xe2\x80\xae" notin s and "\xc2\x9b" notin s
  test "image names and paths entering through the constructors print without control runes":
    # The words print what they are given: `holderOf`, `addPath` and
    # `uninspectableOf` sanitise where the walk's system text enters.
    let r = HoldersReport(snapshotOk: true,
                          holders: @[holder(1, "C:\\x\\evil" & esc & ".exe", dev4 & "\\a" & esc)],
                          uninspectable: @[uninspectableOf(2, "sys" & esc)])
    let w = holdersWords(lit("E:"), r)
    check clean(w)
    check "evil?]0;pwned???.exe (1)" in w
    check "sys?]0;pwned???" in w
    check clean($imageWord(uninspectableOf(3, "a" & esc).image))
  test "the volume word is the member's, printable":
    let word = memberWord(VolumeMember(guidPath: "\\\\?\\Volume{c}" & esc, device: dev4))
    check clean($word)
    check clean(holdersWords(word, HoldersReport()))
    check clean(inUseWords(word, HoldersReport()))
  test "a path word is cut to maxPathRunes with a marker":
    let long = dev4 & "\\" & repeat("\xc3\xa9", 300)
    let h = holder(1, "a.exe", long, dev4 & "\\short")
    check ($h.paths[0]).runeLen == maxPathRunes
    check ($h.paths[0]).endsWith("~")
    check $h.paths[1] == dev4 & "\\short"
    check validateUtf8($h.paths[0]) == -1
    check holdersWords(lit("E:"), HoldersReport(snapshotOk: true, holders: @[h])).len < 400
