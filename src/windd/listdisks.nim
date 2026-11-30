## `windd list`: the inventory, the system facts and the guard's verdict for
## each disk, rendered as the table. The session of a listing, kept out of the
## shell (cli.nim): cli routes the action, this module runs it.
##
## RFC-0002 s2b: the facts are read once, traced, and judged for each disk (no
## source, no flags), so the GUARD column and a refusal read one verdict.

include "warnings.inc"

import vendor/results
import errors, guard, inventory, output, trace, tracewriter, win32inventory, win32system

{.push raises: [].}

proc listDisks*(tracePath: string): int =
  ## Prints the table and returns the exit code. Partial information is still
  ## the answer: a disk or volume that could not be read is listed with its
  ## reason (see inventory.nim), so the exit is 0; no inventory at all is a
  ## set-up failure (exit 2).
  let disks = enumerate()
  if disks.isErr:
    say(sErr, "windd: " & $disks.error)
    return exitCode(ecOpen)
  let inv = disks.get
  let tr = newTracer(tracePath)
  defer: tr.close()
  let sys = readSystemFacts()
  tr.emit TraceEvent(kind: teSystem, facts: sys)
  emit(sOut, render(inv.disks, consoleWidthOr(sOut, 120), guardWords(inv.disks, inv.unmapped, sys), inv.unmapped,
                    inv.unreadable))
  exitCode(ecOk)
