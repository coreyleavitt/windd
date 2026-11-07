# RFC-0002 safe device writes — handoff

- **Stage:** 3 (tdd grind)   •   **Round:** architect rounds 1 and 2 closed (011c889, state ready)
- **Slices:** the fence is the ledger. Order: s0a, s1a, s1b, s3, s2a, s2b, s4, s5, s6, s7a, s7b, s8a, s8b, s9a, s9b, s9c, s9d, s10a, s10, s11, s12, s13a, s13b, s14; s0b, s0c, s0d off the critical path after s0a.
- **Resume:** `/loop implement the next unimplemented RFC-0002 slice with /tdd, ...` (the loop's prompt); re-read this file and MEMORY.md first.
- **Open forks:** none. Decisions d1 (guard policy), d2 (holder naming), d3 (confirm token) are settled; do not reopen.

## Grind method

- One slice at a time: a sonnet agent in the live checkout (nothing else writes); fable for research, design consultation or very hard slices. The agent commits on main and does not push.
- After each commit, the control loop certifies with `tools/certify.ps1 <sha>` (a detached worktree), then `git push` and `quipu warm --push`.
- The first slice's landing commit also moves the header: `quipu set 0002/state in-progress`.
- Commit messages carry no tool or assistant attribution.

## Facts for later slices

(added as slices land)

- s0a: nelli is vendored at `vendor/nelli` (commit e2c5647, v0.9.1, 28 files; provenance in `vendor/README.md`), test-only. Import it by relative path from a test: `import ../../vendor/nelli/nelli/[strategy, engine, datasource]`, plus `nelli/int128` or the compile fails in `engine/targeting.nim` with a `<` type mismatch on Int128 (Nim resolves that open symbol at the instantiating module). Run properties with `pwsh -NoProfile -File dev.ps1 test tests/unit/t_plan_props.nim` (about 1 s once built). A property is `forAll(strategy, proc, Settings(seed: ..))`; build a strategy with `newStrategy(proc (src: var DataSource): T)` and `generate(integers(lo, hi), src)` (integers is int64 wide here). `fail()` in a helper does not fail a unittest test: raise (`doAssert false, repro(r)`). s0b and s0d reuse the same import recipe. No rules row holds "src never imports nelli": no `--path` names it, so `import nelli` fails from src, but a relative path from src would compile; the claim is left narrow on purpose (no text lint). s0a found no bug in plan or operands (windows, len, payload tiling, source alignment; GNU sizes against an independent oracle, 2^62 boundary), mutations of plan.len, a suffix base and the 2^62 check were each caught.
