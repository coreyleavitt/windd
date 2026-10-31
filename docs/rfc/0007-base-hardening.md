+++
type       = "rfc"
id         = "0007"
title      = "RFC-0007 — Base hardening: make the compiler enforce the base's rules before device writes land"
state      = "ready"
profile    = "rfc-flow@6"
wiring     = "unproven"
review     = "unreviewed"
size       = "l"
value      = "high"
blocked_by = ["0001"]

[[slice]]
id    = "s0a"
title = "Pure goldens from the first-commit exe: help text, every refusal message, summary and progress vectors with a fixed Duration, committed before any slice changes output"
state = "pending"
gate  = "tests/unit/t_golden.nim"
body  = "Creates tests/golden/ and tests/unit/t_golden.nim (both new). Captured from the exe built at the commit s0a lands on, which is 0007's first commit and already contains R1h1-R1h3: `windd --help` (the text help.nim renders); every refusal message (one vector per refusal site in spelling, admit, plan and operands); the summary and progress line vectors, rendered with a fixed Duration so no clock enters. t_golden.nim compares the pure renderers to those files and has no I/O beyond reading them. Modules: none in src/windd. Every later byte-identical claim in this RFC is asserted against these files; the only deliberate difference is s2b's exit-6 help line, which that slice regenerates and states. Needs: none (first commit). Gate: tests/unit/t_golden.nim."

[[slice]]
id    = "s0b"
title = "A checks benchmark: bench/checks.ps1 measures the process CPU cost of the copy loop with a recorded baseline"
state = "pending"
gate  = "bench/checks.ps1"
body  = "Creates bench/checks.ps1 (new in this slice; it is the gate: it exits non-zero if the run fails, and prints the figure). Copies a cached multi-GiB file to nul with the release exe on the host and reports process CPU time (user plus kernel), not wall time, so the figure is the CPU cost of the copy loop and not device speed. Each measurement is the median of N runs (N is stated in the script and recorded with the figure; start at N = 9). The baseline is the release exe built at s0a's commit, recorded in this RFC's Definition of done. s2b rebuilds the same sha with and without the check lines and records the delta; the decision rule is written there. Modules: bench/checks.ps1 only. Needs: none (same first-commit exe as s0a). Gate: bench/checks.ps1."

[[slice]]
id    = "s20b"
title = "Test helpers consolidated: tests/support/spawn.nim absorbs the Run, scratch, field and linesOf copies in the e2e files"
state = "pending"
gate  = "tests/e2e/t_copy_aligned.nim"
body  = "A declared mechanical sweep, test-only, early so every later e2e slice writes against one helper. Extends the existing tests/support/spawn.nim with `Run`, `run`, `scratch`, `field` and `linesOf` and deletes the copies (`Run` is declared in t_copy_aligned, t_copy_edges, t_endpoints and others; `scratch` in eight files). Modules: tests/support/spawn.nim and every e2e file that carries a copy. No src change; every e2e passes unchanged, so the slice is certified by running the whole tests/e2e directory (the quipu gate field takes one file, so it names t_copy_aligned.nim as the representative). The trace parser is not here (s20a). Needs: none. Gate: tests/e2e/t_copy_aligned.nim, with the whole tests/e2e directory run for certification."

[[slice]]
id    = "s0c"
title = "Trace goldens from the first-commit exe, compared by decoded fields with the environment-dependent fields masked"
state = "pending"
gate  = "tests/e2e/t_golden_trace.nim"
body  = "Creates tests/e2e/t_golden_trace.nim and tests/golden/trace/ (both new). Runs the exe (the one built at s0a's commit; no src change has landed since) for the e2e copy vectors with WINDD_TRACE set, decodes each line into key/value fields through tests/support/spawn.nim, and compares to the committed transcripts with these fields masked because they depend on the machine and not on the code: `endpoint` (a temp path), `id` (the identity source, fileid or index, depends on the filesystem), `mode` and `attrs` (raw kernel DWORDs of the handle) and any file id the transcript carries. Everything else (line order, `probe`, `open`, `xfer` and `flush` lines, `role`, `kind`, `unit`, `maxxfer`, `buffered`, `devtype`, `evidence`, `size`) is compared exactly. This is the oracle for every slice that says trace output is byte-identical. Modules: tests/e2e/t_golden_trace.nim, tests/golden/trace/. Needs: s0a (the exe), s20b (the spawn helpers). Gate: tests/e2e/t_golden_trace.nim."

[[slice]]
id    = "s1"
title = "Effects are compiler-checked on the real modules: {.push raises: [], tags: [].} on the first pure modules, one rules.list with a fixed row grammar, and a mutation harness over copies of the real sources"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Produces the load-bearing property first. Creates src/windd/rules.list, tests/unit/t_compile_rules.nim and tests/compilefail/ (all new). Row grammar, fixed here: `rule | module | defines | lint | mutation | expected-message`. s1 ships only the raises and tags rows; every later slice adds its own rows in its own commit. Harness: each run copies the whole src/ tree into a uniquely named temp directory (pid and counter in the name; under the temp dir, which dev.ps1 points at the container scratch disk; a pattern for it is added to .gitignore so a crashed run can never be committed; deleted after the run; the live checkout is never mutated), applies the mutations there, and runs `nim check` with the project flags passed explicitly (`--mm:orc --path:<copy>/src --path:<copy>/src/windd` plus the check lines read from nim.cfg) so sibling imports resolve. A positive control per module: the unmutated copy must pass `nim check`. Mutations bind to real code: the lint requires the push line before the first non-import declaration and no `{.pop.}`; the raises mutation inserts a raise into the body of an existing real proc and also appends one; the tags mutation is a stdlib effect (getEnv or echo), never an importc. Each mutation asserts the expected message text and that it names the mutant. Speed: per module, one `nim check --errorMax:0` with all its mutants appended as uniquely named procs, asserting each expected message by name; modules are checked concurrently with startProcess, waitForExit(timeout) and kill (execCmdEx has no timeout; fact k probes this). A slice gate runs the full lint, every positive control, the rows that slice added and one canary mutation per rule; the full sweep is the Definition-of-done run. s1 records the measured wall time of the full sweep and of the gate run, and states the budget against host.yml's 20-minute container step (host.yml:27): if exceeded, raise the step limit or split a dev.ps1 target. Completeness lint: every src/windd/*.nim is in rules.list or in a named exempt list (cli.nim, src/windd.nim, and the vendored results.nim); a new module is classified in the slice that creates it. CLAUDE.md gains the convention line and that rule in this slice. Fixtures and mutated copies are named cf_*.nim (tools/container.ps1 discovers t_*.nim recursively, so a cf_ name never runs as a test). First modules: plan.nim, admit.nim, operands.nim (one push line each, plus what the compiler then forces). Probes first: facts b, j, k and o; the s1 commit records the outcome of j before s2b is written. Modules: rules.list, t_compile_rules.nim, tests/compilefail/, CLAUDE.md, .gitignore, plan.nim, admit.nim, operands.nim. Needs: s0a, s0c. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s2a"
title = "Inventory and devdesc sums saturate, so a corrupt driver extent still prints partial data once the overflow checks turn on"
state = "pending"
gate  = "tests/unit/t_inventory_render.nim"
body  = "Decided: saturate, not validate. Every int64 sum, product and bound check that consumes a driver-returned extent or partition value (the `i64At` reads at devdesc.nim:140, :156 and :196, and their consumers in inventory.nim's `extentsByPartition` join at inventory.nim:127-135, the extents joins at inventory.nim:249 and win32inventory's size handling; the commit lists each site found) saturates at int64.high instead of wrapping, so with s2b's overflow checks a corrupt extent cannot become exit 6 where today it prints partial data (cli.nim:204, 'Partial information is still the answer'). New vector in t_inventory_render: 'corrupt extent still prints partial data' (two extents whose lengths overflow int64; the disk is listed with a saturated size and the list still exits 0). Lands before the checks turn on, so it is green on both sides of s2b. Modules: devdesc.nim, inventory.nim, tests/unit/t_inventory_render.nim. Needs: s0a. Gate: tests/unit/t_inventory_render.nim."

[[slice]]
id    = "s2b"
title = "The shipped exe keeps its runtime checks, and a Defect is a reported internal error with exit 6"
state = "pending"
gate  = "tests/e2e/t_internal_error.nim"
body  = "Modules: nim.cfg, src/windd.nim, src/windd/cli.nim, errors.nim, help.nim, faults.nim, tests/e2e/t_internal_error.nim (new), tests/unit/t_compile_rules.nim, bench/checks.ps1, docs/rfc/0001-review.md. nim.cfg: the five check lines (boundChecks, overflowChecks, rangeChecks, objChecks, fieldChecks) plus `--assertions:on`, unconditional, so unit builds and the exe are identical; only `--stacktrace:off` sits under `@if release`; never -d:danger; `--panics` stays unset (off); the exception mode is pinned in nim.cfg once fact j is probed. A lint in t_compile_rules asserts the check lines are not inside any `@if`, and a build-flag equivalence lint asserts the release exe and the seam exe differ only by -d:winddNobufSeam and that nothing in tools/container.ps1, dev.ps1 or nim.cfg sets -d:danger, --checks:off or --panics:on. src/windd.nim: the handler is total. `except Exception` (a Defect or a CatchableError that escaped) wraps installInterrupt, commandLineArgs and runCli together; inside it the message goes to stderr through output.nim inside a nested last-resort `try ... except Exception: discard`, then the exit code is 6 unconditionally; interruptDone() still runs. The message says whether the copy phase had completed: cli.nim exports a flag set when `copy` returns, so a Defect in the summary after the copy is still exit 6 but says the copy had finished. errors.nim: ExitClass gains ecInternal, mapped to 6 in exitCode. help.nim: one exit line (the golden is regenerated and the diff is that line only). faults.nim: a seam-only Defect marker whose trigger is a real IndexDefect from a bounds check on a runtime-sized seq, reached through at least two `raises: []` frames (engine, then an endpoint method, then faults), never a constant the compiler folds. Rangechecks audit: list and review every int64 to uint32/DWORD narrowing in src/windd alongside the offset math (the conversions at the ioctl and read/write sites in win32io, win32file, win32device, devquery and win32inventory, and `uint32(status)` in probe and win32handle), each either proven in range by an earlier check or accepted as a Defect. t_internal_error runs the release exe and the seam exe: bounds and overflow Defects both exit 6 with a message and no stack. Red-when-removed: it builds the seam exe a second time with `--overflowChecks:off` on the command line (which beats the cfg) and asserts the overflow case no longer exits 6. t_internal_error is also in the gates of s6a, s6b and s6c (they push raises: [] on the frames fact j is about). Bench: bench/checks.ps1 on the SAME sha built with and without the check lines; the figure is process CPU time, median of N; a delta under 2% is acceptable; above it, local `{.push boundChecks: off.}` on the named hot kernel, never global. The RFC-0001 exit-table change is recorded as an amendment note appended to docs/rfc/0001-review.md in this same commit (heading 'Amendments', naming exit 6 and pointing at this RFC's Exit table change), not as a silent edit of 0001's table text. Probe first: fact a; fact l scopes the exit-6 promise. Needs: s1 (fact j), s2a, s0a, s0b. Gate: tests/e2e/t_internal_error.nim."

[[slice]]
id    = "s3a"
title = "elevationHintApplies: one pure predicate and one combined helper used by both callers"
state = "pending"
gate  = "tests/unit/t_elevation_hint.nim"
body  = "errors.wantsElevationHint (errors.nim:68, which takes the effectful `elevated` closure) becomes `func elevationHintApplies(code: uint32; deviceEndpoint: bool): bool`; ONE combined helper in win32error.nim (`elevationHintFor`: applies, and not processIsElevated(), returns the hint) replaces the two copies of the pattern at cli.nim:37 and win32error.nim:34. The predicate keeps `uint32` here: s11a1 re-signs it on `Cause` (a double edit, accepted so this slice stays a pure split of purity from typing). Modules: errors.nim, win32error.nim, cli.nim. t_elevation_hint.nim keeps its vectors on the pure predicate. Output byte-identical. Needs: s2b. Gate: tests/unit/t_elevation_hint.nim."

