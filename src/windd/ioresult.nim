## What a transfer settled as, and what a cancelled call looks like. Here, not in
## errors.nim, so errors stays free of vendor/results (a windd module compiles
## the results module under its own warning state), and not in endpoint.nim, so
## the pure pipeline can read one (RFC-0003 s5). Pure: no handles, no I/O.

include "warnings.inc"
include "strict.inc"

import vendor/results
import errors

{.push raises: [], tags: [], noSideEffect.}

type
  IoResult* = Result[int, WinddError]
    ## What a transfer settled as: the bytes moved, or why it failed.
  VoidResult* = Result[void, WinddError]

func aborted*(c: Cause): bool =
  ## What a cancelled call comes back with, by its cause alone: 995, or the
  ## STATUS_CANCELLED of an Nt query. For a caller that already knows who asked.
  case c.origin
  of oOwn: false
  of oWin32: c.code == errOperationAborted
  of oNt: c.status == STATUS_CANCELLED
