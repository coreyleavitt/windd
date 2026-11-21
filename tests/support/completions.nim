## Fake completion queues, test fixtures never linked into the exe (RFC-0003
## s6, D-completions). Three arms of one contract:
##  - InlineCompletions: nothing ever pends, so `reap` is a Defect. For the
##    Mem-only callers.
##  - ScriptedCompletions: the test names the order records are released in
##    (`script`); `post` marks a record ready, `reap` hands out the scripted
##    head(s) that are ready, at most `batchMax` at a time.
##  - DeferredCompletions: the ring-API rule. A posted record is held and only
##    issued by the next `reap`, never before.
## `wake(q)` is the fakes' waker: the next `reap` returns 0 and nothing becomes
## outstanding. The real waker plumbing is s10.

import std/[sequtils]
import windd/endpoint

type
  FakeCompletions* = ref object of Completions
    table: seq[Io]
    woken: bool
    closed: bool

  InlineCompletions* = ref object of FakeCompletions

  ScriptedCompletions* = ref object of FakeCompletions
    order: seq[Io]          # the scripted release order, consumed from the front
    ready: seq[Io]          # posted, not yet reaped
    batchMax*: int
    beforeReap*: proc () {.closure, raises: [], gcsafe.}   # runs once, at the top of the next reap: a press while the shell is blocked

  DeferredCompletions* = ref object of FakeCompletions
    held: seq[Io]           # posted; not issued until the next reap
    issued*: int            # records the reaps have issued so far
    pick*: proc (n: int): int {.closure, raises: [], gcsafe.}   # which of the n held records a reap hands out next; nil is the oldest
    batchMax*: int          # at most this many per reap; 0 is as many as fit

proc newInlineCompletions*(): InlineCompletions = InlineCompletions()
proc newScriptedCompletions*(batchMax = 1): ScriptedCompletions =
  ScriptedCompletions(batchMax: batchMax)
proc newDeferredCompletions*(): DeferredCompletions = DeferredCompletions()

proc wake*(q: FakeCompletions) = q.woken = true
proc tableSize*(q: FakeCompletions): int = q.table.len
proc closed*(q: FakeCompletions): bool = q.closed

method enroll*(q: FakeCompletions; io: Io) =
  q.table.add io

method retire*(q: FakeCompletions; io: Io) =
  let i = q.table.find io
  if i >= 0: q.table.delete i

method close*(q: FakeCompletions) =
  doAssert not q.closed, "closed twice"
  procCall close(Completions(q))
  q.closed = true

proc takeWake(q: FakeCompletions): bool =
  result = q.woken
  q.woken = false

method reap*(q: InlineCompletions; into: var openArray[Io]): int =
  doAssert false, "reap on an inline queue: nothing ever pends"
  0

method post*(q: InlineCompletions; io: Io) =
  doAssert false, "post on an inline queue: nothing ever pends"

proc script*(q: ScriptedCompletions; ios: openArray[Io]) =
  ## The order the next releases are reaped in.
  q.order.add ios

method post*(q: ScriptedCompletions; io: Io) =
  q.ready.add io

method reap*(q: ScriptedCompletions; into: var openArray[Io]): int =
  if q.beforeReap != nil:
    let hook = q.beforeReap
    q.beforeReap = nil
    hook()
  while true:
    # Past the script (or with none), posted records come out in post order.
    while result < min(q.batchMax, into.len) and
          (if q.order.len > 0: q.order[0] in q.ready else: q.ready.len > 0):
      let io = if q.order.len > 0: q.order[0] else: q.ready[0]
      if q.order.len > 0: q.order.delete 0
      q.ready.delete q.ready.find(io)
      into[result] = io
      inc result
    if result > 0:
      for i in 0 ..< result: q.markCompleted(into[i])
      return
    if q.takeWake(): return 0
    doAssert false, "reap would block for good: the scripted head is not posted and no wake is pending"

method post*(q: DeferredCompletions; io: Io) =
  q.held.add io

method reap*(q: DeferredCompletions; into: var openArray[Io]): int =
  # The submission happens here: whatever was posted is issued now.
  q.issued += q.held.len
  let limit = if q.batchMax > 0: min(q.batchMax, into.len) else: into.len
  while result < limit and q.held.len > 0:
    let k = if q.pick != nil: q.pick(q.held.len) else: 0
    doAssert k in 0 ..< q.held.len, "the pick is outside the held records"
    into[result] = q.held[k]
    q.held.delete k
    inc result
  if result > 0:
    for i in 0 ..< result: q.markCompleted(into[i])
    return
  if q.takeWake(): return 0
  doAssert false, "reap would block for good: nothing issued and no wake is pending"