[[slice]]
id    = "s3b1"
title = "Spelling is pure: classify returns the EndpointSpec variant esPath | esDisk | esVolume, and a separate qualify resolves the path"
state = "pending"
gate  = "tests/unit/t_spelling.nim"
body  = "spelling.classify (spelling.nim:49) becomes pure. Today `EndpointSpec` is an object {spelling, path, hint} (spelling.nim:14-17) and classify calls wide.fullPath (spelling.nim:78). It becomes the variant `EndpointSpec = esPath(raw) | esDisk(DiskNumber) | esVolume(VolumeRef)`. esVolume has a producer today (`vol:X`, `vol:X:`, `vol:{GUID}` are parsed, spelling.nim:61-70), so it stays, with VolumeRef = letter | guid. A separate `qualify(spec, full)` builds the open path (the extended-length form, or the UNC form, from the resolved full path) after the caller resolves; wide.fullPath (wide.nim:35, the GetFullPathNameW tuple) becomes a Result here and is called only for esPath, so failure ordering is preserved: `disk:abc` is still refused before any path call. qualify returns the existing {spelling, path} pair with the spec attached, and `isDeviceEndpoint` (spelling.nim:31) takes that pair. The GetFullPathNameW vectors of t_spelling.nim move to a non-pure test (tests/unit/t_fullpath.nim, new). The `Hint` enum itself stays until s3b2 removes it, so this slice keeps `admit` and `win32device` compiling on `spec.hint` through a derived accessor that s3b2 deletes. Modules: spelling.nim, wide.nim, cli.nim, tests/unit/t_spelling.nim, tests/unit/t_fullpath.nim. Output byte-identical. Needs: s3a. Gate: tests/unit/t_spelling.nim."

[[slice]]
id    = "s3b2"
title = "Hint removed: admit and win32device take the EndpointSpec variant, and the hk* arms that clash with win32handle's go away"
state = "pending"
gate  = "tests/unit/t_admit.nim"
body  = "A declared mechanical sweep over the Hint parameter. `Hint` and its hkPath/hkDisk/hkVolume arms (spelling.nim:9-12, which clash with win32handle's hkFileObject/hkDeviceObject) are deleted together with the accessor s3b1 kept; admit (admit.nim:19, :28: `spellingRefusal` and `admit` take `hint: Hint`) and win32device take the EndpointSpec variant instead. Modules: admit.nim, win32device.nim, spelling.nim, cli.nim, tests/unit/t_admit.nim. Output byte-identical. Needs: s3b1. Gate: tests/unit/t_admit.nim."

[[slice]]
id    = "s3c"
title = "Probed moves to probetypes.nim and the Tracer file sink moves to tracewriter.nim, so trace stops importing probe and the environment"
state = "pending"
gate  = "tests/unit/t_trace.nim"
body  = "`Probed` (probe.nim:9-14) moves to a new pure leaf probetypes.nim; ObjectKind already lives in endpoint.nim:33 (pure) and does not move. trace.nim splits: the pure formatters (probeLine at trace.nim:41 and the other *Line procs) stay; the Tracer file sink (File, writeLine, flushFile; raises IOError) and tracerFromEnv (trace.nim:22, getEnv) move to a new tracewriter.nim (decided: not cli.nim), which swallows IOError explicitly so the sink satisfies raises: []. t_trace.nim splits into a pure half (the formatters, still the byte-for-byte oracle) and a sink half (tests/unit/t_tracewriter.nim, new). probetypes.nim and tracewriter.nim are classified in rules.list in this commit (probetypes raises and tags; tracewriter raises only, since it does file I/O). Modules: trace.nim, probe.nim, probetypes.nim, tracewriter.nim, cli.nim, tests/unit/t_trace.nim, tests/unit/t_tracewriter.nim. Output byte-identical; the golden literals in t_trace.nim are unchanged and s0c compares the exe. Needs: s1, s0c. Gate: tests/unit/t_trace.nim."

[[slice]]
id    = "s5a"
title = "{.push raises: [], tags: [].} on the pure leaves: errors, identity, outcome, summary, progress, help"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "A declared mechanical sweep: one push line per module, plus the fixes the compiler forces; the modules and their rows are added to rules.list in the same commit so the lint and the mutation proof cover them. Modules: errors.nim, identity.nim, outcome.nim, summary.nim, progress.nim, help.nim. summary.nim:12's snprintf importc is s8's problem; if it blocks `tags: []` here, this slice leaves summary.nim to s8. Output unchanged. Needs: s1, s3a, s2b. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s5b"
title = "{.push raises: [], tags: [].} on the descriptor and planning layer: devdesc, inventory, spelling, probetypes, plan"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "A declared mechanical sweep, same shape as s5a. Modules: devdesc.nim, inventory.nim, spelling.nim, probetypes.nim, plan.nim (plan already carries its s1 push), rules.list. Output unchanged. Needs: s1, s2a, s3b1, s3c. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s5c"
title = "{.push raises: [], tags: [].} on the trace formatters"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "The pure formatter half of trace.nim after s3c. Modules: trace.nim, rules.list. Output unchanged. Needs: s3c, s1. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s6a"
title = "{.push raises: [].} on the engine layer: engine, endpoint, alignedbuf, nullendpoint, nobuf, seam, version"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "A declared mechanical sweep: one push line each; added to rules.list as raises-only (these modules allocate and are not in the `tags: []` set; version.nim is a constant and joins the raises row). The Observer closure typing is already in the tree (engine.nim:30) and is not repeated; BufAlloc (alignedbuf.nim:19) is `{.closure.}` without raises and gets `raises: [], gcsafe` here. Modules: engine.nim, endpoint.nim, alignedbuf.nim, nullendpoint.nim, nobuf.nim, seam.nim, version.nim. Rule note: `.get` on an err Result raises ResultDefect, a Defect, which `raises: []` allows; tryValue and expect raise ResultError and are already compile errors under `raises: []`. The rule is therefore 'check before get', which is NOT machine-enforced (review only; listed so in the property table); a `.get` on an err is a Defect and exits 6 (s2b). The gate also runs tests/e2e/t_internal_error.nim, because this slice pushes raises: [] on the frames fact j is about. Needs: s1, s2b. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s6b"
title = "{.push raises: [].} on the Win32 and shell-edge layer: win32, wide, win32error, win32io, output, devquery, interrupt"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "A declared mechanical sweep, same shape as s6a. Modules: win32.nim, wide.nim, win32error.nim, win32io.nim, output.nim, devquery.nim, interrupt.nim. The console handler in interrupt.nim (interrupt.nim:31) is `{.stdcall, raises: [].}`, not a closure pragma set: it is a plain proc registered with SetConsoleCtrlHandler and touches only atomics and importc calls (its `{.cast(gcsafe).}` block stays for the module globals it reads). Probe: fact g, `{.nodiscard.}` on a Result alias, before the slice writes code. Added to rules.list. The gate also runs tests/e2e/t_internal_error.nim. Needs: s1, s2b, s6a. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s6c"
title = "{.push raises: [].} on the handle and device adapters: win32file, win32device, win32handle, win32inventory, probe, faults"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "A declared mechanical sweep, same shape as s6a. Modules: win32file.nim, win32device.nim, win32handle.nim, win32inventory.nim, probe.nim, faults.nim. faults.nim compiles only under -d:winddNobufSeam, so its rules.list row carries that define in the `defines` column and its `nim check` uses it; the row is added in this commit. Every module except cli.nim and windd.nim now carries the push. The gate also runs tests/e2e/t_internal_error.nim. Needs: s1, s2b, s6b. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s7"
title = "func on the pure planning core: plan, admit, operands, devdesc"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "plan roundUp/floorTo/ceilTo/finalEof/windowBytes/staged/plan/skipWarning (plan.nim:49-51, :56, :63, :107, :197), admit, devdesc parsers, operands.parse/parseGnuSize become `func`. `compose` (plan.nim:112) stays a proc (it mutates through ptr). The `transfers` iterator (plan.nim:69) is marked noSideEffect. rules.list rows name the pure functions in the lint column, and the lint rejects any of them declared as `proc`; mutation row: a func calling an effectful proc is rejected. Probe: fact n, a func calling the vendored results constructors. Modules: plan.nim, admit.nim, operands.nim, devdesc.nim, rules.list. Behaviour unchanged. Needs: s5b, s1. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s8"
title = "func on the rest of the pure set, and the snprintf importc made effect-honest"
state = "pending"
gate  = "tests/unit/t_summary_render.nim"
body  = "errors exitCode/failureClass/copyClass/tidyMessage/$, identity, progress tick/finish, summary become `func`, with func-listed rows in rules.list and the lint rejecting a `proc` declaration of any of them. Blocker: summary.nim:12's snprintf importc lacks noSideEffect (and tags); first try dropping it for formatFloat (accepted only if every t_summary_render vector is bit-exact), else mark it noSideEffect and move it into win32.nim or a cstd.nim. Modules: summary.nim, errors.nim, progress.nim, identity.nim (a one-line change), tests/unit/t_summary_render.nim, rules.list. t_summary_render.nim imports outcome instead of engine (it needs only the Outcome type) so the test is pure. Summary and progress output byte-identical. Needs: s5a, s7. Gate: tests/unit/t_summary_render.nim."

[[slice]]
id    = "s4"
title = "Second layer: a poison import, driven by the same module list, rejects a pure module that reaches win32"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "The primary purity rule is s1's `tags: []` plus func; this is the cheap second layer, and it adds the poison rows to rules.list. Modules: win32.nim and wide.nim (`when defined(winddPure): {.error: \"impure import in a pure module\".}`), rules.list, t_compile_rules.nim, tests/unit/t_plan_edges.nim split with the engine half in tests/unit/t_plan_engine.nim (new). t_compile_rules runs `nim check -d:winddPure` on each pure module from rules.list; no other test files move. The pure list includes t_nobuf, t_elevation_hint and t_volume_map where their modules are pure. t_plan_edges.nim splits into pure plan vectors and engine vectors (the engine half imports engine and memendpoint and is not pure). Mutation: an `import windd/win32` appended to a copy of a pure module is rejected under -d:winddPure. Needs: s3a, s3b2, s3c, s5a, s5b, s5c, s7, s8. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s9"
title = "{.requiresInit.} on Progress, and a negative test that OsHandle is not copyable"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Progress (private fields; intervalNs = 0 divides by zero in due()) gets requiresInit. Red-when-removed row: a default-constructed `Progress()` is rejected, with a positive control (`initProgress(...)` compiles) so a typo in the mutation cannot pass. A `compiles` negative test that OsHandle (win32io.nim:19, `=copy` is an error at :30) is not copyable; s12a replaces OsHandle with `Owned[K]` and moves this test onto it. requiresInit does NOT stop `CopyPlan(len: 5)` (public fields) and Transfer has no unit field, so those are not here; the zero-unit protection is s22a's `Unit`, which divides by a stored byte value so a zero unit raises DivByZeroDefect (exit 6), loudly. Not Identity, Outcome, WinddError or OpenInfo. Modules: progress.nim, tests/unit/t_compile_rules.nim, rules.list. Probe first: fact f. Needs: s5a. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s10"
title = "Targeted warnings as errors scoped to src/windd, strictDefs and strictCaseObjects per module, so unit builds and the exe agree"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "First commit is a survey: run `nim --warning:list` and `--hint:list` in the container and record the exact names Nim 2.2.10 accepts, then count warnings per module with the candidate flags (ProveInit, UnsafeDefault, UnsafeSetLen, Uninit, CaseTransition, ResultShadowed, UnreachableCode, CStringConv, PtrToCStringConv, Deprecated, UnusedImport; hint XDeclaredButNotUsed). A global --warningAsError would also cover tests, the stdlib and vendored results.nim, so the rule is scoped per module with `{.warning[X]: error.}` pragmas on src/windd (or a dedicated `nim check` pass over src/), never editing src/vendor. tools/container.ps1 passes `--hints:off` to the exe build (line 47) and the test builds (line 84), which overrides nim.cfg: replace it with named `--hint:X:off` flags, or drop the hint-as-error rule. strictDefs and strictCaseObjects are per-module pragmas on the pure set. Red-when-removed: one mutation per enabled warning, each in rules.list, each asserting the message names the warning. Note: UnsafeSetLen interacts with 0003's slot arrays. Modules: tools/container.ps1, nim.cfg, rules.list, the src/windd modules the survey flags (budget three; split if more). Probe first: fact h and fact p (the `{.warning[X]: error.}` form). Needs: s9, s6c. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s15"
title = "devdesc reads fixed-header fields by name from a declared object; minimum lengths derive from the struct"
state = "pending"
gate  = "tests/unit/t_devdesc.nim"
body  = "`present(limit, T, f)` and `read(b, T, f)` templates over offsetOf, for the five fixed-header descriptors only; no descriptor macro. The templates live in a new pure layout.nim (devdesc does not import win32, so this slice is independent of the Win32 block); reads use copyMem into typed fields (buffers are unaligned), and BOOLEAN and bitfield members are read as bytes. This slice is the FIRST prober of fact e (`offsetOf` over a typedesc template parameter); s14d reuses the outcome. layout.nim joins rules.list (raises and tags) in this commit. Modules: devdesc.nim, layout.nim, rules.list. Every existing t_devdesc vector passes unchanged; a new vector truncates each descriptor one byte short of each field and asserts the field is absent (Option), never 0. Needs: s7, s5b. Gate: tests/unit/t_devdesc.nim."

