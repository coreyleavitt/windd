# RFC-0009 handoff: elevation

**RFC:** docs/rfc/0009-elevation.md, state `ready`.

## Stage

- rfc-flow stage 2 (/architect) is closed after round 2 with no open fork.
- Next is stage 3, `/tdd`, slice by slice.

## Decisions

- **D-elevation-path (C):** an unelevated device run relaunches windd through ShellExecuteExW `runas`, hidden. The child attaches to the user's console. The s2 spike measured this under ConPTY, conhost and Windows Terminal (see the RFC's "s2 outcome").
- **D-over-the-shoulder (A):** a relaunch approved with another user's credentials is supported. The child enables SeDebugPrivilege before opening its parent, compares user SIDs three ways (same, other, unknown) and prints one neutral note. Corey chose A on 2026-11-28.
  - Administrator protection (Windows 11) makes every elevation a different, system-managed account, so A is what keeps the relaunch working there (fact p).

## Review rounds

- **Round 1 (6c468d6):** a single pure verdict; a hidden entry that cannot relaunch; relaunch only when interactive; a stop event and a parent-death stop; the Relaunch wire with the byte-exact user tail; Ambient passed by value; failures at exit 2; `--no-elevate`; the operator-run DoD. relaunch_spike.ps1 moved to bench/.
- **Over-the-shoulder decided (709c0e6).**
- **Round 2 (e995ae0):**
  - Ctrl+C: `raiseStop` and `driveStop`, and the child's single watcher thread.
  - Ports: Standing (token and session), need, sudo and launch, with seam markers in the parent only.
  - Verdict: `evDenied(why)`; origin comes from the Attached evidence; `canAnswer` denies a run that has no way to confirm.
  - Admits: a per-side admit result with a held tracer.
  - Paths: operands are never rewritten; drive-relative and per-session-drive operands are denied in the parent.
  - Exit codes: `ceKilled`; the attach-exit code layout.
  - Operator run: s5c, the operator script and docs/release-checklist.md. DoD 5 dropped.
  - Renames: adopt to attach, refuse to deny, relaunchargs to relaunchwire.

## Slices

| Slice | Gate | Needs | State |
|---|---|---|---|
| s2 | bench/relaunch_spike.ps1 | | pending (complete in substance; mark done in the first /tdd commit, which moves the header to in-progress) |
| s1-probe | bench/relaunch_spike.ps1 -Probe | s2 | pending, operator |
| s1-probe-o | bench/relaunch_spike.ps1 -Probe | s2 | pending, needs a local standard-user account |
| s1-probe-ci | bench/relaunch_spike.ps1 -Runner | s2 | pending, host.yml dispatch |
| s1a | tests/unit/t_elevation_hint.nim | | pending, pure (first /tdd slice) |
| s1b-0 | tests/unit/t_cli_install.nim | | pending, refactor under green |
| s1b-i | tests/unit/t_cli_install.nim | s1a, s1b-0 | pending |
| s1b-ii | tests/host/unelevated_errors.ps1 | s1b-i | pending, host |
| s1c | tests/unit/t_golden.nim | s1b-ii | pending |
| s3a | t_relaunch_wire, t_relaunch_cmdline | s1-probe | pending |
| s3b-i | tests/unit/t_golden.nim | s3a, s1b-0 | pending |
| s3b-ii | tests/e2e/t_relaunch_self.nim | s3a, s3b-i, s1b-i, s1-probe-ci | pending |
| s4a | tests/unit/t_relaunch_wait.nim | s3b-ii, s1-probe | pending |
| s4b | tests/host/unelevated_errors.ps1 | s4a, s1-probe | pending, host |
| s3e | tests/e2e/t_relaunch_self.nim | s3b-ii, s1-probe-o | pending |
| s5a | tests/host/fixture_selftest.ps1 | | pending |
| s5b | tests/host/device_relaunch_e2e.ps1 | s4a, s5a, s1-probe-ci | pending |
| s5c | bench/relaunch_operator.ps1 | s5b, s3e | pending, operator (Corey) |
| s6 | tests/unit/t_golden.nim | s5c | pending |

## Traps

- **Interim wording:** from s1b-i until s3b-ii there is no launcher, so a denial reads "elevation is turned off for this run".
- **Probes:** the probe slices need Corey at the UAC dialog. Launch elevated or unelevated runs myself and he approves; never ask first.
- **Hub:** quipu's hub is often unreachable; `quipu warm --push` is best effort.

## Resume

`/tdd docs/rfc/0009-elevation.md s1a`. The first commit sets `0009/state` to in-progress and s2 to done.
