## The copy's stderr notices as data: what each `Note` says (`line`), and that
## `notify` is the one place status=none silences them, for every kind.

import std/[options, unittest]
import windd/[copyphase, inventory, openinfo, nobuf, plan, shape, writecheck]

var seen: seq[Note] = @[]

proc record(n: Note) {.nimcall, raises: [].} = seen.add n

proc envFor(silent: bool): CopyEnv =
  CopyEnv(silent: silent, ports: CopyPorts(notice: record))

proc buffered(): OpenInfo =
  OpenInfo(role: rSrc, spelling: "in.bin", buffered: true, bufferedWhy: "refused")

proc skipNote(): Note =
  Note(kind: nkSkipPast, skipOperand: "skip=1000", skipSource: "in.bin",
       skipOffset: Pos[rSrc](1024000), skipLength: knownExtent(40960))

proc everyKind(): seq[Note] =
  @[Note(kind: nkCut, cut: Reduction(kind: rkBudgetSlots)),
    Note(kind: nkLocked, volumes: VolumeSet()),
    Note(kind: nkBuffered, opened: buffered()),
    skipNote()]

suite "what a note says":
  test "the skip warning's words":
    check line(skipNote()) == "windd: skip=1000 (1024000 bytes) is past the end of the source " &
                              "in.bin (40960 bytes); nothing was copied"

  test "the buffered notice's words are nobuf's line":
    let i = buffered()
    check line(Note(kind: nkBuffered, opened: i)) == bufferedLine(rSrc, "in.bin", "refused")

  test "the skip condition: past the end only, never exactly at it or without a length":
    let len = knownExtent(40960)
    check skipPastEnd(Pos[rSrc](1024000), len)
    check not skipPastEnd(Pos[rSrc](40960), len)
    check not skipPastEnd(Pos[rSrc](5120), len)
    check not skipPastEnd(Pos[rSrc](1024000), unboundedExtent)

suite "notify":
  test "each kind reaches the sink unless status=none":
    for n in everyKind():
      seen = @[]
      envFor(false).notify n
      check seen.len == 1
      check seen[0].kind == n.kind
      seen = @[]
      envFor(true).notify n
      check seen.len == 0

  test "the buffered notice is for an endpoint that opened buffered only":
    seen = @[]
    envFor(false).notifyBuffered OpenInfo(role: rDst, spelling: "x")
    check seen.len == 0
    envFor(false).notifyBuffered buffered()
    check seen.len == 1 and seen[0].kind == nkBuffered
    seen = @[]
    envFor(true).notifyBuffered buffered()
    check seen.len == 0

  test "the skip warning is for a skip past the end only":
    seen = @[]
    envFor(false).notifySkip("skip=40", "in.bin", Pos[rSrc](40960), knownExtent(40960))
    check seen.len == 0
    envFor(false).notifySkip("skip=1000", "in.bin", Pos[rSrc](1024000), knownExtent(40960))
    check seen.len == 1 and seen[0].kind == nkSkipPast
    check line(seen[0]) == line(skipNote())
    seen = @[]
    envFor(true).notifySkip("skip=1000", "in.bin", Pos[rSrc](1024000), knownExtent(40960))
    check seen.len == 0
