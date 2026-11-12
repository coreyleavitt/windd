## RFC-0002 s14 gate: the handle-table walk finds this test's own pid holding a
## scratch file on the container's volume, finds nothing on a device no handle
## lives on, and leaves `skipPid` out. When the container denies the table the
## report must say so (snapshotOk false, the fallback words), never skip quietly.
## Prints what the container gave, for the handoff.

import std/[os, sequtils, strutils, unittest]
import windd/[holders, holderwords, openinfo, printable, stop, win32file]
import ../support/[scratch, teststop]

proc show(label: string; r: HoldersReport) =
  echo label, ": snapshotOk=", r.snapshotOk,
       " holders=", r.holders.len, " uninspectable=", r.uninspectable.len, " stalled=", r.stalled,
       " visited=", r.visited, " named=", r.named
  for h in r.holders:
    echo "  pid ", h.pid, " ", $h.image, " (", h.paths.len, " paths) ", h.paths[0 ..< min(h.paths.len, 3)].mapIt($it)
  if r.uninspectable.len > 0:
    echo "  uninspectable: ", r.uninspectable[0 ..< min(r.uninspectable.len, 8)].mapIt($imageWord(it.image) & "(" & $it.pid & ")")

suite "the walk":
  let path = scratchPath("s14", "held.bin")
  writeFile(path, "held")
  let held = open(path, fmRead)
  defer: close(held)
  let place = placeOfPath(path)
  require place.kind == spFile
  let device = place.device
  echo "scratch file ", path, " on ", device
  let me = uint32(getCurrentProcessId())

  test "every walk of 10 finds this process holding the scratch file":
    # Repeated: a walk that loses a match now and then is a fault in the slot
    # protocol (s14a lost all but one to vcc's fetchAdd), and one run would not
    # show it.
    var misses = 0
    for walk in 1 .. 10:
      let r = findHolders([device], noStop(), skipPid = 0)
      let mine = r.holders.filterIt(it.pid == me)
      if mine.len != 1 or
         not mine[0].paths.anyIt(toLowerAscii($it).endsWith("\\" & extractFilename(path).toLowerAscii)):
        inc misses
        show("MISS on walk " & $walk, r)
    check misses == 0

  test "this process holds the scratch file":
    let r = findHolders([device], noStop(), skipPid = 0)
    show("self", r)
    if not r.snapshotOk:
      echo "the container denied the handle table or hid our probe handle: the words fall back"
      check holdersWords(lit("C:"), r).contains("Resource Monitor")
    else:
      let mine = r.holders.filterIt(it.pid == me)
      check mine.len == 1
      if mine.len == 1:
        check mine[0].paths.anyIt(toLowerAscii($it).endsWith("\\" & extractFilename(path).toLowerAscii))
        check mine[0].paths.allIt(onVolume($it, device))
        check toLowerAscii($mine[0].image).endsWith(".exe")
        # The container's one volume is everybody's, so the words cap well
        # before this process; render them for this process's row alone.
        var ours = r
        ours.holders = mine
        let words = holdersWords(lit("C:"), ours)
        echo words
        check words.startsWith("held by: tests_unit_t_holders.exe (" & $me & ") ")
        check words.contains("held.bin")
        check not words.contains("Resource Monitor")

  test "a device no handle lives on finds nothing, and the words fall back":
    let r = findHolders(["\\Device\\HarddiskVolume999999"], noStop(), skipPid = 0)
    show("none", r)
    check r.holders.len == 0
    let words = holdersWords(lit("X:"), r)
    check words.contains("see Resource Monitor > CPU > Associated Handles for X:")

  test "skipPid leaves this process out":
    let r = findHolders([device], noStop(), skipPid = me)
    show("skip", r)
    check not r.holders.anyIt(it.pid == me)

  test "a spent budget ends the walk with outOfTime, having inspected nothing":
    let r = findHoldersWithin([device], noStop(), skipPid = 0, budgetMs = 0)
    show("no budget", r)
    if r.snapshotOk:
      check r.outOfTime
      check r.visited == 0
      check r.holders.len == 0
    check not findHolders([device], noStop(), skipPid = 0).outOfTime

  test "a stop that is already up ends the walk with what it has":
    let st = newTestStop()
    trigger(st)
    let r = findHolders([device], st.sig, skipPid = 0)
    show("stopped", r)
    check r.holders.len == 0
