+++
type       = "rfc"
id         = "0007"
title      = "RFC-0007 — Base hardening: make the compiler enforce the base's rules before device writes land"
state      = "complete"
profile    = "rfc-flow@6"
wiring     = "proven"
review     = "floor"
size       = "l"
value      = "high"
blocked_by = ["0001"]

[[slice]]
id    = "s0a"
title = "Pure goldens from the first-commit exe: help text, every refusal message, summary and progress vectors with a fixed Duration, committed before any slice changes output"
state = "done"
gate  = "tests/unit/t_golden.nim"
body  = "Creates tests/golden/ and tests/unit/t_golden.nim (both new). Captured from the exe built at the commit s0a lands on, which is 0007's first commit and already contains R1h1-R1h3: `windd --help` (the text help.nim renders); every refusal message (one vector per refusal site in spelling, admit, plan and operands) and every exit-1 and exit-2 text produced outside those four modules (openplan.nim:49-56 `identityUnreadable` and `targetNoIdentity`; win32file.nim:141-146 the dangling link, :170-173 the stream on a link, :201-202 the read-only target; cli.nim:33-34 and :65-70 `emptyTargetNote` and `stoppedBeforeCopy`, :276-278 the install failure; errors.nim:79 `interruptedWhileOpening`, :84-86 `badArgumentMsg`, :95 `targetChangedMsg`), because s11a1, s29b and s17b claim them byte-identical; the summary and progress line vectors, rendered with a fixed Duration so no clock enters; and the inventory render from a fixed value (a mapped disk, an unmapped section and a ListFailure row), because s2a, s11c2, s12b, s14c and s19b claim list byte-identity and only a host regex pins it today. t_golden.nim compares the pure renderers to those files and has no I/O beyond reading them. Modules: none in src/windd. Every later byte-identical claim in this RFC is asserted against these files; the deliberate differences are s2b's exit-6 help line and s11c2's unmapped-row cause, which those slices regenerate and state. Needs: none (first commit). Gate: tests/unit/t_golden.nim."

[[slice]]
id    = "s0b"
title = "A checks benchmark: bench/checks.ps1 measures the process CPU cost of the copy loop with a recorded baseline"
state = "done"
gate  = "bench/checks.ps1"
body  = "Creates bench/checks.ps1 (new in this slice; it is the gate: it exits non-zero if the run fails, and prints the figure). Copies a cached multi-GiB file to nul with the release exe on the host and reports process CPU time (user plus kernel), not wall time, so the figure is the CPU cost of the copy loop and not device speed. Each measurement is the median of N runs (N is stated in the script and recorded with the figure; start at N = 9). The baseline is the release exe built at s0a's commit, recorded in this RFC's Definition of done. s2b rebuilds the same sha with and without the check lines and records the delta; the decision rule is written there. Modules: bench/checks.ps1 only. Needs: none (same first-commit exe as s0a). Gate: bench/checks.ps1."

[[slice]]
id    = "s20b"
title = "Test helpers consolidated: tests/support/spawn.nim and scratch.nim absorb the Run, scratch, field and linesOf copies in the e2e files"
state = "done"
gate  = "tests/e2e/t_copy_aligned.nim"
body  = "A declared mechanical sweep, test-only, early so every later e2e slice writes against one helper. tests/support/spawn.nim (`ChildRun`, `runWindd`) and tests/support/scratch.nim (`track`) exist, and four e2e files already return `ChildRun` (t_errors:81, t_list:15, t_summary:18, t_status:34). The five e2e files that still declare their own `Run` (t_copy_aligned:21, t_copy_edges:21, t_endpoints:35, t_nobuf_fallback:28, t_operands:25) move onto `ChildRun`, and the nine one-line `scratch` wrappers (t_copy_aligned:28, t_copy_edges:28, t_endpoints:42, t_errors:69, t_interrupt:54, t_nobuf_fallback:35, t_operands:32, t_status:30, t_summary:14) move onto scratch.nim. Only `field` and `linesOf` are added, to spawn.nim; no second run type is created. The unrelated unit-test `Run` records (t_plan_edges:26, t_probe_stop:16, t_stop_device:30) are not touched. Modules: tests/support/spawn.nim, tests/support/scratch.nim and the e2e files above. No src change; every e2e passes unchanged, so the slice is certified by running the whole tests/e2e directory (the quipu gate field takes one file, so it names t_copy_aligned.nim as the representative). The trace parser is not here (s20a). Needs: none. Gate: tests/e2e/t_copy_aligned.nim, with the whole tests/e2e directory run for certification."

[[slice]]
id    = "s0c"
title = "Trace goldens from the first-commit exe, compared by decoded fields with the environment-dependent fields masked"
state = "done"
gate  = "tests/e2e/t_golden_trace.nim"
body  = "Creates tests/e2e/t_golden_trace.nim and tests/golden/trace/ (both new). Runs the exe (the one built at s0a's commit; no src change has landed since) for the e2e copy vectors with WINDD_TRACE set, decodes each line into key/value fields through spawn.nim's `field` (s20b), and compares to the committed transcripts with these fields masked because they depend on the machine and not on the code: `endpoint` (a temp path), `id` (the identity source, fileid or index, depends on the filesystem), `mode` and `attrs` (raw kernel DWORDs of the handle) and any file id the transcript carries. Everything else (line order, `probe`, `open`, `xfer` and `flush` lines, `role`, `kind`, `unit`, `maxxfer`, `buffered`, `devtype`, `evidence`, `size`) is compared exactly. `unit` stays exact: the test asserts once, with a named message, that the scratch volume has 512-byte sectors, so a run on a 4Kn disk fails for that reason and not on a golden mismatch. The goldens come from the release exe, so the seam exe's `fault <name> pending` lines (faults.nim:51-61, written outside the Tracer) never appear in them. This is the oracle for every slice that says trace output is byte-identical. Modules: tests/e2e/t_golden_trace.nim, tests/golden/trace/. Needs: s0a (the exe), s20b (the spawn helpers). Gate: tests/e2e/t_golden_trace.nim."