[[slice]]
id    = "s14a"
title = "win32.nim splits mechanically into win32types.nim and the importc declarations"
state = "pending"
gate  = "tests/unit/t_devicecap.nim"
body  = "First in the Win32 block, before codes, handles and flags, because every later Win32 slice edits one half or the other. A pure move: the types, constants and layout asserts (win32.nim:60-69, :218, :242, :312) go to win32types.nim; the importc declarations stay in win32.nim, using `{.push stdcall.}`/`{.push dynlib.}` blocks, no importc macro; win32.nim re-exports win32types so call sites do not change. Header-importc structs are not adopted. win32types.nim is pure and is NOT poisoned (pure modules may import it; only win32.nim and wide.nim carry the poison); it joins rules.list with raises and tags rows in this commit, and a positive control proves a pure module can import it. Modules: win32.nim, win32types.nim, rules.list. Serialise with every other win32.nim edit (see Order). No behaviour change. Needs: s4, s6b, s10, s15. Gate: tests/unit/t_devicecap.nim."

[[slice]]
id    = "s11a1"
title = "Cause on WinddError, fixing F31: a declared mechanical sweep over every site that sets or reads code"
state = "pending"
gate  = "tests/unit/t_errors_render.nim"
body  = "A declared mechanical sweep. `Cause = oNone (message only, no OS code) | oWin32(code: Win32Code, text) | oNt(status: NtStatus, text) | oOwn(why: OwnReason)` replaces `code: uint32` and `msg` on the flat WinddError, which becomes {op, role, endpoint, at, context (the caller's words), cause, hint}. About eleven windd-own message producers exist (nullendpoint.nim:20, tests/support/memendpoint.nim:35 and :56, win32file.nim:69 and :121, engine.nim:45, endpoint.nim's default start, probe.nim:78; Refusals from spelling and plan are not WinddErrors and are not here), so the message-only arm is live. FormatMessage text is resolved once, at the funnel, into the Cause. OwnReason has only `targetChanged` in this slice (set beside ekTargetChanged at win32file.nim:133 and :154; its reader arrives in s11a2); the short-reply arm arrives in s14c with its producer. One `inContext(r, op, role, off, spelling)` lift replaces the six-argument win32Error funnel (win32error.nim:7). errors.`$` becomes an exhaustive case on the origin (errors.nim:111-112 today appends '(error N)' for any nonzero code); `isCancelled(e)` replaces `error.code == errCancelled` (engine.nim:39, :133, :151). The elevation check (errors.nim:68, cli.nim:37, win32error.nim:34) is re-signed on Cause. The two NTSTATUS producers (probe.nim:17-18 and win32handle.nim:73-76) set oNt, so an NTSTATUS can no longer be rendered through FormatMessage as a Win32 code; unit vector: an NtStatus renders as its NTSTATUS text. At this slice Win32Code and NtStatus are not yet distinct types: oWin32 carries a uint32 and oNt an int32 until s11b. Sites (re-grep at the start of the slice): src/windd errors, probe, win32handle, win32error, engine, cli, nullendpoint, nobuf, win32file, win32device, win32io, faults, inventory (ListFailure, inventory.nim:83, its render reads code at :210), win32inventory; tests t_errors_render, t_engine_aligned, t_engine_slots, t_elevation_hint, t_plan_edges, t_manual_wait, t_overlapped, and tests/support manualendpoint and memendpoint. Rendered output otherwise byte-identical. Needs: s3a, s8, s6c, s14a. Gate: tests/unit/t_errors_render.nim."

[[slice]]
id    = "s11a2"
title = "ErrorKind removed: failureClass and render read the Cause"
state = "pending"
gate  = "tests/unit/t_errors_render.nim"
body  = "`failureClass` (errors.nim:49-56, which tests `e.kind == ekTargetChanged` at :54) and `$` (errors.nim:94) read `oOwn(targetChanged)` instead; `ErrorKind` (errors.nim:9) and its two producers (win32file.nim:133, :154) are deleted. Modules: errors.nim, win32file.nim, tests/unit/t_errors_render.nim. Behaviour unchanged (exit 1, same text). Needs: s11a1. Gate: tests/unit/t_errors_render.nim."

[[slice]]
id    = "s11b"
title = "wincodes.nim: Win32Code and NtStatus as distinct types with one spelling of each code, getLastErrorRaw, lastError and lastCause"
state = "pending"
gate  = "tests/unit/t_errors_render.nim"
body  = "New pure leaf wincodes.nim (in rules.list in this commit): `Win32Code = distinct uint32`, `NtStatus = distinct uint32` with the STATUS literals (STATUS_BUFFER_OVERFLOW, STATUS_PENDING; the sign test `ntOk` becomes a high-bit predicate on the distinct value, win32handle.nim:21), one spelling of 87, 5, 1117, 33, 50 and the rest. Replaces the duplicated literals in nobuf.nim:14-15, nullendpoint.nim:12 and faults.nim:39. `getLastErrorRaw` is the importc (win32.nim:128, DWORD); `lastError(): Win32Code` and `lastCause(): Cause` live in win32error.nim (they need Cause; wincodes stays pure). win32.nim's `getLastError` stays for this slice as a one-line alias over getLastErrorRaw so the layer slices can move their callers one layer at a time; s11c3 deletes it with the last caller. Adopted where codes are duplicated: errors.nim and the inContext funnel. The win32.nim ERROR_* and STATUS_* constants (win32.nim:73-77, :104-108, :254-258) are NOT converted here; each layer slice moves its users and s11c3 deletes them. Probe first: fact q. Modules: wincodes.nim, nobuf.nim, nullendpoint.nim, faults.nim, errors.nim, win32error.nim, win32.nim, rules.list. Needs: s11a2. Gate: tests/unit/t_errors_render.nim."

[[slice]]
id    = "s11c1"
title = "Cause through the I/O layer: win32io, devquery, alignedbuf, engine, and R1h's literals in them"
state = "pending"
gate  = "tests/unit/t_engine_aligned.nim"
body  = "A declared mechanical sweep. `Result[_, Win32Code]` surfaces become `Cause` at their public surface: devquery `IoctlResult` (devquery.nim:15), alignedbuf `AllocResult` and `BufAlloc` (alignedbuf.nim:19), engine `allocFailure` (engine.nim:41), win32io. R1h's literals move to wincodes in these modules: ERROR_IO_PENDING, ERROR_HANDLE_EOF, STATUS_PENDING and ERROR_NOT_FOUND at win32io.nim:60, :63, :72, :81 and :96, ERROR_IO_PENDING at devquery.nim:30, and the 995 at engine.nim:39 (already gone through isCancelled in s11a1). Modules: win32io.nim, devquery.nim, alignedbuf.nim, engine.nim, tests/unit/t_engine_aligned.nim. Needs: s11b. Gate: tests/unit/t_engine_aligned.nim."

[[slice]]
id    = "s11c2"
title = "Cause through win32inventory"
state = "pending"
gate  = "tests/unit/t_inventory_render.nim"
body  = "win32inventory.nim's `listError` and `problemText` (win32inventory.nim:50-53) and the nine ERROR_* comparisons (win32inventory.nim:135, :191-192, :212, :254, :272, :287, :314) move to Cause and wincodes; `ListFailure` (inventory.nim:83) carries a Cause. Modules: win32inventory.nim, inventory.nim, tests/unit/t_inventory_render.nim. Output byte-identical. Needs: s11b. Gate: tests/unit/t_inventory_render.nim."

[[slice]]
id    = "s11c3"
title = "Cause through the open path: probe, wide, win32file, win32device, win32handle; the old constants and the getLastError alias deleted"
state = "pending"
gate  = "tests/unit/t_errors_render.nim"
body  = "probe.nim:76 (ERROR_FILE_NOT_FOUND/ERROR_PATH_NOT_FOUND), wide.nim:35 (`fullPath`'s DWORD code) and wide.nim:49 (`messageFor`), win32file.nim:116, win32device.nim:63, and win32handle.nim:23-30 move to Cause and wincodes. This is the last user of the win32.nim ERROR_* and STATUS_* constants and of the transitional `getLastError` alias, so both are deleted here. Modules: probe.nim, wide.nim, win32file.nim, win32device.nim, win32handle.nim, win32.nim. Needs: s11c1, s11c2. Gate: tests/unit/t_errors_render.nim."

[[slice]]
id    = "s12a"
title = "EventHandle and Owned[K]: one owner for every kind, events and R1h's Waitable first, ThreadHandle for the duplicated main-thread handle"
state = "pending"
gate  = "tests/unit/t_overlapped_handle.nim"
body  = "A declared mechanical sweep for the event path. Raw per-kind types (`EventHandle`, `FileHandle`, `FindHandle`, `DevInfo`, `TokenHandle`, `ThreadHandle`, all `distinct pointer`, in win32types.nim) are borrowed views: they are what C-layout fields and call arguments hold (Overlapped.hEvent at win32.nim:10, Io.wake at endpoint.nim:76, waitAny's argument at win32io.nim:98). One generic owner `Owned[K]` in a new win32own.nim: `=destroy` calls the kind's `release` (resolved by mixin per kind), `=copy` is an error, `adopt(raw): Result[Owned[K], Cause]` is the only way in and checks the kind's sentinel once, `borrow(o): K` is explicit. `Waitable` (endpoint.nim:55) becomes `EventHandle`; the kind-erased `toWait` view is dropped because waitAny takes only events. Events fail with NULL. The existing OsHandle (win32io.nim:19-30) is replaced by `Owned[EventHandle]`, and s9's non-copyable test moves onto Owned. The R1h3 duplicated main-thread handle (interrupt.nim:13, mainThreadHandle at interrupt.nim:25, closed at :61-63) is a ThreadHandle (NULL sentinel). Fact r is probed with a fixture that holds BOTH sentinels (NULL and INVALID_HANDLE_VALUE) in one file, so the per-kind release dispatch is proven once for the whole family. Modules: win32types.nim, win32own.nim (new, in rules.list), win32.nim, win32io.nim, interrupt.nim, devquery.nim, endpoint.nim, engine.nim, cli.nim, tests/unit/t_overlapped_handle.nim, tests/unit/t_manual_wait.nim, tests/support/manualendpoint.nim. Probe first: facts d and r. Needs: s11c3, s14a. Gate: tests/unit/t_overlapped_handle.nim."

[[slice]]
id    = "s12b"
title = "FindHandle and DevInfo: owned, failing with INVALID_HANDLE_VALUE"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "FindHandle (FindFirstVolume) and DevInfo (SetupDiGetClassDevs) are adopted through `Owned[K]` with the INVALID_HANDLE_VALUE (-1) sentinel (win32inventory.nim:123 and :285 compare against invalidHandleValue). Red-when-removed rows in rules.list: `closeHandle(findHandle)` is rejected (wrong handle kind); an event passed where a file is wanted is rejected (this half lands fully in s12d). Modules: win32.nim, win32types.nim, win32inventory.nim, rules.list. Needs: s12a. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s12c"
title = "Token and standard handles typed"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "The process token (TokenHandle, NULL on failure; win32error.nim:15-26) and the std handles (output.nim). Red-when-removed row: a TokenHandle passed to closeHandle for another kind is rejected. Modules: win32.nim, win32types.nim, win32error.nim, output.nim, rules.list. Needs: s12a. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s12d"
title = "FileHandle, one atomic change across its modules, last and alone; raw Handle deleted or private"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Files fail with INVALID_HANDLE_VALUE (-1). `Handle = pointer` (win32.nim:5) stops being the file handle everywhere: about nine modules change in one commit (win32, win32io, win32file, win32device, win32handle, win32inventory, devquery, probe, win32error) because a half-converted tree does not compile. Last in the handle family and alone in its branch. End state: raw `Handle` is deleted or private to win32.nim, with every residual user listed in the commit: the GetCurrentProcess pseudo-handle (win32.nim:330), the SetupDiGetClassDevsW `hwnd` parameter (win32.nim:275), and ntOpenSymbolicLinkObject's out handle (win32.nim:318, used at win32inventory.nim:235). Behaviour unchanged. Red-when-removed row completes the s12b pair: an event passed as a file is rejected. Needs: s12b, s12c. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s13a"
title = "A typed createFile(path, Access, ShareMode, Disposition, OpenFlags) over the raw importc"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Access, ShareMode and OpenFlags as distinct DWORD types with `or` borrowed within a type only (FILE_FLAG_WRITE_THROUGH == GENERIC_READ bitwise, win32.nim:102 and :91; createFileW takes five DWORDs), a Disposition enum. The flags parameter is renamed FileFlags to OpenFlags: it mixes FILE_FLAG_*, FILE_ATTRIBUTE_* and SECURITY_SQOS, and OVERLAPPED is now always present (R1h1). Mutation row: an Access passed where OpenFlags is expected is rejected. Modules: win32types.nim, win32.nim, win32file.nim, win32device.nim, win32inventory.nim, win32handle.nim. Trace output unchanged (the mode DWORD is still the raw value). Needs: s12d. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s13b"
title = "Info classes and getInfoEx[T] / ntQueryInfo[T] returning Cause, with a size taken from sizeof T"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "ExInfoClass, NtFileClass and NtFsClass enums (FileStorageInfoClass and FileModeInformationClass are both 16, for different APIs), `cls(_: typedesc[T])` binding class to struct, `getInfoEx[T](h): Result[T, Cause]` and `ntQueryInfo[T]`, with `when not compiles(cls(T)): {.error: \"no info class registered for this type\".}` as a one-line static error with a custom message. Red-when-removed row: getInfoEx on an unregistered type fails with that message. Modules: win32types.nim, win32.nim, win32file.nim, devquery.nim, win32handle.nim, probe.nim, rules.list. Needs: s11c3, s13a. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s14b"
title = "ctlCode takes enums: eight equality vectors against the literals it replaces"
state = "pending"
gate  = "tests/unit/t_devicecap.nim"
body  = "`func ctlCode(dev: DeviceType, fn: uint16, meth: IoMethod, acc: CtlAccess): uint32` in win32types.nim replaces the 8 hex IOCTL/FSCTL literals (win32.nim:203-207, :250-251, :295). `CtlAccess` is a separate enum, distinct from s13a's file `Access` DWORD type. Unit vector: every ctlCode result equals the literal it replaces. Modules: win32types.nim, win32.nim, tests/unit/t_devicecap.nim. Needs: s13a. Gate: tests/unit/t_devicecap.nim."

