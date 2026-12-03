# RFC-0009 handoff: elevation

**RFC:** docs/rfc/0009-elevation.md, state `in-progress`.

## Stage

- rfc-flow stage 2 (/architect) closed after round 3 with no open fork.
- Stage 3, `/tdd`, is under way in a /loop (2026-11-29): one subagent per slice, then `tools/certify.ps1 <sha>` before the next slice.
- Done and certified: s2, s1a-i (73a25c6), s1a-ii (0fba75b), s1b-0 (c8e8194), s1b-i-a (c580c13), s1b-i-b (07dc926), s1b-i-c (93e49f6; rules sweep re-measured at 710 worker-s, the 924 reading stands), s1b-ii, s1c-i, s1c-ii, s5a-i, s1-probe-wire (fb52213), s3a (7a884a3), s3b-i (e2faec7), s3b-sink (62e2870), s3c-decl (be43baa), s3c-parent (b4a8c3b), s1-probe-ct (40c84c1), s3c-child (cb3d62f; certified with fact v at 653447d), s3c-seam (dfd8d1f).
- Also certified: s4a (6d0e46c, 5a37c57, 2b197b8; certified with the narrow-exchange fix at 59e7f00), s3e (9b545d9). s5a-ii (7f4d188; the elevated fixture_selftest passed, 32 rows).
- s1-probe-env is in-progress: w, v and i measured (i: an S4U task runs in session 0, window station invisible, console present; the ssh half unmeasurable, no sshd); r measured for pty and conhost (2026-11-30, the elevated child gets CTRL_CLOSE and unlocks; bin\bench\relaunch-env-r-29116.txt); n measured (2026-11-30: the prompt came to the foreground in both runs, secure desktop on); r's Windows Terminal tab close measured too (2026-11-30); fact i's ssh half stays unmeasurable here (no sshd). Remaining commands, for the record: `pwsh -NoProfile -File bench\relaunch_spike.ps1 -Probe env -Fact n|r` (r also `-Vector wt`).
- Done 2026-11-30: s1-probe-runner (run 46445641428), s5b (Actions run 46496777918 at de47fdf, every HOST-GATE PASS; main certified at c5f18c5), s4b (elevated host run: UNELEVATED-ERRORS: PASS). s6 (fc37842, certified). s1-probe-env (every fact measured). 2026-12-02: s1-probe-o done; fact u measured 1223 with no prompt, which added s1-probe-o-u (the policy-refused words). s1-probe-o-u done (merge 7c9899f; certified at 6b177d0 with the t_relaunch_self pid-reuse fix fb8699f). 30 of 31 done, 1 remaining: s5c (operator run, from the C:\windd-op kit rebuilt at 6b177d0). The host has no second account, so a temporary local standard account `winddstd` (Users only) was created 2026-12-02 for s1-probe-o and the s5c standard rows (`runas /user:winddstd ...`); delete it and its profile after s5c. Operator-only: s1-probe-env (n, r), s1-probe-o (needs a local standard-user account), s5c, last. Repo public on GitHub since 2026-11-30 (Actions billing).
- Open forks: none.
- History rewritten 2026-11-30 before the first push: session trailers dropped from six commits, every sha after 7936b08 changed (old main kept as local branch backup/pre-trailer-rewrite); the global commit-msg hook now also strips `Claude-Session:` lines.

## Decisions

- **D-elevation-path (C):** an unelevated device run relaunches windd through ShellExecuteExW `runas`, hidden. The child attaches to the user's console. The s2 spike measured this under ConPTY, conhost and Windows Terminal (see the RFC's "s2 outcome").
- **D-over-the-shoulder (A):** a relaunch approved with another user's credentials is supported. The child enables SeDebugPrivilege before opening its parent, compares user SIDs three ways (same, other, unknown) and prints one neutral note. Corey chose A on 2026-11-28.
  - Administrator protection (Windows 11) is described as making every elevation a different, system-managed account, which A would keep working. This is unmeasured: fact p has no row yet (s1-probe-o, and the operator run where the host offers the feature).

## Review rounds