[[slice]]
id    = "s1"
title = "Effects are compiler-checked on the real modules: {.push raises: [], tags: [].} on the first pure modules, one rules.list with a fixed row grammar, and a mutation harness over copies of the real sources"
state = "done"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Produces the load-bearing property first. Creates src/windd/rules.list, tests/unit/t_compile_rules.nim and tests/compilefail/ (all new). Row grammar, fixed here: `rule | module | defines | lint | mutation | expected-message`. rules.list holds a row for EVERY src/windd module from this slice on: s1 ships the raises and tags rows for its first modules and a `pending` row for every other module; each later slice replaces the pending rows of the modules it classifies in its own commit, and s28's lint requires that no pending row is left. Harness: each run copies the whole src/ tree and nim.cfg into a uniquely named temp directory (pid and counter in the name; under TEMP, which tools/container.ps1:78-79 points at C:\\scratch\\tmp, outside the mount, so no .gitignore pattern is needed; deleted after the run; the live checkout is never mutated). nim.cfg sits beside the copied src/ so parent lookup applies exactly as in the checkout, and the harness invokes the command line container.ps1 uses (`nim check` with `-d:release`, plus `-d:winddNobufSeam` for faults.nim), never re-assembled flags (container.ps1 holds them in one variable and exports it as WINDD_BUILD_FLAGS; the defines column adds the seam define), so a check that passes here passes the build. A positive control per module: the unmutated copy must pass `nim check`. Mutations bind to real code: the lint requires the push line before the first non-import declaration and no `{.pop.}`; the raises mutation inserts a raise into the body of the first proc with a body (the harness chooses the target, so a rename cannot invalidate a row) and also appends one; the tags mutation is a stdlib effect (getEnv: echo carries no tag, fact o), never an importc. Each mutation asserts the expected message text and that the message's line falls inside the inserted mutant's line range (fact t). Speed: per module, one `nim check --errorMax:0` with all its mutants appended as uniquely named procs, asserting each expected message by name; modules are checked concurrently, at most min(countProcessors(), 4) at a time (the container has 8 GB), with startProcess, a deadline polled against `running` and kill, through tests/support/spawn.nim (execCmdEx has no timeout, and waitForExit(timeout) kills at the timeout and returns 0; fact k). Two modes: the default gate mode runs the full lint, every positive control, the rows the current slice added (dev.ps1 asks git and passes them as WINDD_RULES_ADDED: the uncommitted edit of rules.list, else HEAD's own commit's) and one canary mutation per rule, budgeted at 60 s; `WINDD_RULES_FULL=1` selects the full sweep, which is the Definition-of-done run. A `dev.ps1 rules` target runs t_compile_rules alone in full mode with WINDD_TEST_TIMEOUT_SEC set to twice the measured full-sweep time; s1 records both measured times here and states them against the per-file test bound (WINDD_TEST_TIMEOUT_SEC, default 300 s, tools/container.ps1:86-111) and host.yml's 20-minute container step (host.yml:34). Completeness lint: every src/windd/*.nim is in rules.list or in a named exempt list (cli.nim, src/windd.nim, and the vendored results.nim); a module absent from the file fails the lint, and a new module is classified in the slice that creates it. Canary: a mutated worktree's `dev.ps1 build` fails (the Definition of done names it). CLAUDE.md gains the convention line and that rule in this slice. Fixtures and mutated copies are named cf_*.nim (tools/container.ps1 discovers t_*.nim recursively, so a cf_ name never runs as a test). First modules: plan.nim, admit.nim, operands.nim (one push line each, plus what the compiler then forces). Probes first: facts b, j, k, o and t; the s1 commit records the outcome of j before s2b is written. Modules: rules.list, t_compile_rules.nim, tests/compilefail/, CLAUDE.md, dev.ps1, plan.nim, admit.nim, operands.nim. Needs: s0a, s0c. Gate: tests/unit/t_compile_rules.nim. Measured at s1 in the container (38 modules, 6 real rows): gate mode 15.8 to 20.8 s (41 nim checks, 2 rows), full sweep 20.3 s (47 nim checks, 6 rows). Both are inside the 60 s budget and the 300 s per-file bound, and gate mode, which is what host.yml's 20-minute container step runs, adds about 20 s to it, so no limit moves and no target splits. `dev.ps1 rules` sets WINDD_TEST_TIMEOUT_SEC to 345 (twice the 171.5 s full sweep measured at s14a, 313 nim checks over 133 rows; the same rows ran in 132.3 s an hour earlier on this machine, so a sweep varies by a quarter between runs; it was 170, twice the 84.1 s measured at s4, 205 nim checks over 78 rows and 162 s at s15; 86, twice 43.0 s at s6a, 110 nim checks over 41 rows, and 42, twice 21 s, before that, until the rows outgrew it, 39.7 s at s5c); a slice whose rows outgrow it re-measures and raises it. Superseded 2026-11-02 by w1: the bound is 1000 s, not twice a reading, because one tree read 300.7 s and 335.8 s and timed out twice under load; a hang is caught by the per-check deadline in t_compile_rules (runAll, checkTimeoutMs), so the outer bound only guards a sweep that has grown out of hand, and no slice re-measures it. Superseded again by review M7: a bound traces to its source, and a reading taken on N workers is scaled to the workers a run has. The bound is a measured cost in worker-seconds (462 s, the worst of w1 to w7, on the 2 workers this machine's container reports: 924) over the container's workers (the cores, at most four), times 2 (the s1 rule): 924 s on 2 workers, 462 s on 4; `dev.ps1` passes the cost and `tools/container.ps1` divides. The per-check deadline is a hang detector, the longest single check's reading (4262 ms) times 30. The harness prints its workers and its longest check beside its elapsed time. Probe outcomes are in the facts table: b, j and t hold, k and o went otherwise and need no fallback design change. Exception mode: `--exceptions:goto`, pinned in nim.cfg. Beyond the rows, each chosen row's mutants must pass once its rule is taken off the push line, so a rejection cannot be an accident. Canary run: `dev.ps1 build` on a scratch worktree with a raising proc appended to plan.nim fails at plan.nim's mutant line; the same worktree without it builds."

[[slice]]
id    = "s2a"
title = "Inventory and devdesc sums saturate, so a corrupt driver extent still prints partial data once the overflow checks turn on"
state = "done"
gate  = "tests/unit/t_inventory_render.nim"
body  = "Decided: saturate, not validate. Every int64 sum, product and bound check that consumes a driver-returned extent or partition value (the `i64At` reads at devdesc.nim:140, :156 and :196, and their consumers in inventory.nim's `extentsByPartition` join at inventory.nim:128-136, `extentsOn` at inventory.nim:255-257, `firstOffset` at win32inventory.nim:331-334 (a `min`, no sum) and win32inventory's size handling; the commit lists each site found) saturates at int64.high instead of wrapping, so a corrupt extent prints partial data, where today the overflow check turns it into a Defect that exits 1 and, after s2b, would exit 6 (cli.nim:266-267, 'Partial information is still the answer'). New vector in t_inventory_render: 'corrupt extent still prints partial data' (two extents whose lengths overflow int64; the disk is listed with a saturated size and the list still exits 0). It is red today, when the overflow is a Defect that exits 1. Modules: devdesc.nim, inventory.nim, tests/unit/t_inventory_render.nim. Needs: s0a. Gate: tests/unit/t_inventory_render.nim."

[[slice]]
id    = "s2b"
title = "The shipped exe keeps its runtime checks, and a Defect is a reported internal error with exit 6"
state = "done"
gate  = "tests/e2e/t_internal_error.nim"
body  = "Evidenced before this slice: the compiler's config (C:/nim/2.2.10-patched/config/nim.cfg:72-94 in the project image) turns the checks off only under danger or quick, so -d:release already keeps them and an overflow in today's exe is an OverflowDefect that exits 1, the refusal code. This slice therefore pins a policy nothing holds and gives a Defect its own exit; it does not turn checks on. Modules: nim.cfg, src/windd.nim, src/windd/cli.nim, errors.nim, help.nim, faults.nim, tests/e2e/t_internal_error.nim (new), tests/unit/t_compile_rules.nim, bench/checks.ps1, docs/rfc/0001-review.md. nim.cfg: the five check lines (boundChecks, overflowChecks, rangeChecks, objChecks, fieldChecks) plus `--assertions:on`, unconditional, so unit builds and the exe are identical; only `--stacktrace:off` sits under `@if release`; never -d:danger; `--panics` stays unset (off); the exception mode is pinned in nim.cfg once fact j is probed. A lint in t_compile_rules asserts the check lines are not inside any `@if`, and a build-flag equivalence lint asserts the release exe and the seam exe differ only by -d:winddNobufSeam and that nothing in tools/container.ps1, dev.ps1 or nim.cfg sets -d:danger, --checks:off or --panics:on; a grep of src/windd allows a `{.push ...Checks: off.}` only on a hot kernel this slice names. src/windd.nim: the handler is total. Today windd.nim:6-15 calls `commandLineArgs()` (:8), handles its failure, calls `runCli` (:13) and runs `interruptDone()` on both paths (:11, :14); `installInterrupt` is not here but is runCli's `installStop` parameter (cli.nim:240), called for `aCopy` only (:273). One `except Exception` (a Defect or a CatchableError that escaped) wraps `commandLineArgs`, the usage branch and `runCli` together; inside it the message goes to stderr through output.nim inside a nested last-resort `try ... except Exception: discard`, then the exit code is 6 unconditionally; interruptDone() still runs. The message says where the run was: `runCli(args, phase: var Phase)` writes a local the shell owns, so there is no cli global; `Phase` has four values (phNoCopy, the initial one, so a Defect in `list` or `--help` claims nothing about a target; before the copy, set at `aCopy`, when an empty target may have been created; during; after, set where `copy` returns at cli.nim:214), so a Defect in the summary is still exit 6 but says the copy loop had finished (the final flush at :226 is still ahead), and one before the copy says a target may exist. errors.nim: ExitClass gains ecInternal, mapped to 6 in exitCode. help.nim: one exit line (the golden is regenerated and the diff is that line only). faults.nim: three seam-only Defect markers, one per phase the message claims. The first's trigger is a real IndexDefect from a bounds check on a runtime-sized seq in a transfer method, reached through at least two `raises: []` frames (engine, then an endpoint method, then faults), never a constant the compiler folds, while the other slot is pending on a `.hang.`-style record; it is one-shot (it settles its record, then raises once), so a `finish` re-entered by the drain (engine.nim:51-58) cannot skip the other slot, and 'both slots finished' is observable: without the drain's cancel and finish the process hangs and the vector's time bound goes red. The second is an int64 overflow computed from a runtime value in `flush`, which runs after `copy` returned (cli.nim:226), so the message says the copy loop had finished. The third is in the `storage` hook after CREATE_NEW, so the message says a target may exist and the empty target does. The release exe has no Defect trigger: its exit-6 liveness rests on the build-flag equivalence lint plus the seam run, and the release run asserts the help line only. Rule: the console handler thread (interrupt.nim:63-107) is outside the shell, so its body stays Defect-free by construction (it indexes nothing and allocates nothing; reviewed, and listed review-only in the property table). Rangechecks audit: list and review every narrowing conversion in src/windd alongside the offset math (int64 to uint32/DWORD at the ioctl and read/write sites in win32io, win32file, win32device, devquery and win32inventory; `uint32(unit)` at win32file.nim:348; `uint32(status)` at probe.nim:20 and win32handle.nim:28 and :118; the `uint16` UNICODE_STRING lengths at win32inventory.nim:242-243 and :250; `int32(s.len)` at wide.nim:9, :12, :16, :26-27 and :31; `DWORD(w.len - 1)` at output.nim:36), each either proven in range by an earlier check or accepted as a Defect. t_internal_error runs the release exe and the seam exe: each marker exits 6 with its phase's message and no stack. Red-when-removed: it builds the seam exe a second time with `--overflowChecks:off` on the command line (which beats the cfg) and asserts the overflow case no longer exits 6. t_internal_error is also in the gates of s6a, s6b and s6c (they push raises: [] on the frames fact j is about). Bench: bench/checks.ps1 on the SAME sha built as shipped and with the checks overridden off on the command line, which records the cost the exe keeps paying; the figure is process CPU time, median of N; a delta under 2% is acceptable; above it, local `{.push boundChecks: off.}` on the named hot kernel, never global. The RFC-0001 exit-table change is recorded as an amendment note appended to docs/rfc/0001-review.md in this same commit (heading 'Amendments', naming exit 6 and pointing at this RFC's Exit table change), not as a silent edit of 0001's table text. Fact j's probe asserts the stronger property that no statement after the raising call executes; fact l scopes the exit-6 promise. Needs: s1 (fact j), s2a, s0a, s0b. Gate: tests/e2e/t_internal_error.nim."

[[slice]]
id    = "s3a"
title = "elevationHintApplies: one pure predicate and one combined helper used by both callers"
state = "done"
gate  = "tests/unit/t_elevation_hint.nim"
body  = "errors.wantsElevationHint (errors.nim:88-93, which takes the effectful `elevated` closure) becomes `func elevationHintApplies(code: uint32; deviceEndpoint: bool): bool`; ONE combined helper in win32error.nim (`elevationHintFor`: applies, and not processIsElevated(), returns the hint) replaces the two copies of the pattern, `reportProbe` (cli.nim:57) and `deviceOpenFailure` (win32error.nim:29-35; a file open never asks, win32file.nim:203). The predicate keeps `uint32` here: s11a1 re-signs it on `Cause` (a double edit, accepted so this slice stays a pure split of purity from typing). Modules: errors.nim, win32error.nim, cli.nim. t_elevation_hint.nim keeps its vectors on the pure predicate. Output byte-identical. Needs: s2b. Gate: tests/unit/t_elevation_hint.nim."

[[slice]]
id    = "s3b1"
title = "Spelling is pure: classify returns the EndpointSpec variant esPath | esDisk | esVolume, and a separate qualify resolves the path"
state = "done"
gate  = "tests/unit/t_spelling.nim"
body  = "spelling.classify (spelling.nim:63) becomes pure. Today `EndpointSpec` is an object {spelling, path, hint} (spelling.nim:14-17) and classify calls wide.fullPath twice (spelling.nim:97, and :108 for the reserved-leaf rebuild through `splitLeaf` :52-61, which `qualify` carries). It becomes the variant `EndpointSpec = esPath(raw) | esDisk(DiskNumber) | esVolume(VolumeRef)`. esVolume has a producer today (`vol:X`, `vol:X:`, `vol:{GUID}` are parsed, spelling.nim:78-87), so it stays, with VolumeRef = letter | guid. A separate `qualify(spec, full)` builds the open path (the extended-length form, or the UNC form, from the resolved full path) after the caller resolves; wide.fullPath (wide.nim:59-69, the GetFullPathNameW tuple) becomes a Result here and is called only for esPath, so failure ordering is preserved: `disk:abc` is still refused before any path call. qualify returns the existing {spelling, path} pair with the spec attached, and `isDeviceEndpoint` (spelling.nim:31) takes that pair; trace.nim:30 (`traceTargetRefused`, which builds an `EndpointSpec` by hand) follows. The GetFullPathNameW vectors of t_spelling.nim move to a non-pure test (tests/unit/t_fullpath.nim, new). The `Hint` enum itself stays until s3b2 removes it, so this slice keeps `admit` and `win32device` compiling on `spec.hint` through a derived accessor that s3b2 deletes. Modules: spelling.nim, wide.nim, cli.nim, trace.nim, tests/unit/t_spelling.nim, tests/unit/t_fullpath.nim. Output byte-identical. Needs: s3a. Gate: tests/unit/t_spelling.nim."

[[slice]]
id    = "s3b2"
title = "Hint removed: admit and win32device take the EndpointSpec variant, and the hk* arms that clash with win32handle's go away"
state = "done"
gate  = "tests/unit/t_admit.nim"
body  = "A declared mechanical sweep over the Hint parameter. `Hint` and its hkPath/hkDisk/hkVolume arms (spelling.nim:9-12, which clash with win32handle's hkFileObject/hkDeviceObject) are deleted together with the accessor s3b1 kept. The readers take the EndpointSpec variant instead: `refusedBySpelling(hint: Hint)` (admit.nim:20-25; `admitSource` :36 and `admitTarget` :46 already take `(spelling, probed: ObjectKind)` and do not change), `deviceKind`, `openSteps` and `openDevice` in win32device (win32device.nim:28, :73, :92, :139), cli.nim:93 (`hint = spec.hint`) and :134 (`refusedBySpelling(ds.hint)`), and trace.nim:30. Tests that spell a Hint: t_admit, t_devicecap, t_inventory_render:38-46, tests/e2e/t_list.nim:25-28. Modules: admit.nim, win32device.nim, spelling.nim, cli.nim, trace.nim, tests/unit/t_admit.nim, tests/unit/t_devicecap.nim, tests/unit/t_inventory_render.nim, tests/e2e/t_list.nim. Output byte-identical. Needs: s3b1. Gate: tests/unit/t_admit.nim."

[[slice]]
id    = "s3c"
title = "Probed moves to probetypes.nim and the Tracer file sink moves to tracewriter.nim, so trace stops importing probe and the environment"
state = "done"
gate  = "tests/unit/t_trace.nim"
body  = "`Probed` (probe.nim:10-15) and the `ObjectKind` it holds (endpoint.nim:33) move to a new pure leaf probetypes.nim, and openplan.nim (`targetPin` takes a `Probed`, openplan.nim:67) imports it instead of probe. trace.nim splits: the pure formatters (probeLine at trace.nim:55-66 and the other *Line procs) stay; the Tracer file sink (trace.nim:12-18 and :38-49: File, writeLine, flushFile; raises IOError), `newTracer` (:32-34), tracerFromEnv (:36, getEnv) and `traceTargetRefused` (:20-30, which imports spelling for `isDeviceEndpoint` and is also used by faults.nim:56) move to a new tracewriter.nim (decided: not cli.nim), which swallows IOError explicitly so the sink satisfies raises: []; faults.nim follows the move. Without the last move trace still reaches win32 through spelling and wide (trace.nim:9), and s4's poison and s5c's `tags: []` fail. t_trace.nim splits into a pure half (the formatters, still the byte-for-byte oracle) and a sink half (tests/unit/t_tracewriter.nim, new). probetypes.nim and tracewriter.nim are classified in rules.list in this commit (probetypes raises and tags; tracewriter raises only, since it does file I/O). `targetPin`'s raiseAssert (openplan.nim:77-78, F99) is not here: s31 removes it by construction. Modules: trace.nim, probe.nim, probetypes.nim, endpoint.nim, tracewriter.nim, openplan.nim, faults.nim, cli.nim, tests/unit/t_trace.nim, tests/unit/t_tracewriter.nim. Output byte-identical; the golden literals in t_trace.nim are unchanged and s0c compares the exe. Needs: s1, s0c. Gate: tests/unit/t_trace.nim."

[[slice]]
id    = "s31"
title = "openplan.nim holds the whole target-open decision table: Expect replaces OpenPlan's booleans, a pure step function owns the open's decisions and order, and targetPin's raiseAssert goes by construction"
state = "done"
gate  = "tests/unit/t_open_plan.nim"
body  = "Closes F96 and F99. `OpenPlan`'s three booleans (openplan.nim:40-47: `absentMeansChanged`, `existsMeansChanged`, `openedMeansChanged`, beside `expect: Option[FileIdentity]` at :37) become one variant `Expect = exNothing | exPinned(id: FileIdentity) | exNoLeaf | exLeafAppeared`: a source, or conv=excl of a probed file, expects nothing; OPEN_EXISTING of a probed file is pinned; CREATE_NEW where the probe saw nothing expects no leaf; OPEN_EXISTING where the probe saw nothing means any handle is a leaf that appeared. `openHandle` (win32file.nim:148-203) becomes a loop over a chain of pure functions that also own the order of the I/O, so it holds no decision: `start(plan, path): Step`, then `afterBase`, `afterOpen`, `afterLeaf` and `afterReprobe`, each taking its answer (the base path's attributes, the open's outcome as opened or failed(code, attempted), the leaf's attributes, the reprobe's kind) and returning the next `Step = sNeed(Need) | sVerdict(Verdict)`. A `Need` is an object variant over nBaseAttrs | nOpen | nLeafAttrs | nReprobe that carries what its answer is read with (the holder's path; the failed open's cause and attempted), so no fact exists before the one it depends on and there is no Option bag. `attempted` is false for a `refuseOpen` hook, because today the leaf is asked about only when CreateFileW really ran (:181), so the seam's `.swap.` and `.nobuf.` path keeps which open reports a change. `Verdict = vAccept | vChanged | vDangling | vStreamOnLink | vReadOnly(code) | vFailed(code)`: the new stream on a link (:160-173), the post-failure table over the code and the leaf (:180-203), and the reprobe that tells a dangling link from a leaf that appeared (:189-194). A reprobe that fails or stops returns at once, as at :191. `fallsBack(code, phase)` stays with its callers and is not an arm; vReadOnly is a refusal in phOpen with code 5 (:201-202), not a target refusal. One more pure step, `afterInfo(plan, identity): Verdict`, takes the checks on the handle (:324, :325 and `verifyPinned` :231), after `verifyIsFile` and `readInfo` as today so their errors keep precedence. t_open_plan pins sequences as well as verdicts: a source open never asks for the leaf's attributes, and it enumerates Expect x code class x leaf attributes. F99: `PinKind`, `TargetPin` and `targetPin` (openplan.nim:67-78) move to probetypes.nim, so admit stays pure before s14a; `DstRoute` (admit.nim:13-15) becomes `dsNull | dsFile(pin: TargetPin)` and `admitTarget` (admit.nim:46) takes the `Probed`, so `targetPin` has no unreachable arm and its `raiseAssert` goes. `CopyPolicy.excl` and `.nocreat` (operands.nim:345) become one `TargetDisposition` (openplan.nim:11-14) set at parse, where operands.nim:323 already refuses the pair. `FileOptions.writeThrough` (win32file.nim:71) folds into a plan input. Codes stay uint32 and the refusals stay text until s11c3 and s17b retype them. Modules: openplan.nim, probetypes.nim, win32file.nim, admit.nim, operands.nim, cli.nim, tests/unit/t_open_plan.nim, t_target_pin.nim, t_admit.nim, t_operands.nim (:263-271), t_overlapped_handle.nim (:24). Output byte-identical. Needs: s3c. Gate: tests/unit/t_open_plan.nim."

[[slice]]
id    = "s32"
title = "Endpoint.facts private with one init, and a decorator forwards by construction through the base methods' defaults; the text scan of base methods goes"
state = "done"
gate  = "tests/unit/t_faultmethods.nim"
body  = "Closes F98. A decorator forwards by construction, with no macro and no text scan: `Endpoint` gains a private `inner: Endpoint` (nil for an adapter), and every base method's default forwards when it is set (`method setEof(e: Endpoint; n: int64) = if e.inner != nil: e.inner.setEof(n) else: <the typed not-implemented error>`), so a decorator that omits an override forwards. `decorate(e, inner)` sets it and is how FaultEndpoint is built (faults.nim:106); FaultEndpoint overrides only what it intercepts, reaches the wrapped endpoint through an exported `inner(e)` getter, and its `setEof` forward (faults.nim:154-155) is deleted. The decorator holds no facts of its own, which ends the copy F98 names: `Endpoint.facts` (endpoint.nim:112, public) becomes private, an exported `init(e, facts)` is called once at the end of each open, and a `facts(e): OpenInfo` getter follows `inner`. The five accessors (endpoint.nim:114-118) become procs, because they are exported templates that read the field from the caller's module. Readers compile unchanged (cli.nim:169, :192; trace.nim:84; faults.nim:146; the tests). Writers change: object constructions with `facts:` (win32file.nim:345, win32device.nim:129, nullendpoint.nim, the support endpoints) call `init`; win32file.nim:406's later write of `created` goes, since the reopen's facts carry `created` already folded; the tests that write after construction (t_engine_slots.nim twelve `geo.length =` sites from :23 to :165, t_engine_aligned.nim:188 and :231-275, t_plan_edges.nim:136) build their endpoints with the facts they want. `baseMethods` (endpoint.nim:130-135) and t_faultmethods' `staticRead` scan of `{.base` (t_faultmethods.nim:51-56) are deleted. Decided: this replaces the `forwardsTo` template of round 3, which could not coexist with overrides in one module. The proof is behavioural: t_faultmethods builds a decorator with no overrides over a recording endpoint, calls every method and asserts each arrived, and the `fHang` forwarding branches it does not cover today get vectors. What no machine holds is that a new base method's default carries the forward; that is one visible line beside the method and is listed as review in the property table. Modules: endpoint.nim, faults.nim, win32file.nim, win32device.nim, nullendpoint.nim, tests/support/memendpoint.nim, tests/support/manualendpoint.nim, tests/unit/t_faultmethods.nim, t_engine_slots.nim, t_engine_aligned.nim, t_plan_edges.nim. Behaviour unchanged. Needs: s3c. Gate: tests/unit/t_faultmethods.nim."

[[slice]]
id    = "s33"
title = "endpoint.nim split: a pure openinfo.nim holds the value types, and Io's state is private to endpoint.nim"
state = "done"
gate  = "tests/unit/t_engine_aligned.nim"
body  = "Closes F73's endpoint half. A declared mechanical move. New pure openinfo.nim takes Geometry, Cap, EndpointInfo, OpenInfo, EndpointKind and Evidence (endpoint.nim:31-109; ObjectKind has already gone to probetypes.nim in s3c, with the `Probed` it describes), so trace, plan, nobuf, openplan and admit import a module with no method machinery; endpoint.nim keeps Endpoint, Io, Waitable, Started, IoState, `arm`, `settle` and the methods (stop.nim and interrupt.nim still import it for `Waitable` until s12a moves that to win32types). Io's fields (endpoint.nim:71-77) are read-only outside endpoint.nim: `arm` (:139) and `settle` (:149) write the transfer's fields, and one exported `setWake(io, wake)` is what a `newIo` calls for `wake` (win32io.nim:41, tests/support/manualendpoint.nim:63; t_engine_slots.nim:150 uses it for the F88 vector). `Win32Io` (win32io.nim) keeps its own `ov`. s19a, s22b and s23 cite openinfo.nim for the types it now holds. openinfo.nim joins rules.list (raises and tags) in this commit. Modules: endpoint.nim, openinfo.nim (new), rules.list, and every importer of the moved types (admit, cli, devquery, engine, faults, nobuf, nullendpoint, openplan, plan, probe, seam, trace, win32device, win32error, win32file, win32handle, win32io, tests/support, tests/unit/t_engine_slots.nim). Behaviour and output unchanged. Needs: s32. Gate: tests/unit/t_engine_aligned.nim."

[[slice]]
id    = "s29a"
title = "stopwait.nim: one stop-aware wait, awaitOrStop, with four written guarantees and Stopped and Answer in stop.nim, replacing the engine's awaitRead, win32io's cancelOnStop and win32handle's raw wait"
state = "done"
gate  = "tests/unit/t_stop_wait.nim"
body  = "Closes F95's wait half and F84. New stopwait.nim owns the wait. `waitAny` and `waitFailed` move here from win32io.nim:100-117 (their callers follow: faults.nim:174, tests/support/manualendpoint.nim and the unit tests that name them), so stopwait imports only stop, endpoint (for `Waitable`, until s12a) and win32, and win32io imports stopwait with no cycle. stop.nim gains the unit type `Stopped` and `Answer[T] = Result[T, Stopped]`; devquery's alias of that name with the opposite meaning (devquery.nim:70, `Result[T, WinddError]`) is renamed here and goes in s29b. `awaitOrStop[P](p: P; stop: StopSignal): Answer[void]` replaces engine.awaitRead (engine.nim:62-80), win32io.cancelOnStop and finishWin32IoUnlessStopped (win32io.nim:119-140, behind devquery.awaitOverlapped :23-37 and win32file.nim:295) and the raw wait in win32handle.settled (:30-55). Each adapter supplies four ops, resolved by mixin and monomorphised (no closure, no allocation): `pending(p): bool`, `wake(p): Waitable`, `cancel(p)` and `settle(p): Settled`, with `Settled = sdOk | sdCancelled | sdFailed`. Guarantees, written in the module, each with its vector: (1) it never waits on a record that already polls complete (t_engine_slots:161, F55; t_probe_stop:89); (2) no path returns with the operation pending, because the buffer must outlive it, and a wait the OS refuses stays stop-aware without losing the transfer: it becomes a poll on the stop's wake alone at a short period, a transfer that completes settles uncancelled, a stop cancels and then settles, and a signal with no wake settles plainly (t_engine_slots:137, F88, whose `blindPoll` becomes one-shot so the loop ends and whose `cancel notin log` assertion stands; a new vector: a refused wait and a stop set from a thread gives err(Stopped)); (3) err(Stopped) means the stop won and the record settled sdOk or sdCancelled, while sdFailed returns ok and the caller's finish reports it, so a read that failed on its own is never hidden by a stop (t_engine_slots:86; t_stop_wait:57); (4) the kernel never writes to memory a Defect has unwound: the pre-endpoint callers (probeUnbuffered, ioctl, settled) issue and settle through one scoped helper with try/finally, closing the windows at win32file.nim:289-295, devquery.nim:56-61 and win32handle.nim:41-55 (a new vector whose body raises a Defect asserts settle ran). Each adapter lives where its record does: (Endpoint, Io) in stopwait; (Handle, ptr Overlapped), with its CancelIoEx, in win32io; the file object in win32handle, whose `pending` is the IOSB status plus a zero-timeout wait on the handle, so a handle the OS refuses to wait on is not pending and `settle` answers STATUS_INVALID_HANDLE (the one case guarantee (2) cannot reach; t_low2_win32:27-41), and whose settle keeps the rule of F71 and F101 that a pending status is never read as the answer (:53-54). The engine holds no wait logic; the code test at engine.nim:78 moves into the Io adapter's `settle`. `Waitable` stays kind-erased, because `settled` waits on a file object beside the stop event (:44-45); s12a gives it an explicit EventHandle conversion. Write the win32handle adapter first: it is the odd one, and the interface freezes against it. stopwait.nim joins rules.list (raises only) in this commit. Probe first: fact x. Modules: stopwait.nim (new), stop.nim, engine.nim, win32io.nim, devquery.nim, win32handle.nim, win32file.nim, faults.nim, rules.list, tests/support/manualendpoint.nim, tests/unit/t_stop_wait.nim, t_engine_slots.nim, t_manual_wait.nim, t_cancel_real.nim, t_probe_stop.nim, t_low2_win32.nim, t_interrupt_handler.nim, t_device_target_stop.nim, t_overlapped.nim. Behaviour unchanged. Needs: s2b, s0c. Gate: tests/unit/t_stop_wait.nim."

[[slice]]
id    = "s29b"
title = "Answer[T] and Asked[T] in the question layer, and one Setback for the pre-copy phase: the stop-to-error conversion happens once, at each adapter's exit"
state = "done"
gate  = "tests/unit/t_stop_class.nim"
body  = "Closes F95's conversion half and F100's first encoding. A declared atomic sweep over one encoding. `Answer[T]` (s29a) is the question layer's result (devquery, win32handle, probe), where a refused query is already an answer (devquery.nim:70-73). A call with three outcomes (ok, stopped, failed on its own: `IoctlResult`, devquery.nim:11-15; win32handle.nim:72; probe.nim:51, :70, :80, :102) returns `Asked[T] = Answer[Result[T, WinddError]]`, named in stop.nim beside three templates, because `?` on the inner Result does not compile in a proc of this type (results.nim:1552-1561 converts only to the same error type). `?` peels the stop where a failure is an answer (`let r = ?ioctl(...); if r.isErr: return ok(false)`); `through(a)` passes both outcomes and leaves the value where a failure propagates (the probe and the open steps, win32file.nim:319-359); `failed(e)` and `answered(v)` build the two inner outcomes. They use `typeof(result)` as `?` itself does (results.nim:1552). So a stop can no longer be mistaken for a failure, the ladders that test `error.kind == ekStopped` (devquery.nim:81, :87, :112; win32device.nim:51, :62, :110) go, and so does the hard-coded `rSrc` of `stoppedAt(rSrc)` (devquery.nim:20, :50, :95). New setback.nim (imports errors and stop; errors.nim cannot hold it, because s17b's refusal.nim imports errors; joins rules.list, raises only) holds the pre-copy result, absorbing `OpenError` (win32file.nim:121-128): `Setback = object; created: bool; case kind: sbStopped | sbFailed(err: WinddError)`, where `created` is false for a probe, a source open and a device open (win32file.nim:422); the first `classOf(Setback)` (sbStopped -> ecStopped, sbFailed -> failureClass(err)), through which cli's report paths classify (cli.nim:21-24, :45-50, :52-59); and `setback(a: Asked[T], ...)`, the one conversion. `Stopped` becomes `sbStopped` exactly once, at each adapter's exit, where `observed` sits today (probe.nim:109, win32device.nim:149, win32file.nim:415). That exit also classifies the synchronous calls that never pass through the question layer (createFileW at win32file.nim:176 and win32device.nim:76-81, probe.nim:82-88, getFileSizeEx at win32file.nim:273, the set-end at :305, the storage hook at :59-63): a failure with op opOpen that is `aborted` under the stop is `sbStopped`, keeping `observed`'s exclusion of writes and allocations (t_stop_class:76-81). `OpenHooks.reprobe` (win32file.nim:43, :55, :190; faults.nim:196) is typed `Asked[Probed]`, the pre-exit form, so the file adapter's exit stays the one conversion. `windd list` never sees `Stopped`: devquery exports a stop-less overload per question (`ioctl` with no signal, returning `Result[T, WinddError]`), which passes `noStop()` and holds one doAssert on the unreachable arm; win32inventory.nim:44, :89, :118, :126, :170, :194 and :279 use it. `stop.aborted(code)` is the one predicate for a call that came back 995 under the stop's cancel (today `cancelledByStop`, stop.nim:38-42, called from engine.nim:78, win32file.nim:297, win32handle.nim:87, :99, :102, :115 and :124, probe.nim:30, devquery.nim:20 and :94), used by the question layer, the adapter exits and stopwait's Io adapter. `ekStopped`, `stoppedAt` (errors.nim:51-58) and win32handle's `ntCode` fold of STATUS_CANCELLED into 995 (:25-28, F31's root) go (`aborted` accepts ERROR_OPERATION_ABORTED and the raw STATUS_CANCELLED until s11a1 re-signs it on Cause); cli.nim:49's `f.err.kind == ekStopped` reads `sbStopped`. `sbRefused` is not here: s11a2 adds it with its producers, so no arm goes unwritten. `Reported` (cli.nim:26) stays the already-printed code. Exit codes and text byte-identical: s0a's goldens hold `interruptedWhileOpening` and `stoppedBeforeCopy`, and the composed texts (cli.nim:17-19, :48-49) are pinned by t_interrupt's substring checks. Modules: stop.nim, setback.nim (new), errors.nim, devquery.nim, win32handle.nim, win32device.nim, win32inventory.nim, probe.nim, win32file.nim, faults.nim, cli.nim, rules.list, tests/unit/t_stop_class.nim, t_stop_signal.nim, t_stop_wait.nim, t_stop_device.nim, t_probe_stop.nim, t_cancel_real.nim, t_device_target_stop.nim, t_low2_win32.nim, t_target_pin.nim (:199, :213, :230, :243, :260-272), t_devquery_fallbacks.nim (`.isErr` at :35 and :46 becomes `.get.isErr`) and the inventory tests. Needs: s29a, s31. Gate: tests/unit/t_stop_class.nim."

[[slice]]
id    = "s30a"
title = "Region and shield as a value reached through StopSignal; one private Interrupt object is the only process global"
state = "done"
gate  = "tests/unit/t_interrupt_handler.nim"
body  = "Closes F97's first half and F83. A `Region` (lock, cancellable, shield depth; today the globals at interrupt.nim:35-38) lives in stop.nim, because interrupt.nim:27 imports stop and `StopSignal` holds it as `region: ptr Region` (nil for `noStop`, and for a test signal unless the test supplies one through `initStop(flag, wake, region)`); stop.nim therefore imports win32 for the SRW lock. The API: `template cancellable(stop, body)`; `template shielded(stop, quiet, body)`, which holds off the handler's cancel for `body` and binds `quiet` to `noStop()`, so a shielded step's waits do not end on the stop and its calls are not refused: the shield means one thing to the handler and to the waits, and the cleanup RFC-0002 runs after a stop (flush, IOCTL_DISK_UPDATE_PROPERTIES, unlock) can issue its ioctls inside it; `isShielded(stop): bool`, a read for the test; and, for interrupt.nim only, `locked(r, body)` and `mayCancel(r): bool`, which is the handler's check at interrupt.nim:92-95 and the take-out at :158-161. The raw enter/leave procs (interrupt.nim:164-186) become unexported, and `nonCancellable` (:194, no caller) is deleted. `probeUnbuffered` (win32file.nim:247-309) splits into `probeRead` and `probeWrite` over one shared `issueProbe`, because the shield at :279-281 is conditional and runs through the restoring set-end at :303-308: `probeWrite` is wholly inside `stop.shielded`, with `hooks.refuseProbe` called inside it as today, and waits through `awaitOrStop` on `quiet`. win32file drops `import interrupt` (win32file.nim:5). `faultHooks` and seam's `fileHooks` take the signal (`fileHooks(stop)`; seam.nim:11, :15; cli.nim:100, :119), so the `.stall.` wait (faults.nim:174) closes over it, the hook type stays as it is, and t_target_pin's hooks do not change. cli's `blockingStep` (cli.nim:72-80) and the direct region at cli.nim:143 use the template. The console handler takes no argument, so exactly one private process global remains in interrupt.nim: an `Interrupt` object (the flag, the events `stopEvent` and `finished`, the thread handle, the Region and the round counter; today interrupt.nim:29-38), read by `handleCtrl` (:63-104) and by `cancelRounds()` (:55), which stays as the named test seam t_report_region waits on. Modules: interrupt.nim, stop.nim, win32file.nim, faults.nim, seam.nim, cli.nim, tests/support/teststop.nim, tests/unit/t_interrupt_handler.nim, t_report_region.nim, t_device_target_stop.nim, t_stop_signal.nim, t_stop_wait.nim (a new vector: an ioctl issued inside a shielded step after the stop completes). Behaviour unchanged. Needs: s29b. Gate: tests/unit/t_interrupt_handler.nim."

[[slice]]
id    = "s30b"
title = "The shield pinned by a test: the write probe runs shielded"
state = "done"
gate  = "tests/unit/t_probe_shield.nim"
body  = "Closes F97's second half. Test-only: `hooks.refuseProbe` runs inside the shield (`probeWrite`, s30a), so the test builds a signal with its own Region and a hook that closes over it and asserts `isShielded(stop)` during the write probe; the target is empty or absent, because a target with data takes the read probe and no shield. Removing the shield turns it red. Modules: tests/unit/t_probe_shield.nim (new). Needs: s30a. Gate: tests/unit/t_probe_shield.nim."

[[slice]]
id    = "s5a"
title = "{.push raises: [], tags: [].} on the pure leaves: errors, identity, outcome, summary, progress, help"
state = "done"
gate  = "tests/unit/t_compile_rules.nim"
body  = "A declared mechanical sweep: one push line per module, plus the fixes the compiler forces; the modules and their rows are added to rules.list in the same commit so the lint and the mutation proof cover them. Modules: errors.nim, identity.nim, outcome.nim, summary.nim, progress.nim, help.nim. summary.nim:12's snprintf importc is s8's problem; if it blocks `tags: []` here, this slice leaves summary.nim to s8. Output unchanged. Needs: s1, s3a, s2b. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s5b"
title = "{.push raises: [], tags: [].} on the descriptor and planning layer: devdesc, inventory, spelling, probetypes, plan"
state = "done"
gate  = "tests/unit/t_compile_rules.nim"
body  = "A declared mechanical sweep, same shape as s5a. Modules: devdesc.nim, inventory.nim, spelling.nim, probetypes.nim, plan.nim (plan already carries its s1 push), rules.list. Output unchanged. Needs: s1, s2a, s3b1, s3c. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s5c"
title = "{.push raises: [], tags: [].} on the trace formatters"
state = "done"
gate  = "tests/unit/t_compile_rules.nim"
body  = "The pure formatter half of trace.nim after s3c. Modules: trace.nim, rules.list. Output unchanged. Needs: s3c, s1. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s6a"
title = "{.push raises: [].} on the engine layer: engine, endpoint, stop, alignedbuf, nullendpoint, nobuf, seam, version"
state = "done"
gate  = "tests/unit/t_compile_rules.nim"
body  = "A declared mechanical sweep: one push line each; added to rules.list as raises-only (these modules allocate and are not in the `tags: []` set; version.nim is a constant and joins the raises row; stop.nim is raises-only here and its `tags` classification waits for a probe of std/atomics' effect tags). The Observer closure typing is already in the tree (engine.nim:33) and is not repeated; BufAlloc (alignedbuf.nim:19) is `{.closure.}` without raises and gets `raises: [], gcsafe` here. stopwait.nim (s29a) and openinfo.nim (s33) are already classified by the slices that created them. Modules: engine.nim, endpoint.nim, stop.nim, alignedbuf.nim, nullendpoint.nim, nobuf.nim, seam.nim, version.nim. Rule note: `.get` on an err Result raises ResultDefect, a Defect, which `raises: []` allows; tryValue and expect raise ResultError and are already compile errors under `raises: []`. The rule is therefore 'check before get', which is NOT machine-enforced (review only; listed so in the property table); a `.get` on an err is a Defect and exits 6 (s2b). The gate also runs tests/e2e/t_internal_error.nim, because this slice pushes raises: [] on the frames fact j is about. Needs: s1, s2b, s29a, s33. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s6b"
title = "{.push raises: [].} on the Win32 and shell-edge layer: win32, wide, win32error, win32io, output, devquery, interrupt"
state = "done"
gate  = "tests/unit/t_compile_rules.nim"
body  = "A declared mechanical sweep, same shape as s6a. Modules: win32.nim, wide.nim, win32error.nim, win32io.nim, output.nim, devquery.nim, interrupt.nim. The console handler in interrupt.nim is two procs: `handler` (interrupt.nim:106-107), a plain `{.stdcall.}` proc registered with SetConsoleCtrlHandler and not a closure, which gains `raises: []` from the push, and `handleCtrl` (:63-104), its body, which sets the flag and the event, takes the SRW region lock (:92-95) and loops on `waitForSingleObject` and `getTickCount64` (:90-101) under a `{.cast(gcsafe).}` block (:67) for the `Interrupt` object it reads (one private global after s30a); every call in it is an importc or an atomic, so the push costs it nothing. Probe: fact g, `{.nodiscard.}` on a Result alias, before the slice writes code. Probed at s6b: the pragma is not accepted in Nim 2.2.10 on an alias, an object type or a proc, and nothing replaces it (a dropped Result is already a compile error); the probe was deleted. Added to rules.list. The gate also runs tests/e2e/t_internal_error.nim. Needs: s1, s2b, s6a, s30a. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s6c"
title = "{.push raises: [].} on the handle and device adapters: win32file, win32device, win32handle, win32inventory, probe, openplan, faults"
state = "done"
gate  = "tests/unit/t_compile_rules.nim"
body  = "A declared mechanical sweep, same shape as s6a. Modules: win32file.nim, win32device.nim, win32handle.nim, win32inventory.nim, probe.nim, openplan.nim, faults.nim. openplan.nim is raises-only here: it imports win32 for constants (openplan.nim:8), and s14a moves that import to win32types and adds its tags and poison rows. The proc-typed fields of `OpenHooks` (win32file.nim:23-49, eight fields with no pragma) and the closures `faultHooks` builds for them (faults.nim:166-204, with the `try ... except OSError, IOError` at :177-180) are typed `{.raises: [], gcsafe.}`; fact w probes first whether a bare proc-type field inherits the push. faults.nim compiles only under -d:winddNobufSeam, so its rules.list row carries that define in the `defines` column and its `nim check` uses it; the row is added in this commit. Every module except cli.nim and windd.nim now carries the push. The gate also runs tests/e2e/t_internal_error.nim. Needs: s1, s2b, s6b, s29b, s31. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s7"
title = "func on the pure planning core: plan, admit, operands, devdesc"
state = "done"
gate  = "tests/unit/t_compile_rules.nim"
body  = "plan finalEof/windowBytes/windowAt/staged/scheduleNeeds/plan/skipWarning (plan.nim:50-52, :57, :64, :70, :114, :119, :155, :222), admit, devdesc parsers, operands.parse/parseGnuSize become `func`. `compose` (plan.nim:138) is a func too: it writes through a `var openArray[byte]`, which a func may mutate, and checks each range against the buffers it is given (review L1). The `transfers` iterator (plan.nim:105) is marked noSideEffect. rules.list rows name the pure functions in the lint column, and the lint rejects any of them declared as `proc`; mutation row: a func calling an effectful proc is rejected. Probe: fact n, a func calling the vendored results constructors. Modules: plan.nim, admit.nim, operands.nim, devdesc.nim, rules.list. Behaviour unchanged. Needs: s5b, s1. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s8"
title = "func on the rest of the pure set, and the snprintf importc made effect-honest"
state = "done"
gate  = "tests/unit/t_summary_render.nim"
body  = "errors exitCode/failureClass/copyClass/badArgumentMsg/tidyMessage/$ (errors.nim:43, :60, :70, :84, :98, :110), identity, progress tick/finish (progress.nim:46, :57), summary become `func`, with func-listed rows in rules.list and the lint rejecting a `proc` declaration of any of them. Blocker: summary.nim:12-13's snprintf importc lacks noSideEffect (and tags); first try dropping it for formatFloat (accepted only if every t_summary_render vector is bit-exact), else mark it noSideEffect and move it into win32.nim or a cstd.nim. Modules: summary.nim, errors.nim, progress.nim, identity.nim (a one-line change), tests/unit/t_summary_render.nim, rules.list. t_summary_render.nim imports outcome instead of engine (it needs only the Outcome type) so the test is pure. Summary and progress output byte-identical. Needs: s5a, s7. Gate: tests/unit/t_summary_render.nim."

[[slice]]
id    = "s4"
title = "Second layer: a poison import, driven by the same module list, rejects a pure module that reaches win32"
state = "done"
gate  = "tests/unit/t_compile_rules.nim"
body  = "The primary purity rule is s1's `tags: []` plus func; this is the cheap second layer, and it adds the poison rows to rules.list. Modules: win32.nim and wide.nim (`when defined(winddPure): {.error: \"impure import in a pure module\".}`), rules.list, t_compile_rules.nim, tests/unit/t_plan_edges.nim split with the engine half in tests/unit/t_plan_engine.nim (new). t_compile_rules runs `nim check -d:winddPure` on each pure module from rules.list; no other test files move. The pure test list today: t_plan_needs, t_compose, t_identity, t_progress, t_devdesc, t_operands, t_elevation_hint, t_volume_map, plus t_spelling after s3b1 and t_open_plan after s3c and s14a (it imports probe and win32 today, t_open_plan.nim:6); t_nobuf is not pure (t_nobuf.nim:5 imports faults and win32file). t_plan_edges.nim splits into pure plan vectors and engine vectors (the engine half imports engine and memendpoint, t_plan_edges.nim:6-7, and is not pure). Mutation: an `import windd/win32` appended to a copy of a pure module is rejected under -d:winddPure. Needs: s3a, s3b2, s3c, s5a, s5b, s5c, s7, s8. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s9"
title = "{.requiresInit.} on Progress, and a negative test that OsHandle is not copyable"
state = "done"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Progress (private fields; intervalNs = 0 divides by zero in due()) gets requiresInit. Red-when-removed row: a default-constructed `Progress()` is rejected, with a positive control (`initProgress(...)` compiles) so a typo in the mutation cannot pass. A `compiles` negative test that OsHandle (win32io.nim:19, `=copy` is an error at :30) is not copyable; s12a replaces OsHandle with `Owned[K]` and moves this test onto it. requiresInit does NOT stop `CopyPlan(len: 5)` (public fields) and Transfer has no unit field, so those are not here; the zero-unit protection is s22a's `Unit`, which divides by a stored byte value so a zero unit raises DivByZeroDefect (exit 6), loudly. Not Identity, Outcome, WinddError or OpenInfo. Modules: progress.nim, tests/unit/t_compile_rules.nim, rules.list. Probe first: fact f. Needs: s5a. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s10"
title = "Targeted warnings as errors scoped to src/windd, strictDefs and strictCaseObjects per module, so unit builds and the exe agree"
state = "done"
gate  = "tests/unit/t_compile_rules.nim"
body  = "First commit is a survey: run `nim --warning:list` and `--hint:list` in the container and record the exact names Nim 2.2.10 accepts, then count warnings per module with the candidate flags (ProveInit, UnsafeDefault, UnsafeSetLen, Uninit, CaseTransition, ResultShadowed, UnreachableCode, CStringConv, PtrToCStringConv, Deprecated, UnusedImport; hint XDeclaredButNotUsed). A global --warningAsError would also cover tests, the stdlib and vendored results.nim, so the rule is scoped per module with `{.warning[X]: error.}` pragmas on src/windd (or a dedicated `nim check` pass over src/), never editing src/vendor. tools/container.ps1 passes `--hints:off` to the exe build (line 47) and the test builds (line 100), which overrides nim.cfg: replace it with named `--hint:X:off` flags, or drop the hint-as-error rule. strictDefs and strictCaseObjects are per-module pragmas on the pure set. Red-when-removed: one mutation per enabled warning, each in rules.list, each asserting the message names the warning. Note: UnsafeSetLen interacts with 0003's slot arrays. Modules: tools/container.ps1, nim.cfg, rules.list, the src/windd modules the survey flags (budget three; split if more). Probe first: fact h and fact p (the `{.warning[X]: error.}` form). Needs: s9, s6c. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s15"
title = "devdesc reads fixed-header fields by name from a declared object; minimum lengths derive from the struct"
state = "done"
gate  = "tests/unit/t_devdesc.nim"
body  = "`present(limit, T, f)` and `read(b, T, f)` templates over offsetOf, for the five fixed-header descriptors only; no descriptor macro. The templates live in a new pure layout.nim (devdesc does not import win32, so this slice is independent of the Win32 block); reads use copyMem into typed fields (buffers are unaligned), and BOOLEAN and bitfield members are read as bytes. This slice is the FIRST prober of fact e (`offsetOf` over a typedesc template parameter); s14d reuses the outcome. layout.nim joins rules.list (raises and tags) in this commit. Modules: devdesc.nim, layout.nim, rules.list. Every existing t_devdesc vector passes unchanged; a new vector truncates each descriptor one byte short of each field and asserts the field is absent (Option), never 0. Needs: s7, s5b. Gate: tests/unit/t_devdesc.nim."

[[slice]]
id    = "s14a"
title = "win32.nim splits mechanically into win32types.nim and the importc declarations"
state = "done"
gate  = "tests/unit/t_devicecap.nim"
body  = "First in the Win32 block, before codes, handles and flags, because every later Win32 slice edits one half or the other. A pure move: the types, constants and layout asserts (win32.nim:59-69, :240, :264, :333-335) go to win32types.nim; the importc declarations stay in win32.nim, using `{.push stdcall.}`/`{.push dynlib.}` blocks, no importc macro; win32.nim re-exports win32types so call sites do not change. The two test-only constants in the production module, FSCTL_SET_SPARSE and FSCTL_REQUEST_OPLOCK (win32.nim:228-229), move to tests/support. openplan.nim imports win32 for constants only (openplan.nim:8; s3c has already moved its `Probed` import to probetypes): here that import becomes win32types, and its tags and poison rows join rules.list beside its s6c raises row. Header-importc structs are not adopted. win32types.nim is pure and is NOT poisoned (pure modules may import it; only win32.nim and wide.nim carry the poison); it joins rules.list with raises and tags rows in this commit, and a positive control proves a pure module can import it. Modules: win32.nim, win32types.nim, openplan.nim, rules.list, tests/support. Serialise with every other win32.nim edit (see Order). No behaviour change. Needs: s4, s6b, s10, s15. Gate: tests/unit/t_devicecap.nim."

[[slice]]
id    = "s11a1"
title = "Cause on WinddError, fixing F31: a declared mechanical sweep over every site that sets or reads code"
state = "done"
gate  = "tests/unit/t_errors_render.nim"
body  = "A declared mechanical sweep. `Cause = object; text: string; case origin: oOwn | oWin32(code: Win32Code) | oNt(status: NtStatus)` replaces `code: uint32` and `msg` on the flat WinddError, which becomes {op, role, endpoint, at, context, cause, hint}. `text` is the reason in every arm, and `context` is an optional caller's prefix over it. There is no message-only `oNone` and no `OwnReason` enum: nothing branches on an own reason, so a typed list would only be rendered, and the goldens already pin the words. Refusals and stops are not causes of an I/O failure (s29b has already made the stop a `Setback` kind, and s11a2 moves the two refusal kinds into `sbRefused`). `oOwn` is windd's own message with no OS code (engine.nim:41, :163-164, :180-181, :195-196 and errors.nim:96 `sourceShorterMsg`; endpoint.nim:163-165, :180-181, :184-185; win32device.nim:89-90, :117-118; tests/support/memendpoint.nim:37-39 and :59-60; and, until s11a2, win32file.nim:144-146, :170-173 and openplan.nim:49-53). Sites that carry a code beside windd's own words keep both, as `oWin32(code, text = the words)` with no FormatMessage: win32file.nim:100-103 (87, read by `fallsBack` at :376 through nobuf.nim:17-21, so an unusable sector size still reopens buffered), :201-202 (the read-only target, error 5), nullendpoint.nim:20-22 and engine.nim:47 `allocFailure`; each gets a vector for its exact text. Everything else that resolves a code resolves FormatMessage text once, at the funnel, into the Cause: one `inContext(r, op, role, off, spelling)` lift replaces the six-argument win32Error funnel (win32error.nim:7), with the contexts at win32file.nim:98, :267, :308. Readers of the text follow: `directRefusal` (win32file.nim:384), `bufferedWhy` (:402) and win32device.nim:71. errors.`$` becomes an exhaustive case on the origin (errors.nim:133-134 today appends '(error N)' for any nonzero code): oWin32 appends it, oOwn appends nothing, and oNt's text is the whole reason, so the two NTSTATUS producers (probe.nim:17-20 `ntError` and win32handle.nim:116-118) render '<what> failed (NTSTATUS 0xC00000BB)' and lose the ' (error 3221225659)' that followed: the deliberate text change of F31, with a vector for that exact string. cli.nim:276-278, which renders `(error N)` by hand from `installStop`'s uint32, goes through `$`. `stop.aborted` (s29b) takes a Cause and accepts both oWin32(995) and oNt(STATUS_CANCELLED), which is what win32handle's deleted `ntCode` fold used to arrange. The elevation predicate (s3a's `elevationHintApplies`, called from cli.nim:57 and win32error.nim:34) is re-signed on Cause and accepts oWin32(5) and oNt(STATUS_ACCESS_DENIED, 0xC0000022), a literal added here. F31's second clause says an NT access denial never gets the hint, so this is a deliberate output change on a device endpoint, with a t_elevation_hint vector. At this slice Win32Code and NtStatus are not yet distinct types: oWin32 carries a uint32 and oNt an int32 until s11b. Modules: errors.nim, stop.nim, probe.nim, openplan.nim, win32handle.nim, win32error.nim, engine.nim, cli.nim, nullendpoint.nim, nobuf.nim, win32file.nim, win32device.nim, win32io.nim, devquery.nim, faults.nim, endpoint.nim, inventory.nim (ListFailure, inventory.nim:84, its render reads code at :215), win32inventory.nim (re-grep at the start of the slice); tests t_errors_render, t_engine_aligned, t_engine_slots, t_elevation_hint, t_plan_edges, t_manual_wait, t_nobuf (:74, :79), t_overlapped, t_overlapped_handle, t_stop_class, t_stop_wait, t_stop_device, t_stop_signal, t_target_pin, t_open_plan, t_probe_stop, t_low2_win32, t_devquery_fallbacks, t_identity, t_cancel_real, t_device_target_stop, t_report_region, t_wide, and tests/support manualendpoint (`cancelCode: uint32` :25, `completeErr(code)` :48), memendpoint and teststop. Rendered output otherwise byte-identical. Needs: s3a, s8, s6c, s14a, s29b, s31. Gate: tests/unit/t_errors_render.nim."

[[slice]]
id    = "s11a2"
title = "ErrorKind removed: failureClass and render read the Cause"
state = "done"
gate  = "tests/unit/t_errors_render.nim"
body  = "`ErrorKind` (errors.nim:9-13) has four arms today (ekIo, ekTargetChanged, ekTargetRefused, ekStopped) and three after s29b. This slice deletes it: `failureClass` (errors.nim:60-68, which tests the kinds at :65-66) becomes op in {opOpen, opAlloc} -> ecOpen else ecCopy, and `$` (errors.nim:110, kind read at :114-117) reads the Cause. setback.nim gains `sbRefused(text)` with its producers: ekTargetChanged (producer `changed`, win32file.nim:137-139) and ekTargetRefused (producers win32file.nim:144 and :171, openplan.nim:53); `classOf(Setback)` gains sbRefused -> ecUsage and stays total. `OpenFailure.err` (win32file.nim:111) becomes refusal or error, so s31's vChanged, vDangling and vStreamOnLink flow into it without a WinddError, and `fallsBack` (:376) reads only the error side. The two kinds render differently today: 'target changed while opening: <endpoint> (why)' (errors.nim:115-117) and 'opening target <endpoint>: <why>' (:118-134), and `changed(role)` has no endpoint until `complain` fills it (cli.nim:18). So the transitional text is the fully rendered line, built at the adapter's exit, which holds the spelling, and cli prints it. s17b converts it to Why arms (`wTargetChanged`, `wIdentityUnreadable`, `wDanglingLink`, `wStreamOnLink`). Readers outside errors today: stop.nim:49, cli.nim:49, win32device.nim:51, :62, :70, :110, devquery.nim:81, :87, :112 (the stop readers among them are already gone with s29b). Modules: errors.nim, setback.nim, win32file.nim, openplan.nim, stop.nim, cli.nim, win32device.nim, devquery.nim, tests/unit/t_errors_render.nim, tests/unit/t_target_pin.nim (:230). Behaviour unchanged (exit 1, same text, pinned by s0a's goldens). Needs: s11a1. Gate: tests/unit/t_errors_render.nim."

[[slice]]
id    = "s11b"
title = "wincodes.nim: Win32Code and NtStatus as distinct types with one spelling of each code, getLastErrorRaw, lastError and lastCause"
state = "done"
gate  = "tests/unit/t_errors_render.nim"
body  = "New pure leaf wincodes.nim (in rules.list in this commit): `Win32Code = distinct uint32`, `NtStatus = distinct uint32` with the STATUS literals (STATUS_BUFFER_OVERFLOW, STATUS_PENDING; the sign test `ntOk` becomes a high-bit predicate on the distinct value, win32handle.nim:21-23), one spelling of 87, 5, 1117, 33, 50, 995 and the rest. Replaces the duplicated literals in nobuf.nim:14-15, nullendpoint.nim:12, faults.nim:48-49 (1117, 8), tests/support/memendpoint.nim:22-23 (87, 33) and stop.nim:13 (995). `getLastErrorRaw` is the importc (win32.nim:134, DWORD); `lastError(): Win32Code` and `lastCause(): Cause` live in win32error.nim (they need Cause; wincodes stays pure). win32.nim's `getLastError` stays for this slice as a one-line alias over getLastErrorRaw so the layer slices can move their callers one layer at a time; s11c3 deletes it with the last caller. Adopted where codes are duplicated: errors.nim and the inContext funnel. The win32.nim ERROR_* and STATUS_* constants (win32.nim:73-77, :79-82, :110-113, :155, :276-280) are NOT converted here; each layer slice moves its users and s11c3 deletes them. Probe first: fact q. Modules: wincodes.nim, nobuf.nim, nullendpoint.nim, faults.nim, stop.nim, errors.nim, win32error.nim, win32.nim, tests/support/memendpoint.nim, rules.list. Needs: s11a2. Gate: tests/unit/t_errors_render.nim."

[[slice]]
id    = "s11c1"
title = "Cause through the I/O layer: win32io, devquery, alignedbuf, engine, and R1h's literals in them"
state = "done"
gate  = "tests/unit/t_engine_aligned.nim"
body  = "A declared mechanical sweep. devquery's `IoctlResult` (devquery.nim:11) and win32io already carry WinddError; what is still code-typed is alignedbuf's `AllocResult` (alignedbuf.nim:15, `Result[AlignedBuf, uint32]`) and `BufAlloc` (:19), engine's `allocFailure(code: uint32)` (engine.nim:43): these become `Cause` at their public surface (s11a1 has already re-signed stop.nim's `aborted`). R1h's literals move to wincodes in these modules: ERROR_IO_PENDING, ERROR_HANDLE_EOF and STATUS_PENDING at win32io.nim:60, :63, :72 and :81, ERROR_IO_PENDING at devquery.nim:60, and the 995 at stop.nim:13 (ERROR_NOT_FOUND's site is gone; the constant at win32.nim:113 is unused and goes with the rest in s11c3). Modules: win32io.nim, devquery.nim, alignedbuf.nim, engine.nim, stop.nim, tests/unit/t_engine_aligned.nim. Needs: s11b. Gate: tests/unit/t_engine_aligned.nim."

[[slice]]
id    = "s11c2"
title = "Cause through win32inventory"
state = "done"
gate  = "tests/unit/t_inventory_render.nim"
body  = "win32inventory.nim's `listError` and `problemText` (win32inventory.nim:62-67), `ZeroOpen.code: DWORD` (:48-50), the `.error.code` reads (:91, :116, :173, :202, :283) and the ten ERROR_* comparisons (:147, :203, :204, :224, :266, :284 twice, :299 twice, :326) move to Cause and wincodes; `ListFailure` (inventory.nim:84) carries a Cause. The fallback's dropped failures (partitionTable, symbolicLinkTarget, dosDeviceTarget) become Cause values carried to the row, and an unmapped row uses s3a's `elevationHintFor`. This changes the output of that row only, as a deliberate difference: s0a's golden line is regenerated and the diff stated in the commit; it closes those two items of GitHub issue #1, and the rest of #1 waits until after s14c. Modules: win32inventory.nim, inventory.nim, tests/unit/t_inventory_render.nim, tests/golden/. Output byte-identical except that row. Needs: s11b, s3a. Gate: tests/unit/t_inventory_render.nim."

[[slice]]
id    = "s11c3"
title = "Cause through the open path: probe, wide, win32file, win32device, win32handle; the old constants and the getLastError alias deleted"
state = "done"
gate  = "tests/unit/t_errors_render.nim"
body  = "probe.nim:86 (ERROR_FILE_NOT_FOUND/ERROR_PATH_NOT_FOUND), wide.nim:59-69 (`fullPath`'s DWORD code; getLastError at :64 and :68) and :73-81 (`messageFor`; `commandLineArgs` at :38-57 returns `Result[_, int]` whose error is an argument position, not a code, and does not change), the open table's code compares (win32file.nim:187, :195, :197 today; in openplan.nim after s31), win32device.nim:63 (ERROR_MORE_DATA) and :81, win32handle.nim:21-23 (`ntOk`), and the remaining `getLastError` callers, interrupt.nim:120, :122, :136 and :142 (returned as a uint32 to cli.nim:273-279) and faults.nim:70 and :74, move to Cause and wincodes. This is the last user of the win32.nim ERROR_* and STATUS_* constants and of the transitional `getLastError` alias, so both are deleted here. Modules: probe.nim, wide.nim, win32file.nim, openplan.nim, win32device.nim, win32handle.nim, interrupt.nim, faults.nim, cli.nim, win32.nim. Needs: s11c1, s11c2. Gate: tests/unit/t_errors_render.nim."

[[slice]]
id    = "s12a"
title = "EventHandle and Owned[K]: one owner for every kind, events and R1h's Waitable first, ThreadHandle for the duplicated main-thread handle"
state = "done"
gate  = "tests/unit/t_overlapped_handle.nim"
body  = "A declared mechanical sweep for the event and thread handles. Raw per-kind types (`EventHandle`, `FileHandle`, `FindHandle`, `DevInfo`, `TokenHandle`, `ThreadHandle`, all `distinct pointer`, in win32types.nim) are borrowed views: they are what C-layout fields and call arguments hold (Overlapped.hEvent at win32.nim:10, Io.wake at endpoint.nim:76, waitAny's argument at win32io.nim:102). One generic owner `Owned[K]` in a new win32own.nim: `=destroy` calls the kind's `release` (resolved by mixin per kind), `=copy` is an error, `adopt(raw): Result[Owned[K], Cause]` is the only way in and checks the kind's sentinel once, `borrow(o): K` is explicit. Events fail with NULL. This slice converts the events and the thread handle only: `OsHandle` (win32io.nim:19-30) also owns FILE handles today (win32io.nim:147 `OverlappedEndpoint.fh`, win32file.nim:318, win32device.nim:82, win32inventory.nim:49 and :60), so it stays for files until s12d retires it as `Owned[FileHandle]`; its event owners (win32io.nim:24 and :39, tests/support/manualendpoint.nim:18, tests/support/teststop.nim:11) become `Owned[EventHandle]` here, and s9's non-copyable test moves onto Owned. `Waitable` (endpoint.nim:55) stays KIND-ERASED, because win32handle's `settled` waits on a file object beside the stop event (win32handle.nim:44-45) and s29a's adapter keeps that; it gains an explicit `EventHandle`-to-`Waitable` conversion and moves to win32types, so stop.nim and interrupt.nim stop importing endpoint (F85). The duplicated main-thread handle (`mainThread`, interrupt.nim:34; duplicated at :133-137, adopted by `initInterrupt` :109-126, closed under the region lock at :158-162) is an `Owned[ThreadHandle]` (NULL sentinel), and `stopEvent` and `finished` (interrupt.nim:32-33, manual-reset events that are never closed today) become `Owned[EventHandle]` fields of s30a's `Interrupt` object. Fact r is probed with a fixture that holds BOTH sentinels (NULL and INVALID_HANDLE_VALUE) in one file, so the per-kind release dispatch is proven once for the whole family. Modules: win32types.nim, win32own.nim (new, in rules.list), win32.nim, win32io.nim, interrupt.nim, stop.nim, devquery.nim (the per-call event, :51-53), endpoint.nim, engine.nim, faults.nim (:131 and :138 `Handle(io.wake)`, :174), win32handle.nim (the cast at :44), cli.nim, tests/unit/t_overlapped_handle.nim, t_manual_wait.nim, t_cancel_real.nim, t_overlapped.nim, t_engine_slots.nim, tests/support/manualendpoint.nim, tests/support/teststop.nim. Probe first: facts d and r. Needs: s11c3, s14a, s29a, s30a. Gate: tests/unit/t_overlapped_handle.nim."

[[slice]]
id    = "s12b"
title = "FindHandle and DevInfo: owned, failing with INVALID_HANDLE_VALUE"
state = "done"
gate  = "tests/unit/t_compile_rules.nim"
body  = "FindHandle (FindFirstVolume) and DevInfo (SetupDiGetClassDevs) are adopted through `Owned[K]` with the INVALID_HANDLE_VALUE (-1) sentinel (win32inventory.nim:135 and :297 compare against invalidHandleValue). Red-when-removed rows in rules.list: `closeHandle(findHandle)` is rejected (wrong handle kind); an event passed where a file is wanted is rejected (this half lands fully in s12d). Modules: win32.nim, win32types.nim, win32inventory.nim, rules.list. Needs: s12a. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s12c"
title = "Token and standard handles typed"
state = "done"
gate  = "tests/unit/t_compile_rules.nim"
body  = "The process token (TokenHandle, NULL on failure; win32error.nim:15-27, `tok` at :19) and the std handles (output.nim:29, :43, `getStdHandle`). Red-when-removed row: a TokenHandle passed to closeHandle for another kind is rejected. Modules: win32.nim, win32types.nim, win32error.nim, output.nim, rules.list. Needs: s12a. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s12d"
title = "FileHandle, one atomic change across its modules, last and alone; raw Handle deleted or private"
state = "done"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Files fail with INVALID_HANDLE_VALUE (-1). `Handle = pointer` (win32.nim:5) stops being the file handle everywhere, and `OsHandle` (s12a left it for files) is retired as `Owned[FileHandle]`: about a dozen modules change in one commit (win32, win32io, win32file, win32device, win32handle, win32inventory, devquery, probe, win32error, interrupt, faults, stop, and tests/support teststop and manualendpoint) because a half-converted tree does not compile. Last in the handle family and alone in its branch. End state: raw `Handle` is deleted or private to win32.nim, with every residual user listed in the commit: the GetCurrentProcess and GetCurrentThread pseudo-handles (win32.nim:352, :354; the latter at interrupt.nim:147) and `duplicateHandle` (:358), the SetupDiGetClassDevsW `hwnd` parameter (:297), ntOpenSymbolicLinkObject's out handle (:340, used at win32inventory.nim:247) and `ObjectAttributes.rootDirectory` (:328), `waitForMultipleObjects(handles: ptr Handle)` (:414, which win32io.nim:111 reaches by casting `ptr Waitable`), the `h: Handle` parameters of the OpenHooks closures (win32file.nim:28, :34, :38) and `hungReadHandle(): Handle` (faults.nim:78). Behaviour unchanged. Red-when-removed row completes the s12b pair: an event passed as a file is rejected. Modules: the list above, rules.list. Needs: s12b, s12c. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s13a"
title = "A typed createFile(path, Access, ShareMode, Disposition, OpenFlags) over the raw importc"
state = "done"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Access, ShareMode and OpenFlags as distinct DWORD types with `or` borrowed within a type only (FILE_FLAG_WRITE_THROUGH == GENERIC_READ bitwise, win32.nim:108 and :96; createFileW takes five DWORDs), a Disposition enum. The four words live in `OpenPlan` today as `access`, `share`, `createDisposition` and `flags: uint32` (openplan.nim:30-32, built at :80-108, combined at win32file.nim:155-157 and passed raw at :176), so openplan.nim is the first module to change; the name is OpenFlags because that word mixes FILE_FLAG_*, FILE_ATTRIBUTE_* and SECURITY_SQOS, and OVERLAPPED is now always present (R1h1). The other raw `createFileW` calls go through the wrapper too: win32device.nim:76-78, probe.nim:82-83, win32inventory.nim:57-58, faults.nim:88-89. Mutation row: an Access passed where OpenFlags is expected is rejected. Modules: win32types.nim, win32.nim, openplan.nim, win32file.nim, win32device.nim, win32inventory.nim, win32handle.nim, probe.nim, faults.nim, tests/unit/t_open_plan.nim. Trace output unchanged (the mode DWORD is still the raw value). Needs: s12d. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s13b"
title = "Info classes and getInfoEx[T] / ntQueryInfo[T] returning Cause, with a size taken from sizeof T"
state = "done"
gate  = "tests/unit/t_compile_rules.nim"
body  = "ExInfoClass, NtFileClass and NtFsClass enums (FileStorageInfoClass and FileModeInformationClass are both 16, for different APIs), `cls(_: typedesc[T])` binding class to struct, `getInfoEx[T](h): Result[T, Cause]` and `ntQueryInfo[T]`, with `when not compiles(cls(T)): {.error: \"no info class registered for this type\".}` as a one-line static error with a custom message. Red-when-removed row: getInfoEx on an unregistered type fails with that message. Modules: win32types.nim, win32.nim, win32file.nim, devquery.nim, win32handle.nim, probe.nim, rules.list. Needs: s11c3, s13a. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s14b"
title = "ctlCode takes enums: an equality vector against every literal it replaces"
state = "done"
gate  = "tests/unit/t_devicecap.nim"
body  = "`func ctlCode(dev: DeviceType, fn: uint16, meth: IoMethod, acc: CtlAccess): uint32` in win32types.nim replaces the hex IOCTL/FSCTL literals: ten today (win32.nim:223-229, :272-273, :317), of which FSCTL_SET_SPARSE and FSCTL_REQUEST_OPLOCK (:228-229) are test-only and moved to tests/support in s14a, so eight production literals and eight equality vectors here, and the two test constants get the same vector in their own test. `CtlAccess` is a separate enum, distinct from s13a's file `Access` DWORD type. Unit vector: every ctlCode result equals the literal it replaces. Modules: win32types.nim, win32.nim, tests/unit/t_devicecap.nim. Needs: s13a. Gate: tests/unit/t_devicecap.nim."

[[slice]]
id    = "s14c"
title = "Ioctl[I, O] with one call path on the overlapped ioctl, a void-output form, and the short reply as the first oOwn Cause"
state = "done"
gate  = "tests/unit/t_devicecap.nim"
body  = "`Ioctl[I, O] = distinct uint32` with `call[I, O](h, c, input: I): Result[O, Cause]` over the overlapped ioctl (`ioctl` at devquery.nim:39-61, `awaitOverlapped` at :23-37), handling fixed-size replies and the short-reply check once; a short reply is an `oOwn` Cause with its own words. `I = void` is the form for the calls that pass nil, 0. The input type is here, not deferred: `queryProperty` (devquery.nim:63-67) passes a `StoragePropertyQuery` (win32.nim:236-238) to IOCTL_STORAGE_QUERY_PROPERTY for `sectorSize` (:80), `adapterMaxTransfer` (:111) and win32inventory.nim:100 and :122. A void-output form covers FSCTL_ALLOW_EXTENDED_DASD_IO. Three fixed-size consumers today: IOCTL_DISK_GET_LENGTH_INFO (win32device.nim:85), IOCTL_STORAGE_GET_DEVICE_NUMBER (win32inventory.nim:170), FSCTL_ALLOW_EXTENDED_DASD_IO (win32device.nim:109). Variable-length replies (win32device.nim:49 and :61, devquery.nim:86, win32inventory.nim:89, :194 and :279) keep the bytes path into devdesc, which also takes a typed `I`; `diskExtents`' two-call path (win32inventory.nim:186-214: ERROR_MORE_DATA, then the sized buffer) stays on the bytes path. Modules: devquery.nim, win32device.nim, win32inventory.nim, win32types.nim, errors.nim. Needs: s14b, s12d, s11c3. Gate: tests/unit/t_devicecap.nim."

[[slice]]
id    = "s14d"
title = "sdkLayout: offsetOf asserts beside the sizeof asserts for hand-laid structs"
state = "done"
gate  = "tests/unit/t_devicecap.nim"
body  = "A `sdkLayout` template puts `offsetOf` asserts beside the existing `sizeof` asserts (win32.nim:59-69, which move to win32types.nim in s14a) for consumed fields of hand-laid structs. These are static checks, not a gated rule (no rules.list row; they fail the build of win32types.nim). Reuses s15's fact e outcome (it does not probe it first). Modules: win32types.nim. Needs: s14a, s15. Gate: tests/unit/t_devicecap.nim."

[[slice]]
id    = "s21"
title = "exitCode stays the one class-to-code mapping; help's exit table is generated from exitDoc, sorted by code; named op sets beside IoOp"
state = "done"
gate  = "tests/unit/t_errors_render.nim"
body  = "ExitClass stays a plain enum (contiguous ordinals, so it indexes arrays) and `exitCode` stays the single exhaustive `case` from class to code; `exitDoc: array[ExitClass, string]` with help printing `exitCode(c)` beside `exitDoc[c]`, rendered sorted by exitCode so the table order is the code order whatever the enum order; e2e tests keep literal ints as the oracle. A new class (0004's verify) fails to compile until it has a code and a line. Red-when-removed row: an ExitClass member with no exitCode arm or no exitDoc row is rejected (mutation appends a member to a copy). setupOps and offsetOps named beside IoOp in errors.nim (IoOp is at errors.nim:6, not endpoint.nim; ExitClass and exitCode at errors.nim:34-49, the hand-written exit table at help.nim:84-90). Modules: errors.nim, help.nim, rules.list. Help text byte-identical against s0a's golden (with s2b's exit-6 line). Needs: s2b, s8. Gate: tests/unit/t_errors_render.nim."

[[slice]]
id    = "s18a"
title = "Operand tables: string-valued enums listing every known spelling, parseFlags driven by one FlagSpec, an Operand enum with doc rows"
state = "done"
gate  = "tests/unit/t_operands.nim"
body  = "Each enum-valued operand (Conv, IFlag, OFlag, Status; operands.nim:20-24) is a string-valued enum listing EVERY known spelling, supported, planned and out of scope, with one table `array[T, Row]` where a Row carries doc, `Support` and the refusal flavour (showUsage or not, so messages stay byte-identical: the usage flavour is `usageErr`, the refusal flavour `refusalErr`, operands.nim:196-197). `Support = supported | planned(rfc: int, topic: string) | outOfScope`. The rows are exactly today's accepted and refused spellings (the convRefusals and oflagRefusals tables, operands.nim:180-185, over the values at :177-179): no new spellings. `stDefault` (operands.nim:23) is not a spelling: Status becomes `Option[Status]` at the parse boundary. One const `FlagSpec[T] = (noun, rows: array[T, Row], multi: bool)` drives `parseFlags[T: enum]` (strict, not strutils.parseEnum, which normalises case and underscores and would accept `skipbytes`); the nouns keep 'invalid input flag', 'invalid output flag' and 'invalid conversion', and `status=` keeps today's comma-list, last-wins behaviour (operands.nim:306-312). The private `Owner` type (operands.nim:173-174), `refusalFor` and the five copied split loops go away. An `Operand` enum (if, of, bs, ibs, obs, skip, seek, count, conv, iflag, oflag, status, ...) with doc rows replaces `acceptedOperands` (help.nim:13, 29 rows) and `usageSynopsis` (operands.nim:43), and makes the parse loop an exhaustive case. Operand-parse errors stay UsageError rendered from the table, not Why. Red-when-removed row: an operand enum member with no table row is a compile error (the mutation appends a member to a copy). Unit vector: `skipbytes` and `SKIP_BYTES` are refused. Modules: operands.nim, help.nim, tests/unit/t_operands.nim, rules.list. Help output byte-identical against s0a. Needs: s7, s21. Gate: tests/unit/t_operands.nim."

[[slice]]
id    = "s18b"
title = "A Switch enum and generated help for the one-line rows; the Not-supported paragraph stays hand-written behind a drift test"
state = "done"
gate  = "tests/unit/t_golden.nim"
body  = "A `Switch` enum plus doc table covers --help, --version and --transfer-size (0002 adds --yes and --allow-fixed as rows). Help generation consumes the Operand and Switch rows for the one-line rows; help is hand-wrapped, so byte-identity is achieved by doc strings that carry their line breaks (relocated, not reflowed). The 'Not supported' paragraph (help.nim:74-77) stays hand-written; a drift test asserts every non-supported row appears in it and every entry in it has a non-supported row. Modules: operands.nim, help.nim, tests/unit/t_golden.nim. Help byte-identical against s0a. Needs: s18a. Gate: tests/unit/t_golden.nim."

[[slice]]
id    = "s18c"
title = "The help-example test becomes a unit test"
state = "done"
gate  = "tests/unit/t_operands.nim"
body  = "The e2e test `every operand the help lists is accepted by the parser` (tests/e2e/t_operands.nim:532-542, 27 spawns) is converted to a pure unit test over the Operand rows' example strings, and the e2e copy is deleted. Modules: tests/e2e/t_operands.nim, tests/unit/t_operands.nim. Needs: s18a. Gate: tests/unit/t_operands.nim."

[[slice]]
id    = "s17a"
title = "refusal.nim: Why and Refusal with render in one leaf, plan's refusals first, with a transitional wText arm"
state = "done"
gate  = "tests/unit/t_plan_edges.nim"
body  = "A declared mechanical sweep over plan's refusal sites. New leaf refusal.nim (in rules.list) holds `Why`, `Refusal` and `render`; `Refusal` moves out of errors.nim (errors.nim:25-31) and becomes a `Why` with the `Role` of the side it is about (none for the kinds about no side). `Why` carries plan's arms (the `refuse` helper at plan.nim:152-153 and its sites :161-166 unverifiable identity, :168-171 missing capability, :181-182 transfer cap too small, :193 no length, :199-205 same file and overlap, :217-219 notrunc without target reads) plus a transitional `wText(msg)` arm whose only producers are admit, spelling and s11a2's `sbRefused` texts until s17b deletes it. A variant only where a reason carries data; render is an exhaustive case; one golden-render test keeps the text byte-identical. Modules: refusal.nim, errors.nim, plan.nim, cli.nim (`planRefusalText`, cli.nim:36-43), tests/unit/t_plan_edges.nim, rules.list. Needs: s18c, s7, s11a2. Gate: tests/unit/t_plan_edges.nim."

[[slice]]
id    = "s17b"
title = "Admit and spelling refusals converted to Why values; wText deleted"
state = "done"
gate  = "tests/unit/t_admit.nim"
body  = "The refusals of admit.nim (`deviceTarget` :17-18, `deviceTargetRefusal` :30, `streamsRefusal` :32-34, the admit arms :42-44 and :54-56) and spelling.nim (:65, :71, :86-87, :90-91, :112) become Why values rendered through refusal.nim, the transitional `sbRefused` texts from s11a2 become the arms `wTargetChanged`, `wIdentityUnreadable`, `wDanglingLink` and `wStreamOnLink`, and `wText` is deleted. Every existing message asserted byte-identical through render. Red-when-removed row: a Why arm without a render arm is a compile error (the mutation appends an arm to a copy). Modules: admit.nim, setback.nim, spelling.nim, refusal.nim, win32file.nim, openplan.nim, tests/unit/t_admit.nim, tests/unit/t_spelling.nim, rules.list. Needs: s17a, s3b2. Gate: tests/unit/t_admit.nim."

[[slice]]
id    = "s16"
title = "Feature lands once as a Why arm: stdin, stdout, device target, pipe"
state = "done"
gate  = "tests/unit/t_operands.nim"
body  = "`Feature = fStdin | fStdout | fDeviceTarget | fPipe` with a table `featureInfo: array[Feature, tuple[rfc: string, what: string]]` lives in refusal.nim and is ONE `wFeature(f: Feature)` arm of Why (not a separate type with its own render). Producers: spelling.nim:64-65 (stdin/stdout `-`), admit.nim:17-18 and :32-34 (device target; pipes and character devices; the admitTarget reader at :54). The two usage-text sites for a missing if= or of= (operands.nim:316-321) render the same table text but stay UsageError (operand-parse errors are not Why). The 'Not supported' prose in help.nim (:72-77) stays hand-written and s18b's drift test is extended to the Feature rows. Modules: refusal.nim, operands.nim, admit.nim, spelling.nim, help.nim, tests/unit/t_operands.nim. Refusal text byte-identical (golden); a unit test asserts every Feature has an owner RFC id and a help line. Needs: s17b, s18b. Gate: tests/unit/t_operands.nim."

[[slice]]
id    = "s19a"
title = "String enums where a case maps members to words, part one: ObjectKind and Role"
state = "done"
gate  = "tests/unit/t_trace.nim"
body  = "ObjectKind (endpoint.nim:33 today, openinfo.nim after s33; the case is trace.probeLine, trace.nim:55-66) and Role (errors.nim:7; `roleName` at trace.nim:53 spells `src`/`dst`, plus `roleNoun: array[Role, string]` for prose) become string-valued enums. The `ok*` prefix on ObjectKind's members is renamed here, which closes the F50 remainder. A unit test asserts that `$member` equals the trace contract words. WinddError.$ is left alone. Modules: probetypes.nim, trace.nim, errors.nim, admit.nim, probe.nim, tests/unit/t_trace.nim. Output byte-identical. Needs: s5c, s11a2, s33. Gate: tests/unit/t_trace.nim."

[[slice]]
id    = "s19b"
title = "String enums where a case maps members to words, part two: IdSource and BusType"
state = "done"
gate  = "tests/unit/t_inventory_render.nim"
body  = "IdSource (identity.nim:8; sourceName :56) and BusType (inventory.nim:65; busName :138, 20 arms) become string-valued enums, with a unit test that `$member` equals the words the trace and the list output use. Modules: identity.nim, inventory.nim, tests/unit/t_inventory_render.nim. Output byte-identical; t_trace and t_inventory_render vectors unchanged. Needs: s8, s19a. Gate: tests/unit/t_inventory_render.nim."

[[slice]]
id    = "s20a"
title = "TraceEvent with a pure render in trace.nim and emit in tracewriter.nim; the parser lives in tests/support"
state = "done"
gate  = "tests/unit/t_trace.nim"
body  = "`TraceEvent` (arms prefixed `te*`: teProbe | teOpen | teXfer | teFlush) replaces the *Line procs (trace.nim:55-81) and their Tracer wrappers (:83-86). `render` (pure) is in trace.nim; `emit(sink, ev)` is in tracewriter.nim and takes a sink `proc(line: string) {.raises: [], gcsafe.}`; cli emits via render at its five sites (cli.nim:85, :161, :168, :199, :231). faults.nim's `faultTrace` (faults.nim:51-61) writes outside the Tracer today: it becomes a `teFault` arm, or the slice states why it stays the one exception. The parser is test-only, so it lives in tests/support (trace_parse.nim, new in this slice), not src. No `parse(render(e)) == e` claim (OpenInfo.identity renders lossy): the parser reads a line into a typed key/value record, and render is tested against the hand-written goldens in t_trace.nim, which stay the independent oracle. The RFC-0001 Trace kind list is checked against ObjectKind by a unit test, not a static. Modules: trace.nim, tracewriter.nim, cli.nim, tests/support/trace_parse.nim, tests/unit/t_trace.nim. WINDD_TRACE output byte-identical (s0c). Needs: s3c, s19a, s20b, s0c. Gate: tests/unit/t_trace.nim."

[[slice]]
id    = "s22a"
title = "units.nim: Unit replaces devdesc.isUnit, with toUnit returning Option[Unit]"
state = "done"
gate  = "tests/unit/t_units.nim"
body  = "New units.nim (in rules.list): `Unit` (a power of two, 512..64K) stores the BYTE VALUE and every use divides or takes mod by it, so a zero unit raises DivByZeroDefect (exit 6), loudly; there is no 'store a shift' alternative and no `requiresInit` on Unit (it would force every Geometry construction to change for a state the first test catches). `toUnit(uint32): Option[Unit]` replaces devdesc.isUnit (devdesc.nim:50) at its call sites (devquery.nim:84, :90, :96; win32file.nim:99; win32inventory.nim:125). Geometry.unit stays `int` in this slice (s22b retypes it). t_units carries the vector that pins the loud failure: a `Unit(0)` divisor raises DivByZeroDefect (the property table's red-when-removed row). Borrowed `<`, `==`, `min`, `max`, `div` and `mod` against int are probed first (fact s). Modules: units.nim, tests/unit/t_units.nim (new), devdesc.nim, devquery.nim, win32file.nim, win32inventory.nim, rules.list. Needs: s15, s11c3. Gate: tests/unit/t_units.nim."

[[slice]]
id    = "s22b"
title = "Geometry in one atomic sweep: Unit, Extent, a derived srcEnd, and TransferLimit"
state = "done"
gate  = "tests/unit/t_plan_edges.nim"
body  = "A declared atomic, mechanical sweep (it folds the old s25). `Geometry.unit: Unit` (endpoint.nim:42); `Geometry.length` becomes `Extent = bkBytes(int64) | bkOpen` (files and devices are known; nul is unbounded) replacing `Option[int64]` (endpoint.nim:41), the `length.isSome` test (plan.nim:208) and the `srcEnd` fallback (plan.nim:210-212), which is DELETED: srcEnd is derived from the Extent. `TransferLimit` replaces `maxTransfer = int.high` (endpoint.nim:43; the name avoids a clash with Cap) as a named unlimited-or-bytes type. exUnknown, AccessPattern, plan() refusing skip/seek on a sequential endpoint, and optional progress totals MOVE to RFC-0006 s1 (named in its body). Every Geometry construction: nullendpoint.nim:17, win32device.nim:135, win32file.nim:347-348, tests/support/memendpoint.nim:29, tests/support/manualendpoint.nim:30, and the test literals. Every reader: cli.nim:110 and :200, plan.nim (many), engine.nim, endpoint.nim:116 and :120-121, nullendpoint.nim:27, trace.nim:74 (the open line's unit and maxxfer), win32file.nim:348, devdesc.nim:211-227, devquery.nim:105-114 (faults.nim reads no geometry), and the test files t_engine_aligned, t_engine_slots, t_overlapped_handle, t_devicecap, t_trace, t_plan_edges, t_identity, t_plan_needs, t_target_pin, t_stop_device, t_low2_win32 (re-grep at the start of the slice). Trace output byte-identical. Modules: endpoint.nim, plan.nim, cli.nim, engine.nim, nullendpoint.nim, win32device.nim, win32file.nim, devdesc.nim, devquery.nim, trace.nim, tests/support/memendpoint.nim, tests/support/manualendpoint.nim and the unit tests above. Lands before RFC-0006. Needs: s22a, s11c3, s19a. Gate: tests/unit/t_plan_edges.nim."

[[slice]]
id    = "s22c"
title = "Pos[S] through plan, engine, cli and the test literals, with the three cross-space bridges"
state = "done"
gate  = "tests/unit/t_engine_aligned.nim"
body  = "A declared atomic, mechanical sweep. Phantom `Pos[R: static Role]` (the one two-valued `Role = rSrc | rDst`, defined in the pure leaf role.nim; there is no separate Space enum), `Pos + int64 -> Pos`, `Pos - Pos -> int64` (same space only), no Len type. The three cross-space operations in plan are named functions: `skew(a: Pos[rSrc], b: Pos[rDst])` (the shift test at plan.nim:177), `rebase` (the source window start from the target position, plan.nim:80) and `overlapsAhead` (the same-file overlap test, plan.nim:202). Enforcement is at the one place the sides meet: typed issuers in the engine (`issueRead(src, io, off: Pos[rSrc], ...)`; the merge read on the target takes Pos[rDst]) convert to the untyped method call (engine.nim:149 and :171 pass t.srcOff today), so `src.start(io, ioRead, t.dst.off, ...)` is a compile error. This REVERSES round 1's untagged choice, on evidence: distinct read/write windows do not stop that call. No ReadWindow/WriteWindow types. Spike rule: if the plan needs more than these three bridges, fall back to untagged Pos and strike the property-table row. Red-when-removed row: `Pos[rSrc]` where `Pos[rDst]` is wanted is rejected. Note for 0004: verify plans re-read the target as a source, so its positions are rSrc in the verify plan. Explicit `$` keeps trace output unchanged. Modules: plan.nim, engine.nim, cli.nim, tests/unit/t_plan_edges.nim, tests/unit/t_engine_aligned.nim, tests/unit/t_compose.nim, tests/support/memendpoint.nim (literals). Probe first: fact s. Needs: s22b. Gate: tests/unit/t_engine_aligned.nim."

[[slice]]
id    = "s23"
title = "Io.off and start retyped at the endpoint boundary, in one atomic sweep"
state = "done"
gate  = "tests/e2e/t_copy_aligned.nim"
body  = "A declared atomic, mechanical sweep. `Io.off` (endpoint.nim:71), `arm`'s `off` (endpoint.nim:139) and the `off` parameter of `start` (the base method at endpoint.nim:160; `startWin32Io` at win32io.nim:44-45, called from win32file.nim:289, win32io.nim:152-154 and faults.nim:117) become a space-erased `FileOff` (a byte offset into the endpoint's own object; the method is shared by both roles, so the tag is erased exactly here and only the engine's typed issuers (s22c) can construct one from a Pos[S]); the Observer's `dstOff` (engine.nim:33) becomes Pos[rDst]. The adapters that build an OVERLAPPED split the offset from FileOff (win32io.nim:52-53). Modules: faults.nim, nullendpoint.nim, win32io.nim, win32device.nim, win32file.nim, endpoint.nim, engine.nim, cli.nim (the Observer closure, cli.nim:209-213), tests/support/memendpoint.nim, tests/support/manualendpoint.nim and the unit tests that call start. Unchanged e2e; trace byte-identical. Needs: s22c, s12d. Gate: tests/e2e/t_copy_aligned.nim."

[[slice]]
id    = "s24"
title = "Plan variants: EofPolicy as a two-member enum and a staging-tagged Transfer"
state = "done"
gate  = "tests/unit/t_plan_edges.nim"
body  = "`EofPolicy = eofTruncate | eofKeep` (a two-member enum) replaces `notrunc: bool` (plan.nim:14 in PlanRequest, :47 in CopyPlan), and `truncateTo` (plan.nim:48, set at :213, consumed at engine.nim:128-129) is deleted: its value is always dstOff, which closes the F73 remainder. Transfer stays one type with `case staging: sDirect | sStaged`, targetReads present only in sStaged, replacing the `staged()` predicate over four fields (plan.nim:114-117; callers plan.nim:136 and :144, engine.nim:142); the strictCaseObjects guards in engine are planned in this slice. Enum prefixes: no new ek*/ev* clashes (use eof*, te* or pure enums). Modules: plan.nim, engine.nim, tests/unit/t_plan_edges.nim. Pure refactor under the plan unit tests: every vector and e2e vector passes unchanged. Probe first: fact h. Needs: s22c, s10. Gate: tests/unit/t_plan_edges.nim."

