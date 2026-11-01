## The other half of bench/checks.ps1's comparison: the release exe of this tree
## with every check line of nim.cfg overridden off on the command line, so the
## figure is what the shipped checks cost and nothing else. Same flags, same
## resources; the shipped exe is what dev.ps1 has just built. A fixture of the
## bench, never a build anything ships:
##   pwsh -NoProfile -File dev.ps1 test bench/build_unchecked.nim
## leaves bin\unchecked\windd.exe.

import std/[os, strutils]
import ../tests/support/spawn

const
  checksOff = ["--boundChecks:off", "--overflowChecks:off", "--rangeChecks:off",
               "--objChecks:off", "--fieldChecks:off", "--assertions:off"]
  res = r"C:\nc\windd\windd.res"   # what container.ps1's Build compiled for this run
  boundMs = 300_000

let repo = currentSourcePath().parentDir.parentDir
let outDir = repo / "bin" / "unchecked"
createDir(outDir)
var args = @["c"] & getEnv("WINDD_BUILD_FLAGS").splitWhitespace & @checksOff &
           @["--nimcache:" & getTempDir() / "nc-unchecked", "-o:" & outDir / "windd.exe",
             "--passL:/link " & res & " /MANIFEST:NO", repo / "src" / "windd.nim"]
let built = runWindd(findExe("nim"), args, merge = true, timeoutMs = boundMs)
if built.code != 0:
  echo built.outp
  quit 1
echo "built ", outDir / "windd.exe"
