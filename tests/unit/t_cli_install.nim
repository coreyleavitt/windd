## F102: only a copy needs Ctrl+C handling. --help, --version and `windd list`
## run (and take the system's default Ctrl+C) even where the handler cannot be
## installed; a copy that cannot be stopped does not start, exit 2, nothing
## created. A run with no console (DETACHED_PROCESS, redirected handles) was
## checked by hand against windd.exe --version, --help and list: the handler
## installs there (SetConsoleCtrlHandler needs no console), exit 0.

import std/[os, unittest]
import vendor/results
import windd/[cli, errors, interrupt, ports, probetypes, role, setback, spelling, stop, win32error, wincodes]

var calls = 0
var phase = phNoCopy

proc failing(): Result[void, Cause] =
  inc calls
  err(systemCause(errAccessDenied))

proc runWith(install: proc (): Result[void, Cause] {.nimcall, raises: [].}): Run =
  ## The product's run, with only the Ctrl+C setup replaced.
  result = realRun()
  result.ports.installStop = install

suite "Ctrl+C handling is installed for a copy only":
  setup:
    calls = 0

  test "--help and --version never ask for it, and succeed when it would fail":
    check runCli(@["--help"], phase, runWith(failing)) == 0
    check runCli(@["--version"], phase, runWith(failing)) == 0
    check calls == 0

  test "list never asks for it":
    discard runCli(@["list"], phase, runWith(failing))
    check calls == 0

  test "a copy that cannot install it exits 2 and creates nothing":
    let dir = getTempDir() / "windd-f102"
    createDir(dir)
    let src = dir / "src.bin"
    let dst = dir / "dst.bin"
    writeFile(src, "data")
    removeFile(dst)
    check runCli(@["if=" & src, "of=" & dst], phase, runWith(failing)) == 2
    check calls == 1
    check not fileExists(dst)
    removeDir(dir)

var probed: seq[Role]

proc stoppedProbe(path: string; role: Role; stop: StopSignal; spec: SpecKind
                  ): Result[Probed, Setback] =
  probed.add role
  err(Setback(kind: sbStopped))

suite "the run's probe is a port":
  test "the copy asks the run's probe port, not probe.nim, and its answer decides":
    probed = @[]
    var run = realRun()   # its installStop is the real one, which the copy asks for
    run.ports.probe = stoppedProbe
    check runCli(@["if=no-such-source.bin", "of=no-such-target.bin"], phase, run) == 4
    interruptDone()
    check probed == @[rSrc]
