# RFC-0007 base hardening — handoff

- **Stage:** 3 implement slices   •   **Round:** architecture closed after round 4
- **Slices:** the fence is the ledger (`[[slice]]` rows; order in the RFC's Order section). 28 of 66 committed, through s9 at 81d4b34, plus the empty-target note fix at be6cfc7. Host CI green at 5e612a0 (s2b) and eb48c08 (s3b2). Next: s10, s15, then the Win32 block. The gate also runs `dev.ps1 rules`, which read 84.1 s against its 170 s bound at s4. Gates take about 5 min; the s6b gate's 9.1 min was not repeated and was never explained.
- **Resume:** `/loop implement the next unimplemented RFC-0007 slice with /tdd, following the standing rules; after each slice report one progress line (e.g. "slice 4/20 done, 16 remaining"); stop when every slice is implemented. do not defer anything, come to me only if you're stuck on a decision that doesnt have a clear best in class phd level design. do research when things are unclear as well (use fable only for that or very hard slices)`
- **Open forks:** none.

## Grind method

- One slice at a time: a sonnet agent in the live checkout (nothing else writes), fable only for research or very hard slices. The agent commits on main and does not push.
- After each commit, the control loop runs the whole container gate from a clean worktree at that sha (`dev.ps1 test tests`), then `git push` and `quipu warm --push`.
- Host CI is dispatched at the points named in the RFC's Testing section, without blocking slices on it.
- Commit messages carry no tool or assistant attribution.

## Facts for later slices

- s0a: regenerating goldens is `pwsh -NoProfile -File dev.ps1 test tests/support/golden_regen.nim`, and a slice that changes a text on purpose states the change. `tests/golden/.gitattributes` holds `* -text`, because the repo has `core.autocrlf=true`. t_golden mirrors three frames of cli.nim (`usageLine`, `parseText`, `complained`) and takes win32file's inline wordings from real opens, because they cannot be reached purely before s31. s11a1's NTSTATUS text is not yet a vector.
- s0b: `bench/checks.ps1` reports QueryProcessCycleTime, pinned to one core at High priority, bs=512 over 12 GiB (25,165,824 iterations), N = 15. A single invocation resolves about 2 to 4% (IQR/median), so s2b's 2% rule sits at the noise floor: s2b builds both variants and alternates them back to back in one session, taking the median of several invocations.
- s1: fact j holds and `nim.cfg` pins `--exceptions:goto`. Fact o was false: `tags: []` and `func` do not catch an importc, so only s4's poison proves a module avoids win32. `dev.ps1 rules` carries a bound of twice the measured sweep, with little margin, so a slice that adds rows re-measures it.
- s2b: fact l is false: a Defect through `raises: []` frames skips destructors, while `finally` and `defer` run. `--rangeChecks` does not guard unsigned targets, so each new unsigned conversion is proven in range at its site. Definition of done item 4 is a back-to-back run against a 9945ae2 build, bound 5%, because the absolute figure drifts between sessions.
- s31: the leaf's attributes are asked once, where the old code asked twice on one path; output differs only if a read-only file appears between the two old calls (access denied instead of the read-only text; nothing is written either way). `settle` is the one place that maps a Verdict to an OpenFailure, and the code compares and refusal text live in `next` and `settle` for s11c3 and s17b. `TargetDisposition` lives in probetypes.nim.
- s32: `Endpoint.facts` and `inner` are private with same-named getters; `newMemEndpoint` and `newManualEndpoint` take `length` and `caps`. `FaultEndpoint.cancel` only signals, so `poll` stays false until `finish`.
- s29a: fact x holds. Three answers are deliberately discarded for s29b's conversion to replace: `awaitOverlapped`, the win32file probe and `win32handle.settled`. Two sites still convert a stop with `cancelledByStop`: the probe and `ioctlFailure`. devquery's alias is now `DeviceAnswer`, which goes in s29b. Close F85 in s12a using the row's new wording.
- s5a: `helpText` is `let`, not `const`: a module that builds a const by calling its own procs crashes the compiler on the harness's "rule removed" mutant, because the raise runs at compile time.
- s5b: stdlib `parseInt` raises ValueError and fails the sweep in a pure module; `spelling.classify` folds digits by hand.
- s6a/s6b: in `t_compile_rules`, `firstProcBody` skips hook procs, because Nim only warns when `=destroy` raises, and "rule removed" copies carry only an appended, unreferenced mutant proc, because an inserted raise can break a method override whose base states `raises: []`. Fact g: `{.nodiscard.}` is an invalid pragma in 2.2.10, and a dropped non-void Result is already a compile error.
- s6c: fact w holds: a bare proc-type field and a lambda assigned to it inherit the push, so a test's `OpenHooks` lambda that can raise needs a guard like t_target_pin's `raceStep`. The fields carry no `gcsafe`, because no rule holds it and no gcsafe caller needs it; the compiler would refuse the call if one did. `win32io` in devquery.nim looks unused and warns, but it supplies the `pending` and `wake` overloads stopwait's generic `awaitOrStop` resolves, so it stays. A Defect between an open and the end of `openHandle` or `openDevice` leaks the handle until exit 6, and a CREATE_NEW target stays on disk, as exit 6 says it may.
- s7: rules.list has a `func` rule: `func | mod.nim | - | func:a,b,c | effect | can have side effects`. Its mutant calls a `{.sideEffect.}` helper from the first listed routine with a block body, and the "rule removed" copy turns the listed funcs back into procs. Fact n holds with no wrapper. Helpers a listed func calls can stay procs, because Nim infers their effects.
- s8: `snprintf` stays, marked `noSideEffect`, because `formatFloat` is not bit-exact with C (`%.0f` gives `1.`, `%g` gives `0.500000`). An importc is exempt from the effect check marked or not, so the mark is documentation and only s4's poison keeps a pure module off win32. `cFormat` indexes a 64-char buffer by snprintf's return, which would raise IndexDefect at 64 characters or more; its three call sites format a duration in seconds and a human-scaled value (`humanReadable` divides by up to 1000^8, and its input is an int64 times a bounded ratio), so it is unreachable. A new call site with an unbounded value must not assume this.
- s4: the poison is one `poison` row per module with a `tags` or `func` row, and `poisonProblems` fails on a missing row either way, so a new pure module needs its poison row in the same commit. `pureTests` in t_compile_rules lists the pure tests, and a lint requires any unit test importing only poisoned modules to be listed. s14a adds `t_open_plan.nim` and openplan's `tags` and `poison` rows. Engine vectors moved to `t_plan_engine`, so s17b and s22c find only pure vectors in `t_plan_edges`.
- s9: `nim check` never sees a `=copy` that is an error, so a copy-refusal check needs `generateJob` (`nim c --compileOnly`), and the fixture must call the offending routine. s12a's move onto `Owned[K]` must use this. `let b = a` and `result = a` elide to cursors or moves; `var b = a`, `b.h = nil` and a later read of `a.h` force a real copy. `Mutant.followOn` explains a second compiler message on the same line.
- s20b: e2e helpers are `ChildRun`, `field`, `linesOf`, `readTrace` and `scratchPath` in tests/support.
- s0c: trace goldens are stored masked in tests/golden/trace/. Regenerate only through `pwsh -NoProfile -File dev.ps1 test tests/support/trace_golden_regen.nim`, and a slice that changes trace text amends the RFC-0001 Trace contract in the same commit.

## Round 3 decisions (2026-10-31, against d54d53a)

- A stop is not an error value: unit `Stopped`, `Answer[T] = Result[T, Stopped]`, and `Setback` for the pre-copy phase. This replaces the `OwnReason` route for stops, which would have kept F100's two encodings.
- The target-open table lands early (s31) with raw codes, and s11c3 and s17b retype it.
- `Ioctl` has an input type from s14c: `queryProperty` already passes one.
- s11c2 deliberately changes one output: an unmapped `windd list` row gets the elevation hint and carries the fallback's failures. This closes two items of https://github.com/coreyleavitt/windd/issues/1.

## Round 4 decisions (2026-11-01, against 362f9ad)

- A1's premise was wrong: `-d:release` keeps the checks (read in the project image, `C:\nim\2.2.10-patched\config\nim.cfg:72-94`). s2b pins a policy and gives a Defect its own exit, where today one exits 1. The Summary, A1, s2a, s2b and fact a are corrected.
- F98: decorators forward by construction, because each base method's default forwards to a private `inner`. Round 3's `forwardsTo` template could not coexist with overrides, so it and fact v are gone. This replaces round 3's softening of the owner's wording; a decorator's facts follow `inner` too.
- `Asked[T]` names the three-outcome type, with `through`, `failed` and `answered`, because `?` cannot cross the inner Result. `setback.nim` holds `Setback` and `classOf`. `sbRefused` arrives in s11a2 with its producers.
- `Cause` carries `text` in every arm: `oOwn | oWin32 | oNt`. No `oNone`, no `OwnReason`: nothing branches on an own reason. The design lens proposed a typed list; declined for that reason.
- s31's table is a pure step function, `next(plan, facts): Step`, that owns the I/O order, so `openHandle` holds no decision.
- `shielded(stop, quiet, body)` binds a stop-blind signal, so the shield means one thing to the handler and the waits, and 0002's post-stop ioctls can run. `probeUnbuffered` splits to fit it.
- s29a: a refused wait becomes a poll on the stop's wake, never a cancel without a stop, which keeps F88.
- s11a1 closes F31's second clause: an NT access denial on a device gets the hint. A deliberate output change.

## Known defect in another RFC

0003 s1's gate names `tests/e2e/t_copy_file.nim`, which does not exist. Fix it when 0003 is next opened.
