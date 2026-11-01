## Writes tests/golden/trace/*.txt from the exe's own traces. Run through the
## container, from the repo root, only when a slice changes the trace on
## purpose (and amends the RFC-0001 Trace contract in the same commit):
##   pwsh -NoProfile -File dev.ps1 test tests/support/trace_golden_regen.nim
## Then read the diff of tests/golden/trace before committing it. The test
## never does this on a mismatch.

import std/os
import spawn, trace_vectors

let exe = getEnv("WINDD_EXE")
doAssert exe.len > 0 and fileExists(exe), "WINDD_EXE names no built exe"

createDir(traceGoldenDir())
for v in vectors():
  let r = runVector(exe, v)
  doAssert r.code == 0, v.name & " exited " & $r.code & ": " & r.output
  var text = ""
  for line in r.trace: text.add masked(line) & "\n"
  writeFile(traceGoldenDir() / v.name & ".txt", text)
echo "wrote ", vectors().len, " trace goldens to ", traceGoldenDir()
