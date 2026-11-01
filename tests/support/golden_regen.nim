## Writes tests/golden/*.txt from the vectors. Run through the container, from
## the repo root, only when a slice changes a text on purpose:
##   pwsh -NoProfile -File dev.ps1 test tests/support/golden_regen.nim
## Then read the diff of tests/golden before committing it.

import std/os
import golden_vectors

childMain()

createDir(goldenDir())
for v in vectors():
  writeFile(goldenDir() / v.name & ".txt", v.text)
echo "wrote ", vectors().len, " goldens to ", goldenDir()
