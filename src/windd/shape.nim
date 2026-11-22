## The shape a copy runs at (RFC-0003 D-tune, D-ring-floor): how many reads and
## writes are in flight on each side, and how many window buffers the ring holds.
## `tune` keeps the depth the user asked for and clamps it to what each endpoint
## allows; `fit` reduces it to the memory budget, depth first and then the ring.
## Every reduction is a value (`Reduction`) with its notice, never silent.
## Imports nothing impure; the memory of a plan is `pipeline.arenaBytes`, which
## `fit` resolves at its call site (pipeline imports this module).

include "warnings.inc"
include "strict.inc"

import std/options

{.push raises: [], tags: [], noSideEffect.}

type
  Depth* = range[1 .. 64]
    ## The operations in flight on one side. No zero in it.

  Shape* = object
    readDepth*: Depth = 1
    writeDepth*: Depth = 1
    slots*: range[1 .. 129] = 3
      ## The ring's window buffers: readDepth + writeDepth + 1 unless a budget
      ## reduced it. One slot is the serial shape: one window at a time.

  Side* = enum
    sdRead = "read", sdWrite = "write"

  ReductionKind* = enum
    rkEndpoint     ## a side's depth cut to its endpoint's maxDepth
    rkBudgetDepth  ## depth cut to fit the memory budget
    rkBudgetSlots  ## one ring slot taken away to fit the memory budget

  Reduction* = object
    ## One step down from the shape that was asked for. `side` is meaningful for
    ## rkEndpoint only.
    kind*: ReductionKind
    side*: Side
    before*, after*: Shape

  Tuned* = object
    shape*: Shape
    cuts*: seq[Reduction]
    asked*: bool
      ## The user gave a depth. A reduction of the default is not news: `fit` keeps
      ## the depth cut of a budget out of `cuts` when this is false.

  Fit* = object
    ## What `fit` made of a shape. `fits` is false only when a single slot does
    ## not fit the budget (the allocation failure): `need` is then the bytes that
    ## slot takes, and `shape` is that one-slot shape.
    fits*: bool
    need*: int64
    shape*: Shape
    cuts*: seq[Reduction]

const
  depthOne* = Shape(readDepth: 1, writeDepth: 1, slots: 3)
    ## D-depth-one: one read and one write in flight, and the ring that lets them
    ## overlap (readDepth + writeDepth + 1). What `--queue-depth=1` asks for.

  defaultDepth* = Depth(8)
    ## D-provisional-default as amended in s20: the smallest depth within 2% of
    ## the best at the transfer a default copy runs at on the bench NVMe (512 KiB
    ## after plan's clamp to the adapter's maximum).

  defaultShape* = Shape(readDepth: defaultDepth, writeDepth: defaultDepth,
                        slots: 2 * int(defaultDepth) + 1)

  memoryBudget* = 256'i64 * 1024 * 1024
    ## What the transfer buffers may take (D-ring-floor).

func ringOf*(r, w: Depth): Shape =
  ## The depths with their full ring.
  Shape(readDepth: r, writeDepth: w, slots: int(r) + int(w) + 1)

func askedDepth*(r: Reduction): int =
  ## The depth the side had before an rkEndpoint cut.
  if r.side == sdRead: int(r.before.readDepth) else: int(r.before.writeDepth)

func gotDepth*(r: Reduction): int =
  ## The depth the side has after an rkEndpoint cut.
  if r.side == sdRead: int(r.after.readDepth) else: int(r.after.writeDepth)

