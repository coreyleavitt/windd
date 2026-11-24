## Shapes only the tests name. The product builds its shapes through `tune` and
## `fit` (src/windd/shape.nim); `--queue-depth=1` is what yields `depthOne`.

import windd/shape

const depthOne* = ringOf(Depth(1), Depth(1))
  ## One read and one write in flight, and the ring that lets them overlap
  ## (readDepth + writeDepth + 1).
