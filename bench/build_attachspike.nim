## Builds bench\attachspike.nim (RFC-0009 s2's throwaway relaunch child) into
## bin\bench\attachspike.exe. The container has no UAC and no medium-IL parent,
## so this proves the spike compiles, answers --version and refuses a bad
## command line; the spike itself is tests\host\relaunch_spike.ps1, on the host:
##   pwsh -NoProfile -File dev.ps1 test bench/build_attachspike.nim

import std/[os, strutils]
import ../tests/support/spawn

const boundMs = 300_000

let repo = currentSourcePath().parentDir.parentDir
let outDir = repo / "bin" / "bench"
let exe = outDir / "attachspike.exe"
createDir(outDir)
let flags = getEnv("WINDD_BUILD_FLAGS").splitWhitespace
let built = runWindd(findExe("nim"),
                     @["c"] & flags & @["--nimcache:" & getTempDir() / "nc-attachspike", "-o:" & exe,
                                        repo / "bench" / "attachspike.nim"],
                     merge = true, timeoutMs = boundMs)
if built.code != 0:
  echo built.outp
  quit 1
let version = runWindd(exe, ["--version"], merge = true).outp.strip
if version != "attachspike 1":
  echo "unexpected --version: ", version
  quit 1
let usage = runWindd(exe, [], merge = true)
if usage.code != 2:
  echo "no arguments should be a usage error (2), got ", usage.code, ": ", usage.outp
  quit 1
echo "built ", exe, " (", version, ")"
echo "attachspike: 2 checks passed"