func tune*(ask, maxSrc, maxDst: Option[Depth]): Tuned =
  ## The user's depth (none: `defaultDepth`) on both sides, each clamped to its
  ## endpoint's maxDepth (none: unbounded). A cut of the user's ask is reported
  ## (D-tune: a depth the user asked for); a bound below the default is not an
  ## ask, so it clamps the default without a cut.
  let want = ask.get(defaultDepth)
  var r = want
  var w = want
  var cuts = newSeq[Reduction]()
  if maxSrc.isSome and maxSrc.get < r:
    r = maxSrc.get
    if ask.isSome: cuts.add Reduction(kind: rkEndpoint, side: sdRead, before: ringOf(want, want),
                       after: ringOf(r, want))
  if maxDst.isSome and maxDst.get < w:
    w = maxDst.get
    if ask.isSome: cuts.add Reduction(kind: rkEndpoint, side: sdWrite, before: ringOf(want, want),
                       after: ringOf(r, w))
  Tuned(shape: ringOf(r, w), cuts: cuts, asked: ask.isSome)

func fit*[P](s: Shape; p: P; budget: int64 = memoryBudget): Fit =
  ## `s` within `budget` bytes of `arenaBytes(p, shape)`. Depth is reduced
  ## first, the deeper side a step at a time (the read side on a tie) down to
  ## (1, 1), reported as one cut; then the ring 3 -> 2 -> 1, one cut per slot. A
  ## single slot at (1, 1) that still does not fit is the allocation failure:
  ## `fits` is false and `need` the bytes it takes. (No Result here: this module
  ## imports nothing impure, and vendor/results compiled under its pushes would
  ## be held to the strict warnings.)
  mixin arenaBytes
  var cur = s
  var cuts = newSeq[Reduction]()
  if arenaBytes(p, cur) <= budget:
    return Fit(fits: true, shape: cur, cuts: cuts)
  var r = cur.readDepth
  var w = cur.writeDepth
  while arenaBytes(p, cur) > budget and (r > 1 or w > 1):
    if r >= w: r = Depth(int(r) - 1) else: w = Depth(int(w) - 1)
    cur = ringOf(r, w)
  if cur.readDepth != s.readDepth or cur.writeDepth != s.writeDepth:
    cuts.add Reduction(kind: rkBudgetDepth, before: s, after: cur)
  while arenaBytes(p, cur) > budget and cur.slots > 1:
    let before = cur
    cur.slots = cur.slots - 1
    cuts.add Reduction(kind: rkBudgetSlots, before: before, after: cur)
  let bytes = arenaBytes(p, cur)
  Fit(fits: bytes <= budget, need: (if bytes <= budget: 0'i64 else: bytes), shape: cur, cuts: cuts)

func notice*(r: Reduction): string =
  ## The stderr line of a reduction, newline included.
  const budgetWords = "to fit the 256 MiB buffer budget"
  case r.kind
  of rkEndpoint:
    let side = if r.side == sdRead: "source" else: "target"
    "windd: queue depth reduced from " & $r.askedDepth & " to " & $r.gotDepth & " on the " & side &
      ": it cannot run more than " & $r.gotDepth & " in flight\n"
  of rkBudgetDepth:
    "windd: queue depth reduced from " & $r.before.readDepth & " reads and " &
      $r.before.writeDepth & " writes to " & $r.after.readDepth & " reads and " &
      $r.after.writeDepth & " writes " & budgetWords & "\n"
  of rkBudgetSlots:
    "windd: buffer ring reduced from " & $r.before.slots & " windows to " & $r.after.slots & " " &
      budgetWords & (if r.after.slots == 1: " (one window at a time)" else: "") & "\n"

func cutNotices*(cuts: openArray[Reduction]): string =
  ## Every cut's line, in order.
  result = ""
  for c in cuts: result.add notice(c)

func fit*[P](t: Tuned; p: P; budget: int64 = memoryBudget): Fit =
  ## `fit` of the tuned shape, with the endpoint cuts `tune` made kept ahead of
  ## the budget's, so one list tells everything that was reduced, in order. A
  ## budget's depth cut of an unasked default is dropped: the trace's rdepth and
  ## wdepth show it, and no depth was promised. Ring cuts stay: they go below the
  ## serial shape's ring.
  result = fit(t.shape, p, budget)
  var cuts = t.cuts
  for c in result.cuts:
    if t.asked or c.kind != rkBudgetDepth: cuts.add c
  result.cuts = cuts
