## RFC-0009 s1-probe-ct: a record, not a test. Builds bench\attachspike.nim and
## runs its `--session-line` once under tests/e2e/conpty.nim in the container,
## printing the line it logs (the inputs of `sessionOf` and the Session it
## gives). Driven by `bench/relaunch_spike.ps1 -Container`, which passes this
## file to `dev.ps1 test`; it is under bench/, so no test sweep picks it up.

import std/[os, strutils]
import ../tests/support/spawn
import ../tests/e2e/conpty

const boundMs = 300_000

let repo = currentSourcePath().parentDir.parentDir
let exe = repo / "bin" / "bench" / "attachspike.exe"
createDir(exe.parentDir)
let flags = getEnv("WINDD_BUILD_FLAGS").splitWhitespace
let built = runWindd(findExe("nim"),
                     @["c"] & flags & @["--nimcache:" & getTempDir() / "nc-attachspike", "-o:" & exe,
                                        repo / "bench" / "attachspike.nim"],
                     merge = true, timeoutMs = boundMs)
if built.code != 0:
  echo built.outp
  quit 1

var s = ptyStart("\"" & exe & "\" --session-line", 120, 25)
if not s.ok:
  echo "ptyStart failed: ", s.why
  quit 1
var waited = false
try:
  waited = ptyWait(s, 60000)
finally:
  let r = ptyFinish(s)
  echo "record: exited=", waited, " code=", r.code, " ok=", r.ok
  for ln in r.raw.splitLines:
    if ln.strip.len > 0: echo "record: ", ln.strip
  if not (waited and r.code == 0): quit 1
