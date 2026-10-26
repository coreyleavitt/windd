# RFC-0001 copy engine — handoff

- **Stage:** 2 architect   •   **Round:** 1 done, round 2 next
- **Resume:** `/architect docs/rfc/0001-copy-engine.md round 2`

## Series
- 0001 copy engine (base, draft, round 1 applied); 0002 device writes, 0003
  throughput, 0004 integrity, 0005 rescue, 0006 streams/images (all seed).
  Each goes through the full flow on its own once 0001 lands.

## Slices (0001, after round 1 re-slicing: 14)
- [ ] s0 toolchain skeleton + container filesystem spike
- [ ] s1 walking skeleton, aligned, kernel-readback unbuffered proof
- [ ] s2 edges (RMW head/tail, zero pad, EOF rules)
- [ ] s3 operand grammar (pure)
- [ ] s4 operands E2E
- [ ] s5 endpoint classification + refusals
- [ ] s6 host VHD fixture builder
- [ ] s7 device reads E2E (host)
- [ ] s8 windd list (host, basic-user token)
- [ ] s9 progress + summary
- [ ] s10 error values + exit 2/3
- [ ] s11 elevation hint (host, unelevated)
- [ ] s12 interrupt (exit 4)
- [ ] s13 no-buffering-refused fallback

## Open forks (awaiting Corey)
- none. `device-e2e-home` decided C (decision d2): host scripts run locally
  elevated and on GitHub windows-latest. Needs a GitHub remote + workflow
  before host gates count. Remote exists: github.com/coreyleavitt/windd (private, Apache-2.0); the workflow lands with s6.

## Key decisions
- Build base `ghcr.io/coreyleavitt/nim:2.2.10-windows` (Corey). Docker
  Desktop Windows-containers mode; podman cannot run Windows images.
- Round 1 (Fable lenses: depth, breadth, design, feasibility, liveness):
  - Tail "round up then truncate" corrupted notrunc targets and leaked stale
    buffer bytes (found by 4 of 5 lenses) -> read-modify-write edges, zeroed
    pad, explicit final-EOF rule.
  - Buffered fallback for misaligned offsets removed; edges handle it, and I/O
    is always unbuffered. Buffered only when a filesystem refuses (s13).
  - Pure plan -> transfer schedule; positional Source/Sink with Mem adapters;
    Observer carries bytes; errors as values. Shaped for 0002-0006.
  - "Unbuffered" proven by FileModeInformation kernel readback (WINDD_TRACE).
  - Listing size from GET_DRIVE_GEOMETRY_EX (GET_LENGTH_INFO needs read access).
  - Transfer size decoupled from bs; bs default 512 for GNU parity.
  - Container tests use the container's scratch disk, not the VSMB bind mount.
  - cli-surface settled as decision d1 (dd operands, --flags, subcommands).
  - Siblings: 0004 blocked on 0001 only (slices s2/s4 noted in prose), verify
    mismatch exit 5; 0002 self-destruct guard, interrupt, unknown-size runtime
    error; 0003 schedule unchanged, executor only; 0005 forces QD=1.
