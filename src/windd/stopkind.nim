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

type
  SignalId* = distinct pointer
    ## Which stop signal a queue wakes on: the address of the signal's flag, nil
    ## for a signal that is never up. Opaque and pure, so endpoint holds it without
    ## importing the handle-owning stop module (stop.nim makes one with `id`).

proc `==`*(a, b: SignalId): bool {.borrow.}

proc isViewOf*(view, base: SignalId): bool =
  ## Whether `view` can be up only when `base` is: `base` itself, or a quieter
  ## signal (nil, what `shielded` binds) that is never up. A different signal with
  ## a flag of its own is louder, and a wait woken by `base` alone would not end
  ## when it comes up.
  pointer(view) == nil or view == base

type
  StopVia* = enum
    ## Where a stop first came from, for the relaunched child's trace line
    ## (`stop via=`). The first source to raise the stop wins.
    svNone          ## no stop, or none recorded
    svConsole       ## the console's own press (Ctrl+C, Ctrl+Break or a close)
    svParentEvent   ## the parent's stop event, set by the parent's own press
    svParentDeath   ## the parent process ended while the child ran
