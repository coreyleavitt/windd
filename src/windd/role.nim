## Which end of the copy a thing belongs to: the source or the target. The one
## two-valued `Role`, a leaf both `units` (a position names its end) and
## `errors` (an error names its end) build on. Imports nothing.

include "warnings.inc"
include "strict.inc"

{.push raises: [], tags: [], noSideEffect.}

type
  Role* = enum
    ## Which end of the copy. The string is the word the trace lines carry
    ## (RFC-0001 Trace); `roleNoun` is the prose word.
    rSrc = "src"
    rDst = "dst"

const roleNoun*: array[Role, string] = ["source", "target"]
  ## What messages call each end: "opening source X", "target X was opened buffered".
