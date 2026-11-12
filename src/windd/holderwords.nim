## What holds a volume windd could not lock (RFC-0002 s14), apart from finding
## it: the report the walk in holders.nim comes back with, the one predicate that
## says a handle's NT name is on a member device, and the sentence vBusy's
## message carries. Pure, so the words and the boundary are unit-tested here and
## the walk (which needs the live handle table) tests only that it finds.
##
## The words are best effort by design (d2): holders when the walk found them, a
## count of the processes windd could not open (named from the kernel's process
## list), and the Resource Monitor sentence whenever the table could not be read
## or no inspectable process holds the volume.

include "warnings.inc"
include "strict.inc"

import std/[sequtils, strutils]
from std/unicode import runeLen, runeSubStr
import printable
export printable  # `$` on Holder text must resolve wherever the record is seen

{.push raises: [], tags: [], noSideEffect.}

type
  Holder* = object
    ## Display-only: built by `holderOf` and `addPath`, which sanitise the system
    ## text once where it enters, so every word below prints it as it is.
    pid*: uint32
    image*: Printable     ## QueryFullProcessImageNameW's path; "" when it failed
    paths*: seq[Printable]  ## the NT names of its handles on the set, in table order, capped

  Uninspectable* = object
    pid*: uint32
    image*: Printable     ## the kernel's ImageName, a file name; "" when it has none

  HoldersReport* = object
    snapshotOk*: bool     ## the handle table was read and windd's own handle was in
                          ## it; false means no process was inspected
    holders*: seq[Holder]
    uninspectable*: seq[Uninspectable]
      ## processes with File handles that refused PROCESS_DUP_HANDLE
    stalled*: int         ## handles abandoned when naming them stalled
    outOfTime*: bool      ## the walk's total budget ended it before every handle was reached
    visited*: int        ## File handles of openable processes the walk reached
    named*: int           ## of those, disk files whose NT name was read

const
  maxHoldersShown* = 5
  maxPathsShown* = 2
  maxUninspectableNamed* = 4
  maxPathRunes* = 120
  resourceMonitorHint* = "see Resource Monitor > CPU > Associated Handles for "

func onVolume*[T: char | uint16](name, device: openArray[T]): bool =
  ## `name` is `device` exactly (a handle to the volume device itself) or continues
  ## it with a path separator, so HarddiskVolume4 never matches HarddiskVolume40.
  ## ASCII letters compare without case, as the object manager resolves them.
  if device.len == 0 or name.len < device.len: return false
  for i in 0 ..< device.len:
    var a = int(name[i])
    var b = int(device[i])
    if a in 65 .. 90: a += 32
    if b in 65 .. 90: b += 32
    if a != b: return false
  name.len == device.len or int(name[device.len]) == ord('\\')

func displayPath(name: string): Printable =
  ## A handle's NT name as the words show it: printable, and cut to
  ## `maxPathRunes` characters with a trailing `~` (a path can be 32k long).
  ## The cut text is printable already, so `printable` leaves it as it is.
  let whole = printable(name)
  let text = $whole
  if text.runeLen > maxPathRunes:
    printable(text.runeSubStr(0, maxPathRunes - 1) & "~")
  else:
    whole

func holderOf*(pid: uint32; image, path: string): Holder =
  ## The first handle of a holder, its system text made printable.
  Holder(pid: pid, image: printable(image), paths: @[displayPath(path)])

func addPath*(h: var Holder; path: string) =
  h.paths.add displayPath(path)

func uninspectableOf*(pid: uint32; image: string): Uninspectable =
  Uninspectable(pid: pid, image: printable(image))

func imageWord*(img: Printable): Printable =
  ## The file name of an image path; "?" for a process with none.
  let image = $img
  if image.len == 0: return lit("?")
  let i = image.rfind('\\')
  if i < 0: img else: printable(image[i + 1 .. ^1])

func holderWords(h: Holder): string =
  result = $imageWord(h.image) & " (" & $h.pid & ")"
  if h.paths.len > 0:
    result.add " " & h.paths[0 ..< min(h.paths.len, maxPathsShown)].mapIt($it).join(", ")
    if h.paths.len > maxPathsShown:
      result.add " +" & $(h.paths.len - maxPathsShown) & " more"

func uninspectableWords(u: seq[Uninspectable]): string =
  ## "N processes windd could not inspect (System, MsMpEng.exe, ...)": the
  ## distinct names in order, capped.
  var names: seq[string] = @[]
  for x in u:
    let w = $imageWord(x.image)
    if w notin names: names.add w
  result = $u.len & (if u.len == 1: " process" else: " processes") &
           " windd could not inspect ("
  result.add names[0 ..< min(names.len, maxUninspectableNamed)].join(", ")
  if names.len > maxUninspectableNamed: result.add ", ..."
  result.add ")"

func holdersWords*(volume: Printable; r: HoldersReport): string =
  ## The sentence after vBusy's "is in use": who holds it, who could not be
  ## asked, and where to look when the walk has no answer. `volume` is the word
  ## the message calls the volume: `memberWord`'s, which is already printable.
  if not r.snapshotOk:
    return "windd could not read the system handle table; " & resourceMonitorHint & $volume
  var parts: seq[string] = @[]
  if r.holders.len > 0:
    var held = "held by: " &
               r.holders[0 ..< min(r.holders.len, maxHoldersShown)].mapIt(holderWords(it)).join(", ")
    if r.holders.len > maxHoldersShown:
      held.add " and " & $(r.holders.len - maxHoldersShown) & " more"
    parts.add held
  else:
    parts.add "no holder among the processes windd could inspect"
  if r.uninspectable.len > 0: parts.add uninspectableWords(r.uninspectable)
  if r.stalled > 0:
    parts.add $r.stalled & (if r.stalled == 1: " handle" else: " handles") &
              " could not be named in time"
  if r.outOfTime: parts.add "the walk ran out of time, so more handles may be held"
  if r.holders.len == 0: parts.add resourceMonitorHint & $volume
  parts.join("; ")

func inUseWords*(volume: Printable; r: HoldersReport): string =
  ## The hint vBusy's error carries after its code: the volume is in use, then
  ## `holdersWords`. "E: is in use; held by: pwsh.exe (51000) ...".
  $volume & " is in use; " & holdersWords(volume, r)
