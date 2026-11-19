# RFC-0003 throughput — handoff

- **Stage:** 2 architect done (rounds 1 and 2); state `ready`; stage 3 next
- **Resume:** `/tdd docs/rfc/0003-throughput.md s1`

## State

- Decided by Corey: cost-target (A), io-model (B, completion port),
  target-prep (C, measure first), default-target (A, 95% of diskspd's best
  cell at default operands).
- Round 1 decisions: D-completions, D-one-executor, D-port-lifetime,
  D-stop-wake, D-io-size, D-taps.
- Round 2 decisions: D-settle, D-records, D-drain, D-wake, D-depth-one,
  D-error-ending, D-tune, D-close-event.
- Slices: s1-s19, none started. s19 (target preparation) and s18's SATA rows
  are blocked on t-fast-drive.
- Tasks: s0 (spike) done; t-fast-drive open, waiting on a non-system drive.

## Forks

None open.

## Round 2 (2026-11-18, five lenses on Fable)

Applied:

- **Settle point (D-settle):** finish stays, non-waiting, as the one settle and
  decorate point. FaultEndpoint's midfail, ioref and indexdefect keep working,
  and reap returns records.
- **Records (D-records):** newIo(e, q) attaches on first use, and the Win32
  Completions owns the table. Port creation failure is exit 2, and only copy
  commands create a port.
- **Drain vs close (D-drain):** drain per copy, close once at the root. Normal
  endings drain through the pipeline; the finally is a Defect backstop, and an
  unknown entry is raised only after outstanding reaches 0.
- **Wake (D-wake):** reap takes no StopSignal and returns 0 on a wake. The
  stop is read at the top of each turn. stop.nim holds an opaque Waker, called
  each cancel round and by TestStop.trigger, so quiet shields and stale wakes
  are safe.
- **Depth 1 (D-depth-one):** one read and one write in flight, since a serial
  depth 1 fails D-cost-target by construction. Equivalence with today is
  asserted against a pure serial reference model, not command order. This
  supersedes one sentence of D-one-executor.
- **Error ending (D-error-ending):** a failure at f still copies windows
  below f. Engine-cancelled reads are abandoned, not errors.
- **Tune and shape (D-tune):** tune runs before plan and shapeFor after.
  maxDepth is an endpoint fact, a reduced depth gets a notice, and a mixed or
  unknown bus is handled.
- **Close event (D-close-event):** a console close cancels writes as well.
- **Body:** warning-severity statuses settled by severity, a notrunc grown
  file cut, an attached-handle type, progress timeout claim dropped, budget
  arithmetic, compare.ps1's grid cache, windd-spread inconclusive and sha
  provenance.
- **Definition of done:** split into "done now" (NVMe read and USB) and
  "done on t-fast-drive". The mutation table was rebuilt so each row names a
  gate that turns red.
- **Re-slice (s1-s19):** trace fields come first, and the contract change
  follows expand, switch, contract (s5 and s6 additive, s9 switch, s10
  cleanup) so the tree is green after every slice. s9 owns the call sites and
  t_compile_rules' anchors; depth 2 becomes reachable through windd.exe at
  s14.
- **Other RFCs:** RFC-0004's Observer sentence now names the taps, and
  RFC-0005 says "depth 1 per side".

Noted for RFC-0008's own review, not edited there: its s2 wait facade should
be validated against D-completions, and 0003's s3-s10 land before it.
