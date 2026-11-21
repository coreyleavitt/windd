## Builds bench\cancelprobe.nim (RFC-0003 s10's cancel-latency probe) into
## bin\bench\cancelprobe.exe with the release flags. The container has no
## physical disk, so this proves the probe compiles, answers --version and
## refuses a missing --disk; the measurement is bench\session.ps1's, on the host:
##   pwsh -NoProfile -File dev.ps1 test bench/build_cancelprobe.nim

import std/[os, strutils]
import ../tests/support/spawn

const boundMs = 300_000

let repo = currentSourcePath().parentDir.parentDir
let outDir = repo / "bin" / "bench"
let exe = outDir / "cancelprobe.exe"
createDir(outDir)
let flags = getEnv("WINDD_BUILD_FLAGS").splitWhitespace
let built = runWindd(findExe("nim"),
                     @["c"] & flags & @["--nimcache:" & getTempDir() / "nc-cancelprobe", "-o:" & exe,
                                        repo / "bench" / "cancelprobe.nim"],
                     merge = true, timeoutMs = boundMs)
if built.code != 0:
  echo built.outp
  quit 1
let version = runWindd(exe, ["--version"], merge = true).outp.strip
if not version.startsWith("cancelprobe "):
  echo "unexpected --version: ", version
  quit 1
let usage = runWindd(exe, [], merge = true)
if usage.code != 2:
  echo "no --disk should be a usage error (2), got ", usage.code, ": ", usage.outp
  quit 1
echo "built ", exe, " (", version, ")"
echo "cancelprobe: 2 checks passed"
