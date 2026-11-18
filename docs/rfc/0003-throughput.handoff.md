# RFC-0003 throughput — handoff

- **Stage:** 2 architect   •   **Round:** 1 done; round 2 next
- **Resume:** answer the open forks (`target-prep`, `default-target`), then `/architect docs/rfc/0003-throughput.md round 2`

## State

- Decided: cost-target (A), io-model (B, completion port).
- Round 1 decisions: D-completions, D-one-executor, D-port-lifetime,
  D-stop-wake, D-io-size, D-taps.
- Slices: s1-s12, none started.
- Tasks: s0 (spike) done; t-fast-drive open, waiting on a non-system drive.

## Open forks awaiting Corey

- `target-prep`: set EOF up front, SetFileValidData (opt-in), or keep
  extending and exclude extending targets until t-fast-drive. Lean C.
- `default-target`: what windd owes at default operands. Lean A (95% of
  diskspd's best cell on the device).

## Round 1 (2026-11-17, five lenses on Fable)

All five lenses agreed the body still described the event model and that
the decided port needed a written contract. Applied:

- **Executor contract:** Completions beside Endpoint; Io.wake, poll and the
  blocking finish retired.
- **Ring:** a pure ring.nim with a five-state slot, a merge join instead of
  a barrier, the same-file ordering invariant, and taps for filled and
  confirmed.
- **Port:** session-scoped; attach in the executor; foreign calls tagged
  through the hEvent low bit; unknown packets are a Defect; skip mode
  recorded per handle.
- **Stop and drain:** the stop is a posted packet under the Region lock;
  drain is close().
- **Failure at depth:** prefix semantics for bytesIn and bytesOut.
- **Memory and operands:** a 256 MiB ring budget; --queue-depth; no
  bs=auto.
- **Gate:** the compare.ps1 protocol (inconclusive band, exclusions); trace
  depth fields; Definition of done with mutation rows.
- **Slices:** re-sliced to s1-s12 with compare.ps1 first.
- **RFC-0005:** reworded to "depth 1 on the same executor".

Noted for RFC-0008's own review, not edited there: its s2 wait facade should
be validated against D-completions, and 0003's s2-s6 should land before it.
