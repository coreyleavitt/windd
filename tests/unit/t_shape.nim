## The shape a copy runs at (RFC-0003 s16, D-tune, D-ring-floor): `tune` keeps
## the depth the user asked for and clamps each side to its endpoint's maxDepth,
## reporting the cut; `fit` reduces depth and then the ring to the budget,
## reporting each step; one slot that does not fit is the allocation failure. Pure.

import std/[options, unittest]
import vendor/results

import windd/[endpoint, pipeline, plan, shape, units]
import ../support/[memendpoint, shapes]

const MiB = 1'i64 shl 20

proc filePlan(transfer: int; srcOff = 0, dstOff = 0; srcLen = 16 * 1024 * 1024; unit = 512): CopyPlan =
  let src = newMemEndpoint(newSeq[byte](srcLen), unit, unlimited, rSrc, caps = {Cap.cRead})
  let dst = newMemEndpoint(newSeq[byte](0), unit, unlimited, rDst)
  let planned = plan(PlanRequest(srcOff: Pos[rSrc](int64(srcOff)), dstOff: Pos[rDst](int64(dstOff)),
                                 count: none(int64), transferSize: TransferSize(transfer),
                                 eof: eofTruncate), src.info, dst.info)
  doAssert planned.isOk
  planned.get

func d(n: int): Depth = Depth(n)
func shapeOf(r, w: int): Shape = Shape(readDepth: d(r), writeDepth: d(w), slots: r + w + 1)

suite "tune":
  test "nothing asked is the default (8, 8) with seventeen slots":
    let t = tune(none(Depth), none(Depth), none(Depth))
    check t.shape == defaultShape
    check t.shape == Shape(readDepth: d(8), writeDepth: d(8), slots: 17)
    check t.cuts.len == 0
    check not t.asked

  test "asking for 1 is the depth-one shape: one read, one write, three slots":
    check tune(some(d(1)), none(Depth), none(Depth)).shape == depthOne
    check depthOne == Shape(readDepth: d(1), writeDepth: d(1), slots: 3)

  test "an ask is marked asked":
    check tune(some(d(1)), none(Depth), none(Depth)).asked

  test "an ask sets both depths and the ring that lets them overlap":
    let t = tune(some(d(4)), none(Depth), none(Depth))
    check t.shape == Shape(readDepth: d(4), writeDepth: d(4), slots: 9)
    check t.cuts.len == 0

  test "each side is clamped to its endpoint's maxDepth, and each cut is reported":
    let t = tune(some(d(4)), some(d(1)), none(Depth))
    check t.shape == Shape(readDepth: d(1), writeDepth: d(4), slots: 6)
    check t.cuts == @[Reduction(kind: rkEndpoint, side: sdRead, before: shapeOf(4, 4), after: shapeOf(1, 4))]
    let u = tune(some(d(4)), some(d(2)), some(d(1)))
    check u.shape == shapeOf(2, 1)
    check u.cuts.len == 2
    check u.cuts[0].side == sdRead and u.cuts[1].side == sdWrite
    check (u.cuts[0].askedDepth, u.cuts[0].gotDepth) == (4, 2)
    check (u.cuts[1].askedDepth, u.cuts[1].gotDepth) == (4, 1)

  test "a bound at or above the ask cuts nothing":
    let t = tune(some(d(4)), some(d(4)), some(d(64)))
    check t.shape == shapeOf(4, 4)
    check t.cuts.len == 0

  test "a bound is not an ask: nothing asked is (8, 8) where the endpoints allow it":
    check tune(none(Depth), some(d(8)), some(d(64))).shape == defaultShape

  test "a bound below the default clamps the default silently":
    let t = tune(none(Depth), some(d(1)), some(d(4)))
    check t.shape == shapeOf(1, 4)
    check t.cuts.len == 0