[[slice]]
id    = "s14c"
title = "Ioctl[O] with one call path on the overlapped ioctl, a void-output form, and the short reply as Cause"
state = "pending"
gate  = "tests/unit/t_devicecap.nim"
body  = "`Ioctl[O] = distinct uint32` with `call[O](h, c): Result[O, Cause]` over the overlapped ioctl (devquery.nim:15), handling fixed-size replies and the short-reply check once (a short reply is a new OwnReason arm, added here with its producer). A void-output form covers FSCTL_ALLOW_EXTENDED_DASD_IO. There is NO input parameter: no consumer passes input today (every call passes nil, 0), so the input type arrives with its first consumer in RFC-0002 (recorded in the 0002 table below). Three fixed-size consumers today: IOCTL_DISK_GET_LENGTH_INFO (win32device.nim:80), IOCTL_STORAGE_GET_DEVICE_NUMBER (win32inventory.nim:158), FSCTL_ALLOW_EXTENDED_DASD_IO (win32device.nim:99). Variable-length replies keep the bytes path into devdesc. Modules: devquery.nim, win32device.nim, win32inventory.nim, win32types.nim. Needs: s14b, s12d, s11c3. Gate: tests/unit/t_devicecap.nim."

[[slice]]
id    = "s14d"
title = "sdkLayout: offsetOf asserts beside the sizeof asserts for hand-laid structs"
state = "pending"
gate  = "tests/unit/t_devicecap.nim"
body  = "A `sdkLayout` template puts `offsetOf` asserts beside the existing `sizeof` asserts (win32.nim:60-69, which move to win32types.nim in s14a) for consumed fields of hand-laid structs. These are static checks, not a gated rule (no rules.list row; they fail the build of win32types.nim). Reuses s15's fact e outcome (it does not probe it first). Modules: win32types.nim. Needs: s14a, s15. Gate: tests/unit/t_devicecap.nim."

[[slice]]
id    = "s21"
title = "exitCode stays the one class-to-code mapping; help's exit table is generated from exitDoc, sorted by code; named op sets beside IoOp"
state = "pending"
gate  = "tests/unit/t_errors_render.nim"
body  = "ExitClass stays a plain enum (contiguous ordinals, so it indexes arrays) and `exitCode` stays the single exhaustive `case` from class to code; `exitDoc: array[ExitClass, string]` with help printing `exitCode(c)` beside `exitDoc[c]`, rendered sorted by exitCode so the table order is the code order whatever the enum order; e2e tests keep literal ints as the oracle. A new class (0004's verify) fails to compile until it has a code and a line. Red-when-removed row: an ExitClass member with no exitCode arm or no exitDoc row is rejected (mutation appends a member to a copy). setupOps and offsetOps named beside IoOp in errors.nim (IoOp is at errors.nim:6, not endpoint.nim). Modules: errors.nim, help.nim, rules.list. Help text byte-identical against s0a's golden (with s2b's exit-6 line). Needs: s2b, s8. Gate: tests/unit/t_errors_render.nim."

[[slice]]
id    = "s18a"
title = "Operand tables: string-valued enums listing every known spelling, parseFlags driven by one FlagSpec, an Operand enum with doc rows"
state = "pending"
gate  = "tests/unit/t_operands.nim"
body  = "Each enum-valued operand (Conv, IFlag, OFlag, Status; operands.nim:20-23) is a string-valued enum listing EVERY known spelling, supported, planned and out of scope, with one table `array[T, Row]` where a Row carries doc, `Support` and the refusal flavour (showUsage or not, so messages stay byte-identical: the usage flavour is `usageErr`, the refusal flavour `refusalErr`, operands.nim:196-197). `Support = supported | planned(rfc: int, topic: string) | outOfScope`. The rows are exactly today's accepted and refused spellings (the convRefusals and oflagRefusals tables, operands.nim:177-185): no new spellings. `stDefault` (operands.nim:23) is not a spelling: Status becomes `Option[Status]` at the parse boundary. One const `FlagSpec[T] = (noun, rows: array[T, Row], multi: bool)` drives `parseFlags[T: enum]` (strict, not strutils.parseEnum, which normalises case and underscores and would accept `skipbytes`); the nouns keep 'invalid input flag', 'invalid output flag' and 'invalid conversion', and `status=` keeps today's comma-list, last-wins behaviour (operands.nim:306-312). The private `Owner` type (operands.nim:173-179), `refusalFor` and the five copied split loops go away. An `Operand` enum (if, of, bs, ibs, obs, skip, seek, count, conv, iflag, oflag, status, ...) with doc rows replaces `acceptedOperands` (help.nim:13, 29 rows) and `usageSynopsis` (operands.nim:43), and makes the parse loop an exhaustive case. Operand-parse errors stay UsageError rendered from the table, not Why. Red-when-removed row: an operand enum member with no table row is a compile error (the mutation appends a member to a copy). Unit vector: `skipbytes` and `SKIP_BYTES` are refused. Modules: operands.nim, help.nim, tests/unit/t_operands.nim, rules.list. Help output byte-identical against s0a. Needs: s7, s21. Gate: tests/unit/t_operands.nim."

[[slice]]
id    = "s18b"
title = "A Switch enum and generated help for the one-line rows; the Not-supported paragraph stays hand-written behind a drift test"
state = "pending"
gate  = "tests/unit/t_golden.nim"
body  = "A `Switch` enum plus doc table covers --help, --version and --transfer-size (0002 adds --yes and --allow-fixed as rows). Help generation consumes the Operand and Switch rows for the one-line rows; help is hand-wrapped, so byte-identity is achieved by doc strings that carry their line breaks (relocated, not reflowed). The 'Not supported' paragraph (help.nim:74-77) stays hand-written; a drift test asserts every non-supported row appears in it and every entry in it has a non-supported row. Modules: operands.nim, help.nim, tests/unit/t_golden.nim. Help byte-identical against s0a. Needs: s18a. Gate: tests/unit/t_golden.nim."

[[slice]]
id    = "s18c"
title = "The help-example test becomes a unit test"
state = "pending"
gate  = "tests/unit/t_operands.nim"
body  = "The e2e `every help example parses` (tests/e2e/t_operands.nim:535-540, 29 spawns) is converted to a pure unit test over the Operand rows' example strings, and the e2e copy is deleted. Modules: tests/e2e/t_operands.nim, tests/unit/t_operands.nim. Needs: s18a. Gate: tests/unit/t_operands.nim."

[[slice]]
id    = "s17a"
title = "refusal.nim: Why and Refusal with render in one leaf, plan's refusals first, with a transitional wText arm"
state = "pending"
gate  = "tests/unit/t_plan_edges.nim"
body  = "A declared mechanical sweep over plan's refusal sites. New leaf refusal.nim (in rules.list) holds `Why`, `Refusal` and `render`; `Refusal` moves out of errors.nim (errors.nim:24-31) and becomes `{why: Why, role: Option[Role]}`. `Why` carries plan's arms (plan.nim:111-180: unverifiable identity, missing capability, transfer cap too small, no length, same file, overlap) plus a transitional `wText(msg)` arm whose only producers are admit and spelling until s17b deletes it. A variant only where a reason carries data; render is an exhaustive case; one golden-render test keeps the text byte-identical. Modules: refusal.nim, errors.nim, plan.nim, cli.nim (render call), tests/unit/t_plan_edges.nim, rules.list. Needs: s18c, s7, s11a2. Gate: tests/unit/t_plan_edges.nim."

[[slice]]
id    = "s17b"
title = "Admit and spelling refusals converted to Why values; wText deleted"
state = "pending"
gate  = "tests/unit/t_admit.nim"
body  = "The refusals of admit.nim and spelling.nim become Why values rendered through refusal.nim and `wText` is deleted. Every existing message asserted byte-identical through render. Red-when-removed row: a Why arm without a render arm is a compile error (the mutation appends an arm to a copy). Modules: admit.nim, spelling.nim, refusal.nim, tests/unit/t_admit.nim, tests/unit/t_spelling.nim, rules.list. Needs: s17a, s3b2. Gate: tests/unit/t_admit.nim."

[[slice]]
id    = "s16"
title = "Feature lands once as a Why arm: stdin, stdout, device target, pipe"
state = "pending"
gate  = "tests/unit/t_operands.nim"
body  = "`Feature = fStdin | fStdout | fDeviceTarget | fPipe` with a table `featureInfo: array[Feature, tuple[rfc: string, what: string]]` lives in refusal.nim and is ONE `wFeature(f: Feature)` arm of Why (not a separate type with its own render). Producers: spelling.nim:51 (stdin/stdout `-`), admit.nim:17 and :34 (device target; pipes and character devices). The two usage-text sites for a missing if= or of= (operands.nim:316-321) render the same table text but stay UsageError (operand-parse errors are not Why). The 'Not supported' prose in help.nim (:72-77) stays hand-written and s18b's drift test is extended to the Feature rows. Modules: refusal.nim, operands.nim, admit.nim, spelling.nim, help.nim, tests/unit/t_operands.nim. Refusal text byte-identical (golden); a unit test asserts every Feature has an owner RFC id and a help line. Needs: s17b, s18b. Gate: tests/unit/t_operands.nim."

[[slice]]
id    = "s19a"
title = "String enums where a case maps members to words, part one: ObjectKind and Role"
state = "pending"
gate  = "tests/unit/t_trace.nim"
body  = "ObjectKind (endpoint.nim:33; the case is trace.probeLine, trace.nim:41-50) and Role (errors.nim:7; trace spelling `src`/`dst` plus `roleNoun: array[Role, string]` for prose) become string-valued enums. A unit test asserts that `$member` equals the trace contract words. WinddError.$ is left alone. Modules: endpoint.nim, trace.nim, errors.nim, tests/unit/t_trace.nim. Output byte-identical. Needs: s5c, s11a2. Gate: tests/unit/t_trace.nim."

[[slice]]
id    = "s19b"
title = "String enums where a case maps members to words, part two: IdSource and BusType"
state = "pending"
gate  = "tests/unit/t_inventory_render.nim"
body  = "IdSource (identity.nim:8; sourceName :56) and BusType (inventory.nim:64; busName :137, 20 arms) become string-valued enums, with a unit test that `$member` equals the words the trace and the list output use. Modules: identity.nim, inventory.nim, tests/unit/t_inventory_render.nim. Output byte-identical; t_trace and t_inventory_render vectors unchanged. Needs: s8, s19a. Gate: tests/unit/t_inventory_render.nim."

[[slice]]
id    = "s20a"
title = "TraceEvent with a pure render in trace.nim and emit in tracewriter.nim; the parser lives in tests/support"
state = "pending"
gate  = "tests/unit/t_trace.nim"
body  = "`TraceEvent` (arms prefixed `te*`: teProbe | teOpen | teXfer | teFlush) replaces the *Line procs. `render` (pure) is in trace.nim; `emit(sink, ev)` is in tracewriter.nim and takes a sink `proc(line: string) {.raises: [], gcsafe.}`; cli emits via render. The parser is test-only, so it lives in tests/support (trace_parse.nim, new in this slice), not src. No `parse(render(e)) == e` claim (OpenInfo.identity renders lossy): the parser reads a line into a typed key/value record, and render is tested against the hand-written goldens in t_trace.nim, which stay the independent oracle. The RFC-0001 Trace kind list is checked against ObjectKind by a unit test, not a static. Modules: trace.nim, tracewriter.nim, cli.nim, tests/support/trace_parse.nim, tests/unit/t_trace.nim. WINDD_TRACE output byte-identical (s0c). Needs: s3c, s19a, s20b, s0c. Gate: tests/unit/t_trace.nim."

