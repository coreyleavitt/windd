## Builds bench\iospike.nim (RFC-0003 spike s0) into bin\bench\iospike.exe with
## the release flags, then proves every model copies byte-exact before a figure
## from it is trusted: each model, every target state the container allows,
## queue depths 1 and 3, in-order and eager writes, a file copied and compared.
## A fixture of the bench, never a build anything ships:
##   pwsh -NoProfile -File dev.ps1 test bench/build_iospike.nim
## ioring is skipped (and says so) where the container's Windows has no IoRing;
## vdl is skipped (and says so) where the token lacks SeManageVolumePrivilege.

import std/[os, random, strutils]
import ../tests/support/spawn

const boundMs = 300_000

let repo = currentSourcePath().parentDir.parentDir
let outDir = repo / "bin" / "bench"
let exe = outDir / "iospike.exe"
createDir(outDir)
let flags = getEnv("WINDD_BUILD_FLAGS").splitWhitespace
let built = runWindd(findExe("nim"),
                     @["c"] & flags & @["--nimcache:" & getTempDir() / "nc-iospike", "-o:" & exe,
                                        repo / "bench" / "iospike.nim"],
                     merge = true, timeoutMs = boundMs)
if built.code != 0:
  echo built.outp
  quit 1
let version = runWindd(exe, ["--version"], merge = true).outp.strip
if not version.startsWith("iospike "):
  echo "unexpected --version: ", version
  quit 1
echo "built ", exe, " (", version, ")"

let dir = getTempDir() / "iospike-check"
createDir(dir)
let srcPath = dir / "src.bin"
const size = 48 shl 20
var r = initRand(20261115)
var data = newString(size)
for i in 0 ..< size: data[i] = char(r.rand(255))
writeFile(srcPath, data)

var failures = 0
var ran = 0
proc copyCheck(model, state: string; bs, qd: int; eager: bool) =
  let dst = dir / "dst.bin"
  if fileExists(dst): removeFile(dst)
  var args = @["--model", model, "--src", srcPath, "--dst", dst, "--bs", $bs, "--qd", $qd,
               "--bytes", $size, "--dst-bytes", $size, "--dst-state", state,
               "--seconds", "600", "--warmup", "0"]
  if eager: args.add "--eager"
  let label = model & " " & state & " bs=" & $bs & " qd=" & $qd & (if eager: " eager" else: "")
  let run = runWindd(exe, args, timeoutMs = boundMs)
  if run.code == 3 or (state == "vdl" and run.code == 1 and "SeManageVolumePrivilege" in run.err):
    echo "skip  ", label, ": ", run.err.strip
    return
  inc ran
  if run.code != 0:
    echo "FAIL  ", label, ": exit ", run.code, " ", run.err.strip
    inc failures
    return
  if readFile(dst) != data:
    echo "FAIL  ", label, ": the copy differs from the source"
    inc failures
    return
  echo "ok    ", label, "  ", run.outp.strip

for model in ["sync", "threads", "events", "iocp", "ioring"]:
  for state in ["extend", "eof", "vdl", "rewrite"]:
    copyCheck(model, state, 1 shl 20, 1, false)
  copyCheck(model, "rewrite", 64 shl 10, 3, false)
  if model in ["events", "iocp", "ioring"]:
    copyCheck(model, "rewrite", 1 shl 20, 3, true)

# One side only: read-only and write-only run and report.
for model in ["sync", "events", "iocp", "ioring"]:
  for (s, d) in [(srcPath, "null"), ("zero", dir / "w.bin")]:
    let run = runWindd(exe, ["--model", model, "--src", s, "--dst", d, "--bs", "1M", "--qd", "4",
                             "--dst-bytes", $size, "--seconds", "1", "--warmup", "0.2"],
                       timeoutMs = boundMs)
    let label = model & " " & s.extractFilename & " -> " & d.extractFilename
    if run.code == 3:
      echo "skip  ", label, ": ", run.err.strip
      continue
    inc ran
    if run.code != 0 or "\"mbps\"" notin run.outp:
      echo "FAIL  ", label, ": exit ", run.code, " ", run.err.strip
      inc failures
    else:
      echo "ok    ", label, "  ", run.outp.strip

removeDir(dir)
if failures > 0:
  echo failures, " of ", ran, " iospike checks failed"
  quit 1
echo "iospike: ", ran, " checks passed"
