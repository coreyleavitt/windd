## What a copy did, as a value: the executor produces it, the summary and the
## exit policy consume it. A leaf, so the pure renderers do not import the
## executor.

include "warnings.inc"
include "strict.inc"

import errors
export errors.Ending, errors.EndingKind, errors.stoppedEnd, errors.failedEnd

{.push raises: [], tags: [], noSideEffect.}

type
  Outcome* = object
    bytesIn*, bytesOut*: int64    # bytesOut = the confirmed payload prefix
    ending*: Ending               # ekEnded unless the engine says otherwise
