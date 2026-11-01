## Fact j (RFC-0007): under nim.cfg's exception mode, a Defect that passes through
## `raises: []` frames reaches `except` in the shell and no statement after the
## raising call runs on the way, in a plain call, a method or a closure. Exit 0 and
## the marker line mean it held. Goto exceptions test a flag only after a call that
## can raise; without --panics:on that means every Nim call, `raises: []` or not,
## and this is what would turn red if the mode or that flag moved.

import std/os

{.push raises: [].}

type
  Base = ref object of RootObj
    data: seq[int]
  Derived = ref object of Base
  Callback = proc (i: int): int {.closure, raises: [], gcsafe.}

var ran: array[16, cstring]
var ranCount = 0

proc mark(s: cstring) =
  ran[ranCount] = s
  inc ranCount

proc indexed(d: seq[int]; i: int): int = d[i]
proc overflowed(i: int): int =
  var x = high(int) - 1
  x += i
  result = x
proc raised(i: int): int =
  if i > 0: raise newException(AssertionDefect, "explicit")
proc asserted(i: int): int =
  doAssert i <= 0, "doAssert"

proc frameIndexed(d: seq[int]; i: int): int =
  result = indexed(d, i)
  mark("after a call")
proc twoFrames(d: seq[int]; i: int): int =
  result = frameIndexed(d, i)
  mark("after a call")
proc frameOverflowed(i: int): int =
  result = overflowed(i)
  mark("after a call")
proc frameRaised(i: int): int =
  result = raised(i)
  mark("after a call")
proc frameAsserted(i: int): int =
  result = asserted(i)
  mark("after a call")
proc noResult(d: seq[int]; i: int) =
  discard d[i]
proc frameNoResult(d: seq[int]; i: int) =
  noResult(d, i)
  mark("after a call")

method get(b: Base; i: int): int {.base, raises: [], gcsafe.} = b.data[i]
method get(b: Derived; i: int): int {.raises: [], gcsafe.} =
  result = b.data[i]
  mark("after a method's index")
proc frameMethod(b: Base; i: int): int =
  result = b.get(i)
  mark("after a call")

proc frameClosure(c: Callback; i: int): int =
  result = c(i)
  mark("after a call")

proc frameFinally(d: seq[int]; i: int): int =
  try:
    result = frameIndexed(d, i)
    mark("after a call")
  finally:
    mark("finally")
  mark("after a call")

{.pop.}

var failures = 0

proc vector(name: string; marksWhenFine: int; marksOnDefect: int;
            body: proc (i: int)) =
  ## `body` runs twice. With 0 nothing raises and every mark lands, so a marker
  ## that cannot fire is not what makes the second run look clean; with a runtime
  ## out-of-bounds value, `except` is reached with only the finally marks.
  ranCount = 0
  try:
    body(0)
    if ranCount != marksWhenFine:
      echo name, ": ", ranCount, " marks without a Defect, want ", marksWhenFine
      inc failures
  except Exception as e:
    echo name, ": raised without a Defect due: ", e.msg
    inc failures
  ranCount = 0
  try:
    body(paramCount() + 100)
    echo name, ": no Defect reached except"
    inc failures
  except Exception:
    if ranCount != marksOnDefect:
      echo name, ": ", ranCount, " statements ran after the raising call:"
      for i in 0 ..< ranCount: echo "  ", ran[i]
      inc failures

let d = @[1, 2, 3]
vector("an index through two frames", 3, 0, proc (i: int) =
  discard twoFrames(d, i)
  mark("after a call"))
vector("an overflow", 2, 0, proc (i: int) =
  discard frameOverflowed(i)
  mark("after a call"))
vector("a raised Defect", 2, 0, proc (i: int) =
  discard frameRaised(i)
  mark("after a call"))
vector("a doAssert", 2, 0, proc (i: int) =
  discard frameAsserted(i)
  mark("after a call"))
vector("a proc with no result", 2, 0, proc (i: int) =
  frameNoResult(d, i)
  mark("after a call"))
vector("a method", 3, 0, proc (i: int) =
  discard frameMethod(Derived(data: d), i)
  mark("after a call"))
vector("a closure", 2, 0, proc (i: int) =
  let local = d
  let c: Callback = proc (j: int): int {.closure, raises: [], gcsafe.} = indexed(local, j)
  discard frameClosure(c, i)
  mark("after a call"))
# The finally runs on the way out, and only it: 1 mark.
vector("a try/finally", 5, 1, proc (i: int) =
  discard frameFinally(d, i)
  mark("after a call"))

if failures > 0: quit 1
echo "FACT-J: HELD"
