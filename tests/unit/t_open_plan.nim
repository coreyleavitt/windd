## F80: how a file endpoint is opened is a pure decision, so the whole matrix
## (role x conv= disposition x what the probe saw) is a table. Pure.

import std/[options, strutils, unittest]
import vendor/results
import windd/[endpoint, errors, openplan, probe, win32]

proc someId(): FileIdentity =
  FileIdentity(volume: 1, source: idFileId)

const reparse = FILE_FLAG_OPEN_REPARSE_POINT

type Row = object
  disposition: TargetDisposition
  seen: PinKind
  refused: bool           ## no plan: a file that cannot be identified cannot be adopted (F94)
  create: bool            ## CREATE_NEW (else OPEN_EXISTING)
  absentMeansChanged, existsMeansChanged, openedMeansChanged: bool

proc pinOf(k: PinKind): TargetPin =
  case k
  of pkAbsent: TargetPin(seen: pkAbsent)
  of pkIdentified: TargetPin(seen: pkIdentified, id: someId())
  of pkUnidentified: TargetPin(seen: pkUnidentified)

const matrix = [
  # default / conv=notrunc: created where absent, opened as it is where a file
  Row(disposition: tdAlways, seen: pkAbsent, create: true, existsMeansChanged: true),
  Row(disposition: tdAlways, seen: pkIdentified, create: false, absentMeansChanged: true),
  Row(disposition: tdAlways, seen: pkUnidentified, refused: true),
  # conv=excl: always CREATE_NEW; a file there is the user's answer, not a race,
  # and it needs no identity because it never adopts the file (F94)
  Row(disposition: tdCreateNew, seen: pkAbsent, create: true, existsMeansChanged: true),
  Row(disposition: tdCreateNew, seen: pkIdentified, create: true),
  Row(disposition: tdCreateNew, seen: pkUnidentified, create: true),
  # conv=nocreat: always OPEN_EXISTING; an absent leaf that opens has appeared
  Row(disposition: tdExisting, seen: pkAbsent, create: false, openedMeansChanged: true),
  Row(disposition: tdExisting, seen: pkIdentified, create: false, absentMeansChanged: true),
  Row(disposition: tdExisting, seen: pkUnidentified, refused: true),
]

suite "the target open plan":
  test "every disposition x probe cell":
    var cells = 0
    for d in TargetDisposition:
      for k in PinKind:
        inc cells
        var rows = 0
        for row in matrix:
          if row.disposition == d and row.seen == k: inc rows
        check ($d & " " & $k, rows) == ($d & " " & $k, 1)   # the table is exhaustive
    check cells == matrix.len
    for row in matrix:
      let cell = $row.disposition & " seen=" & $row.seen
      let r = targetPlan(row.disposition, pinOf(row.seen))
      check (cell, r.isErr) == (cell, row.refused)
      if row.refused:
        check r.error.kind == ekTargetRefused
        check failureClass(r.error) == ecUsage
        continue
      let p = r.get
      check p.role == rDst
      check (cell, p.createDisposition) ==
            (cell, if row.create: CREATE_NEW else: OPEN_EXISTING)
      check p.access == (GENERIC_READ or GENERIC_WRITE)
      check p.share == FILE_SHARE_READ
      check (cell, (p.flags and reparse) != 0) == (cell, row.create)
      check (p.flags and FILE_FLAG_OVERLAPPED) != 0
      check (cell, p.absentMeansChanged) == (cell, row.absentMeansChanged)
      check (cell, p.existsMeansChanged) == (cell, row.existsMeansChanged)
      check (cell, p.openedMeansChanged) == (cell, row.openedMeansChanged)
      # conv=excl adopts nothing, so it has no identity to verify (F87, F101)
      check (cell, p.expect.isSome) == (cell, row.seen == pkIdentified and not row.create)

  test "the identity to verify is the pinned one":
    let p = targetPlan(tdAlways, pinOf(pkIdentified)).get
    check p.expect.get.volume == 1

  test "a source is read-only, shares everything, follows links, and decides nothing":
    let p = sourcePlan()
    check p.role == rSrc
    check p.access == GENERIC_READ
    check p.share == (FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE)
    check p.createDisposition == OPEN_EXISTING
    check (p.flags and reparse) == 0
    check p.expect.isNone
    check not (p.absentMeansChanged or p.existsMeansChanged or p.openedMeansChanged)

suite "the pin of a probed target":
  test "absent pins absence":
    check targetPin(Probed(kind: okAbsent)).seen == pkAbsent

  test "a file pins its identity":
    let pin = targetPin(Probed(kind: okFile, id: some(someId())))
    check pin.seen == pkIdentified
    check pin.id.volume == 1

  test "a file the probe could not identify says so":
    check targetPin(Probed(kind: okFile)).seen == pkUnidentified

  test "the refusal of an unidentified file names the reason, and is not a changed target (F94)":
    let r = targetPlan(tdAlways, pinOf(pkUnidentified))
    check r.isErr
    check r.error.kind == ekTargetRefused
    check "identity" in $r.error
    check "target changed" notin $r.error
    check failureClass(r.error) == ecUsage
    var e = r.error
    e.endpoint = "C:\\out.img"
    check ($e).startsWith("opening target C:\\out.img: ")

suite "the file that holds a named stream (F87)":
  test "a stream leaf gives its file; an ordinary path gives none":
    check streamBase("\\\\?\\C:\\d\\ln:s") == some("\\\\?\\C:\\d\\ln")
    check streamBase("\\\\?\\C:\\d\\f:s:$DATA") == some("\\\\?\\C:\\d\\f")
    check streamBase("\\\\?\\C:\\d\\f.bin").isNone
    check streamBase("\\\\?\\C:\\a:b\\f").isNone      # not in the last component
