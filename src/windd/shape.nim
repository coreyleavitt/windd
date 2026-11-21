## The shape a copy runs at (RFC-0003 D-ring-floor): how many reads and writes
## are in flight on each side, and how many window buffers the ring holds.
## Imports nothing.

include "warnings.inc"
include "strict.inc"

{.push raises: [], tags: [], noSideEffect.}

type
  Depth* = range[1 .. 64]
    ## The operations in flight on one side. No zero in it.

  Shape* = object
    readDepth*, writeDepth*: Depth
    slots*: range[1 .. 129]
      ## The ring's window buffers: readDepth + writeDepth + 1 unless a budget
      ## reduced it. One slot is the serial shape: one window at a time.

const depthOne* = Shape(readDepth: 1, writeDepth: 1, slots: 3)
  ## D-depth-one: one read and one write in flight, and the ring that lets them
  ## overlap (readDepth + writeDepth + 1). What windd.exe runs at until s19.
