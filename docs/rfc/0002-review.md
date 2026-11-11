+++
type    = "review"
id      = "0002-review"
title   = "RFC-0002 safe device writes — code review ledger"
state   = "pending"
profile = "rfc-flow@6"
+++

# RFC-0002 safe device writes — code review ledger

RFC: `docs/rfc/0002-device-writes.md` (id 0002). Wiring precondition:
`0002/wiring = proven` at 11eb106 (four audits; host.yml run 43031532221 green).

## Surface (fixed for the whole loop)

- Range: `011c889..27a9656` (RFC-0002 ready, to the wiring close).
- Paths: the files that range changes under `src/windd.nim`, `src/windd/**`,
  `tests/**`, `tools/**`, `dev.ps1`, `.github/workflows/**`.
- Excluded: `src/vendor/`, and `docs/` other than as the contract the code
  is measured against.

Status values: open | fixed | deferred | wontfix | refuted | out-of-scope.

## Rounds

- Round 1: full surface at 27a9656. Six sonnet reviewers: property 2
  correctness (guard, facts, inventory), property 1 correctness (the write
  session, lock, cli), security, design and ergonomics, liveness, tests and
  host harness.
