## What a copy did, as a value: the executor produces it, the summary and the
## exit policy consume it. A leaf, so the pure renderers do not import the
## executor.

include "warnings.inc"
include "strict.inc"

import std/options
import errors

{.push raises: [], tags: [].}

type
  Outcome* = object
    bytesIn*, bytesOut*: int64    # bytesOut = the confirmed payload prefix
    stopped*: bool                # the stop flag ended the copy early
    error*: Option[WinddError]    # takes precedence over stopped
