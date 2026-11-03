# CLAUDE.md — windd

**windd** is a native Windows replacement for `dd`, in Nim, calling the Win32
API directly: unbuffered sector-aligned I/O, physical disk and volume
endpoints, safe device writes (lock/dismount/guards), dd-compatible operands.

## Toolchain
- Build and non-device tests run in a Windows container
  `FROM ghcr.io/coreyleavitt/nim:2.2.10-windows@sha256:...` (patched Nim
  2.2.10, MSVC; tag for reading, digest for pulling, see the Dockerfile),
  via `dev.ps1`. Windows images need Docker Desktop in Windows-containers
  mode; podman cannot run them.
- Device tests (`tests/host/*.ps1`) and benchmarks (`bench/*.ps1`) run on the
  host, elevated, against the container-built `windd.exe`: containers cannot
  see host physical disks.
- Never run two container builds concurrently.
- `tools/certify.ps1 <sha>` is the certifying gate: a detached worktree at the sha, `dev.ps1 test tests` then `dev.ps1 rules`, a verdict naming the sha.

## Conventions
- Nim, `--mm:orc`. Direct `importc`, no winim. The `importc` declarations
  live in `src/windd/win32.nim`; the types, constants and layout asserts they
  use live in `win32types.nim`, which is pure, so a pure module may import it
  (win32.nim re-exports it). Handle owners are `win32own.nim`.
- `.get` on an err `Result` is a Defect (exit 6), which `raises: []` allows:
  check before `.get`. No rule row or compiler holds this; review does.
- Pure logic (operand parsing, guards, progress math, formatting) stays free
  of I/O so it is unit-testable in the container.
- Every `src/windd` module has rows in `src/windd/rules.list` (or is in
  `t_compile_rules`' exempt list), and every classified module carries a `raises`
  row; the rows state the rules the compiler holds on
  it; `t_compile_rules` proves them by mutating copies of the real sources, and
  `dev.ps1 rules` runs every row. A new module is classified in the slice that
  creates it.
- Design and locked decisions: see `docs/rfc/`.

## Compact Instructions
When compacting, preserve in the summary: the active RFC and its handoff-doc path, the current stage/round, slices done vs remaining, open forks awaiting me, and the exact resume command. After compacting, re-read the handoff doc and MEMORY.md before continuing.