- **Round 1 (6c468d6):** a single pure verdict; a hidden entry that cannot relaunch; relaunch only when interactive; a stop event and a parent-death stop; the Relaunch wire with the byte-exact user tail; Ambient passed by value; failures at exit 2; `--no-elevate`; the operator-run DoD. relaunch_spike.ps1 moved to bench/.
- **Over-the-shoulder decided (709c0e6).**
- **Round 2 (e995ae0):** the stop factored into two halves with one watcher thread in the child; the Standing, sudo and launch ports with seam markers in the parent only; `evDenied(why)`; per-side admits; operands never rewritten; `ceKilled` and the attach-exit code layout; the operator script (s5c) and docs/release-checklist.md; DoD 5 dropped; renames adopt to attach, refuse to deny, relaunchargs to relaunchwire.
- **Round 3:**
  - Verdict: two pure functions, `recourse` and `elevation`, in uac.nim (renamed from an inflection of elevation.nim); needs are a `set[Role]`; the sudo texts and carriers move to sudoadvice.nim. Answerability left the verdict: an unanswerable target ends with the existing `wNoTerminal` refusal (exit 1) before any launch. `Elevated = proc(): bool` stays for list and inventory.
  - Trace: no buffering tracer. A relaunchable run defers tracer creation until after the verdict; tracewriter.nim is unchanged. `elevate verdict=denied why=` lands with the fail-fast slice; a relaunched child's trace names its stop source (`stop via=`).
  - Paths: typed pre-launch denials from a pure `launchable()` (too long, drive-relative, session drive, cwd mismatch, cwd too long). A per-session cwd crosses by QueryDosDevice prefix substitution, and a relative operand that the rewrite would re-point is denied.
  - Stop channel: the yieldStop ordering argument, the launch on a worker thread so Ctrl+C ends a pending dialog (exit 4), the watcher's wait set, ownership and quit event, Defect guards off the main thread. The handler and watcher discipline is review, not a rules row; the getEnv row is dropped for the same reason.
  - Over the shoulder: the parent's SID crosses on the wire (advisory); no OpenProcessToken on the parent, no account lookup, no bounded wait.
  - Slices: 19 became 30 (see the table). Probes split by consumer; the operator record is durable under docs/rfc/0009-operator/ and s6 runs before s5c.

## Slices

