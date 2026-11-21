## What kind of stop ended a copy early (RFC-0003 D-stop-kind). A pure leaf: the
## pipeline reads the kind, and stop.nim, which imports win32, stores it.
## Imports nothing.

include "warnings.inc"
include "strict.inc"

{.push raises: [], tags: [], noSideEffect.}

type
  StopKind* = enum
    ## Ordered by severity: a later kind escalates an earlier one, never the
    ## other way.
    skNone       ## no stop
    skInterrupt  ## Ctrl+C or Ctrl+Break: pending reads are cancelled, writes complete
    skClose      ## the console is closing: reads and writes are cancelled