[[slice]]
id    = "s22a"
title = "units.nim: Unit replaces devdesc.isUnit, with toUnit returning Option[Unit]"
state = "pending"
gate  = "tests/unit/t_units.nim"
body  = "New units.nim (in rules.list): `Unit` (a power of two, 512..64K) stores the BYTE VALUE and every use divides or takes mod by it, so a zero unit raises DivByZeroDefect (exit 6), loudly; there is no 'store a shift' alternative and no `requiresInit` on Unit (it would force every Geometry construction to change for a state the first test catches). `toUnit(uint32): Option[Unit]` replaces devdesc.isUnit (devdesc.nim:50) at its call sites (devquery.nim:49, :54, :58; win32file.nim:67; win32inventory.nim:113). Geometry.unit stays `int` in this slice (s22b retypes it). Borrowed `<`, `==`, `min`, `max`, `div` and `mod` against int are probed first (fact s). Modules: units.nim, tests/unit/t_units.nim (new), devdesc.nim, devquery.nim, win32file.nim, win32inventory.nim, rules.list. Needs: s15, s11c3. Gate: tests/unit/t_units.nim."

[[slice]]
id    = "s22b"
title = "Geometry in one atomic sweep: Unit, Extent, a derived srcEnd, and TransferLimit"
state = "pending"
gate  = "tests/unit/t_plan_edges.nim"
body  = "A declared atomic, mechanical sweep (it folds the old s25). `Geometry.unit: Unit` (endpoint.nim:42); `Geometry.length` becomes `Extent = exKnown(int64) | exUnbounded` (files and devices are known; nul is unbounded) replacing `Option[int64]` (endpoint.nim:41), `oldLen = length.get(0)` (plan.nim:182) and the `srcEnd = int64.high` sentinel (plan.nim:184-186), which is DELETED: srcEnd is derived from the Extent. `TransferLimit` replaces `maxTransfer = int.high` (endpoint.nim:43; the name avoids a clash with Cap) as a named unlimited-or-bytes type. exUnknown, AccessPattern, plan() refusing skip/seek on a sequential endpoint, and optional progress totals MOVE to RFC-0006 s1 (named in its body). Every Geometry construction: nullendpoint.nim:15, win32device.nim:113, win32file.nim:227, tests/support/memendpoint.nim:26, tests/support/manualendpoint.nim:27, and the test literals. Every reader: cli.nim:79 and :141, plan.nim (many), engine.nim, endpoint.nim:113 and :124-125, faults.nim:57, trace.nim (the open line's unit and maxxfer), nullendpoint.nim:25, and the test files t_engine_aligned, t_engine_slots, t_overlapped_handle, t_devicecap, t_trace, t_plan_edges (re-grep at the start of the slice). Trace output byte-identical. Modules: endpoint.nim, plan.nim, cli.nim, engine.nim, nullendpoint.nim, win32device.nim, win32file.nim, faults.nim, trace.nim, tests/support/memendpoint.nim, tests/support/manualendpoint.nim and the unit tests above. Lands before RFC-0006. Needs: s22a, s11c3, s19a. Gate: tests/unit/t_plan_edges.nim."

[[slice]]
id    = "s22c"
title = "Pos[S] through plan, engine, cli and the test literals, with the three cross-space bridges"
state = "pending"
gate  = "tests/unit/t_engine_aligned.nim"
body  = "A declared atomic, mechanical sweep. Phantom `Pos[S: static Space]` (`Space = spSrc | spDst`), `Pos + int64 -> Pos`, `Pos - Pos -> int64` (same space only), no Len type. The three cross-space operations in plan are named functions: `skew(a: Pos[spSrc], b: Pos[spDst])` (the shift test at plan.nim:151), `rebase` (the source window start from the target position, plan.nim:81) and `overlapsAhead` (the same-file overlap test, plan.nim:176). Enforcement is at the one place the sides meet: typed issuers in the engine (`issueRead(src, io, off: Pos[spSrc], ...)`; the merge read on the target takes Pos[spDst]) convert to the untyped method call (engine.nim:126 and :148 pass t.srcOff today), so `src.start(io, ioRead, t.dst.off, ...)` is a compile error. This REVERSES round 1's untagged choice, on evidence: distinct read/write windows do not stop that call. No ReadWindow/WriteWindow types. Spike rule: if the plan needs more than these three bridges, fall back to untagged Pos and strike the property-table row. Red-when-removed row: `Pos[spSrc]` where `Pos[spDst]` is wanted is rejected. Note for 0004: verify plans re-read the target as a source, so its positions are spSrc in the verify plan. Explicit `$` keeps trace output unchanged. Modules: plan.nim, engine.nim, cli.nim, tests/unit/t_plan_edges.nim, tests/unit/t_engine_aligned.nim, tests/unit/t_compose.nim, tests/support/memendpoint.nim (literals). Probe first: fact s. Needs: s22b. Gate: tests/unit/t_engine_aligned.nim."

[[slice]]
id    = "s23"
title = "Io.off and start retyped at the endpoint boundary, in one atomic sweep"
state = "pending"
gate  = "tests/e2e/t_copy_aligned.nim"
body  = "A declared atomic, mechanical sweep. `Io.off` (endpoint.nim:72) and the `off` parameter of `start` (endpoint.nim:150, win32io.nim:45) become a space-erased `FileOff` (a byte offset into the endpoint's own object; the method is shared by both roles, so the tag is erased exactly here and only the engine's typed issuers (s22c) can construct one from a Pos[S]); the Observer's `dstOff` (engine.nim:30) becomes Pos[spDst]. The adapters that build an OVERLAPPED split the offset from FileOff (win32io.nim:52-53). Modules: faults.nim, nullendpoint.nim, win32io.nim, win32device.nim, win32file.nim, endpoint.nim, engine.nim, cli.nim (the Observer closure, cli.nim:152), tests/support/memendpoint.nim, tests/support/manualendpoint.nim and the unit tests that call start. Unchanged e2e; trace byte-identical. Needs: s22c, s12d. Gate: tests/e2e/t_copy_aligned.nim."

[[slice]]
id    = "s24"
title = "Plan variants: EofPolicy as a two-member enum and a staging-tagged Transfer"
state = "pending"
gate  = "tests/unit/t_plan_edges.nim"
body  = "`EofPolicy = eofTruncate | eofKeep` (a two-member enum) replaces `notrunc: bool` (plan.nim:14 in PlanRequest, :46 in CopyPlan), and `truncateTo` (plan.nim:47) is deleted: its value is always dstOff. Transfer stays one type with `case staging: sDirect | sStaged`, targetReads present only in sStaged, replacing the `staged()` predicate over four fields (plan.nim:105-108); the strictCaseObjects guards in engine are planned in this slice. Enum prefixes: no new ek*/ev* clashes (use eof*, te* or pure enums). Modules: plan.nim, engine.nim, tests/unit/t_plan_edges.nim. Pure refactor under the plan unit tests: every vector and e2e vector passes unchanged. Probe first: fact h. Needs: s22c, s10. Gate: tests/unit/t_plan_edges.nim."

[[slice]]
id    = "s26"
title = "Operands: counts resolve to bytes in parse's epilogue, and Operands is a variant on action"
state = "pending"
gate  = "tests/unit/t_operands.nim"
body  = "No Quantity type. skip, count and seek resolve to bytes in parse's epilogue (after the operand loop, operands.nim:316 onward, where skipB/countB are folded at :331-332), so the _bytes flags never exist after parse and `toPlanRequest` (operands.nim:356; the flag consumers are :359-361) becomes a field copy. Overflow of skip or seek is a refusal there, as today (mulBytes at operands.nim:362-365); a count past any possible source keeps its documented clamp to maxByteOffset (operands.nim:366-369), because that is deliberate GNU behaviour and the goldens are byte-identical. `Operands` is a variant on action: aCopy carries the payload; aHelp, aVersion and aList carry none. No distinct BlockSize. Note for 0003: bs=auto. Note for 0002: guards key on the device number read from the opened handle, never the spec. Modules: operands.nim, plan.nim (PlanRequest), cli.nim. Operand behaviour byte-identical. Needs: s18c, s22c, s3b1. Gate: tests/unit/t_operands.nim."

[[slice]]
id    = "s27a"
title = "Outcome as one value: bytesIn, bytesOut, ending = ended | stopped | failed(err); the flush stays in cli"
state = "pending"
gate  = "tests/unit/t_errors_render.nim"
body  = "A declared mechanical sweep. `Outcome = {bytesIn, bytesOut, ending: ended | stopped | failed(err)}`. `flushFailed` stays OUTSIDE Outcome: the conv=fsync flush runs in cli after `copy` returns (cli.nim:163-173), so the engine cannot know it. `copyClass(ending, flushFailed)` (errors.nim:58) takes both, with new vectors for error plus flush failure (class 3, the error wins) and stop plus flush failure (class 3, the stop info is kept for the summary). copyClass truth table otherwise unchanged (3 beats 4; a flush failure is 3). Modules: outcome.nim, errors.nim, summary.nim, engine.nim, cli.nim, tests/unit/t_errors_render.nim. Needs: s11a2, s8, s22b. Gate: tests/unit/t_errors_render.nim."

[[slice]]
id    = "s27b"
title = "probe.filesystemObject: Option[bool] becomes an enum"
state = "pending"
gate  = "tests/unit/t_errors_render.nim"
body  = "`probe.filesystemObject` (probe.nim:22) returns an enum (file | directory | notFilesystem) in place of `Option[bool]`. Modules: probe.nim. Behaviour unchanged. Needs: s11c3. Gate: tests/unit/t_errors_render.nim."

[[slice]]
id    = "s27c"
title = "PlanRequest.transferSize without the 0 sentinel"
state = "pending"
gate  = "tests/unit/t_plan_edges.nim"
body  = "`PlanRequest.transferSize` (plan.nim:13, 0 means the default; the plan.nim:148 test) becomes an Option or a named type. Prefixed enum clashes (hk*, ek*) are NOT a mass rename: each clash is renamed in the slice that touches that enum (s3b2 removes Hint, s11a2 removes ErrorKind). Modules: plan.nim, operands.nim, cli.nim. Needs: s26, s24. Gate: tests/unit/t_plan_edges.nim."

[[slice]]
id    = "s28"
title = "Docs: the vendored-file exemption note and RFC-0004's Depends text"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "The CLAUDE.md convention line and the 'a new module is classified in the slice that creates it' rule landed in s1; this slice keeps the rest. src/vendor/README.md notes that results.nim is exempt from the per-module rules (the s1 completeness lint's exempt list names it); RFC-0004's Depends text (Observer is already widened by R1h3, engine.nim:30). The gate lints that every module in rules.list exists, that the exempt list matches the README, and that CLAUDE.md names the rules file. Modules: src/vendor/README.md, docs/rfc/0004-integrity.md, CLAUDE.md (conventions summary of the win32types split and 'check before .get' as review-only). Needs: every other slice. Gate: tests/unit/t_compile_rules.nim."

+++

# RFC-0007 — Base hardening: make the compiler enforce the base's rules before device writes land

**Depends on:** RFC-0001, past its review floor (see Gating). **Blocks:**
RFC-0002 as a whole, and RFC-0003 to 0006, each of which benefits from slices
here (their `blocked_by` names 0007).

## Summary

RFC-0001 built a correct base. Its rules, though, are held by convention and
by tests that build differently from the shipped exe: modules that claim to
be pure import Win32, the shipped exe runs with runtime checks the unit tests
never saw, a `Handle` is one `pointer` for five kinds of kernel object, an
error code is a bare `uint32` that is sometimes an NTSTATUS (finding F31),
and the same fact (a flag name, an exit code, a trace kind, a "planned"
RFC) is spelled in two or three places. This RFC moves those rules into the
type system and the build, in small slices, with no change to what the tool
prints except where a slice says so.

It adds no feature. It is the last RFC that may reshape the base cheaply:
after 0002 the base carries destructive writes, and each of 0003-0006 builds
on the vocabulary fixed here.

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
  `Io` record (:68, with `wake` at :76), and the methods `newIo` (:145,
  returning a Result), `start` (:150), `poll` (:158), `finish` (:163) and
  `cancel` (:166), all `{.base, raises: [], gcsafe.}`.
- `win32io.nim`: `waitAny` over the records' wakes (:98) and the event-owning
  `OsHandle` (:19-30).
