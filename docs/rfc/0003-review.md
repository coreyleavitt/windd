+++
type    = "review"
id      = "0003-review"
title   = "RFC-0003 throughput — code review ledger"
state   = "pending"
profile = "rfc-flow@6"
+++

# RFC-0003 throughput — code review ledger

RFC: `docs/rfc/0003-throughput.md` (id 0003). Wiring precondition:
`0003/wiring = proven` at 1bed414 (wiring audit W1-W13; session-20261124-130121).

## Surface (fixed for the whole loop)

- Range: `cbf1917..ad9ff08` (RFC-0003 ready, to the wiring close).
- Paths: the files that range changes under `src/windd/**`, `tests/**`,
  `bench/**`, `tools/**`, `dev.ps1`, `.github/workflows/**`.
- Excluded: `src/vendor/`, `docs/` other than as the contract the code is
  measured against, and the RFC-0003 slices still open (s22-s25, t-fast-drive).

Status values: open | fixed | deferred | wontfix | refuted | out-of-scope.

## Rounds

- Round 1: full surface at ad9ff08. Six sonnet reviewers: engine and
  pipeline correctness, Win32 I/O and copy-path correctness, security,
  design and ergonomics, liveness, tests and bench harness.

## Findings

| id | sev | status | area | finding | evidence / test |
|---|---|---|---|---|---|
