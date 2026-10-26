## s0 gate: `windd --version` through the real exe prints the version
## constant the source declares, on stdout, and exits 0.

import std/[os, osproc, strutils, unittest]
import windd/version

let exe = getEnv("WINDD_EXE")

suite "windd --version":
  test "WINDD_EXE names a built exe":
    check exe.len > 0
    check fileExists(exe)

  test "prints `windd <version>` and exits 0":
    let (output, code) = execCmdEx(quoteShell(exe) & " --version")
    check code == 0
    check output.strip == "windd " & winddVersion
