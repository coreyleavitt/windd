## F63/F73: what a plan needs of the engine (target reads, the stage buffer) is
## decided from the first, second and last windows. This checks that shortcut
## against the full walk of the schedule over a grid of plans, so the
## argument in `scheduleNeeds` cannot drift from `transfers`.

import std/unittest
import windd/[plan, openinfo]

proc walked(p: CopyPlan): tuple[targetRead, stage: bool] =
  for t in transfers(p):
    case t.how.staging
    of sDirect: discard
    of sStaged:
      result.stage = true
      if t.how.targetReads.len > 0: result.targetRead = true

suite "scheduleNeeds agrees with the walk":
  test "every plan on a grid of units, offsets, lengths, old lengths and transfers":
    var cases = 0
    var withStage, withoutStage, withReads, withoutReads = 0
    for unit in [512, 1024, 4096]:
      for mult in [1, 2, 3, 8]:
        for srcOff in [0'i64, 100, 512, 700, 4096, 5000]:
          for dstOff in [0'i64, 100, 512, 700, 4096, 5000]:
            for len in [0'i64, 1, 100, 512, 513, 4096, 10000, 20000, 33333]:
              for oldLen in [0'i64, 300, 4096, 9000, 40000]:
                for srcEnd in [unboundedExtent, knownExtent(0), knownExtent(700), knownExtent(5120),
                               knownExtent(24576), knownExtent(65536)]:
                  for notrunc in [false, true]:
                    let p = CopyPlan(srcOff: Pos[rSrc](srcOff), dstOff: Pos[rDst](dstOff), len: len,
                                     oldLen: Pos[rDst](oldLen), unit: Unit(unit),
                                     transfer: unit * mult,
                                     eof: (if notrunc: eofKeep else: eofTruncate),
                                     srcEnd: srcEnd)
                    let w = walked(p)
                    let n = scheduleNeeds(p)
                    if n != w:
                      checkpoint $p
                      fail()
                    inc cases
                    if w.stage: inc withStage else: inc withoutStage
                    if w.targetRead: inc withReads else: inc withoutReads
    # The grid must exercise both answers of both, or the agreement is vacuous.
    check cases > 50000
    check withStage > 0 and withoutStage > 0
    check withReads > 0 and withoutReads > 0

  test "an aligned plan that keeps nothing needs neither":
    let p = CopyPlan(srcOff: Pos[rSrc](0), dstOff: Pos[rDst](0), len: 1 shl 20, oldLen: Pos[rDst](1 shl 20),
                     unit: Unit(4096), transfer: 65536, eof: eofTruncate,
                     srcEnd: unboundedExtent)
    check scheduleNeeds(p) == (targetRead: false, stage: false)