- `engine.nim`: the `Observer` closure type
  `(dstOff: int64; payload: openArray[byte]) {.closure, raises: [], gcsafe.}`
  (:30); the slots are created once, and the transfer loop runs in a
  `try ... finally` (:112, :181) so the drain happens on every exit.
- `interrupt.nim`: `stopWaitable()` (:20) and `mainThreadHandle()` (:25).

Carried in from the RFC-0001 review (ledger round 4, deferred at its checkpoint),
to be folded into this RFC's slices when implementation starts: F95 (one
stop-aware wait, one stop-to-error conversion), F96 (the target-open decision
table moves out of `openHandle` into `openplan.nim`), F97 (the cancellable region
and shield stop being process globals; unused raw procs removed; the shield
pinned by a test), F98 (`Endpoint.facts` private; the decorator contract pinned
by the type system rather than a text scan). The citations above predate rounds
2-4 of that review and are to be re-checked then.
The goldens (s0a, s0c) and the bench baseline (s0b) are taken from the exe
built at 0007's first commit, which already contains all of this.

## Blocking

0002 is blocked by this RFC as a whole (its `blocked_by` carries `0007`), not
by a floor. The tables map each later RFC's slices to the 0007 slices they
need, so a floor could be cut later if 0007 stalls. Slice ids are the fence's.

| 0002 slice | Needs from 0007 |
|---|---|
| s1 (image onto a mounted VHD; lock, dismount) | s2b (exit 6, cleanup), s12a-d (handle kinds), s14c (`Ioctl[O]` with a void-output form), s11a1-c3 (`Cause`, `Win32Code`) |
| s2 (guards) | s17a-b (`Why` as values), s11b (`Win32Code`), s22a-c (`Unit`, `Extent`, `Pos[S]` for size checks) |
| s3 (confirmation; --yes) | s18a-b (`Switch` table rows), s16 (`Feature` as a `Why` arm) |
| s4 (volume targets) | s3b1 (`EndpointSpec` with `esVolume`), s14c |
| s5 (lock contention) | s11a1-c3, s12a-d |

`Ioctl[O]` ships in s14c with no input parameter: no consumer passes input
today (every call passes nil, 0). The input type arrives with its first
consumer, in 0002 (its first IOCTL or FSCTL that takes a buffer); it is
recorded here so 0002's author finds it.

| 0003 slice | Needs from 0007 |
|---|---|
| s0 (measurement spike) | nothing |
| s1 (overlapped ring) | s22c (`Pos[S]` through the engine), s23 (`Io.off` and `start` retyped), s12a (`EventHandle` per buffer) |

| 0004 slice | Needs from 0007 |
|---|---|
| s1 (inline hashing) | s2b (the hot-kernel rule for checks; the payload `Observer` is already in the tree, engine.nim:30) |
| s2 (verify; exit 5) | s21 (`ExitClass` row and generated help), s2b (exit 6 beside it), s22c (the verify plan re-reads the target as a source: its positions are `spSrc`) |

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
checks. Every row below, except the one marked review, has a red-when-removed
row in `rules.list` (added by the slice named), so deleting the rule turns a
gate red.

