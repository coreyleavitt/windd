## counter.nim (RFC-0002 s14b): the atomic counter that replaces std/atomics'
## fetchAdd, which on vcc (Nim 2.2.10) returns 0 whatever the counter held and
## never reloads its expected value after a failed exchange. `tick` gives the
## value before; two threads bumping one counter both finish with an exact
## count; and faults.nim's hung pipes, named from the counter, get distinct
## names, so a second one in a process opens.

import std/[atomics, typedthreads, unittest]
import vendor/results
import windd/[counter, faults, win32own]

var shared: Atomic[int]

proc worker(p: ptr Atomic[int]) {.thread.} =
  for i in 0 ..< 100_000: bump(p[])

suite "the counter":
  test "tick is the value before, and bump adds one":
    var a: Atomic[int]
    check tick(a) == 0
    check tick(a) == 1
    bump(a)
    check a.load == 3

  test "two threads bumping one counter both finish, and the count is exact":
    var ths: array[2, Thread[ptr Atomic[int]]]
    for t in ths.mitems: createThread(t, worker, addr shared)
    joinThreads(ths)
    check shared.load == 200_000

suite "the hung pipes of faults.nim":
  test "two hung read handles in one process both open: their pipe names differ":
    let a = adopt(hungReadHandle())
    let b = adopt(hungReadHandle())
    check a.isOk
    check b.isOk
    if a.isOk and b.isOk:
      check pointer(borrow(a.get)) != pointer(borrow(b.get))