[[slice]]
id    = "s26"
title = "Operands: counts resolve to bytes in parse's epilogue, and Operands is a variant on action"
state = "done"
gate  = "tests/unit/t_operands.nim"
body  = "No Quantity type. skip, count and seek resolve to bytes in parse's epilogue (after the operand loop, operands.nim:316 onward, where skipB/countB/seekB are folded into the flag sets at :331-333), so the _bytes flags never exist after parse and `toPlanRequest` (operands.nim:354; the flag consumers are :357-359) becomes a field copy. Overflow of skip or seek is a refusal there, as today (`mulBytes` at operands.nim:338-341, called at :360-363); a count past any possible source keeps its documented clamp to maxByteOffset (operands.nim:365-368), because that is deliberate GNU behaviour and the goldens are byte-identical. `Operands` (operands.nim:27) already carries `action: Action` (:24); it becomes a variant on that field: aCopy carries the payload (including `CopyPolicy`, operands.nim:343-352); aHelp, aVersion and aList carry none. No distinct BlockSize. Note for 0003: bs=auto. Note for 0002: guards key on the device number read from the opened handle, never the spec. Modules: operands.nim, plan.nim (PlanRequest), cli.nim. Operand behaviour byte-identical. Needs: s18c, s22c, s3b1. Gate: tests/unit/t_operands.nim."

