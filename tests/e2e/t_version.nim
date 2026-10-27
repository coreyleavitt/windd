## s0 gate: `windd --version` through the real exe prints the version
## constant the source declares, on stdout, and exits 0. The constant must also
## name a commit: a build that lost git (a `git worktree` the container cannot
## see) used to get `0.0.0-0-g` and every comparison against the constant still
## passed (F16).

import std/[os, re, strutils, unittest]
import windd/version
import ../support/spawn

let exe = getEnv("WINDD_EXE")

suite "windd --version":
  test "WINDD_EXE names a built exe":
    check exe.len > 0
    check fileExists(exe)

  test "prints `windd <version>` and exits 0":
    let r = runWindd(exe, ["--version"])
    check r.code == 0
    check r.outp.strip == "windd " & winddVersion
    check r.err == ""

  test "the version names a commit":
    check winddVersion.match(re"^[0-9]+\.[0-9]+\.[0-9]+-[0-9]+-g[0-9a-f]{7,40}(-dirty)?$")
