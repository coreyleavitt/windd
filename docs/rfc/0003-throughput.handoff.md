# RFC-0003 throughput — handoff

- **Stage:** 2 architect done (rounds 1-3); state `ready`; stage 3 next
- **Resume:** `/tdd docs/rfc/0003-throughput.md s1`

## State

- Decided by Corey: cost-target (A), io-model (B, completion port),
  target-prep (C, measure first), default-target (A, 95% of diskspd's best
  cell at default operands).
- Round 1 decisions: D-completions, D-one-executor, D-port-lifetime,
  D-stop-wake, D-io-size, D-taps.
- Round 2 decisions: D-settle, D-records, D-drain, D-wake, D-depth-one,
  D-error-ending, D-tune, D-close-event.
- Round 3 decisions: D-io-states, D-inline-status, D-error-key, D-stop-kind,
  D-waker, D-ring-floor, D-protocol, D-provisional-default, D-bus-scope.
- Slices: s1-s25, none started.
  - s1-s21 are "done now": the system NVMe and the USB stick.
  - s22-s25 are the t-fast-drive group: the bus fact, the file bus join, the
    per-bus table and target preparation.
- Tasks: s0 (spike) done; t-fast-drive open, waiting on a non-system drive.

## Forks

None open.

## Round 3 (2026-11-18, five lenses on Fable)

Applied:

- **Settle ownership (D-io-states):** reap only releases a record and
  finish is the one writer of the result.
  - pend is the only way to return stPending, and it counts the record; drain
    is a plain proc over reap.
  - The tag on Io is opaque, so endpoint.nim never names a pipeline type.
  - retire runs at copy end. During the transition a record's mode decides
    whether finish waits.
- **Inline FALSE returns (D-inline-status):** settled from GetLastError when
  the IOSB was never written, which includes EOF. A warning status is
  settled and its OVERLAPPED tombstoned, never predicted. This supersedes
  round 2's severity prediction; s3 characterizes what the kernel does.
- **Error key (D-error-key):** the reported error is the minimum (window,
  phase). bytesIn is the payload of whole joins below it. Serial equivalence
  holds for failures and prefix consistency for stops, with a close as its
  own row. This fixes round 2's overclaimed invariant.
- **Stop kind (D-stop-kind):** a kind enum in a pure leaf. A close
  escalates a Ctrl+C in progress, and a close-cancelled write ends the copy
  as a stop with a notice.
- **Waker (D-waker):** one slot in Region, with the raw port handle as its
  env. One wake is queued at a time.
- **Ring floor (D-ring-floor):** the budget reduces depth, then slots from 3
  to 1. Only a budget-forced one-slot ring is serial. A staged plan needs
  readDepth stages.
- **Protocol (D-protocol):**
  - The verdict is an interval test on interleaved repeats.
  - The grid only nominates a cell, which is rerun for the verdict.
  - Both tools read the same extent; runs last at least 10 s on a quiesced
    host.
  - Reruns are capped, then the cell becomes a task.
- **Provisional default (D-provisional-default):** taken from s2's measured
  disk:0 read grid. s0 suggests 1 MiB at depth 2 fails default-target, and
  depth 4 is likely.
- **Bus scope (D-bus-scope):** the per-bus work moves behind t-fast-drive.
  Null carries no bus constraint, and the bus enum moves to a pure leaf so
  RFC-0008 s6c inherits it.
- **Interfaces:**
  - Cmd is a case object carrying arena Spans.
  - records returns a (src, dst) pair and side() names a record's side.
  - next is `next(x, c: var Cmd): bool` and halt is `halt(x, why)`.
  - Shape gains slots, with Tuned and Fit beside it.
  - IoResult moves to errors.nim, and Outcome gains beyond and later.
  - Completions sits in the Endpoint family, and its facade is the
    constructor only.
- **Re-slice (s1-s25):**
  - s1 declares every trace field and converts the exact-line asserts to
    field reads.
  - s2's selftest moves to tests/host.
  - The serial model is proven against today's engine (s4).
  - Tagged calls and DataHandle are split (s8, s9).
  - The executor work runs shell (s11), switch (s12), delete (s13), cleanup
    (s14).
  - Endings are reported (s18) before depth is reachable (s19), and the
    default flips separately (s20).
  - A mutation slice measures the rows (s21).
- **Definition of done:** "done now" is s1-s21 and "done on t-fast-drive" is
  s22-s25. The mutation table gained 12 rows and lost the unkillable
  attach-at-open row.
- **Other RFCs:**
  - RFC-0004 and RFC-0005 now list 0003 in blocked_by.
  - RFC-0005's rescue re-read is a pipeline policy, not a waiting finish.
  - RFC-0006's pipe note is in 0003's Other RFCs.

Noted for RFC-0008's own review, not edited there: its s2 wait facade and
Async I/O row should be revised against D-completions and D-io-states; 0003's
s3-s14 land before 0008's s2; 0008 s6c inherits s22's bus enum. RFC-0006 s1
must run its blocking pipe read inside the cancellable region.