| Slice | Gate | Needs | State |
|---|---|---|---|
| s2 | bench/relaunch_spike.ps1 | | done |
| s1-probe-wire | bench/relaunch_spike.ps1 -Probe wire | s2 | done 2026-11-29; j dialog and the mapped-drive half recorded as not confirmed, see the RFC outcome |
| s1-probe-env | bench/relaunch_spike.ps1 -Probe env | s2 | done 2026-11-30 (w, v, i, n, r measured; i's ssh half unmeasurable here): w measured (a pre-attach Break handler is lost, ignore-Ctrl+C survives; register Break after AttachConsole); i partly (no sshd; task half pending a UAC approval); v pending (20 min run; 10 min lower bound seen); n and r pending operator |
| s1-probe-o | bench/relaunch_spike.ps1 -Probe o | s2 | done 2026-12-02 (bin\bench\relaunch-o-32008.txt, from the temporary standard account winddstd): o holds as designed, p not available (Administrator protection off), k's credential half recorded, u measured 1223 (no prompt) |
| s1-probe-o-u | tests/unit/t_cli_install.nim | s1-probe-o | done (certified at 6b177d0): 1223 under ConsentPromptBehaviorUser=0 for a standard user says refused by policy, trace `outcome=policy-refused`; end to end in s5c `uzero` |
| s1-probe-ct | bench/relaunch_spike.ps1 -Container | s2 | done, container, record only |
| s1-probe-runner | bench/relaunch_spike.ps1 -Runner | s2 | done, Actions run 46439732973 (2026-11-30); facts f and s recorded |
| s1a-i | tests/unit/t_elevation_hint.nim | | done |
| s1a-ii | tests/unit/t_sudo_advice.nim | s1a-i | done |
| s1b-0 | tests/unit/t_cli_install.nim | | done |
| s1b-i-a | tests/unit/t_low2_win32.nim | s1a-i | done |
| s1b-i-b | tests/unit/t_cli_install.nim | s1a-i, s1b-0, s1b-i-a | done |
| s1b-i-c | tests/unit/t_cli_install.nim | s1b-i-b, s1a-ii | done |
| s1b-ii | tests/host/unelevated_errors.ps1 | s1b-i-c | done |
| s1c-i | tests/unit/t_golden.nim | s1b-i-c | done |
| s1c-ii | tests/host/unelevated_errors.ps1 | s1c-i, s1b-ii | done |
| s5a-i | tests/e2e/t_pty_std.nim | | done |
| s3a | tests/unit/t_relaunch_wire.nim (and t_relaunch_cmdline) | s1-probe-wire | done |
| s3b-i | tests/unit/t_golden.nim | s3a, s1b-i-c | done |
| s3b-sink | tests/e2e/t_golden_trace.nim | s3b-i | done |
| s3c-decl | tests/unit/t_low2_win32.nim | s1b-i-a | done |
| s3c-parent | tests/unit/t_relaunch_wait.nim | s3a, s3b-i, s3c-decl, s1c-i, s1c-ii, s1-probe-wire | done |
| s3c-child | tests/unit/t_cli_install.nim | s3c-parent, s1-probe-wire, s1-probe-env | done |
| s3c-seam | tests/e2e/t_relaunch_self.nim | s3c-child, s3b-sink, s5a-i, s1-probe-wire | done |
| s4a | tests/unit/t_relaunch_wait.nim | s3c-seam, s1-probe-wire, s1-probe-env | done |
| s4b | tests/host/unelevated_errors.ps1 | s3c-parent, s1c-ii, s1-probe-env | done (elevated host run 2026-11-30: UNELEVATED-ERRORS: PASS, the no-desktop task vector included) |
| s3e | tests/e2e/t_relaunch_self.nim | s3c-seam, s4a, s1-probe-o, s1-probe-wire | done (s1-probe-o remains an operator probe, record-only here) |
| s5a-ii | tests/host/fixture_selftest.ps1 | s5a-i | done |
| s5b | tests/host/device_relaunch_e2e.ps1 | s4a, s5a-ii, s1-probe-runner, s1-probe-wire | done (Actions run 46496777918 at de47fdf: every HOST-GATE PASS, R1-R9 ok; the break reached both processes, fact l) |
| s6 | tests/unit/t_golden.nim | s5b, s3e, s4b | done (help.nim and the exit-2 line reworded; the help golden regenerated a second time, tests/golden/help.txt only; facts table outcomes recorded) |
| s5c | bench/relaunch_operator.ps1 | s6, s5b, s3e, s4b, s1-probe-o, s1-probe-o-u | pending, operator (Corey), last |

## Traps

- **Host gate red window:** tests/host/unelevated_errors.ps1 was red between s1b-i-c and s1b-ii (closed by s1b-ii). Land them back to back and do not dispatch CI between them.
- **Probes:** s1-probe-wire, s1-probe-env and s1-probe-o need Corey at the UAC dialog. Launch the runs myself and he approves; never ask first. s1-probe-runner is a host.yml dispatch with nobody at a dialog, and s1-probe-ct is a container run. The probes run in parallel with the product slices; s3a is the first slice that waits on one (s1-probe-wire).
- **Fact p is unmeasured:** everything the RFC says about Administrator protection is from the feature's description; s1-probe-o found it off on the dev host (2026-12-02), so it stays unmeasured.
- **Operator record:** its one home is docs/rfc/0009-operator/<sha>-<host>.md, written by s5c. This doc only links it.
- **Narrow `Atomic.exchange` on vcc:** std/atomics (Nim v2.2.10, atomics.nim line 256) exchanges with `cast[int64](desired)`, so `exchange` on any `Atomic[bool]`, enum or int32 reads and writes 8 bytes at the field and clobbers its neighbours; `load`, `store` and `compareExchange` are sized right (the s4a diagnosis blamed an enum compare-exchange on `via`; the culprit was `handling.exchange(true)`, which `via`'s layout change only masked). `counter.exchange` is a compare-exchange loop at the field's width; a module that exchanges imports `std/atomics except exchange` and `counter` (both in scope is an ambiguous call, a compile error). Held by `tests/unit/t_atomic_width.nim`; nothing in rules.list holds the import line, review does.
- **s4a, fact r:** the console-close relaunch vector's oracle is the s1-probe-env unelevated smoke; the operator run of fact r (runas, and `-Vector wt`) still confirms the real case.
- **noChildrenSoon and pid reuse:** a process created before the parent (vctip.exe, the MSVC telemetry daemon, outliving its cl.exe) can carry a recycled parent pid; the helper counts only processes created at or after the parent (fb8699f: 1 failure in 30 runs before, 0 in 20 after).
- **Hub:** quipu's hub is often unreachable; `quipu warm --push` is best effort.

## Resume

Run s5c from the C:\windd-op kit at the certified 98c898c (walk fixes d5b3abc and 98c898c from a preflight dry run; host CI run 47027362819 at 7331c29, only bench/relaunch_operator.ps1 changed since) (the standard rows via `runas /user:winddstd`), then delete winddstd. Operator record: docs/rfc/0009-operator/ (written by s5c).

## UAC dialog text and the sudo-state oracle (s6)

- **Dialog text, unsigned exe.** Never recorded in this repo. Known: the
  consent prompt is raised by `runas` of an unsigned windd.exe, so Windows
  shows the unknown-publisher form of the dialog (fact 8235's words say
  windd.exe is unsigned). The exact title, publisher line and details text
  are an s5c operator row (docs/rfc/0009-operator/), not written here.
- **Dialog text, MOTW copy.** Never recorded. Known: s1-probe-wire launched a
  ZoneId=3 copy and ShellExecuteExW returned ok (8.9 s including the
  approval); whether a security-warning or SmartScreen dialog appeared beyond
  UAC is unobserved (fact j). The exact text, if any, is the s5c MOTW row.
- **Sudo-state oracle.** tests/host/unelevated_errors.ps1 computes the state
  itself, from the contract (RFC-0009 B7, src/windd/sudoadvice.nim): no
  sudo.exe under the system directory is `ssAbsent`; else the registry value
  `Enabled` (a DWORD) under HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Sudo
  (the setting; absent or unreadable is 0) and under
  HKLM\SOFTWARE\Policies\Microsoft\Windows\Sudo (the policy, a cap; absent is
  3), each clamped to 3. A policy of 0, or unreadable for a reason other than
  absence, is `ssPolicyOff`. Otherwise the minimum of the two gives 0
  `ssDisabled`, 1 `ssNewWindow`, 2 `ssInputClosed`, 3 `ssInline`. The script
  prints the state it computed and checks the denial's advice lines against it.
- **Operator record:** docs/rfc/0009-operator/ (one home, written by s5c; this
  doc only links it).
