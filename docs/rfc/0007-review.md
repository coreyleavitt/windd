+++
type    = "review"
id      = "0007-review"
title   = "RFC-0007 base hardening — code review ledger"
state   = "pending"
profile = "rfc-flow@6"
+++

# RFC-0007 base hardening — code review ledger

RFC: `docs/rfc/0007-base-hardening.md` (id 0007). Wiring precondition:
`0007/wiring = proven` at 619272a (four audits; certified full sweep, 185 rows).

## Surface (fixed for the whole loop)

- Range: `9945ae2..619272a` (s0a, the goldens committed from the unchanged
  base, to the wiring close).
- Paths: `src/windd.nim`, `src/windd/**`, `tests/**`, `dev.ps1`,
  `tools/**`, `bench/**`, `nim.cfg`, `.github/workflows/host.yml`,
  `CLAUDE.md`.
- Excluded: `src/vendor/` (vendored nim-results), `docs/` other than as the
  contract the code is measured against.

Status values: open | fixed | deferred | wontfix | refuted | out-of-scope.

## Rounds

- Round 1: full surface at 619272a. Six sonnet reviewers: copy engine and
  pure logic correctness, Win32 boundary, security, design and ergonomics,
  liveness, rules harness and tests.
