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
  present: bool
  create: bool            ## CREATE_NEW (else OPEN_EXISTING)
  absentMeansChanged, existsMeansChanged, openedMeansChanged: bool

const matrix = [
  # default / conv=notrunc: created where absent, opened as it is where a file
  Row(disposition: tdAlways, present: false, create: true, existsMeansChanged: true),
  Row(disposition: tdAlways, present: true, create: false, absentMeansChanged: true),
  # conv=excl: always CREATE_NEW; a file there is the user's answer, not a race
  Row(disposition: tdCreateNew, present: false, create: true, existsMeansChanged: true),
  Row(disposition: tdCreateNew, present: true, create: true),
  # conv=nocreat: always OPEN_EXISTING; an absent leaf that opens has appeared
  Row(disposition: tdExisting, present: false, create: false, openedMeansChanged: true),
  Row(disposition: tdExisting, present: true, create: false, absentMeansChanged: true),
]

suite "the target open plan":
  test "every disposition x probe cell":
    for row in matrix:
      let pin = if row.present: TargetPin(present: true, id: someId())
                else: TargetPin(present: false)
      let p = targetPlan(row.disposition, pin)
      let cell = $row.disposition & " present=" & $row.present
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
      check (cell, p.expect.isSome) == (cell, row.present)

  test "the identity to verify is the pinned one":
    let p = targetPlan(tdAlways, TargetPin(present: true, id: someId()))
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
    check not targetPin(Probed(kind: okAbsent)).get.present

  test "a file pins its identity":
    let pin = targetPin(Probed(kind: okFile, id: some(someId()))).get
    check pin.present
    check pin.id.volume == 1

  test "a file the probe could not identify is refused, with the reason":
    let r = targetPin(Probed(kind: okFile))
    check r.isErr
    check r.error.kind == ekTargetChanged
    check "identity" in $r.error
