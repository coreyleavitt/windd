+++
type       = "rfc"
id         = "0004"
title      = "RFC-0004 — Integrity: inline hashing and verify-after-write"
state      = "seed"
profile    = "rfc-flow@6"
wiring     = "unproven"
review     = "unreviewed"
size       = "s"
value      = "med"
blocked_by = ["0001", "0003", "0007"]

[[slice]]
id    = "s1"
title = "hash=sha256 hashes the bytes copied, inline in the pipeline, digest printed with the summary; matches certutil -hashfile on E2E vectors"
state = "pending"
gate  = "tests/e2e/t_hash.nim"

[[slice]]
id    = "s2"
title = "verify: after a device write, re-read the target range unbuffered and compare its digest to the source digest; mismatch exits 5 with the first differing offset"
state = "pending"
gate  = "tests/host/device_write_e2e.ps1"

[[slice]]
id    = "s2a"
title = "Exit 5 lands with its producer: an ExitClass arm, an exitDoc row and a verify trace arm"
state = "pending"
gate  = "tests/unit/t_errors_render.nim"
body  = "Added by RFC-0007 w12 (RFC-0007 adds no class for exit 5 because no producer exists: a member without one is dormant). In the same commit as s2's mismatch producer: an `ExitClass` member for a verify mismatch whose `exitCode` arm is 5, an `exitDoc` row (help renders the exit table from it, so tests/golden/help.txt changes by hand and t_errors_render holds the pair), a `TraceEventKind` arm for verify with its field and `render` line in trace.nim (no `else`, so the arm needs its line to compile), and the golden trace vector for the line. The t_compile_rules blocks `exitClass` and the trace rows are re-run; the `exitClass` block's mutants cover the new member without an edit, which the slice confirms."

[[slice]]
id    = "s3"
title = "expect=<hex>: fail before writing anything if the source digest does not match (two-pass for files, refused for non-seekable sources)"
state = "pending"
gate  = "tests/e2e/t_hash.nim"

[[slice]]
id    = "s4"
title = "Hash cost gate: hashing keeps throughput within RFC-0003's cost target on a >= 1 GB/s device"
state = "pending"
gate  = "bench/compare.ps1"

[[item]]
id       = "hash-backend"
title    = "Which SHA-256 implementation?"
question = "Should windd hash with Windows CNG (BCryptHash), a pure-Nim implementation such as nimcrypto, or a vendored C implementation?"
state    = "open"
owner    = "corey"
kind     = "design"
recommendation = "hash-backend.A"
lean     = "CNG ships with every supported Windows, uses the SHA-NI instructions where the CPU has them, and adds no dependency. A pure-Nim SHA-256 is unlikely to keep pace with an NVMe copy."

[[option]]
id    = "hash-backend.A"
of    = "hash-backend"
title = "Windows CNG (bcrypt.dll)"
cost  = "Windows-only, which windd already is."

[[option]]
id    = "hash-backend.B"
of    = "hash-backend"
title = "nimcrypto"
cost  = "External dependency; likely slower than SHA-NI, to be measured in s4."

[[option]]
id    = "hash-backend.C"
of    = "hash-backend"
title = "Vendored C (for example, a SHA-NI-capable implementation)"
cost  = "Vendored code to audit and keep current."
+++

# RFC-0004 — Integrity: inline hashing and verify-after-write

**Depends on:** RFC-0001 (the Observer the hash taps; verify is a plan over the
target into NullEndpoint). This RFC depends on the Observer as the engine now
has it, `Observer = proc (dstOff: Pos[spDst]; payload: openArray[byte])`
(`engine.nim`; under RFC-0003 D-taps it is the confirmed tap of `Taps`, beside a filled tap in source order), whose payload view is exactly the bytes copied (no discarded
source head, no merged or zeroed target bytes), since the hash is its first
reader. Verify
refuses targets the trace reports as compressed or encrypted: NTFS serves
those through the cache even with NO_BUFFERING set. Slice s2 also waits on RFC-0002 (device writes to
verify), and s4 on RFC-0003 (the pipeline whose throughput it must hold).
RFC-0003's buffer ring must not reuse a buffer until observers have seen it,
in source order.

## Summary

Imaging tools are only trusted when they can prove the write landed. windd
hashes what it copies, inline and in the same pass. It can verify a device
write by re-reading the target from the media, unbuffered so the cache cannot
answer for it, and it can refuse a source whose digest does not match an
expected value.

## Load-bearing property

**`verify` reads the written range back from the device rather than from the
system cache, and reports any mismatch with the first differing offset.**
NO_BUFFERING on the re-read is what makes this property hold; a verify that
the cache can satisfy proves nothing.

## Method and cost

SHA-256 per FIPS 180-4. With SHA-NI, CNG sustains several GB/s per core, which
is above the sequential bandwidth of most single devices, so inline hashing
should cost nothing measurable. Slice s4 measures this against RFC-0003's
target; it is not assumed.

## Inputs from RFC-0003's wiring audit (2026-11-24)

s2 (verify) has a seam waiting for it that cannot run as RFC-0003 declares
it. `WriteJob.afterFlush` (devicewrite.nim, the `AfterFlush` hook called
after the target's flush, which emits the `verify` trace line) has no
producer: cli.nim builds `WriteJob` without it. When s2 produces it, two
things must change with it:

- The hook runs under `shielded(stop, quiet)`, and `quiet` is `noStop()`,
  which has no region (stop.nim, `shielded`). `engine.copy` asserts that a
  queue that wakes on stop is given a signal with a region (engine.nim,
  "a real queue needs a stop signal with a region"), and the session's
  Win32 queue does wake on stop, so a re-read through `copy` on the
  session's queue would be a Defect (exit 6). The quiet signal needs a
  region whose flag never sets, or the assert's condition must admit a
  signal that can never stop.
- `AfterFlush` receives the queue but no stop signal; give it the one the
  re-read runs under.
