+++
type    = "review"
id      = "0001-review"
title   = "RFC-0001 copy engine — code review ledger"
state   = "pending"
profile = "rfc-flow@6"
+++

# RFC-0001 copy engine — code review ledger

RFC: `docs/rfc/0001-copy-engine.md` (id 0001). Wiring precondition:
`0001/wiring = proven` at fc4a7d9 (host run 40478175416).

## Surface (fixed for the whole loop)

- Range: `cb82218..b4d3c91` (the RFC series commit to the wiring close).
- Paths: `src/windd.nim`, `src/windd.rc`, `src/windd.manifest`,
  `src/windd/*.nim`, `tests/**`, `dev.ps1`, `tools/container.ps1`,
  `Dockerfile`, `nim.cfg`, `.github/workflows/host.yml`.
- Excluded: `src/vendor/` (vendored nim-results), `docs/` other than as the
  contract the code is measured against.

Status values: open | fixed | deferred | wontfix | refuted | out-of-scope.

## Rounds

- Round 1: full surface at b4d3c91.