[[slice]]
id    = "s27a"
title = "Outcome as one value: bytesIn, bytesOut, ending = ended | stopped | failed(err); the flush stays in cli"
state = "done"
gate  = "tests/unit/t_errors_render.nim"
body  = "A declared mechanical sweep. `Outcome = {bytesIn, bytesOut, ending: ended | stopped | failed(err)}`; with s29b's Setback already carrying the stop, the remaining work is folding `error`, `stopped` and the early-end flag into `ending`. `flushFailed` stays OUTSIDE Outcome: the conv=fsync flush runs in cli after `copy` returns (cli.nim:221-234), so the engine cannot know it. `copyClass` (errors.nim:70-77) already takes `(copyErr, flushErr, earlyEnd)`; it is re-signed as `copyClass(ending, flushErr)` and its truth table is unchanged (3 beats 4; a flush failure is 3; the error wins over a flush failure). Commit 406d4df removed a stopped-flush test, but a stop does not skip the flush: cli flushes whatever the copy's status, so a stop and a flush failure can meet, and the answer is 3. Modules: outcome.nim, errors.nim, summary.nim, engine.nim, cli.nim, tests/unit/t_errors_render.nim. Needs: s11a2, s8, s22b, s29b. Gate: tests/unit/t_errors_render.nim."

[[slice]]
id    = "s27b"
title = "probe.filesystemObject: Option[bool] becomes an enum"
state = "done"
gate  = "tests/unit/t_errors_render.nim"
body  = "`probe.filesystemObject` (the proc at probe.nim:24; `FsObject = Result[Option[bool], WinddError]` at :22) returns `Result[FsKind, WinddError]` with `FsKind = file | directory | notFilesystem` in place of the inner `Option[bool]`. Modules: probe.nim. Behaviour unchanged. Needs: s11c3. Gate: tests/unit/t_errors_render.nim."

[[slice]]
id    = "s27c"
title = "PlanRequest.transferSize without the 0 sentinel"
state = "done"
gate  = "tests/unit/t_plan_edges.nim"
body  = "`PlanRequest.transferSize` (plan.nim:13, 0 means the default; the plan.nim:174 test) becomes an Option or a named type. Prefixed enum clashes (hk*, ek*) are NOT a mass rename: each clash is renamed in the slice that touches that enum (s3b2 removes Hint, s11a2 removes ErrorKind). Modules: plan.nim, operands.nim, cli.nim. Needs: s26, s24. Gate: tests/unit/t_plan_edges.nim."

