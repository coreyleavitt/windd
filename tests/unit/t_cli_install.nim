## F102: only a copy needs Ctrl+C handling. --help, --version and `windd list`
## run (and take the system's default Ctrl+C) even where the handler cannot be
## installed; a copy that cannot be stopped does not start, exit 2, nothing
## created. A run with no console (DETACHED_PROCESS, redirected handles) was
## checked by hand against windd.exe --version, --help and list: the handler
## installs there (SetConsoleCtrlHandler needs no console), exit 0.

import std/[os, unittest]
import vendor/results
import windd/[cli, errors, win32error, wincodes]

var calls = 0
var phase = phNoCopy

proc failing(): Result[void, Cause] =
  inc calls
  err(systemCause(errAccessDenied))

suite "Ctrl+C handling is installed for a copy only":
  setup:
    calls = 0

  test "--help and --version never ask for it, and succeed when it would fail":
    check runCli(@["--help"], phase, failing) == 0
    check runCli(@["--version"], phase, failing) == 0
    check calls == 0

  test "list never asks for it":
    discard runCli(@["list"], phase, failing)
    check calls == 0

  test "a copy that cannot install it exits 2 and creates nothing":
    let dir = getTempDir() / "windd-f102"
    createDir(dir)
    let src = dir / "src.bin"
    let dst = dir / "dst.bin"
    writeFile(src, "data")
    removeFile(dst)
    check runCli(@["if=" & src, "of=" & dst], phase, failing) == 2
    check calls == 1
    check not fileExists(dst)
    removeDir(dir)
