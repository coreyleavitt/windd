## Test-only views of a `Composition`: the kept bytes a direct window does not
## have, read as zero. Nothing in `src` calls them.

import windd/plan

func headMergeOf*(c: Composition): int =
  ## Bytes kept from the target ahead of the payload; none in a direct window.
  case c.staging
  of sDirect: 0
  of sStaged: c.headMerge

func tailMergeOf*(c: Composition): int =
  ## Bytes kept from the target after the payload; none in a direct window.
  case c.staging
  of sDirect: 0
  of sStaged: c.tailMerge