[[slice]]
id    = "s28"
title = "Docs: the vendored-file exemption note and RFC-0004's Depends text"
state = "done"
gate  = "tests/unit/t_compile_rules.nim"
body  = "The CLAUDE.md convention line and the 'a new module is classified in the slice that creates it' rule landed in s1; this slice keeps the rest. src/vendor/README.md notes that results.nim is exempt from the per-module rules (the s1 completeness lint's exempt list names it); RFC-0004's Depends text (Observer is already widened by R1h3, engine.nim:33). The gate lints that every module in rules.list exists, that no module is still on s1's `pending` rule kind, that the exempt list matches the README, and that CLAUDE.md names the rules file. Modules: src/vendor/README.md, docs/rfc/0004-integrity.md, CLAUDE.md (conventions summary of the win32types split and 'check before .get' as review-only). Needs: every other slice. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "w1"
title = "Wiring audit: the full rules sweep has a runner in the repository"
state = "done"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Kind 6. WINDD_RULES_FULL=1 is set only by `dev.ps1 rules` (dev.ps1#L34-L41), and neither host.yml#L35 nor anything else in the repo invokes it, so 146 of 153 rows' proofs ran only because a session-local script did. Add a `dev.ps1 rules` step to host.yml after the container gate, and a lint that holds it there. Re-measure against the 345 s bound on the runner: local readings on one tree were 300.7 s and 335.8 s, and two runs timed out, so this bound fails on load and w1 settles it from what it guards. Definition of done item 1 names the sha the sweep ran at."

[[slice]]
id    = "w2"
title = "Wiring audit: a canary proves the push lines bind in the shipped build"
state = "done"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Kind 3. Definition of done item 6 and the rule table name `dev.ps1 build` on a canary worktree; no script or test does it. The windd.nim-root jobs (tests/unit/t_compile_rules.nim#L1937-L1950) cover warning and strict rows only, never raises, tags or func. Add a generateJob (`nim c --compileOnly`) rooted at windd.nim, on a tree carrying a raising proc called from a pure module, which must be refused."

[[slice]]
id    = "w3"
title = "Wiring audit: a failed open-time probe is an open failure, exit 2"
state = "done"
gate  = "tests/e2e/t_errors.nim"
body  = "Kind 2. issueProbe builds opRead or opWrite (src/windd/win32file.nim#L268-L271). openSteps rewrites the op to opOpen only under direct (#L395-L397); the non-fallback arm returns it unchanged (#L390-L391), so failureClass (src/windd/errors.nim#L158) answers ecCopy: exit 3, 'reading source at offset 0', for a copy that never started. Confirmed by reading; RED proves it with a source locked at offset 0, expecting exit 2 (the t_errors lock sits at 2T, so nothing reaches this). Lift inside issueProbe, for read and write probes alike."

[[slice]]
id    = "w4"
title = "Wiring audit: the list elevation hint reaches refusing disks and interfaces"
state = "done"
gate  = "tests/unit/t_inventory_render.nim"
body  = "Kind 2. mapRefused appends the hint (src/windd/win32inventory.nim#L346); describeDisk (#L84) and the interface row (#L173) do not. Thread `elevated` through both. Same module: `replyTruncatedMsg` (src/windd/errors.nim#L86) replaces the three hand spellings (win32inventory.nim#L95, #L111, #L200)."

[[slice]]
id    = "w5"
title = "Wiring audit: diskExtents' two-call path and the fallback's failures run through injected replies"
state = "done"
gate  = "tests/unit/t_inventory_render.nim"
body  = "Replaces issue #1's two-VHD host vector, which cannot exist: `convert dynamic` is refused on a file-backed VHD on Windows 11 26100 (Mount-DiskImage and diskpart attach, fixed and expandable, MBR and GPT) and on the windows-2025 runner (Mount-DiskImage), 'The operation is not supported by the object'. The script is at 0b2bde5, reverted by the next commit. Split diskExtents (src/windd/win32inventory.nim#L188) over an injected call, so ERROR_MORE_DATA then the sized reply, an implausible count and a count that keeps changing are vectors; give dosDeviceTarget's failure arm and the partition-table failures the same injection; pin error 21's unmapped text in a golden. The real two-call path stays unproven on a real span, stated in RFC-0001 Listing."

[[slice]]
id    = "w6"
title = "Wiring audit: a Cause is resolved once, and Win32 results carry it"
state = "done"
gate  = "tests/unit/t_errors_render.nim"
body  = "Kinds 5 and 7, against the RFC's 'resolved once, at the funnel'. OpenOutcome and Verdict carry Cause instead of failedCode then a second FormatMessage (src/windd/win32file.nim#L208, #L168). fullPath returns a Cause and wInvalidPath renders its text, a stated golden change (src/windd/wide.nim#L67-L77, src/windd/refusal.nim#L135). ioctl and callBytes return Answer[Result[int, Cause]], dropping the opOpen and rSrc stamp list never reads (src/windd/devquery.nim#L27). The storage hook takes a Cause. Fixed-struct queries refuse STATUS_BUFFER_OVERFLOW."

[[slice]]
id    = "w7"
title = "Wiring audit: the set side, hand-laid headers and the device and probe opens use the same vocabulary"
state = "done"
gate  = "tests/unit/t_devicecap.nim"
body  = "Kind 2. setInfoEx[T] beside getInfoEx, through src/windd/win32file.nim#L289 and #L448. sdkLayout rows and layout.read for SYSTEM_INFO (src/windd/devquery.nim#L146-L149), the setup-API structs (src/windd/win32inventory.nim#L146-L170) and FILE_NAME_INFORMATION (src/windd/probe.nim#L33, src/windd/win32handle.nim#L137). devicePlan and probePlan beside sourcePlan (src/windd/openplan.nim#L102), read by src/windd/win32device.nim#L81-L83 and src/windd/probe.nim#L66-L68."

[[slice]]
id    = "w8"
title = "Wiring audit: Unit reaches past the plan boundary"
state = "done"
gate  = "tests/unit/t_units.nim"
body  = "Kind 2. CopyPlan.unit and roundUp, floorTo, ceilTo take Unit (src/windd/plan.nim#L65, #L72-L74, src/windd/engine.nim#L77). Inventory holds Option[Unit] and TransferLimit, with absent rendering the dash (src/windd/win32inventory.nim#L119, #L127, src/windd/inventory.nim#L113)."

[[slice]]
id    = "w9"
title = "Wiring audit: one text for each fact"
state = "done"
gate  = "tests/unit/t_operands.nim"
body  = "Kinds 1, 2 and 3. featureWords reads the topic row (src/windd/refusal.nim#L127 against #L74). --transfer-size's row stops claiming a multiple of the sector size (src/windd/operands.nim#L320 against #L473-L477, RFC-0001 rounds up). One const per environment variable, read by help and by the reader (src/windd/help.nim#L35-L37, src/windd/tracewriter.nim#L40, src/windd/cli.nim#L194, src/windd/progress.nim#L35). skipGiven's comment says what it stores (src/windd/operands.nim#L93, #L562). rfcTraceKinds covers the open lines' kind and evidence (tests/unit/t_trace.nim#L109-L125). Each text change is stated."

[[slice]]
id    = "w10"
title = "Wiring audit: the recorded end-to-end gaps"
state = "done"
gate  = "tests/e2e/t_errors.nim"
body  = "Stop plus flush failure through cli (seam marker, answers 3). Identity unreadable at the plan and buffered reopen through the seam exe. Trace values quoted so a space in endpoint= parses (amends RFC-0001's Trace contract and tests/support/trace_parse.nim). A lint holds engine.nim as the only caller of the issuers. The NT-denial hint through win32device has no producer on a host; say so at hintedOnDevice's vector and in the RFC table."

[[slice]]
id    = "w11"
title = "Wiring audit: the lints cover what the rule table claims"
state = "done"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Kind 2. func rows for openplan, inventory, trace, help, progress, and a lint refusing a top-level var in a poisoned module, since tags: [] does not refuse a global write. forbiddenFlagProblems refuses any .cfg or .nims but nim.cfg (tests/unit/t_compile_rules.nim#L1798-L1802, copyTree at #L1152-L1157). checkLines holds --exceptions:goto. The unit root runs unit flags (#L1939-L1948 against tools/container.ps1#L107)."

[[slice]]
id    = "w12"
title = "Wiring audit: documents match the code, and later RFCs own their hooks"
state = "done"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Kind 7. Rule table: six 'rules.list' cells say t_compile_rules block; the exit-6 row says seam exe; handleCtrl's lines. C1 states that wNoLength, wCannotRead, wCannotWrite and wNoTargetRead are reachable only through test endpoints until RFC-0006. The contract section records s16's help change. help.nim#L64-L65 names t_operands. Slices in later RFCs retire their rows: fDeviceTarget (0002), fStdin, fStdout, fPipe and cvSparse (0006), and exit 5's ExitClass arm, exitDoc row and verify trace arm (0004)."

[[slice]]
id    = "w13"
title = "Wiring re-audit: every routine of a pure module is a func or named exempt"
state = "done"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Kind 2, on the load-bearing property. Rule table row 2 (#L693) says a pure module has no side effect, but funcProblems (tests/unit/t_compile_rules.nim#L663-L670, applied at #L2044-L2047) holds only the names a func: row lists, and nothing requires a routine to be listed. Unlisted body-bearing routines called only from impure modules, so an echo in them compiles in every build: plan.nim#L91 at, #L181 compose, devdesc.nim#L281 readExtents, #L312 readLayout, #L326 readDosTarget; also help.nim#L68 buildHelp, win32types.nim#L392 waitable and the borrows at wincodes.nim#L16-L18 and win32types.nim#L234-L236. Add a lint over every poison module requiring each top-level proc or iterator to be in its func: row or in a named exempt list with its reason (buildHelp reads module lets; a func cannot call an injected proc parameter), proven by a vector and a mutated real source. Convert and list the rest. Row 2's red-when-removed cell names the global-variable lint and the new one beside rules.list."

[[slice]]
id    = "w14"
title = "Wiring re-audit: the source lints walk every shipped source, and a classified module has a raises row"
state = "done"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Kind 2. nim.cfg#L13-L15 says no check is turned off outside a named kernel, but checksOffProblems' real-tree walk (tests/unit/t_compile_rules.nim#L1951-L1956) and the fileOffEscapes walk (#L1924) cover src/windd only; src/windd.nim and src/vendor/results.nim, whose generics every module instantiates, are never scanned. Walk src. completenessProblems (#L471-L483) accepts a module with any row, so a new module carrying only a warning row ships without raises: []; require a raises row for every classified module, proven by a vector."

[[slice]]
id    = "w15"
title = "Wiring re-audit: Nt wrappers return NtStatus, and every open hook carries a Cause"
state = "done"
gate  = "tests/unit/t_wincodes.nim"
body  = "Kind 2. NtStatus (src/windd/wincodes.nim#L14) is lifted by hand from int32 at four sites: win32handle.nim#L83, #L88, win32inventory.nim#L224, #L234, because the wrappers at win32.nim#L209-L225 return int32; win32types imports wincodes (both pure) so the wrappers return NtStatus and a bare less-than-zero test stops compiling. OpenHooks' refuseOpen, refuseProbe and readback (src/windd/win32file.nim#L27, #L29, #L52) return uint32 with 0 as no failure, lifted at #L202, #L279, #L344-L345 with an rb != 0 sentinel at #L343, while w6 gave storage Result[void, Cause] (#L32-L33); give the three the same type, with faults.nim#L220-L238 producing Causes."

[[slice]]
id    = "w16"
title = "Wiring re-audit: Unit reaches the transfer bound and the probes, and the bound has one computation"
state = "done"
gate  = "tests/unit/t_devicecap.nim"
body  = "Kinds 1 and 2. adapterMaxTransfer's doc says it is the one place maxTransfer is computed (src/windd/devquery.nim#L157-L165), but the file open spells the DWORD bound again at src/windd/win32file.nim#L364; it calls deviceMaxTransfer (devdesc.nim#L353) with no adapter limits, or both read one dwordBound(unit). adapterMaxTransfer (devquery.nim#L157, #L188), deviceMaxTransfer and issueProbe, probeRead, probeWrite, probeUnbuffered (win32file.nim#L255, #L282, #L288, #L303) take unit: int, erased at win32device.nim#L118, win32inventory.nim#L127 and win32file.nim#L356; they take Unit, and the probe path erases it twice, for the transfer length passed to startWin32Io (win32file.nim#L273) and for the allocation (#L321). win32inventory.nim#L45 spells FILE_DEVICE_DISK again beside devdesc's table (devdesc.nim#L2-L3, #L33); an isDiskType beside isCdromType is read at win32inventory.nim#L181."

[[slice]]
id    = "w17"
title = "Wiring re-audit: a storage property query is typed by the property it asks"
state = "done"
gate  = "tests/unit/t_ioctl_call.nim"
body  = "Kind 2. Ioctl[I, O] (src/windd/win32types.nim#L287) binds a code to its reply, but IOCTL_STORAGE_QUERY_PROPERTY's reply depends on propertyId, a bare uint32 (win32types.nim#L303-L309, #L339; devquery.nim#L116, #L178), and the parser is picked at each caller (devquery.nim#L128-L130, #L163-L164, win32inventory.nim#L100-L101, #L121-L123), so a parser over the wrong property's reply compiles. A StorageProperty enum and a query generic over a static property returning that property's parsed reply; a t_compile_rules block proves a crossed pair is refused, with a control."

[[slice]]
id    = "w18"
title = "Wiring re-audit: one planned-RFC table, one remedy text, one progress default"
state = "done"
gate  = "tests/unit/t_operands.nim"
body  = "Kinds 1 and 3. RFC-0006's topic is 'streams' for fPipe (src/windd/refusal.nim#L78) and 'streams and images' for fStdin, fStdout (#L74-L75) and operands' planned row (src/windd/operands.nim#L238): one table of planned RFCs (id to topic) read by featureInfo and Support, and t_operands' repoRfc check (#L723-L733) then holds operands' rows too. help.nim#L58-L59 hand-writes the conv groups' RFC numbers and the drift test strips parentheses (tests/unit/t_operands.nim#L655-L658); compare them with the rows. The bs= remedy is spelled at errors.nim#L122-L123 and engine.nim#L58; one const. The progress default 1000 is a literal at progress.nim#L37, #L40 and help.nim#L37; one const. Each text change is stated in the contracts section and DoD item 3."

[[slice]]
id    = "w19"
title = "Wiring re-audit: the documents record what changed and where hooks live"
state = "done"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Kind 7. DoD item 3 (#L739-L742) and the Help and Refusals contract bullets omit s16 (help), w6 (refusal-spelling-invalid-path, error 206) and w9 (help --transfer-size, refusal-spelling-stdio), all visible in git log of tests/golden. RFC-0001 Listing's DiskInfo sketch (docs/rfc/0001-copy-engine.md#L930-L944) predates w8 (src/windd/inventory.nim#L83-L116). 0006's body (docs/rfc/0006-streams-and-images.md#L25) puts the - sentence in notSupportedText (it is help.nim#L88) and missingOperand in operands.nim (it is refusal.nim#L85-L88); 0002's fDeviceTarget retirement (docs/rfc/0002-device-writes.md#L53) omits help.nim#L83-L86, operands.nim#L293, admit.nim#L27-L32 and cli.nim#L123-L133. The Gating cell for F96 (#L626) still says partly landed; 0001-review.md#L375 still counts 6 deferred to 0007, all fixed."

[[slice]]
id    = "w20"
title = "Wiring re-audit 2: a pure module's top-level statements are held, and every exemption names a pure module"
state = "done"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Kind 7 and kind 2, on the load-bearing property. Rule table row 2 (#L742) says a pure module has no side effect, but its three holds see only routines: the push and func bind procs, routineProblems (tests/unit/t_compile_rules.nim#L716-L732) reads proc and iterator lines, and globalVarProblems (#L1168-L1176) reads var lines. A column-0 statement in a pure module (an `echo`, a bare call) runs at module init and compiles in every build; nothing refuses it. Add a lint over every poison module: each column-0 line is a declaration (import, include, export, type, const, let, proc, func, iterator, template, macro, when, a pragma line, or a continuation of one), proven by a vector and a mutated real source, applied beside routineProblems (#L2111-L2127). Row 2's cells name it. Also: the funcExempt stale-entry check (#L730-L732) runs inside the per-poison-row loop (#L2116-L2118), so an entry naming a module outside the pure set is never checked; assert every funcExempt module is a poison module. And routineProblems accepts `iterator ... {.noSideEffect.}` (#L727, used at src/windd/plan.nim#L149) on the assumption the compiler holds it; prove that with a rejected fixture (an iterator marked noSideEffect that echoes) in an existing block."

[[slice]]
id    = "w22"
title = "Rule row 2 is held by the compiler: a noSideEffect push replaces the func rows and the hand-written routine, global and top-level lints"
state = "done"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Kind 7, and a correction of w13 and w20: those slices approximated by source-text parsing what Nim holds itself. Probed 2026-11-03 in the container (Nim 2.2.10): `{.push noSideEffect.}` rejects with 'can have side effects' an effectful proc, iterator, method, nested proc, closure and a proc a template declares, and rejects reading or writing any global var or let ('accesses global state'), {.global.} and {.threadvar.}; an importc stays exempt (fact o); a proc-typed parameter needs a noSideEffect type, which the push gives devdesc's BytesCall and WideCall because they are declared under it. Pushed on all 21 pure modules, only help.nim's buildHelp (#L67) failed, on usageSynopsis (operands.nim#L343) and acceptedOperands (help.nim#L30). No Nim mechanism checks module top-level statements (push, strictFuncs and strictEffects all leave a top-level echo accepted). Do: every pure module's push line becomes `{.push raises: [], tags: [], noSideEffect.}` (the module set is the poison rows); usageSynopsis, acceptedOperands and helpText become const and buildHelp a func; drop the now-redundant {.noSideEffect.} on plan.nim#L149's iterator; add `{.experimental: \"strictFuncs\".}` to strict.inc (all pure modules pass it once help is const; it adds refusal of mutation through a ref or ptr a parameter reaches). rules.list: the func rows and their func: name lists go; each pure module gets an effect row whose mutation puts an effectful call in the first proc body (the shape of the raises and tags rows), plus one row whose mutation adds a global var and a routine reading it, expecting 'accesses global state'. t_compile_rules: delete funcProblems, routineProblems, funcExempt, exemptModuleProblems, topLevelProblems, globalVarProblems and their tests and vectors, and pushProblem's placement and pop parse (the mutations prove placement: a push after the first body leaves the mutant accepted), keeping an exact-token check that the push line is present; the iterators block from w20 goes too (the effect rows prove iterators through plan.nim). help.nim#L40-L52's hand-written insertion sort in exitTable, justified as sort being generic over effects, becomes std/algorithm sort (probed: a func may call it with a func comparator). Rule row 2's cells: every routine of a pure module (proc, func, iterator, method, nested, closure, template-expanded) is noSideEffect by the module push, so it calls no effectful routine and reads or writes no global; not seen: importc bodies (the win32 wall is the poison row), and module top-level statements, which no Nim feature checks: the only one left is win32types' let, and review holds the rest. Red when removed: rules.list. Update CLAUDE.md and the RFC convention text wherever they describe func rows or the removed lints."

[[slice]]
id    = "w23"
title = "Wiring re-audit 3: the transfer rounding lives in units and the plan reads it; help's three planned lines read one table"
state = "done"
gate  = "tests/unit/t_devicecap.nim"
body  = "Kind 2. boundedTo (src/windd/devdesc.nim#L372-L376) says it is the one rounding every transfer bound shares, but the plan's final transfer bound rounds by its own spelling: TransferLimit.clampedTo (src/windd/openinfo.nim#L131-L135, `t.bytes div u * int(u)`), read on every copy at src/windd/plan.nim#L222. Move the rounding into units.nim (both modules import units; openinfo and devdesc do not import each other), exported, and have devdesc and openinfo read it. Help's three planned-feature lines read two tables: the `-` line reads featureInfo[fStdin].rfc (src/windd/help.nim#L88), the other two the PlannedRfc literals (help.nim#L58-L62); spell all three through featureInfo. refusal.nim's featureInfo doc (src/windd/refusal.nim#L93-L95) still says help's prose is hand-written; correct it. t_operands' line-lost test (tests/unit/t_operands.nim#L761-L764) has no `-` case; add one."

[[slice]]
id    = "w21"
title = "Wiring re-audit 2: one bound function, and help's stream line reads the planned-RFC table"
state = "done"
gate  = "tests/unit/t_devicecap.nim"
body  = "Kind 2. w16 made dwordBound (src/windd/devdesc.nim#L372-L376) the one spelling of the DWORD bound, but deviceMaxTransfer (#L378-L390) repeats its rounding (`cap div unit * int64(unit)`) instead of calling it; the two agree only by test (tests/unit/t_devicecap.nim#L51). Give devdesc one func that bounds a cap to a multiple of the unit and have both read it. w18 made featureInfo's rfc the one spelling of a planned RFC, but help.nim#L87 still writes `(planned: RFC-0006)` by hand inside buildHelp's literal, and t_operands.nim#L733-L736 holds it with a second hand copy. Build that line from featureInfo[fStdin].rfc and build the test's expected lines from the table too. Also correct w16's body wording: the probe path erases Unit to int twice (src/windd/win32file.nim#L273 for the transfer length and #L321 for the allocation), not once."


[[audit]]
id = "wiring-1"
closes = "wiring"
verdict = "proven"
at = "619272a405c3995d0f3e99f9f1dc908384e1a42e"
owner = "corey"
date = 2026-11-04
reason = "Four wiring audits (2026-11-02 to 2026-11-04). Load-bearing property: the compiler enforces the base's rules. Every rule row is held by a pragma, type or mutation the gate runs: tools/certify.ps1 runs dev.ps1 test tests and the full sweep (dev.ps1 rules, 185 rows, certified at 619272a). Rule row 2 is the noSideEffect push on all 21 pure modules (w22), and module top-level statements are stated as review's. w1-w23 closed the gaps the audits found; the fourth audit found only wording, fixed at 619272a."

[[audit]]
id = "review-1"
closes = "review"
verdict = "pending"
at = "619272a405c3995d0f3e99f9f1dc908384e1a42e"
owner = "corey"
date = 2026-11-04
reason = "RFC-0007's slices s0a-s33 and w1-w23 landed and wiring is proven at 619272a; first review of the surface 9945ae2..619272a."
ledger = "0007-review"

[[audit]]
id = "review-2"
closes = "review"
verdict = "floor"
at = "6120360259592a447231e888715de8dce5b604ed"
owner = "corey"
date = 2026-11-04
reason = "round 4, 0 C/H/M at 6120360 (certified, full sweep 192/192)"
ledger = "0007-review"
+++

# RFC-0007 — Base hardening: make the compiler enforce the base's rules before device writes land

**Depends on:** RFC-0001, past its review floor (see Gating). **Blocks:**
RFC-0002 as a whole, and RFC-0003 to 0006, each of which benefits from slices
here (their `blocked_by` names 0007).

## Summary

RFC-0001 built a correct base. Its rules, though, are held by convention:
modules that claim to be pure import Win32, an uncaught Defect in the shipped
exe exits 1, the refusal code, and nothing pins the runtime checks that make
one fire, a `Handle` is one `pointer` for five kinds of kernel object, an
error code is a bare `uint32` that is sometimes an NTSTATUS (finding F31),
and the same fact (a flag name, an exit code, a trace kind, a "planned"
RFC) is spelled in two or three places. This RFC moves those rules into the
type system and the build, in small slices, with no change to what the tool
prints except where a slice says so.

It adds no feature. It is the last RFC that may reshape the base cheaply:
after 0002 the base carries destructive writes, and each of 0003-0006 builds
on the vocabulary fixed here. Architecture review round 3 re-based this RFC
on the tree as it stands after the RFC-0001 code review, so every citation
and slice body below describes that tree.

## Gating

This RFC starts after the RFC-0001 review reaches its floor. The corpus has
no way to express "review round N cleared" as a `blocked_by` target (only
document ids), so the fence says `blocked_by = ["0001"]` and the floor is
stated here: the 0001 review ledger (`docs/rfc/0001-review.md`) has no open
finding above its floor. That floor includes R1h1-R1h3 (the overlapped-capable
`Io` reshape, finding F2), which have landed: they are the base of this RFC,
not part of it, and no slice waits on them. What they left in the tree, which
this RFC cites by file and line:

- `endpoint.nim`: `Waitable` (:55), `Started` (:59), `IoState` (:63), the
  `Io` record (:68, with `wake` at :76), the `baseMethods` template (:130)
  and the methods `newIo` (:155, returning a Result), `start` (:160), `poll`
  (:168), `finish` (:173), `cancel` (:176), `setEof` (:179) and `flush`
  (:183), all `{.base, raises: [], gcsafe.}`.
- `win32io.nim`: `waitAny` over the records' wakes (:102) and the
  event-owning `OsHandle` (:19-30).
- `engine.nim`: the `Observer` closure type
  `(dstOff: int64; payload: openArray[byte]) {.closure, raises: [], gcsafe.}`
  (:33); the slots are created once, and the transfer loop runs in a
  `try ... finally` (:135, :201) so the drain happens on every exit.
- `interrupt.nim`: `stopSignal()` (:48-53) over the module's stop event,
  `initInterrupt` (:109-126) and `installInterruptFor` (:128-143), and the
  duplicated main-thread handle `mainThread` (:34).

The RFC-0001 review ledger (`docs/rfc/0001-review.md`) carried findings into
this RFC. Each is owned by a slice here, and the owning slice closes it in the
ledger when it lands; where the ledger names s3c or s12b as the owner, this
table corrects it:

| Finding | Owning slice |
|---|---|
| F31 (an NTSTATUS rendered as a Win32 code) | s11a1 |
| F50 (names: `ok*` prefix; `hint`) | s19a (`ok*`), s3b2 (`hint`) |
| F73 (Io state; endpoint.nim split; `truncateTo`) | s24 (`truncateTo`), s33 |
| F83 (interrupt globals) | s30a |
| F84 (`awaitRead` fallback) | s29a |
| F85 (`Waitable` out of endpoint; stop's import) | s12a, s29a |
| F86 (`bufferedWhy` text) | none: the text is pinned by the goldens and stays |
| F95 (one stop-aware wait, one stop-to-error conversion) | s29a, s29b |
| F96 (the open decision table out of `openHandle`) | s31 (landed: closed in docs/rfc/0001-review.md) |
| F97 (cancellable region and shield not process globals; shield pinned) | s30a, s30b |
| F98 (`Endpoint.facts` private; decorator contract typed) | s32 |
| F99 (`targetPin`'s `raiseAssert`) | s31 |
| F100 (stop encoding unified) | s29b, s27a |

The /zero-tech-debt hand-off that `WAIT_OBJECT_0` is declared and unused is
stale: win32io.nim:117 and win32handle.nim:46-52 use it.
The goldens (s0a, s0c) and the bench baseline (s0b) are taken from the exe
built at 0007's first commit, which already contains all of this.

## Blocking

0002 is blocked by this RFC as a whole (its `blocked_by` carries `0007`), not
by a floor. The tables map each later RFC's slices to the 0007 slices they
need, so a floor could be cut later if 0007 stalls. Slice ids are the fence's.

| 0002 slice | Needs from 0007 |
|---|---|
| s1 (image onto a mounted VHD; lock, dismount) | s2b (exit 6, cleanup), s12a-d (handle kinds), s14c (`Ioctl[I, O]` with a void-output form), s11a1-c3 (`Cause`, `Win32Code`), s29a and s30a (one stop-aware wait; the cancellable region as a value the lock-and-dismount code can hold; `shielded`, whose `quiet` signal is what the post-stop flush, update and unlock ioctls run on) |
| s2 (guards) | s17a-b (`Why` as values), s11b (`Win32Code`), s22a-c (`Unit`, `Extent`, `Pos[S]` for size checks) |
| s3 (confirmation; --yes) | s18a-b (`Switch` table rows), s16 (`Feature` as a `Why` arm), s12c (the std handles as typed owners, for the prompt) |
| s4 (volume targets) | s3b1 (`EndpointSpec` with `esVolume`), s14c |
| s5 (lock contention) | s11a1-c3, s12a-d, s29a, s30a |

`Ioctl[I, O]` ships in s14c with both type parameters: the input type is not
deferred, because a consumer already passes input (`queryProperty`,
devquery.nim:63-67, sends a `StoragePropertyQuery` to
IOCTL_STORAGE_QUERY_PROPERTY). The calls that pass nil, 0 use `I = void`.
0002's FSCTL_LOCK_VOLUME, FSCTL_DISMOUNT_VOLUME and
IOCTL_DISK_UPDATE_PROPERTIES are `Ioctl[void, void]`;
IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS reuses the bytes path that
`diskExtents` (win32inventory.nim:186-214) already walks.

| 0003 slice | Needs from 0007 |
|---|---|
| s0 (measurement spike) | nothing |
| s1 (overlapped ring) | s22c (`Pos[S]` through the engine), s23 (`Io.off` and `start` retyped), s12a (`EventHandle` per buffer) |

| 0004 slice | Needs from 0007 |
|---|---|
| s1 (inline hashing) | s2b (the hot-kernel rule for checks; the payload `Observer` is already in the tree, engine.nim:33) |
| s2 (verify; exit 5) | s21 (`ExitClass` row and generated help), s2b (exit 6 beside it), s22c (the verify plan re-reads the target as a source: its positions are `rSrc`) |

| 0005 slice | Needs from 0007 |
|---|---|
| s1 (fault seam; noerror, sync) | s11a1 (`Cause`), s11b (`Win32Code` for the read-error classify) |

| 0006 slice | Needs from 0007 |
|---|---|
| s1 (stdin and stdout) | s22b (`Extent`, where `exUnknown` is added), s18a (operand rows), s16 (`Feature` rows for `-`) |

0003-0006 gain `0007` in their `blocked_by` in the same commit as this
revision; each later RFC benefits from named slices (see Motivation).

## Load-bearing property

**The compiler, not convention, enforces the base's rules.** Which build
enforces which rule is stated here, so nothing is claimed that only a test
checks. The last column names what turns red when the rule is removed: a
`rules.list` row (a mutation of a copy of the real source that `nim check`
must reject), a named `t_compile_rules` block (a rejected tree of its own,
with a control that compiles), a named test, or review where no machine check exists.

| Rule | Slice | Enforced by | Red when removed |
|---|---|---|---|
| A raising proc in a `raises: []` module is rejected | s1, s5, s6 | Every build: release exe, seam exe and unit builds, because the push is in the source | rules.list |
| A pure module has no side effect | s1, s7, s8, w22 | Every build: `{.push raises: [], tags: [], noSideEffect.}` on the module (the push is held to the module's end by the appended mutant the push must refuse, exactly one push line, no `{.pop.}` closing it; a routine above the push is outside it, and review holds that), so every routine of it below the push (proc, func, iterator, method, nested, closure, template-expanded) calls no effectful routine and reads or writes no global; `strictFuncs` (strict.inc) adds refusal of mutation through a ref or ptr a parameter reaches. Not seen: importc bodies (the compiler exempts them, fact o; the win32 wall is the next row's), and module top-level statements, which no Nim feature checks: the only one left is win32types' `let`, and review holds the rest | rules.list (the `effect` and `strict` rows on every pure module; one `global` row, plan.nim, proves the compiler refuses a global read under the same push, which the push check applies to each) |
| A pure module does not reach win32 | s4 | Second layer, `nim check -d:winddPure` from `t_compile_rules` (test/CI only); the first layer is the row above | rules.list |
| A handle of the wrong kind (`closeHandle` on a `FindHandle`; an event passed as a file) | s12a-d | Every build (types) | `t_compile_rules` blocks `copier`, `releaser`, `kinds`, `ownedKinds` |
| `getInfoEx` on a type with no registered info class | s13b | Every build (a one-line static error with a custom message) | `t_compile_rules` blocks `infoClasses`, `noClass` |
| A storage property query read as another property's reply, or asked by a bare number | w17 | Every build (the query is generic over a static `StorageProperty` and returns that property's parsed reply) | `t_compile_rules` block `storageProperty` |
| A source-space position used as a target-space position | s22c | Every build (a position names its end with the one `Role`, which an endpoint also carries; `Pos[rSrc]` and `Pos[rDst]` are different types; the typed issuers in endpoint.nim are the only place the sides meet, and each takes an `Ended[R]` (an object with a private field and `requiresInit`, so only endpoint.nim can make one: minted once by `asEnd` where the open hands the endpoint over, which checks the endpoint's own role there, a Defect at the mint pinned by `t_issue_end`) with the `Pos[R]` of the same end, so an endpoint of the other end at an issuer is a compile error too) | `t_compile_rules` blocks `posSpaces` and `endSpaces` |
| A transfer started at an offset and kind the caller names: an `Xfer` built, declared or passed as a number outside endpoint.nim | s23 | Every build (`Xfer` is `requiresInit` with private fields and no exported constructor; `start` takes one, and only the issuers and `probeXfer` make one). Held residue: `default(Xfer)` compiles on Nim 2.2.10 (probed: `requiresInit` refuses `var x: Xfer` and `Xfer(...)` but not `default`), and so does `cast[Xfer]`, a zero request (a read of length 0 at offset 0, no buffer) that `cast` and `privateAccess` also reach; those are review's, as for any type. That the engine alone calls the issuers is not held: an issuer takes a typed `Pos`, which is what a caller must have | `t_compile_rules` block `xferSeam` (with a control that opens the type) |
| A check switched off in src (`checks`, `boundChecks`, `overflowChecks`, `rangeChecks`, `objChecks`, `fieldChecks`, `infChecks`, `nanChecks` with `off`) | s2b | An exact list of those switch names over the pragma text (lower case, no spaces or `_`, `=` as `:`); no compiler form holds it, because `compileOption` sees the state where it is written and a `push` further down a file is invisible to it | `t_compile_rules` test "a check turned off in a module fails, in any spelling" |
| An operand enum member with no table row | s18a | Every build (exhaustive `case` and enum-indexed array) | `t_compile_rules` block `tables` |
| An `ExitClass` member with no `exitCode` arm or `exitDoc` row | s21 | Every build (exhaustive `case` and enum-indexed array) | `t_compile_rules` block `exitClass` |
| A `Why` arm with no `render` arm | s17b | Every build (exhaustive `case`) | `t_compile_rules` block `whyArms` |
| `Progress` default-constructed (zero interval) | s9 | Every build (`requiresInit`; the row has a positive control so a typo cannot pass) | rules.list |
| A zero `Unit` | s22a | Every build, at run time: `Unit` divides by its stored byte value, so zero is a `DivByZeroDefect` (exit 6), loud, not a masked 0 | `t_units`: the `Unit(0)` divisor vector raises `DivByZeroDefect` |
| Warnings that matter are errors on src/windd (one row per enabled warning) | s10 | Every build of src/windd | rules.list |
| A Defect exits 6 with a message and no stack | s2b | Seam exe only, by e2e (runtime, test only): the release exe has no seam to provoke a Defect, so its test asks for the help line | `t_internal_error` |
| Runtime checks stay on in the exe | s2b | nim.cfg applies to the release exe, the seam exe and the unit builds; a lint asserts the lines are not in any `@if`, and a build with `--overflowChecks:off` turns the e2e red | `t_internal_error` |
| The rule set is real: removing a rule turns a gate red | s1 | `t_compile_rules` mutates copies of the real modules (test/CI only) | `t_compile_rules` itself, and its shipped-build canary (w2, 2026-11-02: the `shipped` block, `generateJob` rooted at `windd.nim`, in the gate on every run, not `dev.ps1 build` on a worktree) |
| A decorator forwards every base method | s32 | By construction in every build: each base method's default forwards to `inner`, so an omitted override forwards. That a new base method's default carries the forward is review | `t_faultmethods`' behavioural vectors (a decorator with no overrides) |
| The target-open decision is a pure table | s31, s14a | Every build once s14a moves `openplan`'s imports and adds its tags row (`raises: []` from s6c) | `t_open_plan` (the unit vectors), rules.list (the tags row) |
| The non-cancellable shield covers the region it names | s30b | **Test only.** A hook inside the write probe asserts `shielded > 0` on a hand-built signal | `t_probe_shield` |
| The handler thread is Defect-free by construction | s2b | **Not machine-enforced (review).** No indexing, no allocation, no `.get` in `handleCtrl` (interrupt.nim:81-121) | review |
| "Check before `.get`" | s6a | **Not machine-enforced (review).** `.get` on an err is a Defect and exits 6 | review |

Not in the table, on purpose: the `offsetOf` asserts of s14d are static
checks beside the `sizeof` asserts, not a gated rule.

Test/CI only: the `-d:winddPure` layer, the mutation proofs, the exit-6 e2e
and the shield. The two review rows have no machine check. Everything else is the compiler on the build that ships.

The slice that produces the property first is **s1**: `{.push raises: [],
tags: [].}` on plan, admit and operands, a single module list with a fixed row
grammar, and a proof that mutates copies of the real sources and requires
`nim check` to reject them. Everything later widens the set of rules and
modules the compiler holds.

## Definition of done

The RFC is done when all of the following hold, from a worktree at the
certified sha (gates never run in the live checkout):

1. `t_compile_rules`'s full mutation sweep passes: for every row in
   `rules.list`, the mutation applied to a copy of the real source turns the
   gate red, the unmutated copy passes, and the completeness lint holds.
   The sha the sweep ran at is the one `tools/certify.ps1` printed.
2. The seam exe proves exit 6 on a real `IndexDefect` deep in the engine
   (through at least two `raises: []` frames), and a build-flag equivalence
   lint proves the release and seam exes differ only by `-d:winddNobufSeam`
   (a text match on `tools/container.ps1`: one `Build` function, called with
   no extra flag and with that one) and that nothing in `tools/container.ps1`,
   `dev.ps1` or `nim.cfg` sets `-d:danger`, `--checks:off` or `--panics:on`.
   What nim ran with is shown by the compiler: `t_compile_rules` compiles a
   canary under the exported `WINDD_BUILD_FLAGS` and `nim.cfg`, whose `static`
   block asserts every runtime check on, no `panics`, no `danger`, `release`.
3. The help, refusal, trace and summary goldens from s0a and s0c are
   byte-identical (trace by decoded fields with the masked fields named in
   s0c), except the deliberate changes the slices state: the exit-6 help line,
   s11c2's unmapped row, s11a1's NTSTATUS text and hint, s16's help sentence
   for pipes and character devices, w6's invalid-path refusal text (error 206),
   w9's `--transfer-size` help row and `-` refusal topic, and w18's pipe
   refusal topic and exit-table bs= remedy. Two goldens are additions and not
   changes: s11a1's `error-*` vectors and w5's `list-unmapped-not-ready`.
4. The bench (`bench/checks.ps1`) re-run at the certified sha is within the s2b
   bound of the s0b baseline (baseline and bound recorded here).
   Baseline (s0b): median 1,707 Mcycles of process CPU (QueryProcessCycleTime,
   user plus kernel), N = 15, 25,165,824 iterations (a 12 GiB cached file to
   nul at bs=512, one pinned core, a run about 3 s), (max-min)/median 10.4%,
   IQR/median 1.8%. Three further invocations gave medians 1,679, 1,677 and
   1,706 Mcycles with IQR/median 4.1%, 2.2% and 1.6%: invocation medians agree
   within 2%, and a single invocation resolves roughly 2 to 4%. The exe is the
   code of s0a's commit 9945ae2: measured from the HEAD build `0.0.0-211-g61cedf1`,
   whose `src`, `Dockerfile`, `nim.cfg`, `tools` and `dev.ps1` are unchanged from
   9945ae2 (`git diff` empty). Unpinned runs of the same exe read lower by
   unrelated drift and spread up to 37% IQR, so s2b must compare its two builds
   back to back in one session. The bound is s2b's to record; it must exceed the
   spread above, not be fitted to a reading.
   Delta (s2b, one tree, shipped against every check line off on the command line,
   `bench/build_unchecked.nim`; 6 alternating invocations each, N = 15): 1,864
   against 1,865 Mcycles, -0.06%, under the 2% rule and under what the bench can
   resolve, so no kernel takes a local push. Invocation medians spanned 0.71% and
   1.07%. The two exes differ (557,568 and 506,880 bytes), so the override took.
   The absolute baseline does not reproduce across sessions: that session read 9%
   above 1,707, and the same exe read 1,864 and then 1,759 an hour apart. This
   tree against 9945ae2 in one session (4 alternating invocations each) was 1,759
   against 1,775, -0.86%: drift, not code. So this item is run that way, and not
   against the number: `bench/checks.ps1 -Against <worktree at 9945ae2>\bin\windd.exe
   -OtherTree`, at least 5 rounds. Bound: the certified sha's median of medians is
   at most 5% above 9945ae2's. That exceeds the spread above (a single invocation's
   IQR/median to 4.2%) and the widest span of invocation medians seen in one
   session (4.98%); the readings it is checked against were -0.06% and -0.86%.
   No gate holds this item: `tools/certify.ps1` and `dev.ps1` do not run the
   bench (it needs the host and a quiet machine), so it is run by hand at close-out.
   It was run on 2026-11-04 at 641dc08: delta 4.09%, PASS.
5. The full container gate (`dev.ps1 test`, every test file, from a
   worktree at the certified sha) is green, and `host.yml` is dispatched
   green at that sha, after the interim dispatches named in Testing.
6. s1's canary holds: the shipped-build block of `t_compile_rules` (w2, 2026-11-02; it replaces a `dev.ps1 build` on a canary worktree, which no script ran) refuses a raise, a tag and a side effect in a pure module the exe calls, rooted at `src/windd.nim` with the release flags, compiles the unmutated tree, and compiles the same three mutants once `errors.nim`'s pushes are stripped (the rule-removed control).
7. Every finding in the Gating table is closed in `docs/rfc/0001-review.md`
   by the slice that owns it.
8. `/wiring-audit` then flips `wiring`.

## Motivation: why before 0002

Each later RFC names where it benefits:

- **0002 (device writes).** The guard engine (its s2) is pure and
  unit-tested exhaustively; it needs refusal reasons as values (s17) and
  Win32 codes that cannot be mixed up (s11). Lock and dismount add a new
  family of handles (volumes, find handles, device-info sets) that must not
  be closed with the wrong call (s12). Its IOCTL volume work uses
  `Ioctl[I, O]` (s14c), whose input type is already there. Its
  cleanup on interrupt depends on
  `--panics:off` and an internal-error exit that still calls
  `interruptDone()` (s2b): a bounds Defect in a destructive tool must not
  skip the unlock. Volume targets (its s4) need `EndpointSpec` (s3b1).
  Guards must key on the device number read from the opened handle, never
  the spec. Note for 0002: unlock and dismount cleanup must live in a
  `finally` or a `defer`, never straight-line code after the copy and never in
  a destructor alone: a Defect through `raises: []` frames skips their
  destructors (fact l).
- **0003 (throughput).** The ring of in-flight `Io` records does offset
  arithmetic on source and target positions concurrently; `Pos[S]` (s22c)
  and the retyped `Io.off` (s23) make a mixed-space offset a compile error.
  `Unit` stops a zero unit reaching a div/mod in the hot path unnoticed
  (s22a: it is a loud Defect). Note: `bs=auto` interacts with s26.
- **0004 (integrity).** Exit 5 enters a contiguous `ExitClass` whose help is
  generated (s2b, s21); the Digest variant stays deferred to 0004. Trace
  gains a `TraceEvent` (s20a) rather than a fifth hand-written line.
- **0005 (rescue).** A `classify` on read-error codes needs `Win32Code`
  (s11b); the parametric fault sites and their table are 0005's (it has the
  consumer); the `runs: seq[Run]` plan stays deferred.
- **0006 (streams, images).** Unknown-length streams need `Extent.exUnknown`
  and `AccessPattern`, which move to 0006 s1 because no producer exists
  today; `-` and the stream features are `Feature` rows (s16), not new
  hand-written strings.

## Global verdicts

Decided by the owner; recorded here with their reasons so a reviewer does
not reopen them.

**Kept.**

- **`method` dispatch for endpoints.** The choice of endpoint is a runtime
  one, decorators (the fault endpoint) wrap it, and test-only endpoints
  (MemEndpoint) must not link into the exe. Sum types are for data, not for
  behaviour that tests substitute.
- **Flat `WinddError`.** Its fields are set after construction, which a
  variant forbids. Only its origin becomes a `Cause` (s11a1).
- **`--mm:orc` and `--panics:off`.** `--panics:on` turns a Defect into an
  abort that skips 0002's lock and dismount cleanup. `nim.cfg` does not set
  `--panics`; off is the default and stays.

**No custom macros.** Every gain in this RFC is a string-valued enum, an
enum-indexed array, a compile-time `func`, a small generic, a sum type or an
effect pragma. An operand DSL, a trace macro, a descriptor-parser macro or
an `importc` macro would each hide more than it saves, and none is needed.
No macro generates distinct types.

**No threads or channels for 0003-0006.** Overlapped I/O already overlaps
device and CPU; SHA-256 is one sequential chain; decoding is the bottleneck
wherever it runs. The one exception, a measured blocking stdin starving
writes, would hide behind the endpoint, so the decision stays reversible.

**Deferred, to the RFC that has its consumer.**

| Item | Where |
|---|---|
| Volume typestate (locked, dismounted) | 0002 |
| `Digest` variant | 0004 |
| `runs: seq[Run]` plan | 0005 |
| Parametric faults and the fault site table | 0005 (s1) |
| `Extent.exUnknown`, `AccessPattern`, sequential skip/seek refusal, optional progress totals | 0006 (s1) |
| SI/IEC prefix table shared by operands and summary (D6; summary stops at Y while the parser accepts R/Q) | only if touched; not scheduled |

**Do not.**

- No `range[]` for sizes: `RangeDefect` fights errors-as-values. It is used
  only for parser-validated values (`DiskNumber`).
- No variant for `WinddError`.
- No `distinct` inside summary, progress or help formatting; convert at
  their boundary.
- No `strictNotNil`.
- No blanket `warningAsError`; the list is targeted and scoped to src/windd
  (s10), never the stdlib, the tests or the vendored `results.nim`.
- No global `strictFuncs`/`strictDefs`: per module, never the vendored
  `results.nim`.
- No `-d:danger`.
- No `strutils.parseEnum` for operands: it normalises case and underscores
  and would accept `skipbytes`.
- No header-importc structs.
- No `requiresInit` on `Unit`: it would force every Geometry construction to
  change for a state the first test catches.
- No `Len` type and no `ReadWindow`/`WriteWindow` types (see C2: the phantom
  `Pos[S]` is the one mechanism).

## A. Compile-time enforcement

**A1 — the shipped exe keeps its runtime checks, and a Defect has its own exit
(s2a, s2b).** The compiler's `config/nim.cfg` (read in the project image,
`C:\nim\2.2.10-patched\config\nim.cfg:72-94`) turns the checks off only under
`danger` or `quick`, so `-d:release` keeps them and the unit tests and the exe
already run the same checks. Two things are wrong all the same: nothing in the
project holds that policy, and a Defect in the exe is uncaught, so it exits 1,
the refusal code. Those checks are load-bearing: devdesc indexes driver-returned
buffers (`devdesc.nim`) while the engine and operands do int64 offset and size
math (the multiplications in `operands.toPlanRequest`, `operands.nim:354`
onward, and the sums in `plan.nim`). Fix:

```nim
# nim.cfg  (no @if around the checks: unit builds and the exe carry the same)
--boundChecks:on
--overflowChecks:on
--rangeChecks:on
--objChecks:on
--fieldChecks:on
--assertions:on
@if release:
  --stacktrace:off
@end
```

The compiler's own `config/nim.cfg` loads before the project `nim.cfg`, so
these lines pin the policy against it; the project `nim.cfg` also applies to
the tests by parent lookup, so unit and release builds carry identical checks
(fact a). A lint asserts the check lines are not inside any `@if`; only
`--stacktrace:off` is. s1 pinned the exception mode in `nim.cfg` from fact j:
`--exceptions:goto`, and never `--panics:on`.

The handler is total. It wraps everything `windd.nim` runs (today
`src/windd.nim:6-15`: `commandLineArgs`, the usage exit, `runCli`, and
`interruptDone()` on both paths at :11 and :14; `runCli` installs the Ctrl+C
handler itself for the copy action, `cli.nim:240` and `:273`, so the shell
has no install line):

```nim
# windd.nim
when isMainModule:
  var code = exitCode(ecInternal)
  var phase = phNoCopy          # owned here, written by runCli; no cli global
  try:
    let args = commandLineArgs()
    code = if args.isErr: usageExit(args.error) else: runCli(args.get, phase)
  except Exception as e:        # a Defect, or a CatchableError that escaped cli
    try:
      say(sErr, internalErrorMessage(e.msg, phase))   # through output.nim
    except Exception:
      discard                   # last resort: the message is best effort
    code = exitCode(ecInternal) # unconditional: the exit code is 6 whatever happened
  interruptDone()
  quit code
```

`internalErrorMessage` says where the Defect struck: `runCli` advances a
four-valued `Phase` the shell owns (no copy, the initial value, for `list` and
`--help`; before the copy; during it; after `copy` returned at `cli.nim:214`),
so a Defect after the copy returned, in the summary for example, is still exit
6 but the message says the copy loop had finished. A Defect inside a destroyer is still fatal. "Assertion" now means
`assert` and `doAssert` alike: the cfg enables `--assertions:on`, so `assert`
is not compiled out under `-d:release`. A corrupt driver extent in `windd list`
(devdesc `i64At` feeding the inventory joins) is an overflow Defect today, which
exits 1 against `list`'s "partial information is still the answer" policy
(`cli.nim:266-267`). s2a lands first and makes those sums SATURATE, with a
vector ('corrupt extent still prints partial data'); s2b then gives a real
Defect exit 6.
Evidence: `src/windd.nim:11` and `:14` (`interruptDone()`), `devdesc.nim:156,196`.

Red-when-removed: `t_internal_error` builds the seam exe a second time with
`--overflowChecks:off` on the command line (which beats the cfg) and asserts
the overflow case no longer exits 6. The seam trigger is a real `IndexDefect`
from a bounds check on a runtime-sized seq, reached through at least two
`raises: []` frames (engine, an endpoint method, faults), never a constant the
compiler folds; `t_internal_error` is also in the gates of s6a-c. s2b audits
the rangeChecks narrowing sites (int64 to uint32/DWORD conversions in
src/windd) alongside the offset math and lists them in the commit. Probed there:
`--rangeChecks` guards a conversion to a signed type or a range only. One to an
unsigned type (`uint32`, `DWORD`, `uint16`, `csize_t`) truncates silently, in
every build, so such a site cannot be accepted as a Defect: it is proven in range
or it is a bug. That is also why `uint32(status)` on an NTSTATUS reinterprets the
bits instead of raising.

Measure with `bench/checks.ps1`: process CPU time (not wall time), median of N
runs (N stated in the script), the delta measured by building the SAME sha as
shipped and with the checks overridden off (baseline at s0b, delta at s2b), so
the figure is the cost the exe keeps paying. A delta
under 2% is acceptable; above it, the hot kernel gets a local
`{.push boundChecks: off.}` (compose; 0004's hash loop), never a global
switch. Eases 0002 (a `finally` always runs) and 0004/0005 (offset math on
untrusted sizes).

**A2 — `raises: []` per module (s1, s5, s6).** Every module but `cli.nim`
(the shell) and `windd.nim` starts with `{.push raises: [].}`. Closure aliases
are typed `{.closure, raises: [], gcsafe.}` (the Observer already is,
`engine.nim:33`, as are memendpoint's `onWrite`/`onRead`
(`tests/support/memendpoint.nim:17-18`) and manualendpoint's `onStart`
(`tests/support/manualendpoint.nim:23`); s6a does BufAlloc,
`alignedbuf.nim:19`; s6c does the `OpenHooks` fields (`win32file.nim:23-49`)
and the `faultHooks` closures that fill them (`faults.nim:166-204`); the
remaining bare proc types are `Partitions` (`win32inventory.nim:291`) and
`runCli`'s `installStop` parameter (`cli.nim:240`)). The interrupt handler
`handler` (`interrupt.nim:123-124`) is a plain `{.stdcall.}` proc that calls
`handleCtrl` (`:81-121`) under `cast(gcsafe)`; s6b types it `raises: []`. It
takes the region lock and signals events; it never allocates or indexes.
strictEffects is on per module,
starting with plan, admit and operands. The rule on `Result`: `.get` and
`.value` on an err raise `ResultDefect`, a Defect, which `raises: []` allows;
`tryValue` and `expect` raise `ResultError` and are already compile errors
under `raises: []`. So there is no grep; the rule is "check before `.get`",
which is enforced by review only (it is listed as such in the property
table), and a `.get` on an err is a Defect that exits 6.

```nim
{.push raises: [].}
type Observer* = proc (dstOff: int64; payload: openArray[byte]) {.closure, raises: [], gcsafe.}
```

Evidence: `engine.nim:33` (Observer), `cli.nim:209-213` (the progress closure
captures `seen`, `prog` and `started` and compiles as `raises: []` and
gcsafe: fact m, evidenced), `alignedbuf.nim` (`newAlignedBuf`),
`interrupt.nim:106`. Eases 0003 (callbacks from a completion loop cannot
throw) and 0002 (a lock-release path with no hidden exit).

**A3 — purity made real (s1, s3, s4).** The primary rule is `{.push raises:
[], tags: [], noSideEffect.}` on the pure set (w22; it was `func`): stdlib `getEnv` and file I/O
carry effect tags. An `importc` without a tags pragma passes both (fact o), so
the poison import below is what keeps a pure module off win32. Four paths from modules
claiming purity are not: `admit -> spelling -> wide -> win32`
(`spelling.nim:97` and `:108`, through `splitLeaf` at `:52-61`, call
`fullPath`, which is `GetFullPathNameW`, `wide.nim:59-69`); `trace` imports
`probe` for the `Probed` type, writes a `File` (raising IOError) and calls
`getEnv` (`trace.nim:36`, `tracerFromEnv`); `trace` also imports `spelling`
(`trace.nim:9`) to build an `EndpointSpec` in `traceTargetRefused`
(`:30`); `errors.wantsElevationHint` (`errors.nim:88`) takes an
effectful closure. Fix: `classify` returns a variant and the caller resolves
the path (s3b1, with the Hint removal in s3b2); `Probed` moves to a pure
`probetypes.nim` and the Tracer sink and `tracerFromEnv` move to
`tracewriter.nim`, which swallows IOError, and `traceTargetRefused` goes
with them (s3c); the hint splits (s3a).

```nim
func elevationHintApplies*(code: uint32; deviceEndpoint: bool): bool
# one combined helper in win32error.nim uses it:
#   elevationHintFor(code, dev): Option[string]   # and not processIsElevated()
```

s3a keeps `uint32` and s11a1 re-signs the predicate on `Cause`: a double edit,
accepted so each slice stays one idea.

A poison import stays as a cheap second layer:

```nim
# win32.nim, wide.nim
when defined(winddPure):
  {.error: "impure module reached from a pure unit".}
```

Each pure module in `rules.list` is `nim check`ed with `-d:winddPure` by
`t_compile_rules`; no test files move except that `t_plan_edges` splits into
pure plan vectors and engine vectors (`t_plan_engine`). `t_summary_render`
imports `outcome` instead of `engine`; the pure list is s4's: `t_plan_needs`,
`t_compose`, `t_identity`, `t_progress`, `t_devdesc`, `t_operands`,
`t_elevation_hint` and `t_volume_map`, then `t_spelling` after s3b1 and
`t_open_plan` after s3c and s14a (`t_nobuf` imports faults and win32file and
is not pure). `win32types.nim` (s14a) is pure and is NOT poisoned. Eases 0002 (the guard
engine is pure by construction) and 0004 (hash state machine testable without
a handle).

**The harness and the rule table (s1).** `rules.list` has one row per
rule and module, in a fixed grammar:

```
rule | module | defines | lint | mutation | expected-message
```

s1 ships the `raises` and `tags` rows for plan, admit and operands and a
`pending` row for every other module, so the completeness lint holds from the
first commit; each later slice replaces its modules' `pending` rows with real
ones in its own commit (s4 poison; s7 and s8 func; s9; s10; s12a-d; s13b;
s18a; s21; s17b; s22c; s6c with the `-d:winddNobufSeam` define), and s28's
lint requires that none is left. The harness copies the whole `src/` tree and
`nim.cfg` beside it into a uniquely named directory under the test TEMP
(`tools/container.ps1:78-79` points TEMP at `C:\scratch\tmp`, outside the
checkout, so no `.gitignore` pattern is needed; deleted after), applies the
mutations there, and runs `nim check` with the command line
`tools/container.ps1` uses for the real build (`-d:release`, and
`-d:winddNobufSeam` for faults.nim) so sibling imports and the project
`nim.cfg` resolve as they do in the gate. A positive control per module: the
unmutated copy must pass. Each mutation asserts the expected message text and
that the message's line falls inside the mutant's line range (fact t).
Mutations bind to real code: every mutant is a routine appended at the end of
the module, which the push must refuse (so the push is in force at the module's
end), and the lint holds the rest of the placement by exact tokens, with no
parser (review M5): exactly one push line carries the pragma, no `{.pop.}`
closes it (a stack over the push and pop lines, so the pop of another push is
no matter), and no line starts with `proc `, `func `, `iterator `, `method `,
`converter `, `template ` or `macro ` above it, so the push, once in force,
covers every routine of the module and none is left to review; the tags mutation is a stdlib effect, `getEnv` (`echo` carries
no tag, fact o), never an importc; the effect and global rows put a call to a `.sideEffect` helper and a
global read in a pure module, which noSideEffect refuses (w22).

A completeness lint closes the loop: every `src/windd/*.nim` is in
`rules.list` or in a named exempt list (`cli.nim`, `src/windd.nim`, the
vendored `results.nim`). Every new module (wincodes, units, refusal,
win32types, win32own, layout, probetypes, tracewriter, stopwait, setback, openinfo)
joins `rules.list` in the slice that creates it; `help.nim` joins in s5a and
`version.nim` in s6a; `win32types` is pure and NOT poisoned. The CLAUDE.md
convention line, and the rule "a new module is classified in the slice that
creates it", land in s1.

Speed: per module, one `nim check --errorMax:0` with all its mutants appended
as uniquely named procs, asserting each expected message by name; modules are
checked concurrently, `min(countProcessors(), 4)` at a time, with
`startProcess`, a deadline polled against `running`, and `kill` (`execCmdEx`
has no timeout, and `waitForExit(timeout)` kills at the timeout and returns 0;
fact k). A slice gate runs the full lint, every positive
control, the rows that slice added and one canary mutation per rule, and is
budgeted at 60 s; the full sweep runs under `WINDD_RULES_FULL=1` (a `dev.ps1
rules` target) and is the Definition-of-done run. s1 records both measured
wall times and states them against the runner's per-file timeout
(`WINDD_TEST_TIMEOUT_SEC`, default 300 s, `tools/container.ps1:86-111`) and
`host.yml`'s 20-minute container step (`host.yml:34`), raising a limit or
splitting a `dev.ps1` target if either is exceeded. A canary
inside the harness (corrected 2026-11-02 by w2; it was `dev.ps1 build` on a
worktree carrying one mutation, which no script ran): a block of
`t_compile_rules`, in the gate on every run, generates code
(`generateJob`, `nim c --compileOnly`) from the real `src/windd.nim` with the
release flags, on a copied tree carrying a raise, a tag-carrying effect and a
side effect in a listed `func` of `errors.nim`, each in a routine the exe
calls. Each must be refused with its rule's message, and the unmutated copy
compiles under the same job. This proves the push lines bind in the shipped
build and not only under `nim check`. The two jobs (control and mutated) took
3.1 to 3.9 s together in the container, so they stay in the gate. A tags
mutant cannot be a bare `getEnv` call in a `func` (the func rule then also
fires on it), so it calls a helper declared `{.tags: [ReadEnvEffect].}`.
Taking the push line, or the `func` keyword, off `errors.nim` turned each
mutant red (the three lines named `no message with ...`).

**A4 — `func` on the pure set (s7, s8).** The pure functions named in the
slices become `func`, so a side effect in them is a compile error (this
w22 turned strictFuncs on in strict.inc, per module). Blocker:
`summary.nim:12` `snprintf` is an `importc` without `noSideEffect`; drop it
for `formatFloat` if every summary vector stays bit-exact, else mark it and
move it to `win32.nim` or a `cstd.nim`. (s8: `formatFloat` is not bit-exact against `%.0f` and `%g`, so the call stays; `noSideEffect` on it changes nothing the compiler checks, a func calling the importc compiles marked or not, so only the funcs' own bodies are proven.) `compose` (a proc in `plan.nim:112`)
stays a `proc` (it mutates through a `ptr`). Eases 0003 (ring arithmetic
provably effect-free).

**A5 — `requiresInit` and warnings (s9, s10).** `{.requiresInit.}` on
`Progress` (default `intervalNs = 0` divides by zero in `due()`; its fields
are private, so no one can write a literal around it). It does not stop
`CopyPlan(len: 5)` (public fields), and Transfer has no unit field, so the
zero-unit protection is `Unit` in s22a, which stores the byte value and
divides by it: a zero unit is a `DivByZeroDefect`, exit 6, loud. Targeted
`--warningAsError` is scoped to src/windd with per-module
`{.warning[X]: error.}` pragmas (or a dedicated `nim check` pass over `src/`),
never editing `src/vendor`; s10's first commit is a survey of counts per
module, one red-when-removed mutation per enabled warning follows, and
`tools/container.ps1`'s `--hints:off` (lines 47 and 100), which overrides
`nim.cfg`, is replaced by named `--hint:X:off` flags or the hint-as-error rule
is dropped. `compiles` negative tests (`OsHandle` is not copyable until s12a
replaces it with `Owned[K]`, which carries the same test). Note: UnsafeSetLen
interacts with 0003's slot arrays.

## B. Win32 vocabulary

The block's order is fixed: s14a (the mechanical split of `win32.nim`) first,
then codes (s11), handles (s12), flags (s13), the ioctl vocabulary (s14b-d).

**B0 — split `win32.nim` (s14a).** Pure `win32types.nim` (types, constants,
layout asserts) and the `importc` half using `{.push stdcall.}` or
`{.push dynlib.}` blocks; no `importc` macro. A mechanical move, first,
because every later Win32 slice edits one half. `win32types.nim` is pure,
joins `rules.list` and is not poisoned.

**B1 — handle kinds and one owner (s12a-d).** Today `Handle = pointer`
(`win32.nim:5`) and `OsHandle` (`win32io.nim:19-30`) guards both NULL and -1,
so `closeHandle(findHandle)` compiles. The failure sentinels differ:
`FindHandle` and `DevInfo` fail with `INVALID_HANDLE_VALUE` (-1)
(`win32inventory.nim:135`, `:297`), files -1, events, tokens and threads NULL.

The raw per-kind types are borrowed views, because C-layout fields and call
arguments hold them (`Overlapped.hEvent` at `win32.nim:10`, `Io.wake` at
`endpoint.nim:76`, `waitAny`'s argument at `win32io.nim:102`). One generic
owner, `Owned[K]`, holds the lifetime: `=destroy` calls the kind's `release`,
`=copy` is an error, `adopt(raw): Result[Owned[K], Cause]` is the only way in
and checks the kind's sentinel once, and `borrow(o): K` is explicit.

```nim
type
  FileHandle*   = distinct pointer   # invalid = INVALID_HANDLE_VALUE
  FindHandle*   = distinct pointer   # invalid = INVALID_HANDLE_VALUE
  DevInfo*      = distinct pointer   # invalid = INVALID_HANDLE_VALUE
  EventHandle*  = distinct pointer   # invalid = NULL
  TokenHandle*  = distinct pointer   # invalid = NULL
  ThreadHandle* = distinct pointer   # invalid = NULL
  Owned*[K] = object
    raw: K
proc `=destroy`*[K](o: Owned[K]) = release(o.raw)      # per-kind release, by mixin
proc `=copy`*[K](a: var Owned[K]; b: Owned[K]) {.error.}
proc adopt*[K](raw: K): Result[Owned[K], Cause]        # checks the kind's sentinel once
proc borrow*[K](o: Owned[K]): K
```

`Waitable` (`endpoint.nim:55`) stays kind-erased, because `win32handle.settled`
waits on a file object beside the stop event (`win32handle.nim:44-45`) and
s29a's adapter keeps that wait; it gains an explicit `EventHandle`-to-`Waitable`
conversion (no implicit `toWait` view) and moves to `win32types`, so stop.nim
and interrupt.nim stop importing endpoint (F85). `OsHandle` owns events and
file handles alike today (`win32io.nim:147`, `win32file.nim:318`,
`win32device.nim:82`, `win32inventory.nim:49`), so s12a converts only its
event owners and the duplicated main-thread handle (`mainThread`,
`interrupt.nim:34`, duplicated at `:133-137`, closed at `:158-162`; an
`Owned[ThreadHandle]`, NULL sentinel), and `OsHandle` stays for files until
s12d retires it as `Owned[FileHandle]`. `Owned[K]` lives in a new
`win32own.nim` because its `release` procs call importc. s12a defines `Owned`
with both sentinels in its probe fixture (fact r), so the dispatch is proven
once for the family. Order: s12a EventHandle, Owned and ThreadHandle; s12b
FindHandle and DevInfo; s12c token and std handles; s12d FileHandle last and
alone (one atomic change across about a dozen modules). End state at s12d: raw
`Handle` is deleted or private to `win32.nim`, with every residual user listed
in the commit: the GetCurrentProcess and GetCurrentThread pseudo-handles
(`win32.nim:352`, `:354`) and `duplicateHandle` (`:358`), the
SetupDiGetClassDevsW `hwnd` parameter (`win32.nim:297`),
ntOpenSymbolicLinkObject's out handle (`win32.nim:340`,
`win32inventory.nim:247`) and `ObjectAttributes.rootDirectory` (`:328`), and
`waitForMultipleObjects`'s `ptr Handle` (`:414`, reached from `win32io.nim:111`
by a cast). Eases 0002 (volume enumeration holds find, file and device-info handles
together) and 0003 (per-buffer `EventHandle`s).

**B2 — `Cause`, `wincodes.nim` (s11a1-c3).** Seven slices, in this order:

- s11a1 `Cause` and F31 (both of its clauses), a declared mechanical sweep over every site that
  sets or reads `code` (errors, stop, probe, openplan, win32handle,
  win32error, engine, cli, nullendpoint, nobuf, win32file, win32device,
  win32io, devquery, faults, endpoint, inventory, win32inventory, and the
  tests and support modules the slice body lists; re-grep at the start). The
  stop predicate `stop.cancelledByStop` (`stop.nim:38-42`, read at
  `engine.nim:78`), already `aborted` after s29b and read by stopwait's Io
  adapter, is re-signed on `Cause` and
  accepts both `oWin32(995)` and `oNt(STATUS_CANCELLED)`.
- s11a2 removes `ErrorKind` (errors, setback, win32file, openplan, stop, cli,
  win32device, devquery, t_errors_render, t_target_pin); its refusal kinds
  become `sbRefused`, added there with its producers, with transitional text
  until s17b.
- s11b `wincodes.nim`; `getLastErrorRaw` (the importc, DWORD) plus
  `lastError(): Win32Code` and `lastCause(): Cause`, adopted where codes are
  duplicated (`nobuf.nim:14-15`, `nullendpoint.nim:12`, `faults.nim:48-49`,
  `tests/support/memendpoint.nim:22-23`, `stop.nim:13`). `getLastError`
  stays as a one-line alias until s11c3 deletes it with the last caller.
- s11c1 win32io, devquery, alignedbuf, engine, stop (and R1h's literals in
  them); s11c2 win32inventory; s11c3 probe, wide, win32file, openplan,
  win32device, win32handle, interrupt, faults (and the deletion of the
  win32.nim `ERROR_*`/`STATUS_*` constants, `:73-77`, `:79-82`, `:110-113`,
  `:155`, `:276-280`).

The shape of `Cause`: every arm carries `text`, the reason, and `oOwn` is
windd's own message with no OS code (listed in s11a1's body). There is no
`OwnReason` enum: nothing branches on an own reason, so a typed list would only
be rendered. Refusals and stops are not causes of an I/O failure (s29b's and
s11a2's `Setback` carries them). `FormatMessage` text is resolved once, at the
funnel. `WinddError` becomes `{op, role, endpoint, at, context, cause, hint}`
where `context` is an optional prefix in the caller's words;
one `inContext(r, op, role, off, spelling)` lift replaces the six-argument
`win32Error` funnel (`win32error.nim:7`); `errors.$` is an exhaustive `case`
on the origin, and cli's hand-rendered `(error N)` (`cli.nim:276-278`) goes
through it.

```nim
const errInvalidParameter* = Win32Code(87)
type
  Win32Code* = distinct uint32
  NtStatus*  = distinct uint32          # with STATUS_* literals (fact q)
  Cause* = object
    text*: string                        # the reason, in every arm
    case origin*: Origin
    of oOwn: discard                     # windd's own message, no OS code
    of oWin32: win32*: Win32Code
    of oNt: nt*: NtStatus
```

Every Win32-layer Result carries `Cause`, not `Win32Code`. A `classify` with
an exhaustive `case` on read-error codes is 0005's.

**B3 — flag and class types (s13a-b).** s13a is a typed
`createFile(path, Access, ShareMode, Disposition, OpenFlags)` wrapper over the
raw importc: `Access`, `ShareMode` and `OpenFlags` are distinct with `or`
borrowed within a type only (`FILE_FLAG_WRITE_THROUGH` equals `GENERIC_READ`
bitwise, `win32.nim:108`, `:96`; `createFileW` takes five DWORDs). The four
words live in `OpenPlan` today as plain `uint32` fields (`openplan.nim:30-32`),
so openplan.nim is retyped first and the raw `createFileW` calls follow; the
flags word is named `OpenFlags` because it mixes `FILE_FLAG_*`,
`FILE_ATTRIBUTE_*` and `SECURITY_SQOS` (and OVERLAPPED is always present now).
s13b has `ExInfoClass`, `NtFileClass`, `NtFsClass` enums
(`FileStorageInfoClass` and `FileModeInformationClass` are both 16, for
different APIs), `cls(_: typedesc[T])` binding class to struct, and
`getInfoEx[T]` and `ntQueryInfo[T]` returning `Cause`, guarded by a one-line
`when not compiles(cls(T)): {.error: "...".}` with a custom message (a
red-when-removed row). s13b depends on s11c3 and s13a.

```nim
proc getInfoEx*[T](h: FileHandle): Result[T, Cause] =
  var v: T
  if getFileInformationByHandleEx(h, cls(T), addr v, sizeof(T).DWORD) == 0:
    return err lastCause()
  ok v
```

Evidence: `win32file.nim`, `devquery.nim`. Eases 0002 (`WRITE_THROUGH` is
added to the open flags without touching the access argument).

**B4 — `ctlCode`, `Ioctl[I, O]`, layout asserts (s14b-d).** s14b `ctlCode`
takes enums and has an equality vector against every literal it replaces (ten
literals today, `win32.nim:223-229`, `:272-273`, `:317`; the two test-only
FSCTLs at `:228-229` move to tests/support in s14a and keep their vector
there); `CtlAccess` is its own enum, distinct from s13a's file `Access`. s14c
`Ioctl[I, O]` and `call` on the overlapped ioctl (`devquery.nim:39-61`), with
a void-output form (`FSCTL_ALLOW_EXTENDED_DASD_IO` has no output; 0002's lock
and dismount are the same). The input type is present from the start:
`queryProperty` (`devquery.nim:63-67`) already passes a `StoragePropertyQuery`
to IOCTL_STORAGE_QUERY_PROPERTY, and the calls that pass nil, 0 use
`I = void`. The three fixed-size consumers today are
`IOCTL_DISK_GET_LENGTH_INFO` (`win32device.nim:85`),
`IOCTL_STORAGE_GET_DEVICE_NUMBER` (`win32inventory.nim:170`) and
`FSCTL_ALLOW_EXTENDED_DASD_IO` (`win32device.nim:109`); a short reply is an
`oOwn` `Cause`. s14c depends on s12d and
s11c3. s14d `sdkLayout` puts `offsetOf` asserts beside the `sizeof` asserts
(`win32.nim:59-69` today, in `win32types.nim` after s14a) for consumed fields
of hand-laid structs; they are static checks, not a gated rule.

```nim
type
  DeviceType = enum dtDisk = 7, dtFileSystem = 9, dtStorage = 0x2D, dtVolume = 0x56
  IoMethod = enum imBuffered, imInDirect, imOutDirect, imNeither
  CtlAccess = enum caAny, caRead, caWrite   # not s13a's file Access
func ctlCode(dev: DeviceType, fn: uint16, meth: IoMethod, acc: CtlAccess): uint32 =
  (uint32(dev) shl 16) or (uint32(acc) shl 14) or (uint32(fn) shl 2) or uint32(meth)
type Ioctl[I, O] = distinct uint32          # I = void for the nil, 0 calls
proc call[I, O](h: FileHandle; c: Ioctl[I, O]; input: I): Result[O, Cause]
```

Variable-length replies keep the bytes path into devdesc, which also takes a
typed `I`; `diskExtents`' two-call path (`win32inventory.nim:186-214`) stays
on it. Eases 0002 (every volume FSCTL is one `Ioctl` row).

**B5 — devdesc by field name (s15).** Fixed-header descriptors read fields
from a declared object, so minimum-length rules derive from the struct:
`present(limit, T, f)` / `read(b, T, f)` templates over `offsetOf`, living in
a pure `layout.nim` (devdesc does not import win32, so s15 runs independently
of the Win32 block); `copyMem` into typed fields (buffers are unaligned);
BOOLEAN and bitfield members read as bytes. The five fixed-header
descriptors only, no descriptor macro. s15 is the first prober of fact e;
s14d reuses it. Evidence: `devdesc.nim` (the parsers' hand-written length
constants). Eases 0002 (the guard reads bus type and removable flag from
parsed fields).

## C. Domain type model

**C1 — one refusal leaf and the operand table (s17a-b, s16, s18a-c).**
`refusal.nim` holds `Why`, `Refusal` and `render`. Refusal reasons are values:
`Refusal` is a `Why` and, for a refusal about one side, the `Role` (private fields: `refusal` makes one about no side, of the four kinds that name no operand, and `aboutSide` one about a side; `render` takes both operand spellings from the caller); `Why` keeps only the arms
today's refusals produce (0002 adds guard arms with their producer), a variant
only where a reason carries data, with an exhaustive `render`; one
golden-render test keeps the text byte-identical. s17a introduces `Why` with
plan's arms plus a transitional `wText(msg)` arm whose producers are admit and
spelling (stated); s17b converts those and deletes `wText`. `Feature` (s16)
covers only the non-value features (stdin, stdout, device target, pipe) and
lands ONCE, as a single `wFeature` arm of `Why` with its `featureInfo` table;
the value-like "planned" strings are rows of the operand table (D1). Operand
parse errors stay `UsageError`, rendered from the table, not `Why`. `wNoLength`,
`wCannotRead`, `wCannotWrite` and `wNoTargetRead` are reachable only through
test endpoints until RFC-0006: `plan` produces them, but no endpoint the exe
opens today lacks the capability or the length they refuse for. Order:
s18a-c, s17a, s17b, s16. Eases 0002 s2 (the guard engine returns `Why` values
and tests them exhaustively) and 0006 (`-` becomes a Feature row that is
removed, not a string hunt).

```nim
type Feature* = enum fStdin, fStdout, fDeviceTarget, fPipe
const featureInfo: array[Feature, tuple[rfc: string, what: string]] = ...
type Why* = object
  case kind*: WhyKind
  of wFeature: feature*: Feature
  of wText: msg*: string          # transitional: s17a-b only
  ...
```

**C2 — `Unit`, `Extent`, `Pos[S]` (s22a-c, s23).** `Unit` (a power of two,
512..64K) stores the BYTE VALUE and every use divides or takes mod by it; a
zero unit raises `DivByZeroDefect` (exit 6, loud). There is no "store a shift"
alternative, and no `requiresInit` on `Unit` (it would force every Geometry
construction to change for a state the first test catches). `toUnit(uint32):
Option[Unit]` replaces `devdesc.isUnit` and its call sites (`devquery.nim:84,
90, 96`, `win32file.nim:99`, `win32inventory.nim:125`) in s22a; `Geometry.unit`
stays `int` until s22b.

Positions are a phantom-tagged type. This REVERSES round 1's untagged choice,
on evidence: distinct read/write window types do not stop
`src.start(io, ioRead, t.dst.off, ...)`, because the method call takes a bare
offset.

```nim
type
  Role* = enum rSrc, rDst            # errors.nim: the one enum for the two ends
  Pos*[R: static Role] = distinct int64
func `+`*[R](p: Pos[S]; n: int64): Pos[S]
func `-`*[R](a, b: Pos[S]): int64             # same space only
func skew*(a: Pos[rSrc]; b: Pos[rDst]): int64          # plan.nim:177
func rebase*(...)                                         # plan.nim:80
func overlapsAhead*(...)                                  # plan.nim:202
```

`Pos + int64 -> Pos`, `Pos - Pos -> int64` (same space only), no `Len` type.
The three cross-space operations in plan are named functions: `skew` (the
shift test, `plan.nim:177`), `rebase` (the source window start from the target
position, `plan.nim:80`) and `overlapsAhead` (the same-file overlap, `plan.nim:202`).
Enforcement is at the one place the sides meet: typed issuers in the engine
(`issueRead(src, io, off: Pos[rSrc], ...)`; the merge read on the target takes
`Pos[rDst]`) convert to the untyped method call, where `engine.nim:149` and
`:171` pass `t.srcOff` today. Each issuer takes an `Ended[R]`, minted once by `asEnd` (an object with a private field and `requiresInit`, so no other module can make one, `mintSeam`; the one place a runtime role meets a static one: a mismatch is a Defect at the mint, exit 6; `t_issue_end`), so the end is held by the type at every issue (`endSpaces`). `Role` lives in the pure leaf `role.nim`, which `units` and `errors` import. No ReadWindow/WriteWindow. Spike rule kept: if the
plan needs more than these three bridges, fall back to untagged and strike the
property-table row. s23 then retypes `Io.off` (`endpoint.nim:71`) to a plain `int64` and
`start` to take one `Xfer` (kind, offset, length, buffer; private fields,
`requiresInit`, no exported constructor) that only the typed issuers and the
open's probe make, so the untyped call cannot be made outside endpoint.nim, and the Observer's `dstOff` to `Pos[rDst]`. Explicit
`$` keeps trace output unchanged. Note for 0004: verify plans re-read the
target as a source, so its positions are `rSrc` in the verify plan. Evidence:
`plan.nim:50-62`, `engine.nim:141-200`. Eases 0003 (offset mix-ups in
concurrent `Io`) and 0005 (run arithmetic).

The re-cut by axis, each declared a mechanical or atomic sweep:

- s22a `units.nim`, `toUnit`. `Unit` is `distinct range[512 .. 65536]` (review L3): a made Unit is never zero; its operators with int are bodies, not borrows. units.nim also owns every rounding to a Unit:
  `floorTo`, `ceilTo` (int64 and `Pos`), `roundedDown` (a transfer cap, as an
  int) and `roundedUp`; plan and openinfo call them (review M14).
  Extent and TransferLimit are two object types over `bkBytes | bkOpen` (a
  length is an int64, a transfer limit the int an I/O length is, so a length
  cannot stand where a limit is wanted); `heldBytes`, `pastEnd`, `roundedUp`
  and `clampedTo` are Extent's, `smaller`, `admits`, `lessUnit` and `clampedTo`
  TransferLimit's (review R2-L7: a generic over a tag had one user per tag).
- s22b one atomic Geometry sweep: `Geometry.unit: Unit`, `length` as `Extent =
  bkBytes(int64) | bkOpen` (files and devices are known; nul is
  unbounded), the derived `srcEnd` (the `length.isSome` test and the fallback
  at `plan.nim:208` and `:210-212` are DELETED), and `TransferLimit` replacing
  `maxTransfer = int.high` (`endpoint.nim:43`; the name avoids the `Cap`
  clash). `exUnknown`, `AccessPattern`, the `plan()` refusal of skip/seek on a
  sequential endpoint, and optional progress totals move to RFC-0006 s1, which
  has the producer. Every Geometry construction and reader is listed in the
  slice (cli, plan, engine, nullendpoint, win32device, win32file, devdesc,
  devquery, memendpoint, manualendpoint, trace, and the test files; faults.nim
  reads no geometry; re-grep at the start). The old s25 is folded in here.
- s22c atomic `Pos[S]` through plan, engine, cli and the test literals.
- s23 atomic `Io.off`/`start` retype (faults, nullendpoint, win32io,
  win32device, win32file, memendpoint, manualendpoint, endpoint, engine and the
  unit tests).

**C3 — plan variants (s24).** `EofPolicy` collapses to a two-member enum,
`eofTruncate | eofKeep`, replacing `notrunc: bool` (`plan.nim:14`, `:47`);
`truncateTo` (`plan.nim:48`) is deleted, since its value is always `dstOff`
(the F73 remainder).

```nim
type EofPolicy* = enum eofTruncate, eofKeep
```

`Transfer` stays one type with `case staging: sDirect | sStaged`, `targetReads`
only in `sStaged`, replacing the `staged()` predicate over four fields
(`plan.nim:114`); the `strictCaseObjects` guards in engine are planned in the
slice. Enum prefixes avoid new `ek*`/`ev*` clashes (`eof*`, `te*` or pure
enums). A pure refactor under the plan unit tests. Eases 0003 (barrier
transfers are a variant, not a predicate).

**C4 — operands (s26, s3b1).** No `Quantity` type. `skip`, `count` and `seek`
resolve to bytes in parse's epilogue (`operands.nim` after the operand loop,
`:316` onward, where the `_bytes` flags are folded at `:331-333`), so those
flags never exist after parse and `toPlanRequest` (`operands.nim:354`; the
flag consumers are `:357-359`) becomes a field copy. Overflow of skip or seek
is a refusal there, as it is today; a `count` past any possible source keeps
its documented clamp (`operands.nim:365-368`), which is deliberate GNU
behaviour. `Operands` becomes a variant on its existing `action` field:
`aCopy` carries the payload; `aHelp`, `aVersion` and `aList` carry none.
`EndpointSpec = esPath(raw) | esDisk(DiskNumber) | esVolume(VolumeRef)` is
s3b1's, from a pure `classify`, with `qualify(spec, full)` after the caller
resolves; `VolumeRef = letter | guid` (`vol:X` and `vol:{GUID}` are parsed
today, `spelling.nim:78-87`), and
`DiskNumber` is a parser-validated `range[0..9999]`. For 0002: guards key on
the device number read from the opened handle, never the spec. For 0003:
`bs=auto`.

**C5 — small ones (s27a-c).** `Outcome = {bytesIn, bytesOut, ending: ended |
stopped | failed(err)}` (s27a). `flushFailed` stays OUTSIDE Outcome: the
`conv=fsync` flush runs in cli after `copy` returns (`cli.nim:221-234`), so the
engine does not know it; `copyClass` already takes the flush error beside the
copy error (`errors.nim:70-77`) and is re-signed as `copyClass(ending,
flushErr)` with its truth table unchanged; a stop does not skip the flush, so
a stop and a flush failure can meet and the answer is 3. `probe.filesystemObject` (`probe.nim:24`; its
`Result[Option[bool], WinddError]` alias at `:22`) returns an enum in place of
the inner `Option[bool]` (s27b); `PlanRequest.transferSize` without the 0
sentinel (`plan.nim:13`) (s27c). Prefixed enum clashes (`hk*`, `ek*`) are
renamed in the slice that touches that enum, never as a mass rename.
`EndpointKind` is not derived from (Route, DeviceKind): there is no consumer.
`wide.fullPath` as a Result is in s3b1.

## D. One source of truth

**D1 — operand enums and the table (s18a-c).** Each enum-valued operand (Conv,
IFlag, OFlag, Status) is a string-valued enum listing EVERY known spelling
(supported, planned and out of scope), with one table that drives parsing, the
refusal text and the help. The table is one const, `FlagSpec[T] = (noun, rows:
array[T, Row], multi: bool)`; the refusal flavour (usage text with the
synopsis, or a bare refusal) is carried by the row so messages stay
byte-identical. The rows are exactly today's accepted and refused spellings,
no new ones.

```nim
type IFlag* = enum
  ifSkipBytes = "skip_bytes", ifCountBytes = "count_bytes",
  ifDirect = "direct", ifFullblock = "fullblock", ifNocache = "nocache"
type Support* = object
  case kind*: SupportKind
  of supported, outOfScope: discard
  of planned: rfc*: int; topic*: string
type Row* = object
  doc*: string
  support*: Support
  showUsage*: bool               # the refusal flavour (operands.nim:196-197)
func parseFlags*[T: enum](spec: FlagSpec[T]; s: string): Result[set[T], UsageError]  # strict
```

`parseFlags` is strict, not `parseEnum`; the nouns keep "invalid input flag",
"invalid output flag" and "invalid conversion"; `status=` keeps today's
comma-list, last-wins behaviour (`operands.nim:306-312`); `stDefault` is not a
spelling (the parsed value is `Option[Status]`). An `Operand` enum (if, of,
bs, ibs, obs, skip, seek, count, conv, iflag, oflag, status, ...) with doc rows
replaces `acceptedOperands` (`help.nim:13`) and `usageSynopsis`
(`operands.nim:43`) and makes the parse loop an exhaustive case (s18a). A
`Switch` enum plus doc table covers `--help`, `--version` and
`--transfer-size` (0002 adds `--yes` and `--allow-fixed` as rows), and help
generation consumes it for the one-line rows (s18b). Help is hand-wrapped:
byte-identity is achieved by doc strings that carry their line breaks
(relocated, not reflowed). The "Not supported" paragraph (`help.nim:74-77`)
stays hand-written, behind a drift test: every non-supported row appears in it
and vice versa. It replaces the five copied split loops (the `of "skip_bytes"`
arms at `operands.nim:278-279` show the pattern), the private `Owner` type
(`operands.nim:173-174`) with its tables (`:176-185`) and `refusalFor`
(`:187`); shrinks `acceptedOperands` to the non-enum operands; and s18c turns
the e2e "every operand the help lists is accepted by the parser"
(`tests/e2e/t_operands.nim:532-542`, 27 spawns) into a pure unit test. An
operand value with no table row is a compile error. Order: s18a-c before the
`Why` slices (s17a). Eases every RFC that adds an operand: one enum row, one
doc row.

**D2 — string enums for case-to-words (s19a-b).** s19a: `ObjectKind`
(`endpoint.nim:33` today, `probetypes.nim` after s3c; the case is
`trace.probeLine`, `trace.nim:55`) and `Role` (`errors.nim:7`; `roleName` at
`trace.nim:53` spells `src`/`dst`, plus `roleNoun: array[Role, string]` for
prose), touching openinfo, trace, errors and the `ok*` readers in admit and
probe (the `ok*` prefix goes here: the F50 remainder). s19b: `IdSource`
(`identity.nim:8`; `sourceName` `:56`) and `BusType` (`inventory.nim:65`;
`busName` `:138`, 20 arms), touching identity and inventory. A unit test
asserts that `$member` equals the trace contract words. `WinddError.$` is left
alone.

**D3 — `TraceEvent` (s20a; helpers in s20b).** `teProbe | teOpen | teXfer |
teFlush | teFault` (arms prefixed `te*`; `teFault` carries the seam's `fault <name> <state>` lines, which faults.nim sends through `render` to its own append, outside the Tracer). The pure `render` lives in `trace.nim`;
`emit(sink, ev)` lives in `tracewriter.nim` and takes a sink `proc(line:
string) {.raises: [], gcsafe.}`, replacing the `*Line` procs, and cli emits via
`render`. s3c has already moved the Tracer sink to `tracewriter.nim` (decided,
not cli.nim) and split `t_trace` into pure and sink halves. The parser lives in
`tests/support` (a test-only consumer), not in src. There is no `parse(render(e))
== e` claim (`OpenInfo.identity` renders lossy): the parser reads a line into a
typed key/value record, and render is tested against the hand-written goldens
in `t_trace.nim`, which stay the independent oracle (otherwise a render bug
and a parse bug would cancel). The RFC-0001 Trace kind list is checked against
`ObjectKind` by a unit test. Helper consolidation extends the existing
`tests/support/spawn.nim` and `tests/support/scratch.nim` (a `Run` type and
runner copied in five e2e files, a `scratch` wrapper in nine) as a separate
test-only slice, s20b, early; it is a declared mechanical
sweep and it is certified by the whole `tests/e2e` directory (its fence gate names `t_copy_aligned.nim`, the quipu gate field taking one file). Eases 0004 (verify
events are a new variant arm, compile-checked at every `render`).

**D4 — `ExitClass` (s21).** `ExitClass` stays a plain enum, so its ordinals
are contiguous and it indexes arrays; `exitCode` stays the one exhaustive
`case` from class to code, and is the only place a code is written.
`exitDoc: array[ExitClass, string]` generates help's exit table, each line
`exitCode(c)` beside `exitDoc[c]`, rendered sorted by `exitCode` (`errors.nim:
34-49` today, `help.nim:84-90`). A new class (0004's verify) then fails to
compile until it has both a code and a line. Making the ordinals equal the
codes was considered and rejected: it buys nothing over the `case`, and it
would force either a placeholder class for exit 5 (no producer until 0004) or
renumbering an agreed exit. e2e tests keep literal ints. Named op sets
(`setupOps`, `offsetOps`) beside `IoOp` in `errors.nim:6`.

**D5 — fault site table: deferred to RFC-0005.** Parametric faults give the
site table a consumer and a counting hook. s2b's Defect fault marker stays.

**D6 — one SI/IEC prefix table.** Low value; only if touched while doing
another slice. Not scheduled.

## Unverified Nim facts

Each of these is probed in the container by the slice that first relies on it,
before that slice writes code; a failed probe is recorded in the slice's body
and the stated fallback applies. Letters are stable across revisions, so a
removed fact leaves its letter unused.

| | Fact | First probed by | Fallback |
|---|---|---|---|
| a | `-d:release` leaves the checks on, and the project `nim.cfg` loads after the compiler's | evidenced: `C:\nim\2.2.10-patched\config\nim.cfg:72-94` in the project image turns them off only under `danger` or `quick`; s2b's `--overflowChecks:off` vector proves the lines are live | n/a |
| b | `raises: []` ignores Defects | s1: holds (`tests/compilefail/cf_defects_pass_raises.nim`) | `except Exception` stays only at the shell; the rule is unchanged |
| c | `checkMethodEffects` enforces an explicit base `raises` on overrides | evidenced by R1h: the base methods carry `{.base, raises: [], gcsafe.}` (`endpoint.nim:155-185`) | n/a |
| d | `{.borrow.}` on generic distinct types | s12a: does not hold for a generic proc (`borrow with generic parameter is not supported`, plain and `static` enum parameters alike). A concrete `proc `+`(a, b: P[spA]): P[spA] {.borrow.}` works per instantiation, and two instantiations stay apart | inline bodies, which is what s22c uses: `proc `<`[S: static Space](a, b: P[S]): bool = int64(a) < int64(b)` |
| e | `offsetOf` over a typedesc template parameter | s15 (first); s14d reuses it. Holds: `template off(T: typedesc; f: untyped): int = offsetOf(T, f)` and `sizeof(default(T).f)` / `typeof(default(T).f)` compile in the project image and give the declared offsets and types, for byte, uint32 and uint64 members; `layout.nim`'s `present` and `read` are built on them | per-struct asserts, no generic template |
| f | `requiresInit` on private-field objects inside `Result` (`Progress`) | s9: holds on the type, `The Progress type requires the following fields to be initialized: ...` for `Progress()` and for a constructor that omits a field (`initProgress` now names `shown: 0`); no `Result` carries a `Progress`, so that case never arises | `Option`-free ctor helpers; drop the pragma on that type |
| g | `{.nodiscard.}` on a `Result` alias | s6b: does not exist in Nim 2.2.10 (`invalid pragma: nodiscard` on an alias, an object type and a proc alike) | n/a: the compiler already refuses a dropped non-void value (`expression has to be used`), so a `Result` needs no pragma |
| h | `strictCaseObjects` accepts an `and` guard chain | s10: does not hold. `if o.k and o.a > 0` is `field access outside of valid case branch: o.a`, and an `if o.k:` over a bool discriminant does not prove either; plan.nim's `src.identity.kind == idKnown and ... sameFile(src.identity.file, ...)` fails the same way. A `case` on the kind proves the field in its branch, so `identity.sameIdentity` nests two cases (a func in the identity row) | nest the guards |
| j | A Defect propagating through `raises: []` frames under `--mm:orc`'s default exception mode still reaches `except` in `windd.nim` (goto-exceptions may skip error checks after raise-free calls); the outcome pins the exception mode in `nim.cfg` | s1: holds. Goto exceptions under the release flags, through two or more `raises: []` frames, by index, overflow, doAssert and raise, in a plain call, a method, a closure and a try/finally: `except` is reached and no statement after the raising call runs, only the finally. The generated C tests the error flag after every Nim call, `raises: []` included. `nim.cfg` pins `--exceptions:goto`; `--panics:on` removes that test and makes a Defect fatal where it strikes, so it stays off. Held by `tests/compilefail/cf_defect_through_raises.nim` in `t_compile_rules`; fallback not needed | `--exceptions:setjmp`, or no `raises: []` in the release build |
| k | `startProcess` with `waitForExit(timeout)` and `kill` works inside the container test runner (`execCmdEx` has no timeout) | s1: `startProcess` and `kill` work. `waitForExit(timeout)` does not fit: on Windows it kills the child at the timeout and returns 0 (a child sleeping 30 s returned 0 from `waitForExit(500)`), so a hang reads as a pass. `t_compile_rules` polls `running` against its own deadline through `tests/support/spawn.nim`, which also drains the pipes: `outputStream.readAll` returned only the child's first write. Fallback not needed | `dev.ps1` runs the compile-fail fixtures as a script step |
| l | A Defect unwinding runs destructors (the scope of the exit-6 promise) | s2b: does not hold, so the fallback applies. Under the release flags, an object with `=destroy` local to a `raises: []` frame the Defect crosses was not destroyed, in a plain frame, beside a `defer`, or around a try/finally. Destruction is not reliable in such a frame either way (a frame with further calls did run its own). The `finally` body and the `defer` always ran, and the same frame raising a tracked ValueError destroyed its local. Promised: message, exit 6, `interruptDone()`, and whatever is in a `finally`, so the drain holds; a process exit closes the handles the destructors would have | the promise shrinks to message, exit 6 and `interruptDone()` |
| m | gcsafe closure aliases that capture cli locals | evidenced at `cli.nim:209-213`: the progress closure is `raises: [], gcsafe` and captures `seen`, `prog`, `started` and `width`; no probe | n/a |
| n | A `func` can call the vendored results constructors | s7: holds. `func plan` (returns `ok`/`err`) and `func parseGnuSize` and `func parse` (the same constructors) compile with no wrapper, so the real sources are the probe: the unmutated copies pass `nim check` in t_compile_rules | n/a: the wrapper is not needed |
| o | `importc` procs without a `tags` pragma are or are not rejected under `tags: []` | s1: not rejected, and `func` does not reject them either: the compiler exempts importc from noSideEffect. A tags pragma on the importc is rejected, and `echo` carries no tag (`tests/compilefail/cf_tags_blind_spots.nim`). So `tags: []` and `func` do not prove a module avoids win32; s4's poison does. plan, admit and operands declare no importc | mark each importc used by a pure module, or move it out |
| p | The error form `{.warning[X]: error.}` is accepted per module | s10: does not exist (`undeclared identifier: 'error'`). `{.warningAsError[X]: on.}` does, per module, and by itself also enables a warning that is off by default (Uninit, UnsafeDefault, UnsafeSetLen, ProveInit). Held in one `include "warnings.inc"` per src/windd module; a pragma binds its own module, so vendor/results.nim and a test-like root keep warnings as warnings (t_compile_rules). `{.pop.}`-balanced `{.push warning[UnusedImport]: off.}` suppresses at one import | a dedicated `nim check` pass over src/ with `--warningAsError:X` |
| q | `NtStatus = distinct uint32` with `STATUS_*` literals; the sign test becomes a high-bit predicate | s11b: holds. `NtStatus(0xC0000022'u32)` is a valid `const` with no cast, `==` borrows, `Win32Code(5) == NtStatus(5)` is `type mismatch` (`[1] :c1: Win32Code`, `[2] :c2: NtStatus`), and with plain `uint32` aliases the same expressions compile, so the `not compiles(...)` checks in `t_wincodes` are red when the distinction is removed. `ntOk` (`not ntFailed(s) or s == STATUS_BUFFER_OVERFLOW`) agrees with the old int32 sign test on 0, 0x7FFFFFFF, 0x80000000, 0xFFFFFFFF, STATUS_BUFFER_OVERFLOW and STATUS_PENDING, pinned in `t_wincodes`. The `STATUS_*` constants moved from win32types.nim to wincodes.nim as `NtStatus` | `distinct int32` with a cast at the literals |
| r | `Owned[K]` generic `=destroy` resolves the per-kind `release` (mixin), with both sentinels (NULL and -1) in one fixture | s12a: holds (`tests/unit/t_owned.nim`, whose local kinds win32own has never heard of). `failure(K)` is resolved the same way. `Result[Owned[K], Cause]` works, and the value leaves it by `move(r.get)` on a `var`, since `get` on a `let` is only a view. A hook's raising `release` is only a warning, so `=destroy` goes through a non-hook generic, which refuses it per instantiation (`t_compile_rules`) | one non-generic owner per kind, same API |
| s | Borrowed `<`, `==`, `min`, `max`, `div` and `mod` for distinct `Pos[R]`/`Unit` mixing with int; a `static` enum phantom parameter on a distinct generic | s22a: the `Unit` half holds. `Unit` is `distinct int` (not generic, so `{.borrow.}` is accepted): `==` and `<` (Unit with Unit, Unit with int, int with Unit), `div` and `mod` (int or int64 by Unit, result plain) and `min` and `max` (Unit, Unit) all borrow and mix with int, pinned in `t_units`. A `Unit(0)` divisor raises DivByZeroDefect in-process under `expect` (`--panics` is off and goto exceptions reach the handler), so no child process is needed. s22c: the phantom half holds. `Pos[R: static Role] = distinct int64` with inline operator bodies (generic `{.borrow.}` is refused, fact d) compiles under strictDefs, in an object field, `Option`, array literal, `seq`, tuple and a `for` over an array; `Pos[rSrc]` against `Pos[rDst]` is `type mismatch` at assignment, constructor field, call, `==`, `<`, `>`, `-`, `+`, `min`, array, `Option` and `seq.add`, as are `Pos` to `int64` and back without a conversion, with no compiler crash. Pinned in `t_units`, `t_plan_edges` and `t_compile_rules` (`posSpaces`). The plan needed exactly the three bridges, so the spike rule did not fire | inline operator bodies; the spike rule in C2 if the phantom fails |
| t | The line a `raises`/`tags` violation message reports falls inside the inserted mutant's line range, so the harness can bind a message to its mutant by line | s1: holds; the line is the raise's or the call's own, inside the mutant, and the text carries the mutant's id through its string literal, so the harness binds by both | bind by the mutant's unique proc name in the message text only |
| w | A bare proc-type field (not `{.closure.}`) inherits the module's `{.push raises: [].}`, or needs `raises: [], gcsafe` written on the field type | s6c: inherits `raises: []` (gcsafe not probed; no rule holds it) (probed in Nim 2.2.10 with nim check: under the push a bare proc-type field rejects a raising proc, a call through it passes in a raises: [] proc, and without the push that call is refused; a lambda assigned to it inherits the push too, so a test lambda that can raise needs a wrapper) | no pragma written on the fields |
| x | A generic under `{.push raises: [].}` whose body calls mixin symbols is effect-checked per instantiation, and the adapters' procs infer empty effects before s6a and s6b push them | s29a | three non-generic overloads sharing a body template |

(`i`, the `requiresInit`-on-a-case-object fact, is dropped: s9 no longer
touches `Transfer`. The `Option[Unit]`/`requiresInit` probe is dropped with
the pragma on `Unit`. `u` is dropped because no decision hung on it, and `v`
because s32 no longer has a template that declares methods.)

## Exit table change

RFC-0001's table (0 success, 1 refusal, 2 setup failure, 3 mid-copy, 4
interrupted) is a contract. s2b adds a row and records the change as an
amendment note in `docs/rfc/0001-review.md` (heading 'Amendments', naming exit
6 and pointing here) in the same commit, so the amendment is a visible record
and not a silent edit of 0001's table text.

| Exit | Meaning |
|---|---|
| 6 | internal error: a Defect (bounds, overflow, range, `doAssert`) or a CatchableError that escaped the shell reached the top; the message says so, and whether the copy phase had completed; the target may be partial; `interruptDone()` ran, and, for a Defect during the copy phase, the engine's drain completed (the drain is a try/finally, `engine.nim:135-201`, so no in-flight I/O outlives its buffer; before the copy, s29a's stop-aware wait helper owns the one in-flight probe I/O) |

The row does not promise that every destructor ran (fact l). Why 6: exits 0-4
are taken, and RFC-0001 states RFC-0004 will take 5 for a verify mismatch, so
5 is spoken for and 6 is the next free code. A distinct code (not 3) because
exit 3 promises "the target is exactly the confirmed prefix"; a Defect makes
no such promise, and a script that retries on 3 must not retry on a bug. It is
not a Unix signal-style code (128+n) because Windows exit codes have no such
convention, and keeping the codes small and dense keeps the table readable
(70, `EX_SOFTWARE`, would be the BSD choice). `ecInternal` maps to 6 in
`exitCode`; no class exists for 5 until RFC-0004 adds one with its producer
(D4).

## RFC-0001 contracts touched

Output stays byte-identical except where a slice says so. Per contract:

- **Trace** (`0001` Trace section, `WINDD_TRACE`). No key, line or value
  changes. s3c moves `tracerFromEnv` and the file sink to `tracewriter.nim`
  (same variable, same read-once rule, IOError swallowed); s19a-s20a change how
  lines are produced (`render`), not their text. The golden literals in
  `t_trace.nim` and s0c's decoded transcripts are the oracle and are not
  regenerated. If a slice needs a trace change, it states it and amends the
  RFC-0001 Trace contract in the same commit. w10 does: a value holding
  whitespace or a double quote (an `endpoint=` spelling with a space) is
  quoted, with inner quotes doubled; every other line is as it was.
- **Exit codes** (`0001` exit table). Adds exit 6 (s2b) and nothing else;
  0-4 keep their meanings. `copyClass` keeps its truth table (3 beats 4;
  flush failure is 3) through s27a's Outcome change.
- **Help.** Gains one exit line (s2b); w9 rewords the `--transfer-size` row
  to `(rounded up to the sector size)`, and w18 words the exit table's open
  class with the one `bs=` remedy. s18a-b and s21 generate the flag and
  exit sections from tables; the generated text must equal the current text
  byte for byte, pinned by s0a's goldens. s16 adds a sentence to the
  hand-written not-supported prose (pipes and character devices are planned
  for RFC-0006), the one `Feature` help never named; `tests/golden/help.txt`
  changed by hand, and `t_operands` now holds the prose to a line for every
  `Feature`.
- **Refusals and error text** (`render`, FormatMessage text). Unchanged,
  except s11a1, both for F31: an NTSTATUS error renders as an NTSTATUS, and an
  NT access denial on a device endpoint gets the elevation hint. That hint has
  no producer on a host (w10): an unelevated device open is refused at
  `CreateFileW` with the Win32 code 5 (vectored in `unelevated_errors.ps1`),
  and no host vector has made a query on the handle that open returned
  (`queryHandleInfo`) answer `STATUS_ACCESS_DENIED`, so the NT form reaches
  `hintedOnDevice` only through the unit funnel (`t_low2_win32`, the token's
  answer supplied). And w18, for one spelling of each: the pipe and character
  device refusal now ends `(planned: RFC-0006, streams and images)`, where it
  said `streams`, so RFC-0006 has one topic everywhere; and the exit-table line
  for the open class now says `(use a smaller bs= or --transfer-size=)`, the
  text the allocation error's hint already carried, now one const. w6: an
  invalid path now reads
  `<path>: not a valid path: <FormatMessage text> (error 206)`, where it read
  `<path>: not a valid path (error 206)`. w9: the `-` refusal's topic is read
  from the featureInfo row, so it ends `(planned: RFC-0006, streams and
  images)` too (the same change w18 states for pipes). s11c2: the unmapped
  volume row of `list` ends with each fallback failure and, for an access
  denial under an unelevated token, the elevation hint.
- **Summary and progress.** Unchanged (s8 proves the `snprintf` change
  bit-exact or keeps the call).

## Testing

- **Compile-failure tests.** `tests/unit/t_compile_rules.nim` (s1) reads
  `src/windd/rules.list`, lints each listed module for its pragma lines, and
  mutates a copy of the whole `src/` tree in a unique temp directory (a
  raising proc appended to the module, for `raises`; an
  effectful call for `func`/`tags`; an `import windd/win32` for the pure set),
  runs `nim check` with explicit project flags and a timeout, and asserts
  failure with the expected message, after a positive control on the unmutated
  copy. Plain fixtures remain only for compiler facts. Fixtures and mutated
  copies are `cf_*.nim`, so `tools/container.ps1` (which discovers `t_*.nim`
  recursively) never runs them as tests.
- **Goldens.** s0a commits pure goldens (help, refusals, summary and progress
  vectors with a fixed Duration, gate `t_golden.nim`); s0c commits trace goldens
  (gate `tests/e2e/t_golden_trace.nim`), compared by decoded fields with
  `endpoint`, `id`, `mode`, `attrs` and any file id masked. Both come from the
  exe at 0007's first commit; later slices assert byte-identity against them.
- **Container gate per slice; host gates at named points.** The container
  gate (53 test files, each under the runner's 300 s per-file timeout,
  serialised by `dev.ps1`'s named mutex, `dev.ps1:110`) runs for every slice,
  from a `git worktree` at the sha it certifies. `host.yml` is dispatch-only by
  project practice, so it is dispatched at named points: after s2b, after
  s3b2, after s11c3 (s11a1 re-signs the elevation-hint predicate, and
  `tests/host/unelevated_errors.ps1:89` is the only gate that exercises it
  demoted), after s12d, after s14c and after s23 (not one dispatch after the
  whole Win32 block), and again at the certified sha. No host script exercises
  a stop, so s29a-s30b are pinned by `t_interrupt` and the unit stop tests in
  the container gate.
  `host.yml` asserts the host script set exactly, so a slice that adds a host
  script adds its row there in the same commit.
- **Unit.** The pure tests compile with `-d:winddPure` from `t_compile_rules`;
  none moves except `t_plan_edges`, which splits.
- **Bench.** `bench/checks.ps1` (s0b) records a baseline; s2b records the
  delta on the same sha with and without the check lines (process CPU time,
  median of N), and the Definition of done re-runs it.

## Order

The sequence (a topological order; slices on one line may be reordered unless a
Needs line forbids it):

1. s0a, s0b, s20b, s0c
2. s1, s2a, s2b
3. s3a, s3b1, s3b2, s3c; s31, s32, s33, s29a, s29b, s30a, s30b; s5a, s5b,
   s5c; s6a, s6b, s6c; s7, s8; s4 (the second layer); s9; s10; s15
4. Win32 block: s14a, s11a1, s11a2, s11b, s11c1, s11c2, s11c3, s12a, s12b,
   s12c, s12d, s13a, s13b, s14b, s14c, s14d
5. Domain block: s21, s18a, s18b, s18c, s17a, s17b, s16, s19a, s19b, s20a,
   s22a, s22b, s22c, s23, s24, s26, s27a, s27b, s27c
6. s28 (docs) last

Every slice body ends with a `Needs:` line naming its predecessor slices. The
profile (`rfc-flow@6`) has no slice-level dependency field (the slice table
takes id, title, state, gate and body, and `blocked_by` exists only on
documents), so the Needs lines are the record.

Hot files serialise their slices (one open branch at a time, in the Order
above), re-derived from the final slice bodies:

| File | Slices touching it |
|---|---|
| `errors.nim` | s2b, s3a, s29b, s5a, s8, s11a1, s11a2, s11b, s14c, s21, s17a, s19a, s27a |
| `plan.nim` | s1, s33, s5b, s7, s17a, s22b, s22c, s24, s26, s27c |
| `operands.nim` | s1, s31, s7, s18a, s18b, s16, s26, s27c |
| `win32.nim` | s6b, s4, s14a (first of the block), s11b, s11c3, s12a, s12b, s12c, s12d, s13a, s13b, s14b |
| `endpoint.nim` | s3c, s32, s33, s6a, s11a1, s12a, s22b, s23 |
| `cli.nim` | s2b, s3a, s3b1, s3b2, s3c, s31, s33, s29b, s30a, s11a1, s11a2, s11c3, s12a, s17a, s20a, s22b, s22c, s23, s26, s27a, s27c |
| `engine.nim` | s33, s29a, s6a, s11a1, s11c1, s12a, s22b, s22c, s23, s24, s27a |
| `help.nim` | s2b, s5a, s21, s18a, s18b, s16 |
| `devdesc.nim` | s2a, s5b, s7, s15, s22a, s22b |
| `trace.nim` | s3b1, s3b2, s3c, s33, s5c, s19a, s20a, s22b |
| `spelling.nim` | s3b1, s3b2, s5b, s17b, s16 |
| `probe.nim` | s3c, s33, s29b, s6c, s11a1, s11c3, s12d, s13a, s13b, s19a, s27b |
| `win32error.nim` | s3a, s33, s6b, s11a1, s11b, s12c, s12d |
| `win32file.nim` | s31, s32, s33, s29a, s29b, s30a, s6c, s11a1, s11a2, s11c3, s12d, s13a, s13b, s17b, s22a, s22b, s23 |
| `win32device.nim` | s3b2, s32, s33, s29b, s6c, s11a1, s11a2, s11c3, s12d, s13a, s14c, s22b, s23 |
| `faults.nim` | s2b, s3c, s32, s33, s29a, s29b, s30a, s6c, s11a1, s11b, s11c3, s12a, s12d, s13a, s23 |
| `win32io.nim` | s33, s29a, s6b, s11a1, s11c1, s12a, s12d, s23 |
| `devquery.nim` | s33, s29a, s29b, s6b, s11a1, s11a2, s11c1, s12a, s12d, s13b, s14c, s22a, s22b |
| `win32inventory.nim` | s29b, s6c, s11a1, s11c2, s12b, s12d, s13a, s14c, s22a |
| `stop.nim` | s29a, s29b, s30a, s6a, s11a1, s11a2, s11b, s11c1, s12a, s12d |
| `openplan.nim` | s3c, s31, s33, s6c, s14a, s11a1, s11a2, s11c3, s13a, s17b |
| `interrupt.nim` | s30a, s6b, s11c3, s12a, s12d |
| `win32handle.nim` | s33, s29a, s29b, s6c, s11a1, s11c3, s12a, s12d, s13a, s13b |

## Out of scope

R1h (overlapped `Io`; 0001 review; landed, it is the base). Volume typestate
(0002). `Digest` variant (0004). `runs:
seq[Run]` and parametric faults with their site table (0005).
`Extent.exUnknown` and `AccessPattern` (0006). Any feature, operand or output
change. Macros, threads and channels (see Global verdicts).