suite "fit":
  test "a shape within the budget is unchanged and reports nothing":
    let p = filePlan(int(MiB))
    let f = fit(shapeOf(4, 4), p, memoryBudget)
    check f.fits
    check f.shape == shapeOf(4, 4)
    check f.cuts.len == 0

  test "the budget is 256 MiB":
    check memoryBudget == 256 * MiB

  test "depth is reduced first, one step at a time, and reported once":
    # 1 MiB windows against a 16 MiB budget: (8, 8) is 17 slots, (7, 8) is 16.
    let p = filePlan(int(MiB))
    let f = fit(shapeOf(8, 8), p, 16 * MiB)
    check f.fits
    check f.shape == shapeOf(7, 8)
    check f.cuts == @[Reduction(kind: rkBudgetDepth, before: shapeOf(8, 8), after: shapeOf(7, 8))]
    check arenaBytes(p, f.shape) <= 16 * MiB

  test "depth goes to (1, 1) before the ring shrinks":
    # 4 MiB windows against 10 MiB: (1, 1) is 3 slots, 12 MiB; 2 slots is 8 MiB.
    let p = filePlan(int(4 * MiB))
    let f = fit(shapeOf(4, 4), p, 10 * MiB)
    check f.fits
    check f.shape == Shape(readDepth: d(1), writeDepth: d(1), slots: 2)
    check f.cuts.len == 2
    check f.cuts[0].kind == rkBudgetDepth
    check f.cuts[0].after == depthOne
    check f.cuts[1] == Reduction(kind: rkBudgetSlots, before: depthOne,
                                     after: Shape(readDepth: d(1), writeDepth: d(1), slots: 2))

  test "slots go 3 -> 2 -> 1, each step reported":
    # 4 MiB windows against 5 MiB: two slots are 8 MiB, one is 4 MiB.
    let p = filePlan(int(4 * MiB))
    let f = fit(depthOne, p, 5 * MiB)
    check f.fits
    check f.shape == Shape(readDepth: d(1), writeDepth: d(1), slots: 1)
    check f.cuts.len == 2
    check f.cuts[0].after.slots == 2
    check f.cuts[1].before.slots == 2 and f.cuts[1].after.slots == 1
    check f.cuts[1].kind == rkBudgetSlots

  test "a single slot that does not fit is the allocation failure, naming its bytes":
    let p = filePlan(int(4 * MiB))
    let f = fit(depthOne, p, 3 * MiB)
    check not f.fits
    check f.need == 4 * MiB
    check f.shape == Shape(readDepth: d(1), writeDepth: d(1), slots: 1)

  test "a tuned shape keeps its endpoint cuts ahead of the budget's":
    let p = filePlan(int(4 * MiB))
    let t = tune(some(d(4)), some(d(1)), none(Depth))      # (1, 4), 6 slots: 24 MiB
    let f = fit(t, p, 10 * MiB)
    check f.fits
    check f.cuts.len == 3
    check f.cuts[0].kind == rkEndpoint
    check f.cuts[1].kind == rkBudgetDepth
    check f.cuts[2].kind == rkBudgetSlots
    check f.shape == Shape(readDepth: d(1), writeDepth: d(1), slots: 2)

  test "a staged plan counts readDepth stages":
    # Skew: every window is staged, a stage is a window and a unit per source record.
    let p = filePlan(int(MiB), srcOff = 100)
    check p.needsStage
    let s = shapeOf(8, 8)
    check arenaBytes(p, s) == 17 * MiB + 8 * (MiB + 512)
    # A budget that holds the windows but not the stages reduces depth.
    let budget = 17 * MiB + 4 * (MiB + 512)
    let f = fit(s, p, budget)
    check f.fits
    check f.shape != s
    check arenaBytes(p, f.shape) <= budget
    check f.cuts[0].kind == rkBudgetDepth

suite "the default and the budget":
  test "a budget that cannot hold the default depth reduces it without a notice":
    # 1 MiB windows against 16 MiB: (8, 8) is 17 slots, (7, 8) is 16.
    let p = filePlan(int(MiB))
    let f = fit(tune(none(Depth), none(Depth), none(Depth)), p, 16 * MiB)
    check f.fits
    check f.shape == shapeOf(7, 8)
    check f.cuts.len == 0

  test "an asked depth the budget reduces is still noticed":
    let p = filePlan(int(MiB))
    let f = fit(tune(some(d(8)), none(Depth), none(Depth)), p, 16 * MiB)
    check f.shape == shapeOf(7, 8)
    check f.cuts.len == 1 and f.cuts[0].kind == rkBudgetDepth

  test "a ring cut is noticed whether or not depth was asked":
    # 4 MiB windows against 5 MiB: the default goes to (1, 1), then 3 -> 2 -> 1 slots.
    let p = filePlan(int(4 * MiB))
    let f = fit(tune(none(Depth), none(Depth), none(Depth)), p, 5 * MiB)
    check f.fits
    check f.shape.slots == 1
    check f.cuts.len == 2
    check f.cuts[0].kind == rkBudgetSlots and f.cuts[1].kind == rkBudgetSlots

suite "the notices":
  test "an endpoint cut names the side and both depths":
    let r = Reduction(kind: rkEndpoint, side: sdRead, before: shapeOf(4, 4), after: shapeOf(1, 4))
    check notice(r) == "windd: queue depth reduced from 4 to 1 on the source: " &
                       "it cannot run more than 1 in flight\n"
    let w = Reduction(kind: rkEndpoint, side: sdWrite, before: shapeOf(4, 4), after: shapeOf(4, 2))
    check notice(w) == "windd: queue depth reduced from 4 to 2 on the target: " &
                       "it cannot run more than 2 in flight\n"

  test "a budget cut names both depths, or the ring":
    check notice(Reduction(kind: rkBudgetDepth, before: shapeOf(8, 8), after: shapeOf(7, 8))) ==
      "windd: queue depth reduced from 8 reads and 8 writes to 7 reads and 8 writes " &
      "to fit the 256 MiB buffer budget\n"
    check notice(Reduction(kind: rkBudgetSlots, before: depthOne,
                           after: Shape(readDepth: d(1), writeDepth: d(1), slots: 2))) ==
      "windd: buffer ring reduced from 3 windows to 2 to fit the 256 MiB buffer budget\n"
    check notice(Reduction(kind: rkBudgetSlots, before: Shape(readDepth: d(1), writeDepth: d(1), slots: 2),
                           after: Shape(readDepth: d(1), writeDepth: d(1), slots: 1))) ==
      "windd: buffer ring reduced from 2 windows to 1 to fit the 256 MiB buffer budget " &
      "(one window at a time)\n"