| Rule | Slice | Enforced by |
|---|---|---|
| A raising proc in a `raises: []` module is rejected | s1, s5, s6 | Every build: release exe, seam exe and unit builds, because the push is in the source |
| A pure module has no side effect | s1, s7, s8 | Every build: `{.push tags: [].}` plus `func`, which the compiler checks (stdlib getEnv and file I/O carry tags; an importc without tags is caught by `func`'s noSideEffect unless marked) |
| A pure module does not reach win32 | s4 | Second layer, `nim check -d:winddPure` from `t_compile_rules` (test/CI only); the first layer is the row above |
| A handle of the wrong kind (`closeHandle` on a `FindHandle`; an event passed as a file) | s12a-d | Every build (types) |
| `getInfoEx` on a type with no registered info class | s13b | Every build (a one-line static error with a custom message) |
| A source-space position used as a target-space position | s22c | Every build (`Pos[spSrc]` and `Pos[spDst]` are different types; the typed issuers in the engine are the only place the sides meet) |
| An operand enum member with no table row | s18a | Every build (exhaustive `case` and enum-indexed array) |
| An `ExitClass` member with no `exitCode` arm or `exitDoc` row | s21 | Every build (exhaustive `case` and enum-indexed array) |
| A `Why` arm with no `render` arm | s17b | Every build (exhaustive `case`) |
| `Progress` default-constructed (zero interval) | s9 | Every build (`requiresInit`; the row has a positive control so a typo cannot pass) |
| A zero `Unit` | s22a | Every build, at run time: `Unit` divides by its stored byte value, so zero is a `DivByZeroDefect` (exit 6), loud, not a masked 0 |
| Warnings that matter are errors on src/windd (one row per enabled warning) | s10 | Every build of src/windd |
| A Defect exits 6 with a message and no stack | s2b | Release exe and seam exe, by e2e (runtime, test only) |
| Runtime checks stay on in the exe | s2b | nim.cfg applies to the release exe, the seam exe and the unit builds; a lint asserts the lines are not in any `@if`, and a build with `--overflowChecks:off` turns the e2e red |
| The rule set is real: removing a rule turns a gate red | s1 | `t_compile_rules` mutates copies of the real modules (test/CI only) |
| "Check before `.get`" | s6a | **Not machine-enforced (review).** `.get` on an err is a Defect and exits 6 |

Not in the table, on purpose: the `offsetOf` asserts of s14d are static
checks beside the `sizeof` asserts, not a gated rule.

Test/CI only: the `-d:winddPure` layer, the mutation proofs, the exit-6 e2e.
Everything else is the compiler on the build that ships.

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
2. The seam exe proves exit 6 on a real `IndexDefect` deep in the engine
   (through at least two `raises: []` frames), and a build-flag equivalence
   lint proves the release and seam exes differ only by `-d:winddNobufSeam`
   and that nothing in `tools/container.ps1`, `dev.ps1` or `nim.cfg` sets
   `-d:danger`, `--checks:off` or `--panics:on`.
3. The help, refusal, trace and summary goldens from s0a and s0c are
   byte-identical (trace by decoded fields with the masked fields named in
   s0c), except the deliberate exit-6 help line.
4. The bench (`bench/checks.ps1`) re-run at the certified sha is within the s2b
   bound of the s0b baseline (baseline and bound recorded here).
5. `host.yml` is dispatched green at the certified sha, after the interim
   dispatches named in Testing.
6. `/wiring-audit` then flips `wiring`.

## Motivation: why before 0002

Each later RFC names where it benefits:

- **0002 (device writes).** The guard engine (its s2) is pure and
  unit-tested exhaustively; it needs refusal reasons as values (s17) and
  Win32 codes that cannot be mixed up (s11). Lock and dismount add a new
  family of handles (volumes, find handles, device-info sets) that must not
  be closed with the wrong call (s12). Its IOCTL volume work is the first
  consumer of `Ioctl[O]` (s14c) and brings the input type with it. Its
  cleanup on interrupt depends on
  `--panics:off` and an internal-error exit that still calls
  `interruptDone()` (s2b): a bounds Defect in a destructive tool must not
  skip the unlock. Volume targets (its s4) need `EndpointSpec` (s3b1).
  Guards must key on the device number read from the opened handle, never
  the spec. Note for 0002: unlock and dismount cleanup must live in a
  destructor or a `finally`, never straight-line code after the copy.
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
| The input type of `Ioctl` | 0002 (its first consumer that passes input) |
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

**A1 — the shipped exe keeps its runtime checks (s2a, s2b).** Unit tests build
without `-d:release`; the shipped exe builds with it. The exe therefore runs
code with checks (bounds, overflow, range) that the tests never had to
satisfy, and devdesc indexes driver-returned buffers (`devdesc.nim`) while
the engine and operands do int64 offset and size math (the multiplications in
`operands.toPlanRequest`, `operands.nim:356` onward, and the sums in
`plan.nim`). Fix:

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
these lines override its release defaults; the project `nim.cfg` also applies
to the tests by parent lookup, so unit and release builds carry identical
checks (fact a). A lint asserts the check lines are not inside any `@if`; only
`--stacktrace:off` is. The exception mode is pinned in `nim.cfg` once fact j
is probed.

The handler is total. It wraps everything `windd.nim` runs, not only `runCli`:

```nim
# windd.nim
when isMainModule:
  var code = exitCode(ecInternal)
  try:
    installInterrupt()
    code = runCli(commandLineArgs())
  except Exception as e:        # a Defect, or a CatchableError that escaped cli
    try:
      say(sErr, internalErrorMessage(e.msg, copyReturned()))   # through output.nim
    except Exception:
      discard                   # last resort: the message is best effort
    code = exitCode(ecInternal) # unconditional: the exit code is 6 whatever happened
  interruptDone()
  quit code
```

`internalErrorMessage` says whether the copy phase had completed (cli.nim sets
`copyReturned` when `copy` returns): a Defect after the copy returned, in the
summary for example, is still exit 6 but the message says the copy had
finished. A Defect inside a destroyer is still fatal. "Assertion" now means
`assert` and `doAssert` alike: the cfg enables `--assertions:on`, so `assert`
is not compiled out under `-d:release`. Accepted trade-off: with overflow
checks on, a corrupt driver extent in `windd list` (devdesc `i64At` feeding
the inventory joins) would become exit 6 where today it prints partial data.
s2a lands first and makes those sums SATURATE, so `list` keeps its "partial
information is still the answer" policy (`cli.nim:204`), with a vector
('corrupt extent still prints partial data'); s2b then turns the checks on.
Evidence: `src/windd.nim:8` (`interruptDone()`), `devdesc.nim:156,196`.

Red-when-removed: `t_internal_error` builds the seam exe a second time with
`--overflowChecks:off` on the command line (which beats the cfg) and asserts
the overflow case no longer exits 6. The seam trigger is a real `IndexDefect`
from a bounds check on a runtime-sized seq, reached through at least two
`raises: []` frames (engine, an endpoint method, faults), never a constant the
compiler folds; `t_internal_error` is also in the gates of s6a-c. s2b audits
the rangeChecks narrowing sites (int64 to uint32/DWORD conversions in
src/windd) alongside the offset math and lists them in the commit.

Measure with `bench/checks.ps1`: process CPU time (not wall time), median of N
runs (N stated in the script), the delta measured by building the SAME sha
with and without the check lines (baseline at s0b, delta at s2b). A delta
under 2% is acceptable; above it, the hot kernel gets a local
`{.push boundChecks: off.}` (compose; 0004's hash loop), never a global
switch. Eases 0002 (cleanup always runs) and 0004/0005 (offset math on
untrusted sizes).

**A2 — `raises: []` per module (s1, s5, s6).** Every module but `cli.nim`
(the shell) and `windd.nim` starts with `{.push raises: [].}`. Closure aliases
are typed `{.closure, raises: [], gcsafe.}` (the Observer already is,
`engine.nim:30`; s6a does BufAlloc, `alignedbuf.nim:19`). The interrupt
handler is a plain `{.stdcall, raises: [].}` proc (s6b), not a closure: it
touches only atomics and importc calls. strictEffects is on per module,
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

Evidence: `engine.nim:30` (Observer), `cli.nim:152` (the progress closure
captures `seen`, `prog` and `started` and compiles as `raises: []` and
gcsafe: fact m, evidenced), `alignedbuf.nim` (`newAlignedBuf`),
`interrupt.nim:31`. Eases 0003 (callbacks from a completion loop cannot
throw) and 0002 (a lock-release path with no hidden exit).

**A3 — purity made real (s1, s3, s4).** The primary rule is `{.push raises:
[], tags: [].}` plus `func` on the pure set: stdlib `getEnv` and file I/O
carry effect tags, and an `importc` without tags is caught by `func`'s
noSideEffect unless marked (probe first, fact o). Three modules claiming
purity are not: `admit -> spelling -> wide -> win32` (`spelling.nim:78`
`fullPath` is `GetFullPathNameW`); `trace` imports `probe` for the `Probed`
type, writes a `File` (raising IOError) and calls `getEnv` (`trace.nim:22`,
`tracerFromEnv`); `errors.wantsElevationHint` (`errors.nim:68`) takes an
effectful closure. Fix: `classify` returns a variant and the caller resolves
the path (s3b1, with the Hint removal in s3b2); `Probed` moves to a pure
`probetypes.nim` and the Tracer sink and `tracerFromEnv` move to
`tracewriter.nim`, which swallows IOError (s3c); the hint splits (s3a).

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
imports `outcome` instead of `engine`; the pure list includes `t_nobuf`,
`t_elevation_hint` and `t_volume_map` where their modules are pure.
`win32types.nim` (s14a) is pure and is NOT poisoned. Eases 0002 (the guard
engine is pure by construction) and 0004 (hash state machine testable without
a handle).

**The harness and the rule table (s1).** `rules.list` has one row per
rule and module, in a fixed grammar:

```
rule | module | defines | lint | mutation | expected-message
```

s1 ships only the `raises` and `tags` rows; each later slice adds its own rows
in its own commit (s4 poison; s7 and s8 func; s9; s10; s12a-d; s13b; s18a;
s21; s17b; s22c; s6c with the `-d:winddNobufSeam` define). The harness copies
the whole `src/` tree into a uniquely named temp directory per run (never in
the live checkout; deleted after; the pattern is in `.gitignore`), applies the
mutations there, and runs `nim check` with the project flags passed explicitly
(`--mm:orc --path:<copy>/src --path:<copy>/src/windd` plus the check lines read
from `nim.cfg`) so sibling imports resolve. A positive control per module: the
unmutated copy must pass. Each mutation asserts the expected message text and
that the message names the mutant. Mutations bind to real code: the lint
requires the push line before the first non-import declaration and no
`{.pop.}`; the raises mutation inserts a raise into the body of an existing
real proc as well as appending one; the tags mutation is a stdlib effect such
as `getEnv` or `echo`, never an importc; func-listed rows name the pure
functions and the lint rejects them declared as `proc`.

A completeness lint closes the loop: every `src/windd/*.nim` is in
`rules.list` or in a named exempt list (`cli.nim`, `src/windd.nim`, the
vendored `results.nim`). Every new module (wincodes, units, refusal,
win32types, win32own, layout, probetypes, tracewriter) joins `rules.list` in
the slice that creates it; `help.nim` joins in s5a and `version.nim` in s6a;
`win32types` is pure and NOT poisoned. The CLAUDE.md convention line, and the
rule "a new module is classified in the slice that creates it", land in s1.

Speed: per module, one `nim check --errorMax:0` with all its mutants appended
as uniquely named procs, asserting each expected message by name; modules are
checked concurrently with `startProcess`, `waitForExit(timeout)` and `kill`
(`execCmdEx` has no timeout; fact k probes this). A slice gate runs the full
lint, every positive control, the rows that slice added and one canary
mutation per rule; the full sweep is the Definition-of-done run. s1 records the
measured wall time and states the budget against `host.yml`'s 20-minute
container step (`host.yml:27`), raising the step limit or splitting a `dev.ps1`
target if it is exceeded.

**A4 — `func` on the pure set (s7, s8).** The pure functions named in the
slices become `func`, so a side effect in them is a compile error (this
needs strictFuncs off globally, hence per-module use). Blocker:
`summary.nim:12` `snprintf` is an `importc` without `noSideEffect`; drop it
for `formatFloat` if every summary vector stays bit-exact, else mark it and
move it to `win32.nim` or a `cstd.nim`. `compose` (a proc in `plan.nim:112`)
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
`tools/container.ps1`'s `--hints:off` (lines 47 and 84), which overrides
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
(`win32inventory.nim:123`, `:285`), files -1, events, tokens and threads NULL.

The raw per-kind types are borrowed views, because C-layout fields and call
arguments hold them (`Overlapped.hEvent` at `win32.nim:10`, `Io.wake` at
`endpoint.nim:76`, `waitAny`'s argument at `win32io.nim:98`). One generic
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

`Waitable` (`endpoint.nim:55`) becomes `EventHandle` (one type); the
kind-erased `toWait` view is dropped, because `waitAny` takes only events. The
R1h3 duplicated main-thread handle (`interrupt.nim:13`, `:25`, closed at
`:61-63`) is a `ThreadHandle` (NULL sentinel). `Owned[K]` lives in a new
`win32own.nim` because its `release` procs call importc. s12a defines `Owned`
with both sentinels in its probe fixture (fact r), so the dispatch is proven
once for the family. Order: s12a EventHandle, Owned and ThreadHandle; s12b
FindHandle and DevInfo; s12c token and std handles; s12d FileHandle last and
alone (one atomic change across about nine modules). End state at s12d: raw
`Handle` is deleted or private to `win32.nim`, with every residual user listed
in the commit: the GetCurrentProcess pseudo-handle (`win32.nim:330`), the
SetupDiGetClassDevsW `hwnd` parameter (`win32.nim:275`), and
ntOpenSymbolicLinkObject's out handle (`win32.nim:318`, `win32inventory.nim:235`).
Eases 0002 (volume enumeration holds find, file and device-info handles
together) and 0003 (per-buffer `EventHandle`s).

**B2 — `Cause`, `wincodes.nim` (s11a1-c3).** Seven slices, in this order:

- s11a1 `Cause` and F31, a declared mechanical sweep over every site that
  sets or reads `code` (errors, probe, win32handle, win32error, engine, cli,
  nullendpoint, nobuf, win32file, win32device, win32io, faults, inventory,
  win32inventory, and the tests t_errors_render, t_engine_aligned,
  t_engine_slots, t_elevation_hint, t_plan_edges, t_manual_wait, t_overlapped
  and tests/support's manualendpoint and memendpoint; re-grep at the start).
  `isCancelled(e)` replaces `error.code == errCancelled` (`engine.nim:133`,
  `:151`).
- s11a2 removes `ErrorKind` (errors, win32file, t_errors_render).
- s11b `wincodes.nim`; `getLastErrorRaw` (the importc, DWORD) plus
  `lastError(): Win32Code` and `lastCause(): Cause`, adopted where codes are
  duplicated (`nobuf.nim:14-15`, `nullendpoint.nim:12`, `faults.nim:39`).
  `getLastError` stays as a one-line alias until s11c3 deletes it with the
  last caller.
- s11c1 win32io, devquery, alignedbuf, engine (and R1h's literals in them);
  s11c2 win32inventory; s11c3 probe, wide, win32file, win32device,
  win32handle (and the deletion of the win32.nim `ERROR_*`/`STATUS_*`
  constants, `:73-77`, `:104-108`, `:254-258`).

The shape of `Cause`: feasibility found about eleven windd-own message
producers, so a message-only arm is live. `OwnReason` has only `targetChanged`
in s11a1 (its consumer is `failureClass`, moved in s11a2); the short-reply arm
arrives in s14c with its producer. `FormatMessage` text is resolved once, at the funnel.
`WinddError` becomes `{op, role, endpoint, at, context, cause, hint}` where
`context` is the caller's words and `cause` carries the OS text; one
`inContext(r, op, role, off, spelling)` lift replaces the six-argument
`win32Error` funnel (`win32error.nim:7`); `errors.$` is an exhaustive `case`
on the origin.

```nim
const errInvalidParameter* = Win32Code(87)
type
  Win32Code* = distinct uint32
  NtStatus*  = distinct uint32          # with STATUS_* literals (fact q)
  OwnReason* = enum orTargetChanged
  Cause* = object
    case origin*: Origin
    of oNone: discard                    # windd's own message, no OS code
    of oWin32: win32*: Win32Code; win32Text*: string
    of oNt: nt*: NtStatus; ntText*: string
    of oOwn: own*: OwnReason
```

Every Win32-layer Result carries `Cause`, not `Win32Code`. A `classify` with
an exhaustive `case` on read-error codes is 0005's.

**B3 — flag and class types (s13a-b).** s13a is a typed
`createFile(path, Access, ShareMode, Disposition, OpenFlags)` wrapper over the
raw importc: `Access`, `ShareMode` and `OpenFlags` are distinct with `or`
borrowed within a type only (`FILE_FLAG_WRITE_THROUGH` equals `GENERIC_READ`
bitwise, `win32.nim:102`, `:91`; `createFileW` takes five DWORDs); the old
`FileFlags` is renamed `OpenFlags` because its parameter mixes `FILE_FLAG_*`,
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

**B4 — `ctlCode`, `Ioctl[O]`, layout asserts (s14b-d).** s14b `ctlCode`
takes enums and has eight equality vectors against the literals it replaces
(8 literals: `win32.nim:203-207`, `:250-251`, `:295`); `CtlAccess` is its own
enum, distinct from s13a's file `Access`. s14c `Ioctl[O]` and `call` on the
overlapped ioctl (`devquery.nim:15`), with a void-output form
(`FSCTL_ALLOW_EXTENDED_DASD_IO` has no output; 0002's lock and dismount are
the same). It has NO input parameter: no consumer passes input today (all pass
nil, 0), so 0002 adds the input type with its first consumer. The three
fixed-size consumers today are `IOCTL_DISK_GET_LENGTH_INFO`
(`win32device.nim:80`), `IOCTL_STORAGE_GET_DEVICE_NUMBER`
(`win32inventory.nim:158`) and `FSCTL_ALLOW_EXTENDED_DASD_IO`
(`win32device.nim:99`); a short reply is a `Cause` `oOwn` arm that s14c adds
with them. s14c depends on s12d and s11c3. s14d `sdkLayout` puts `offsetOf`
asserts beside the `sizeof` asserts (`win32.nim:60-69` today, in
`win32types.nim` after s14a) for consumed fields of hand-laid structs; they
are static checks, not a gated rule.

```nim
type
  DeviceType = enum dtDisk = 7, dtFileSystem = 9, dtStorage = 0x2D, dtVolume = 0x56
  IoMethod = enum imBuffered, imInDirect, imOutDirect, imNeither
  CtlAccess = enum caAny, caRead, caWrite   # not s13a's file Access
func ctlCode(dev: DeviceType, fn: uint16, meth: IoMethod, acc: CtlAccess): uint32 =
  (uint32(dev) shl 16) or (uint32(acc) shl 14) or (uint32(fn) shl 2) or uint32(meth)
type Ioctl[O] = distinct uint32
proc call[O](h: FileHandle; c: Ioctl[O]): Result[O, Cause]
```

Variable-length replies keep the bytes path into devdesc. Eases 0002 (every
volume FSCTL is one `Ioctl` row).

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
`Refusal` is `{why: Why, role: Option[Role]}`; `Why` keeps only the arms
today's refusals produce (0002 adds guard arms with their producer), a variant
only where a reason carries data, with an exhaustive `render`; one
golden-render test keeps the text byte-identical. s17a introduces `Why` with
plan's arms plus a transitional `wText(msg)` arm whose producers are admit and
spelling (stated); s17b converts those and deletes `wText`. `Feature` (s16)
covers only the non-value features (stdin, stdout, device target, pipe) and
lands ONCE, as a single `wFeature` arm of `Why` with its `featureInfo` table;
the value-like "planned" strings are rows of the operand table (D1). Operand
parse errors stay `UsageError`, rendered from the table, not `Why`. Order:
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
Option[Unit]` replaces `devdesc.isUnit` and its call sites (`devquery.nim:49,
54, 58`, `win32file.nim:67`, `win32inventory.nim:113`) in s22a; `Geometry.unit`
stays `int` until s22b.

Positions are a phantom-tagged type. This REVERSES round 1's untagged choice,
on evidence: distinct read/write window types do not stop
`src.start(io, ioRead, t.dst.off, ...)`, because the method call takes a bare
offset.

```nim
type
  Space* = enum spSrc, spDst
  Pos*[S: static Space] = distinct int64
func `+`*[S](p: Pos[S]; n: int64): Pos[S]
func `-`*[S](a, b: Pos[S]): int64             # same space only
func skew*(a: Pos[spSrc]; b: Pos[spDst]): int64          # plan.nim:151
func rebase*(...)                                         # plan.nim:81
func overlapsAhead*(...)                                  # plan.nim:176
```

`Pos + int64 -> Pos`, `Pos - Pos -> int64` (same space only), no `Len` type.
The three cross-space operations in plan are named functions: `skew` (the
shift test, `plan.nim:151`), `rebase` (the source window start from the target
position, `plan.nim:81`) and `overlapsAhead` (the same-file overlap, `plan.nim:176`).
Enforcement is at the one place the sides meet: typed issuers in the engine
(`issueRead(src, io, off: Pos[spSrc], ...)`; the merge read on the target takes
`Pos[spDst]`) convert to the untyped method call, where `engine.nim:126` and
`:148` pass `t.srcOff` today. No ReadWindow/WriteWindow. Spike rule kept: if the
plan needs more than these three bridges, fall back to untagged and strike the
property-table row. s23 then retypes `Io.off` (`endpoint.nim:72`) and the
`off` parameter of `start` to a space-erased `FileOff`, which only the typed
issuers can construct, and the Observer's `dstOff` to `Pos[spDst]`. Explicit
`$` keeps trace output unchanged. Note for 0004: verify plans re-read the
target as a source, so its positions are `spSrc` in the verify plan. Evidence:
`plan.nim:49-62`, `engine.nim:126-149`. Eases 0003 (offset mix-ups in
concurrent `Io`) and 0005 (run arithmetic).

The re-cut by axis, each declared a mechanical or atomic sweep:

- s22a `units.nim`, `toUnit`.
- s22b one atomic Geometry sweep: `Geometry.unit: Unit`, `length` as `Extent =
  exKnown(int64) | exUnbounded` (files and devices are known; nul is
  unbounded), the derived `srcEnd` (the `int64.high` sentinel at
  `plan.nim:184-186` is DELETED), and `TransferLimit` replacing
  `maxTransfer = int.high` (`endpoint.nim:43`; the name avoids the `Cap`
  clash). `exUnknown`, `AccessPattern`, the `plan()` refusal of skip/seek on a
  sequential endpoint, and optional progress totals move to RFC-0006 s1, which
  has the producer. Every Geometry construction and reader is listed in the
  slice (cli, plan, engine, nullendpoint, win32device, win32file, faults,
  memendpoint, manualendpoint, trace, and the test files; re-grep at the
  start). The old s25 is folded in here.
- s22c atomic `Pos[S]` through plan, engine, cli and the test literals.
- s23 atomic `Io.off`/`start` retype (faults, nullendpoint, win32io,
  win32device, win32file, memendpoint, manualendpoint, endpoint, engine and the
  unit tests).

**C3 — plan variants (s24).** `EofPolicy` collapses to a two-member enum,
`eofTruncate | eofKeep`, replacing `notrunc: bool` (`plan.nim:14`, `:46`);
`truncateTo` (`plan.nim:47`) is deleted, since its value is always `dstOff`.

```nim
type EofPolicy* = enum eofTruncate, eofKeep
```

`Transfer` stays one type with `case staging: sDirect | sStaged`, `targetReads`
only in `sStaged`, replacing the `staged()` predicate over four fields
(`plan.nim:107`); the `strictCaseObjects` guards in engine are planned in the
slice. Enum prefixes avoid new `ek*`/`ev*` clashes (`eof*`, `te*` or pure
enums). A pure refactor under the plan unit tests. Eases 0003 (barrier
transfers are a variant, not a predicate).

**C4 — operands (s26, s3b1).** No `Quantity` type. `skip`, `count` and `seek`
resolve to bytes in parse's epilogue (`operands.nim` after the operand loop,
`:316` onward, where the `_bytes` flags are folded at `:331-332`), so those
flags never exist after parse and `toPlanRequest` (`operands.nim:356`; the
flag consumers are `:359-361`) becomes a field copy. Overflow of skip or seek
is a refusal there, as it is today; a `count` past any possible source keeps
its documented clamp (`operands.nim:366-369`), which is deliberate GNU
behaviour. `Operands` is a variant on action: `aCopy` carries the payload;
`aHelp`, `aVersion` and `aList` carry none. `EndpointSpec = esPath(raw) |
esDisk(DiskNumber) | esVolume(VolumeRef)` is s3b1's, from a pure `classify`,
with `qualify(spec, full)` after the caller resolves; `VolumeRef = letter |
guid` (`vol:X` and `vol:{GUID}` are parsed today, `spelling.nim:61-70`), and
`DiskNumber` is a parser-validated `range[0..9999]`. For 0002: guards key on
the device number read from the opened handle, never the spec. For 0003:
`bs=auto`.

**C5 — small ones (s27a-c).** `Outcome = {bytesIn, bytesOut, ending: ended |
stopped | failed(err)}` (s27a). `flushFailed` stays OUTSIDE Outcome: the
`conv=fsync` flush runs in cli after `copy` returns (`cli.nim:163-173`), so the
engine does not know it; `copyClass(ending, flushFailed)` takes both, with
vectors for error plus flush failure and for stop plus flush failure (both
class 3, the stop info kept). `probe.filesystemObject: Option[bool]`
(`probe.nim:22`) to an enum (s27b); `PlanRequest.transferSize` without the 0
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
(`operands.nim:173-179`) and `refusalFor` (`:187`); shrinks `acceptedOperands`
to the non-enum operands; and s18c turns the e2e "every help example parses"
(`tests/e2e/t_operands.nim:535-540`, 29 spawns) into a pure unit test. An
operand value with no table row is a compile error. Order: s18a-c before the
`Why` slices (s17a). Eases every RFC that adds an operand: one enum row, one
doc row.

**D2 — string enums for case-to-words (s19a-b).** s19a: `ObjectKind`
(`endpoint.nim:33`; the case is `trace.probeLine`, `trace.nim:41`) and `Role`
(`errors.nim:7`; trace spelling `src`/`dst` plus `roleNoun: array[Role,
string]` for prose), touching endpoint, trace and errors. s19b: `IdSource`
(`identity.nim:8`; `sourceName` `:56`) and `BusType` (`inventory.nim:64`;
`busName` `:137`, 20 arms), touching identity and inventory. A unit test
asserts that `$member` equals the trace contract words. `WinddError.$` is left
alone.

**D3 — `TraceEvent` (s20a; helpers in s20b).** `teProbe | teOpen | teXfer |
teFlush` (arms prefixed `te*`). The pure `render` lives in `trace.nim`;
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
`tests/support/spawn.nim` (`Run` copied in several e2e files, `scratch` in
eight) as a separate test-only slice, s20b, early; it is a declared mechanical
sweep and it is certified by the whole `tests/e2e` directory (its fence gate names `t_copy_aligned.nim`, the quipu gate field taking one file). Eases 0004 (verify
events are a new variant arm, compile-checked at every `render`).

**D4 — `ExitClass` (s21).** `ExitClass` stays a plain enum, so its ordinals
are contiguous and it indexes arrays; `exitCode` stays the one exhaustive
`case` from class to code, and is the only place a code is written.
`exitDoc: array[ExitClass, string]` generates help's exit table, each line
`exitCode(c)` beside `exitDoc[c]`, rendered sorted by `exitCode` (`errors.nim:
32-47` today, `help.nim:84-89`). A new class (0004's verify) then fails to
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
| a | The compiler's own `config/nim.cfg` loads before the project `nim.cfg`, so the check lines override its release defaults. Probe: with the lines absent, the seam release exe wraps on overflow (the premise); with them present it exits 6 | s2b | pragmas, or `--define` the full set |
| b | `raises: []` ignores Defects | s1 | `except Exception` stays only at the shell; the rule is unchanged |
| c | `checkMethodEffects` enforces an explicit base `raises` on overrides | evidenced by R1h: the base methods carry `{.base, raises: [], gcsafe.}` (`endpoint.nim:145-166`) | n/a |
| d | `{.borrow.}` on generic distinct types | s12a (then s22c) | inline bodies |
| e | `offsetOf` over a typedesc template parameter | s15 (first); s14d reuses it | per-struct asserts, no generic template |
| f | `requiresInit` on private-field objects inside `Result` (`Progress`) | s9 | `Option`-free ctor helpers; drop the pragma on that type |
| g | `{.nodiscard.}` on a `Result` alias | s6b | per-proc `nodiscard` |
| h | `strictCaseObjects` accepts an `and` guard chain | s10 (then s24) | nest the guards |
| j | A Defect propagating through `raises: []` frames under `--mm:orc`'s default exception mode still reaches `except` in `windd.nim` (goto-exceptions may skip error checks after raise-free calls); the outcome pins the exception mode in `nim.cfg` | s1, before s2b | `--exceptions:setjmp`, or no `raises: []` in the release build |
| k | `startProcess` with `waitForExit(timeout)` and `kill` works inside the container test runner (`execCmdEx` has no timeout) | s1 | `dev.ps1` runs the compile-fail fixtures as a script step |
| l | A Defect unwinding runs destructors (the scope of the exit-6 promise) | s2b | the promise shrinks to message, exit 6 and `interruptDone()` |
| m | gcsafe closure aliases that capture cli locals | evidenced at `cli.nim:152`: the progress closure is `raises: [], gcsafe` and captures `seen`, `prog`, `started` and `width`; no probe | n/a |
| n | A `func` can call the vendored results constructors | s7 | a local wrapper marked `{.noSideEffect.}` |
| o | `importc` procs without a `tags` pragma are or are not rejected under `tags: []` | s1 | mark each importc used by a pure module, or move it out |
| p | The error form `{.warning[X]: error.}` is accepted per module | s10 | a dedicated `nim check` pass over src/ with `--warningAsError:X` |
| q | `NtStatus = distinct uint32` with `STATUS_*` literals; the sign test becomes a high-bit predicate | s11b | `distinct int32` with a cast at the literals |
| r | `Owned[K]` generic `=destroy` resolves the per-kind `release` (mixin), with both sentinels (NULL and -1) in one fixture | s12a | one non-generic owner per kind, same API |
| s | Borrowed `<`, `==`, `min`, `max`, `div` and `mod` for distinct `Pos[S]`/`Unit` mixing with int; a `static` enum phantom parameter on a distinct generic | s22a (`Unit`), s22c (`Pos[S]`) | inline operator bodies; the spike rule in C2 if the phantom fails |

(`i`, the `requiresInit`-on-a-case-object fact, is dropped: s9 no longer
touches `Transfer`. The `Option[Unit]`/`requiresInit` probe is dropped with
the pragma on `Unit`.)

## Exit table change

RFC-0001's table (0 success, 1 refusal, 2 setup failure, 3 mid-copy, 4
interrupted) is a contract. s2b adds a row and records the change as an
amendment note in `docs/rfc/0001-review.md` (heading 'Amendments', naming exit
6 and pointing here) in the same commit, so the amendment is a visible record
and not a silent edit of 0001's table text.

| Exit | Meaning |
|---|---|
| 6 | internal error: a Defect (bounds, overflow, range, `doAssert`) or a CatchableError that escaped the shell reached the top; the message says so, and whether the copy phase had completed; the target may be partial; `interruptDone()` ran, and the engine's drain completed (the drain is a try/finally, `engine.nim:112-181`, so no in-flight I/O outlives its buffer) |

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
  RFC-0001 Trace contract in the same commit.
- **Exit codes** (`0001` exit table). Adds exit 6 (s2b) and nothing else;
  0-4 keep their meanings. `copyClass` keeps its truth table (3 beats 4;
  flush failure is 3) through s27a's Outcome change.
- **Help.** Gains one exit line (s2b). s18a-b and s21 generate the flag and
  exit sections from tables; the generated text must equal the current text
  byte for byte, pinned by s0a's goldens.
- **Refusals and error text** (`render`, FormatMessage text). Unchanged,
  except s11a1: an NTSTATUS error renders as an NTSTATUS, which fixes F31.
- **Summary and progress.** Unchanged (s8 proves the `snprintf` change
  bit-exact or keeps the call).

## Testing

- **Compile-failure tests.** `tests/unit/t_compile_rules.nim` (s1) reads
  `src/windd/rules.list`, lints each listed module for its pragma lines, and
  mutates a copy of the whole `src/` tree in a unique temp directory (a
  raising proc, or a raise inserted into a real proc, for `raises`; an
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
  gate runs for every slice, from a `git worktree` at the sha it certifies.
  `host.yml` is dispatch-only by project practice, so it is dispatched at named
  points: after s2b, after s3b2, after s12d, after s14c, and after s23 (not one
  dispatch after the whole Win32 block), and again at the certified sha.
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
3. s3a, s3b1, s3b2, s3c; s5a, s5b, s5c; s6a, s6b, s6c; s7, s8; s4 (the second
   layer); s9; s10; s15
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
| `errors.nim` | s2b, s3a, s5a, s8, s11a1, s11a2, s11b, s17a, s19a, s21, s27a |
| `plan.nim` | s1, s5b, s7, s17a, s22b, s22c, s24, s26, s27c |
| `operands.nim` | s1, s7, s18a, s18b, s16, s26, s27c |
| `win32.nim` | s4, s6b, s11b, s11c3, s12a, s12b, s12c, s12d, s13a, s13b, s14a (first of the block), s14b |
| `endpoint.nim` | s6a, s12a, s19a, s22b, s23 |
| `cli.nim` | s2b, s3a, s3b1, s3b2, s3c, s11a1, s12a, s17a, s20a, s22b, s22c, s23, s26, s27a, s27c |
| `engine.nim` | s6a, s11a1, s11c1, s12a, s22b, s22c, s23, s24, s27a |
| `help.nim` | s2b, s5a, s18a, s18b, s16, s21 |
| `devdesc.nim` | s2a, s5b, s7, s15, s22a |
| `trace.nim` | s3c, s5c, s19a, s20a, s22b |
| `spelling.nim` | s3b1, s3b2, s5b, s17b, s16 |
| `probe.nim` | s3c, s6c, s11a1, s11c3, s13b, s27b |
| `win32error.nim` | s3a, s6b, s11a1, s11b, s12c |

## Out of scope

R1h (overlapped `Io`; 0001 review; landed, it is the base). Volume typestate
(0002). The `Ioctl` input type (0002). `Digest` variant (0004). `runs:
seq[Run]` and parametric faults with their site table (0005).
`Extent.exUnknown` and `AccessPattern` (0006). Any feature, operand or output
change. Macros, threads and channels (see Global verdicts).
