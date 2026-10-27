+++
type       = "rfc"
id         = "0007"
title      = "RFC-0007 — Base hardening: make the compiler enforce the base's rules before device writes land"
state      = "draft"
profile    = "rfc-flow@6"
wiring     = "unproven"
review     = "unreviewed"
size       = "l"
value      = "high"
blocked_by = ["0001"]

[[slice]]
id    = "s0a"
title = "Goldens from the pre-0007 exe: help text, every refusal message, trace transcripts, summary vectors, committed before any slice changes output"
state = "pending"
gate  = "tests/unit/t_golden.nim"
body  = "Creates tests/golden/ and t_golden.nim (both new in this slice). Captured from the exe built at origin/main before any 0007 slice: `windd --help`; every refusal message (spelling, admit, plan, operands); the WINDD_TRACE transcripts for the e2e vectors; the summary line vectors. Help, summary and refusals are compared by the pure unit test; the trace transcripts are compared through the container e2e (a spawn of the built exe), so t_golden.nim carries the pure half and tests/e2e/t_golden_trace.nim (new) the exe half. Modules: none in src/windd. Every later byte-identical claim in this RFC is asserted against these files; the only deliberate difference is s2's exit-6 help line, which that slice regenerates and states."

[[slice]]
id    = "s0b"
title = "A checks benchmark: bench/checks.ps1 measures the CPU cost of runtime checks, with a recorded baseline"
state = "pending"
gate  = "bench/checks.ps1"
body  = "Creates bench/checks.ps1 (new in this slice; it is the gate: it exits non-zero if the run fails, and prints the figure). Copies a cached multi-GiB file to nul with the release exe on the host, so the figure is CPU cost of the copy loop, not device speed. Records the baseline (pre-0007 release exe) in this RFC's Definition of done. Modules: bench/checks.ps1 only. s2 runs it again and records the delta; the decision rule is written in s2."

[[slice]]
id    = "s20b"
title = "Test helpers consolidated: tests/support/spawn.nim absorbs the Run, scratch, field and linesOf copies in the e2e files"
state = "pending"
gate  = "tests/e2e/t_copy_aligned.nim"
body  = "Test-only, early so every later e2e slice writes against one helper. Extends the existing tests/support/spawn.nim with `Run`, `run`, `scratch`, `field` and `linesOf` and deletes the copies (`Run` is declared in t_copy_aligned, t_copy_edges, t_endpoints and others; `scratch` in eight files). Modules: tests/support/spawn.nim, the e2e files that carry a copy. No src change; every e2e passes unchanged. The trace parser is not here (s20a)."

[[slice]]
id    = "s1"
title = "Effects are compiler-checked on the real modules: {.push raises: [], tags: [].} plus func on the pure set, one module list, and mutation proofs on copies of the real sources"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Produces the load-bearing property first. Creates src/windd/rules.list (one file; per rule, the modules that must carry it) and tests/unit/t_compile_rules.nim (new in this slice). The test (a) lints each listed module for its pragma lines and (b) mutates a copy of each real listed module (append a raising proc for raises, an effectful call for func/tags, an `import windd/win32` for the pure set), runs `nim check` with a timeout through execCmdEx, and asserts failure with the expected message text. Plain fixtures remain only for compiler facts. Fixtures and mutated copies are named cf_*.nim under tests/compilefail/ (tools/container.ps1 discovers t_*.nim recursively, so a cf_ name is never run as a test). First modules: plan.nim, admit.nim, operands.nim (one push line each, plus whatever the compiler then forces). Probes first: facts (b), (j), (k), (n) and (o); the s1 commit records the outcome of (j) before s2 is written."

[[slice]]
id    = "s2"
title = "The shipped exe keeps its runtime checks, and a Defect is a reported internal error with exit 6"
state = "pending"
gate  = "tests/e2e/t_internal_error.nim"
body  = "Modules: nim.cfg (boundChecks, overflowChecks, rangeChecks, objChecks, fieldChecks on, stacktrace off, in no `@if release:` block, so unit builds and the exe carry the same checks; never -d:danger), src/windd.nim (`except Exception` around `runCli(commandLineArgs())`, which catches a Defect and a CatchableError that escaped cli; ecInternal; the message goes through output.nim, not stderr.writeLine; interruptDone() still called), errors.nim (ExitClass gains ecInternal, exit code 6), help.nim (one exit line), src/windd/inventory.nim and devdesc.nim (validate or saturate the extent and partition sums so `windd list` keeps its partial-information policy, cli.nim:203), faults.nim (a seam-only Defect marker whose trigger uses a runtime value: an index past a runtime-sized seq, an int64 overflow on a parsed number, never a constant the compiler folds). t_internal_error.nim is new in this slice and runs the release exe and the seam exe: bounds and overflow Defects both exit 6 with a message and no stack; with the nim.cfg lines removed the overflow case wraps silently and the test goes red. Keeps the default --panics:off (nim.cfg does not set it). Amends RFC-0001's exit table text in the same commit. Runs bench/checks.ps1 and records the delta against s0b; decision rule: if the checks cost is unacceptable, hot kernels get a local `{.push boundChecks: off.}` (compose; 0004's hash loop) and the global checks stay. Probe first: fact (a); fact (l) scopes the exit-6 promise."

[[slice]]
id    = "s3a"
title = "elevationHintApplies: one pure predicate and one combined helper used by both callers"
state = "pending"
gate  = "tests/unit/t_elevation_hint.nim"
body  = "errors.wantsElevationHint (errors.nim:68, which takes the effectful `elevated` closure) becomes `func elevationHintApplies(code: uint32; deviceEndpoint: bool): bool`; ONE combined helper in win32error.nim (`elevationHintFor`: applies, and not processIsElevated(), returns the hint) replaces the two copies of the pattern at cli.nim:37 and win32error.nim:34. Modules: errors.nim, win32error.nim, cli.nim. t_elevation_hint.nim keeps its vectors on the pure predicate. Output byte-identical."

[[slice]]
id    = "s3b"
title = "Spelling is pure: classify returns the EndpointSpec variant esPath | esDisk | esVolume, and a separate qualify resolves the path"
state = "pending"
gate  = "tests/unit/t_spelling.nim"
body  = "spelling.classify becomes pure and returns `EndpointSpec = esPath(raw) | esDisk(DiskNumber) | esVolume(VolumeRef)` (the `Hint` enum and its hkPath/hkDisk/hkVolume arms, which clash with win32handle's hkFileObject/hkDeviceObject, go away). esVolume has a producer today (`vol:X`, `vol:X:`, `vol:{GUID}` are parsed, spelling.nim:61-70), so it stays, with VolumeRef = letter | guid. A separate `qualify(spec, full)` builds the \\\\?\\ path after the caller resolves; wide.fullPath (wide.nim:35, the GetFullPathNameW tuple) becomes a Result here and is called only for esPath, so failure ordering is preserved: `disk:abc` is still refused before any path call. The GetFullPathNameW vectors of t_spelling.nim move to a non-pure test. Modules: spelling.nim, wide.nim, admit.nim, cli.nim, win32device.nim (the hint parameter), t_spelling.nim. Absorbs the EndpointSpec part of the old operands slice. Output byte-identical."

[[slice]]
id    = "s3c"
title = "Probed moves to probetypes.nim and the Tracer file sink leaves trace.nim, so trace stops importing probe and the environment"
state = "pending"
gate  = "tests/unit/t_trace.nim"
body  = "`Probed` (probe.nim:9-14) moves to a new pure leaf probetypes.nim; ObjectKind already lives in endpoint.nim:14-15 (pure) and does not move. trace.nim splits: the pure formatters (probeLine and the other *Line procs) stay; the Tracer file sink (File, writeLine, flushFile; raises IOError) and tracerFromEnv (trace.nim:22, getEnv) move to cli.nim or a writer module, which swallows IOError explicitly so the sink satisfies raises: []. Modules: trace.nim, probe.nim, probetypes.nim, cli.nim (or tracewriter.nim). Output byte-identical; the golden literals in t_trace.nim are unchanged."

[[slice]]
id    = "s5a"
title = "{.push raises: [], tags: [].} on the pure leaves: errors, identity, outcome, summary, progress"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "One push line each, plus the fixes the compiler forces; the modules are added to rules.list in the same commit so the lint and the mutation proof cover them. Modules: errors.nim, identity.nim, outcome.nim, summary.nim, progress.nim. summary.nim:13's snprintf importc is s8's problem; if it blocks `tags: []` here, this slice leaves summary.nim to s8. Output unchanged."

[[slice]]
id    = "s5b"
title = "{.push raises: [], tags: [].} on the descriptor and planning layer: devdesc, inventory, spelling, probetypes, plan"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Same shape as s5a. Modules: devdesc.nim, inventory.nim, spelling.nim, probetypes.nim, plan.nim (plan already carries its s1 push). Added to rules.list. Output unchanged."

[[slice]]
id    = "s5c"
title = "{.push raises: [], tags: [].} on the trace formatters"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "The pure formatter half of trace.nim after s3c. Modules: trace.nim, rules.list. Output unchanged."

[[slice]]
id    = "s6a"
title = "{.push raises: [].} on the engine layer: engine, endpoint, alignedbuf, nullendpoint, nobuf, seam"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "One push line each; added to rules.list as raises-only (these modules allocate and are not in the `tags: []` set). The Observer and BufAlloc closure typing is already done by R1h3 and is not repeated. Modules: engine.nim, endpoint.nim, alignedbuf.nim, nullendpoint.nim, nobuf.nim, seam.nim. Rule note: `.get` on an err Result raises ResultDefect, a Defect, which `raises: []` allows; tryValue and expect raise ResultError and are already compile errors under `raises: []`. The rule is therefore 'check before get', enforced by review, not by grep; a `.get` on an err is a Defect and exits 6 (s2)."

[[slice]]
id    = "s6b"
title = "{.push raises: [].} on the Win32 and shell-edge layer: win32, wide, win32error, win32io, output, devquery, interrupt"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Same shape as s6a. Modules: win32.nim, wide.nim, win32error.nim, win32io.nim, output.nim, devquery.nim, interrupt.nim (the interrupt handler is `{.closure, raises: [], gcsafe.}`). Probe: fact (g), `{.nodiscard.}` on a Result alias, before the slice writes code. Added to rules.list."

[[slice]]
id    = "s6c"
title = "{.push raises: [].} on the handle and device adapters: win32file, win32device, win32handle, win32inventory, probe, faults"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Same shape as s6a. Modules: win32file.nim, win32device.nim, win32handle.nim, win32inventory.nim, probe.nim, faults.nim. faults.nim compiles only under -d:winddNobufSeam, so its rules.list entry carries that define and its `nim check` uses it. Every module except cli.nim now carries the push."

[[slice]]
id    = "s7"
title = "func on the pure planning core: plan, admit, operands, devdesc"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "plan roundUp/floorTo/ceilTo/finalEof/windowBytes/staged/plan/skipWarning, admit, devdesc parsers, operands.parse/parseGnuSize become `func`. `compose` (plan.nim:112) stays a proc (it mutates through ptr). The `transfers` iterator (plan.nim:69) is marked noSideEffect. Mutation row in rules.list: a func calling an effectful proc is rejected. Probe: fact (n), a func calling the vendored results constructors. Modules: plan.nim, admit.nim, operands.nim, devdesc.nim. Behaviour unchanged."

[[slice]]
id    = "s8"
title = "func on the rest of the pure set, and the snprintf importc made effect-honest"
state = "pending"
gate  = "tests/unit/t_summary_render.nim"
body  = "errors exitCode/failureClass/copyClass/tidyMessage/$, identity, progress tick/finish, summary. Blocker: summary.nim:13's snprintf importc lacks noSideEffect (and tags); first try dropping it for formatFloat (accepted only if every t_summary_render vector is bit-exact), else mark it noSideEffect and move it into win32.nim or a cstd.nim. Modules: summary.nim, errors.nim, progress.nim, identity.nim (a one-line change). t_summary_render.nim imports outcome instead of engine (it needs only the Outcome type) so the test is pure. Summary and progress output byte-identical."

[[slice]]
id    = "s4"
title = "Second layer: a poison import, driven by the same module list, rejects a pure module that reaches win32"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "The primary purity rule is s1's `tags: []` plus func; this is the cheap second layer. Modules: win32.nim and wide.nim (`when defined(winddPure): {.error: \"impure import in a pure module\".}`), rules.list, t_compile_rules.nim. t_compile_rules runs `nim check -d:winddPure` on each pure module from rules.list; no test files move (the earlier plan to move twelve tests into tests/unit/pure/ is dropped). The pure list includes t_nobuf, t_elevation_hint and t_volume_map where their modules are pure. t_plan_edges.nim splits into pure plan vectors and engine vectors (the engine half imports engine and memendpoint and is not pure). Mutation: an `import windd/win32` appended to a copy of a pure module is rejected under -d:winddPure."

[[slice]]
id    = "s9"
title = "{.requiresInit.} on Progress, and a negative test that OsHandle is not copyable"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Progress (private fields; intervalNs = 0 divides by zero in due()) gets requiresInit. A `compiles` negative test that OsHandle (win32io.nim:14) is not copyable. requiresInit does NOT stop `CopyPlan(len: 5)` (public fields) and Transfer has no unit field, so those are not here; the zero-unit protection is s22a's `Unit`. Not Identity, Outcome, WinddError or OpenInfo. Modules: progress.nim, t_compile_rules.nim. Probe first: fact (f)."

[[slice]]
id    = "s10"
title = "Targeted warnings as errors scoped to src/windd, strictDefs and strictCaseObjects per module, so unit builds and the exe agree"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "First commit is a survey: run `nim --warning:list` and `--hint:list` in the container and record the exact names Nim 2.2.10 accepts, then count warnings per module with the candidate flags (ProveInit, UnsafeDefault, UnsafeSetLen, Uninit, CaseTransition, ResultShadowed, UnreachableCode, CStringConv, PtrToCStringConv, Deprecated, UnusedImport; hint XDeclaredButNotUsed). A global --warningAsError would also cover tests, the stdlib and vendored results.nim, so the rule is scoped per module with `{.warning[X]: on/error.}` pragmas on src/windd (or a dedicated `nim check` pass over src/), never editing src/vendor. tools/container.ps1 passes `--hints:off` to the exe build (line 47) and the test builds (line 84), which overrides nim.cfg: replace it with named `--hint:X:off` flags, or drop the hint-as-error rule. strictDefs and strictCaseObjects are per-module pragmas on the pure set. Note: UnsafeSetLen interacts with 0003's slot arrays. Modules: tools/container.ps1, nim.cfg, rules.list, the src/windd modules the survey flags (budget three; split if more). Probe first: fact (h)."

[[slice]]
id    = "s14a"
title = "win32.nim splits mechanically into win32types.nim and the importc declarations"
state = "pending"
gate  = "tests/unit/t_devicecap.nim"
body  = "First in the Win32 block, before codes, handles and flags, because every later Win32 slice edits one half or the other. A pure move: the types, constants and layout asserts go to win32types.nim; the importc declarations stay in win32.nim, using `{.push stdcall.}`/`{.push dynlib.}` blocks, no importc macro; win32.nim re-exports win32types so call sites do not change. Header-importc structs are not adopted. Modules: win32.nim, win32types.nim. Serialise with every other win32.nim edit (see Order). No behaviour change."

[[slice]]
id    = "s11a"
title = "Cause on WinddError: oNone | oWin32 | oNt | oOwn, fixing F31 alone"
state = "pending"
gate  = "tests/unit/t_errors_render.nim"
body  = "`Cause = oNone | oWin32(Win32Code) | oNt(NtStatus) | oOwn(OwnReason)` replaces `code: uint32` on the flat WinddError. The two NTSTATUS producers (probe.nim:18, win32handle.nim:74) set oNt; errors.`$` and the elevation check switch on the origin, so an NTSTATUS can no longer be rendered through FormatMessage as a Win32 code. oOwn absorbs ekTargetChanged (errors.nim:11, :54, :94; win32file.nim:133; ErrorKind is removed) and gives `Ioctl.call`'s short reply an honest reason. At this slice Win32Code and NtStatus are not yet distinct types: oWin32 carries a uint32 until s11b. Unit vector: an NtStatus value renders as its NTSTATUS text, not a Win32 message. Modules: errors.nim, probe.nim, win32handle.nim, win32file.nim, win32error.nim, cli.nim. Rendered output otherwise byte-identical."

[[slice]]
id    = "s11b"
title = "wincodes.nim: Win32Code and NtStatus as distinct types with one spelling of each code, adopted at the funnel"
state = "pending"
gate  = "tests/unit/t_errors_render.nim"
body  = "New pure leaf wincodes.nim: `Win32Code = distinct uint32`, `NtStatus = distinct int32`, one spelling of 87, 5, 1117, 33 and the rest. Replaces the literals in nobuf.nim:14-15, nullendpoint.nim:14 and faults.nim:39, and is adopted in errors.nim and the win32Error funnel; `getLastError` returns Win32Code at its one producer. Modules: wincodes.nim, nobuf.nim, nullendpoint.nim, faults.nim, errors.nim, win32error.nim. Needs s11a."

[[slice]]
id    = "s11c"
title = "Win32Code through the Win32 layer: IoctlResult, AllocResult/BufAlloc, allocFailure, win32inventory, the ERROR_* constants and R1h's literals"
state = "pending"
gate  = "tests/unit/t_errors_render.nim"
body  = "Win32Code through devquery IoctlResult, alignedbuf AllocResult and BufAlloc, engine allocFailure, win32inventory, and the ERROR_* constants (win32.nim:73, :104, :105, :251, :252). Also R1h's literals (995, 996, 997, 1168, ERROR_HANDLE_EOF, STATUS_PENDING) in win32io, devquery and win32handle. Every Win32-layer Result carries Cause, not Win32Code, at its public surface. Modules: devquery.nim, alignedbuf.nim, engine.nim, win32inventory.nim, win32.nim, win32io.nim, win32handle.nim. Depends on R1h2 (the literals exist only after it)."

[[slice]]
id    = "s12a"
title = "EventHandle: one type for events and R1h's Waitable, owned, with its own sentinel"
state = "pending"
gate  = "tests/unit/t_overlapped_handle.nim"
body  = "Events fail with NULL. The owner is the existing OsHandle (win32io.nim:14-27), generalised per kind (overloaded close/valid per kind, no concept). EventHandle absorbs R1h's `Waitable` (one type) and offers a kind-erased `toWait` view for WaitForMultipleObjects; Overlapped.hEvent (win32.nim:10) is an EventHandle. Modules: win32.nim, interrupt.nim, devquery.nim, win32io.nim. Depends on R1h2 (Waitable). Probe first: fact (d)."

[[slice]]
id    = "s12b"
title = "FindHandle and DevInfo: owned, failing with INVALID_HANDLE_VALUE"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "FindHandle (FindFirstVolume) and DevInfo (SetupDiGetClassDevs) fail with INVALID_HANDLE_VALUE (-1), not NULL (win32inventory.nim:123 and :285 compare against invalidHandleValue). Each has its own close and valid. Mutation row: `closeHandle(findHandle)` is rejected. Modules: win32.nim, win32inventory.nim."

[[slice]]
id    = "s12c"
title = "Token and standard handles typed"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "The process token (NULL on failure) and the std handles. Modules: win32.nim, win32error.nim (processIsElevated), output.nim."

[[slice]]
id    = "s12d"
title = "FileHandle, one atomic change across its modules, last and alone"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Files fail with INVALID_HANDLE_VALUE (-1). `Handle = pointer` (win32.nim:5) stops being the file handle everywhere: about nine modules change in one commit (win32, win32io, win32file, win32device, win32handle, win32inventory, devquery, probe, win32error) because a half-converted tree does not compile. Last in the handle family and alone in its branch. Behaviour unchanged."

[[slice]]
id    = "s13a"
title = "A typed createFile(path, Access, ShareMode, Disposition, OpenFlags) over the raw importc"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Access, ShareMode and OpenFlags as distinct DWORD types with `or` borrowed within a type only (FILE_FLAG_WRITE_THROUGH == GENERIC_READ bitwise, win32.nim:102 and :91; createFileW takes five DWORDs), a Disposition enum. The flags parameter is renamed FileFlags to OpenFlags: it mixes FILE_FLAG_*, FILE_ATTRIBUTE_* and SECURITY_SQOS, and OVERLAPPED is now always present (R1h1). Mutation row: an Access passed where OpenFlags is expected is rejected. Modules: win32.nim, win32file.nim, win32device.nim, win32inventory.nim, win32handle.nim. Trace output unchanged (the mode DWORD is still the raw value)."

[[slice]]
id    = "s13b"
title = "Info classes and getInfoEx[T] / ntQueryInfo[T] returning Cause, with a size taken from sizeof T"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "ExInfoClass, NtFileClass and NtFsClass enums (FileStorageInfoClass and FileModeInformationClass are both 16, for different APIs), `cls(_: typedesc[T])` binding class to struct, `getInfoEx[T](h): Result[T, Cause]` and `ntQueryInfo[T]`, with `when not compiles(cls(T)): {.error.}` as the guard. Modules: win32.nim, win32file.nim, devquery.nim, win32handle.nim, probe.nim. Depends on s11c."

[[slice]]
id    = "s14b"
title = "ctlCode: eight equality vectors against the literals it replaces"
state = "pending"
gate  = "tests/unit/t_devicecap.nim"
body  = "`func ctlCode(dev, fn, meth, acc)` in win32types.nim replaces the 8 hex IOCTL/FSCTL literals (win32.nim:197-201, :244-245, :289). Unit vector: every ctlCode result equals the literal it replaces. Modules: win32types.nim, t_devicecap.nim."

[[slice]]
id    = "s14c"
title = "Ioctl[I, O] with one call path on R1h's overlapped ioctl, void-input and void-output overloads, and the short reply as Cause"
state = "pending"
gate  = "tests/unit/t_devicecap.nim"
body  = "`Ioctl[I, O] = distinct uint32` with `call[I, O](h, c, inp): Result[O, Cause]` over R1h's overlapped ioctl, handling fixed-size replies and the short-reply check once (a short reply is Cause oOwn). Void-input and void-output overloads: FSCTL_ALLOW_EXTENDED_DASD_IO is void/void, as are 0002's lock and dismount. Three fixed-size consumers today: IOCTL_DISK_GET_LENGTH_INFO (win32device.nim:80), IOCTL_STORAGE_GET_DEVICE_NUMBER (win32inventory.nim:158), FSCTL_ALLOW_EXTENDED_DASD_IO (win32device.nim:99). Variable-length replies keep the bytes path into devdesc. Modules: devquery.nim, win32device.nim, win32inventory.nim, win32types.nim. Depends on s12d and s11c."

[[slice]]
id    = "s14d"
title = "sdkLayout: offsetOf asserts beside the sizeof asserts for hand-laid structs"
state = "pending"
gate  = "tests/unit/t_devicecap.nim"
body  = "A `sdkLayout` template puts `offsetOf` asserts beside the existing `sizeof` asserts (win32.nim:69) for consumed fields of hand-laid structs. Modules: win32types.nim. Probe first: fact (e)."

[[slice]]
id    = "s15"
title = "devdesc reads fixed-header fields by name from a declared object; minimum lengths derive from the struct"
state = "pending"
gate  = "tests/unit/t_devdesc.nim"
body  = "`present(limit, T, f)` and `read(b, T, f)` templates over offsetOf, for the five fixed-header descriptors only; no descriptor macro. The templates live in devdesc.nim or a pure layout.nim (devdesc does not import win32, so this slice runs independently of s14); reads use copyMem into typed fields (buffers are unaligned), and BOOLEAN and bitfield members are read as bytes. Modules: devdesc.nim, layout.nim. Every existing t_devdesc vector passes unchanged; a new vector truncates each descriptor one byte short of each field and asserts the field is absent (Option), never 0."

[[slice]]
id    = "s21"
title = "exitCode stays the one class-to-code mapping; help's exit table is generated from exitDoc; named op sets beside IoOp"
state = "pending"
gate  = "tests/unit/t_errors_render.nim"
body  = "ExitClass stays a plain enum (contiguous ordinals, so it indexes arrays) and `exitCode` stays the single exhaustive `case` from class to code; `exitDoc: array[ExitClass, string]` with help printing `exitCode(c)` beside `exitDoc[c]`, so the exit table in help is generated and a new class (0004's verify) fails to compile until it has a code and a line; e2e tests keep literal ints as the oracle. setupOps and offsetOps named beside IoOp in errors.nim (IoOp lives at errors.nim:6, not endpoint.nim). Modules: errors.nim, help.nim. Help text byte-identical against s0a's golden (with s2's exit-6 line)."

[[slice]]
id    = "s18"
title = "Operand values are string-valued enums listing every known spelling, with one table of doc and support that drives parsing, refusal text and help"
state = "pending"
gate  = "tests/unit/t_operands.nim"
body  = "Each enum-valued operand (Conv, IFlag, OFlag, Status) is a string-valued enum listing EVERY known spelling, supported, planned and out of scope, with one table `array[T, tuple[doc: string, support: Support]]` and `Support = supported | planned(rfc: int, topic) | outOfScope`. That table drives `parseFlags[T: enum]` (strict, not strutils.parseEnum, which normalises case and underscores and would accept `skipbytes`), the refusal text (replacing the private Owner type, operands.nim:173-179, and the strings at :193, :317, :320) and the help. `flagNoun(T)` overloads keep 'invalid input flag', 'invalid output flag' and 'invalid conversion'; status= is a single-value mode. A `Switch` enum plus doc table covers --help, --version and --transfer-size (0002 adds --yes and --allow-fixed as rows). Help is hand-wrapped: byte-identity is achieved by doc strings that carry their line breaks (relocated, not reflowed). `acceptedOperands` shrinks to the non-enum operands. The e2e `every help example parses` (tests/e2e/t_operands.nim:535-540, 29 spawns) becomes a pure unit test. An operand value with no table row is a compile error (exhaustive case). Modules: operands.nim, help.nim, t_operands.nim (unit and e2e). Unit vector: `skipbytes` and `SKIP_BYTES` are refused. Must land before s16."

[[slice]]
id    = "s16"
title = "Feature covers the non-value features only: stdin, stdout, device target, pipe"
state = "pending"
gate  = "tests/unit/t_operands.nim"
body  = "After s18 the value-like \"planned: RFC-NNNN\" strings come from the operand table; `Feature` is left with the non-value features (stdin, stdout, device target, pipe) and its table (owner RFC, wording) replaces the remaining strings at operands.nim:317 and :320, spelling.nim:51, admit.nim:17 and :34 and help.nim:72-77. It lives in the refusal leaf refusal.nim (s17a), so the order is s18, s17a, s16. Help's 'Not supported' prose is generated from the tables. Modules: refusal.nim, operands.nim, admit.nim, spelling.nim, help.nim. Refusal text byte-identical (golden); a unit test asserts every Feature has an owner RFC id and a help line."

[[slice]]
id    = "s17a"
title = "refusal.nim: Why, Feature, Refusal and render in one leaf, reasons as values, plan's refusals first"
state = "pending"
gate  = "tests/unit/t_plan_edges.nim"
body  = "One refusal leaf refusal.nim holds Why, Feature (added by s16), Refusal and `render`. `Refusal` becomes `{why: Why, role: Option[Role], spelling}`; `Why` keeps only the arms today's refusals produce (0002 adds guard arms with their producer); a variant only where a reason carries data; exhaustive render. One golden-render test keeps the text byte-identical. This slice converts plan's refusals. Modules: refusal.nim, plan.nim, cli.nim (render call), t_plan_edges.nim."

[[slice]]
id    = "s17b"
title = "Admit and spelling refusals converted to Why values"
state = "pending"
gate  = "tests/unit/t_admit.nim"
body  = "The refusals of admit.nim and spelling.nim become Why values rendered through refusal.nim. Every existing message asserted byte-identical through render; adding a Why without a render arm is a compile error. Modules: admit.nim, spelling.nim, t_admit.nim, t_spelling.nim."

[[slice]]
id    = "s19"
title = "String enums where a case maps members to words: ObjectKind, IdSource, BusType, Role"
state = "pending"
gate  = "tests/unit/t_inventory_render.nim"
body  = "ObjectKind (endpoint.nim:14-15; the case is trace.probeLine, trace.nim:43), IdSource (identity.nim:8; sourceName :56), BusType (inventory.nim:64; busName :137, 20 arms), Role (errors.nim:7; trace spelling `src`/`dst` plus `roleNoun: array[Role, string]` for prose). A unit test asserts that `$member` equals the trace contract words. WinddError.$ is left alone. Modules: endpoint.nim, trace.nim, identity.nim, inventory.nim, errors.nim. Output byte-identical; t_trace and t_inventory_render vectors unchanged."

[[slice]]
id    = "s20a"
title = "TraceEvent with render and emit in src; the parser lives in tests/support"
state = "pending"
gate  = "tests/unit/t_trace.nim"
body  = "`TraceEvent` (evProbe | evOpen | evXfer | evFlush) with `render` and `emit` in a pure src module replaces the *Line procs; cli emits via render. The parser is test-only, so it lives in tests/support (trace_parse.nim, new in this slice), not src. No `parse(render(e)) == e` claim (OpenInfo.identity renders lossy): the parser reads a line into a typed key/value record, and render is tested against the hand-written goldens in t_trace.nim, which stay the independent oracle. The RFC-0001 Trace kind list is checked against ObjectKind by a unit test, not a static. Modules: trace.nim, cli.nim, tests/support/trace_parse.nim. WINDD_TRACE output byte-identical."

[[slice]]
id    = "s22a"
title = "units.nim: Unit replaces devdesc.isUnit, with toUnit returning Option[Unit]"
state = "pending"
gate  = "tests/unit/t_devdesc.nim"
body  = "New units.nim: `Unit` (power of two 512..64K) stored so a zero or unset Unit cannot silently mask to 0 (store a shift, or keep divide-based forms), `toUnit(uint32): Option[Unit]` replaces devdesc.isUnit (devdesc.nim:50) and its call sites (devquery.nim:49, :54, :58; win32file.nim:67; win32inventory.nim:113). Also `{.requiresInit.}` on Unit: probe `type Unit {.requiresInit.} = distinct int`; containing objects must then initialise it, including Endpoint subclasses that assign geo after construction (win32file.nim:224, win32device.nim:113, FaultEndpoint, the test endpoints). Probe first: facts (d) and (f). Modules: units.nim, devdesc.nim, devquery.nim, win32file.nim, win32device.nim, win32inventory.nim, endpoint.nim, faults.nim, tests/support/memendpoint.nim."

[[slice]]
id    = "s22b"
title = "Pos and Len in plan, PlanRequest, Geometry/EndpointInfo and cli, with ReadWindow and WriteWindow as distinct types"
state = "pending"
gate  = "tests/unit/t_plan_edges.nim"
body  = "Untagged affine `Pos`/`Len` (Pos - Pos -> Len, Pos + Len -> Pos, no Pos + Pos). The role mix-up is prevented structurally, not by a phantom tag: `Transfer = {src: ReadWindow, dst: WriteWindow, ...}`, two distinct object types. `Len` is for file-space byte counts only; buffer sizes and window lengths stay int. Explicit `$` so trace output is unchanged. Note for 0004: verify re-reads the target as a source; Pos is plan-relative, so no conversion problem arises without tags. Modules: units.nim, plan.nim, endpoint.nim (Geometry, EndpointInfo), cli.nim, t_plan_edges.nim. Probe first: fact (d)."

[[slice]]
id    = "s22c"
title = "Pos and Len through the engine and the test literals"
state = "pending"
gate  = "tests/unit/t_engine_aligned.nim"
body  = "Modules: engine.nim, tests/support/memendpoint.nim, t_engine_aligned.nim, t_plan_edges.nim (literals). Unit and e2e unchanged."

[[slice]]
id    = "s23a"
title = "Pos and Len at the endpoint boundary: Io offsets and Observer"
state = "pending"
gate  = "tests/e2e/t_copy_aligned.nim"
body  = "Applies s22's types in endpoint.nim (Io offsets, Observer) and engine.nim. Builds on R1h's overlapped Io and lands after R1h3. Modules: endpoint.nim, engine.nim. Unchanged e2e; trace byte-identical."

[[slice]]
id    = "s23b"
title = "Pos and Len in the adapters that build an OVERLAPPED"
state = "pending"
gate  = "tests/e2e/t_copy_aligned.nim"
body  = "Modules: win32io.nim, win32file.nim, win32device.nim, tests/support/memendpoint.nim. Land one adapter family per commit if more than three modules are touched. Unchanged e2e; trace byte-identical."

[[slice]]
id    = "s24"
title = "Plan variants: EofPolicy as a two-member enum and a staging-tagged Transfer"
state = "pending"
gate  = "tests/unit/t_plan_edges.nim"
body  = "`EofPolicy = eofTruncate | eofKeep` (a two-member enum) replaces `notrunc: bool` (plan.nim:14 in PlanRequest, :46 in CopyPlan), and `truncateTo` (plan.nim:47) is deleted: its value is always dstOff. Transfer stays one type with `case staging: sDirect | sStaged`, targetReads present only in sStaged, replacing the `staged()` predicate over four fields; the strictCaseObjects guards in engine are planned in this slice. Enum prefixes: no new ek*/ev* clashes (use eof*, te* or pure enums). Modules: plan.nim, engine.nim. Pure refactor under the plan unit tests: every vector and e2e vector passes unchanged. Probe first: fact (h)."

[[slice]]
id    = "s25"
title = "Extent for the producers that exist: exKnown | exUnbounded, a named unlimited cap, srcEnd derived"
state = "pending"
gate  = "tests/unit/t_plan_edges.nim"
body  = "`Extent = exKnown(Len) | exUnbounded` replaces `length: Option[int64]` (endpoint.nim:22; files and devices are known, nul is unbounded), `oldLen = length.get(0)` (plan.nim:182) and `srcEnd = int64.high` (plan.nim:184-186); srcEnd becomes a derived Len. `maxTransfer` (endpoint.nim:24, `int.high` when unbounded) is a cap, not a length: it gets a named `unlimited` cap. exUnknown, AccessPattern, plan() refusing skip/seek on a sequential endpoint, and optional progress totals MOVE to RFC-0006 s1 (named in its body). Modules: endpoint.nim, plan.nim, win32file.nim, nullendpoint.nim. Lands before RFC-0006."

[[slice]]
id    = "s26"
title = "Operands: Quantity folds skip/count/seek bytes in parse's epilogue, and Operands is a variant on action"
state = "pending"
gate  = "tests/unit/t_operands.nim"
body  = "skip_bytes, count_bytes and seek_bytes fold into `Quantity {n, bytes}` in parse's epilogue (after the operand loop, operands.nim:258 onward), so those flags never exist after parse; toPlanRequest (operands.nim:355; the flag consumer is :359) reads the Quantity. No distinct BlockSize. `Operands` is a variant on action (aHelp and the like carry no copy payload). EndpointSpec moved to s3b. Note for 0003: bs=auto. Note for 0002: guards key on the device number read from the opened handle, never the spec. Modules: operands.nim, plan.nim (PlanRequest), cli.nim. Operand behaviour byte-identical."

[[slice]]
id    = "s27a"
title = "Outcome as one value: bytesIn, bytesOut, ending = ended | stopped | failed(err)"
state = "pending"
gate  = "tests/unit/t_errors_render.nim"
body  = "`Outcome = {bytesIn, bytesOut, ending: ended | stopped | failed(err)}`. A flush failure is already an opFlush error, and 'first failure wins' gives the truth table, so `copyClass` (errors.nim:58) takes one value. Modules: outcome.nim, errors.nim, summary.nim, engine.nim, cli.nim. copyClass truth table unchanged (3 beats 4; flush failure is 3)."

[[slice]]
id    = "s27b"
title = "probe.filesystemObject: Option[bool] becomes an enum"
state = "pending"
gate  = "tests/unit/t_errors_render.nim"
body  = "`probe.filesystemObject` (probe.nim:22) returns an enum (file | directory | notFilesystem) in place of `Option[bool]`. Modules: probe.nim. Behaviour unchanged."

[[slice]]
id    = "s27c"
title = "PlanRequest.transferSize without the 0 sentinel"
state = "pending"
gate  = "tests/unit/t_plan_edges.nim"
body  = "`PlanRequest.transferSize` (plan.nim:13, 0 means the default; the plan.nim:148 test) becomes an Option or a named type. Prefixed enum clashes (hk*, ek*) are NOT a mass rename: each clash is renamed in the slice that touches that enum (s3b removes Hint, s11a removes ErrorKind). Modules: plan.nim, operands.nim, cli.nim."

[[slice]]
id    = "s28"
title = "Docs: CLAUDE.md conventions, the vendored-file exemption, and RFC-0004's Depends text"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "The gate lints that every module in rules.list exists and that CLAUDE.md names the rules file. CLAUDE.md conventions (`raises: []` everywhere but cli.nim, `tags: []` and func for the pure set, the rules.list, the win32types split, 'check before .get'); src/vendor/README.md notes that results.nim is exempt from the per-module rules; RFC-0004's Depends text (Observer is already widened by R1h3). Modules: CLAUDE.md, src/vendor/README.md, docs/rfc/0004-integrity.md. (The fault site table, once an s28 here, moved to RFC-0005 s1.)"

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
finding above its floor, and R1h has landed.

**R1h is not in this RFC.** The overlapped-capable `Io` reshape (finding F2)
lands in the 0001 review in three parts. R1h1 is merged (data handles open
overlapped, a manual-reset event per record, overlapped-safe queries). R1h2
is in flight and adds Started/poll/cancel/waitAny and `newIo` as a Result to
`endpoint.nim` and `win32io.nim`. R1h3 will add the engine slots, a drained
exit that also holds under a Defect, the payload Observer
`{.closure, raises: [], gcsafe.}`, and a stop event. Slices that touch those
files (s11c, s12a, s14c, s23a, s23b) wait for the part they name; the Order
section lists them. 0007 does not repeat R1h's `checkMethodEffects` probe
(fact c).

## Blocking

0002 is blocked by this RFC as a whole (its `blocked_by` carries `0007`), not
by a floor. The table maps each 0002 slice to the 0007 slices it needs, so a
floor could be cut later if 0007 stalls:

| 0002 slice | Needs from 0007 |
|---|---|
| s1 (image onto a mounted VHD; lock, dismount) | s2 (exit 6, cleanup), s12a-d (handle kinds), s14c (void/void `Ioctl`), s11a-c (`Cause`, `Win32Code`) |
| s2 (guards) | s17a-b (`Why` as values), s11b (`Win32Code`), s22a-c (`Pos`/`Len` for size checks) |
| s3 (confirmation; --yes) | s18 (`Switch` table rows), s17a (`Feature`) |
| s4 (volume targets) | s3b (`EndpointSpec` with `esVolume`), s14c |
| s5 (lock contention) | s11a-c, s12a-d |

0003-0006 gain `0007` in their `blocked_by` in the same commit as this
revision; each later RFC benefits from named slices (see Motivation).

## Load-bearing property

**The compiler, not convention, enforces the base's rules.** Which build
enforces which rule is stated here, so nothing is claimed that only a test
checks:

| Rule | Slice | Enforced by |
|---|---|---|
| A raising proc in a `raises: []` module is rejected | s1, s5, s6 | Every build: release exe, seam exe and unit builds, because the push is in the source |
| A pure module has no side effect | s1, s7, s8 | Every build: `{.push tags: [].}` plus `func`, which the compiler checks (stdlib getEnv and file I/O carry tags; an importc without tags is caught by `func`'s noSideEffect unless marked) |
| A pure module does not reach win32 | s4 | Second layer, `nim check -d:winddPure` from `t_compile_rules` (test/CI only); the first layer is the row above |
| A handle of the wrong kind | s12 | Every build (types) |
| A source-role position used as a target-role position | s22 | Every build (`ReadWindow` and `WriteWindow` are distinct types) |
| An operand value with no table row | s18 | Every build (exhaustive `case` and enum-indexed array) |
| `Progress` with a zero interval; `Unit` unset | s9, s22a | Every build (`requiresInit`) |
| Warnings that matter are errors on src/windd | s10 | Every build of src/windd |
| A Defect exits 6 with a message and no stack | s2 | Release exe and seam exe, by e2e (runtime, test only) |
| Runtime checks stay on in the exe | s2 | nim.cfg applies to the release exe, the seam exe and the unit builds |
| The rule set is real: removing a rule turns a gate red | s1 | `t_compile_rules` mutates copies of the real modules (test/CI only) |

Test/CI only: the `-d:winddPure` layer, the mutation proofs, the exit-6 e2e.
Everything else is the compiler on the build that ships.

The slice that produces the property first is **s1**: `{.push raises: [],
tags: [].}` plus `func` on plan, admit and operands, a single module list,
and a proof that mutates copies of the real sources and requires `nim check`
to reject them. Everything later widens the set of rules and modules the
compiler holds.

## Definition of done

The RFC is done when all of the following hold, from a worktree at the
certified sha:

1. A scripted mutation sweep: for every rule in `rules.list`, apply its
   mutation to the real source and a gate turns red; on the unmutated tree
   every gate is green.
2. The release exe and the seam exe show a Defect exiting 6 with a message
   and no stack.
3. The help, refusal, trace and summary goldens from s0a are byte-identical,
   except the deliberate exit-6 help line.
4. The bench delta (`bench/checks.ps1`, baseline at s0b, delta at s2) is
   recorded in this RFC.
5. `/wiring-audit` then flips `wiring`.

## Motivation: why before 0002

Each later RFC names where it benefits:

- **0002 (device writes).** The guard engine (its s2) is pure and
  unit-tested exhaustively; it needs refusal reasons as values (s17) and
  Win32 codes that cannot be mixed up (s11). Lock and dismount add a new
  family of handles (volumes, find handles, device-info sets) that must not
  be closed with the wrong call (s12). Its IOCTL volume work is the first
  consumer of `Ioctl[I, O]` (s14). Its cleanup on interrupt depends on
  `--panics:off` and an internal-error exit that still calls
  `interruptDone()` (s2): a bounds Defect in a destructive tool must not
  skip the unlock. Volume targets (its s4) need `EndpointSpec` (s3b).
  Guards must key on the device number read from the opened handle, never
  the spec. Note for 0002: unlock and dismount cleanup must live in a
  destructor or a `finally`, never straight-line code after the copy.
- **0003 (throughput).** The ring of in-flight `Io` records does offset
  arithmetic on source and target positions concurrently; `Pos`/`Len` and
  the `ReadWindow`/`WriteWindow` split (s22-s23) make a mixed-role offset a
  compile error. `requiresInit` and `Unit` stop a zero unit reaching a
  div/mod in the hot path (s22a). Note: `bs=auto` interacts with s26.
- **0004 (integrity).** Exit 5 enters a contiguous `ExitClass` whose help is
  generated (s2, s21); the Digest variant stays deferred to 0004. Trace
  gains a `TraceEvent` (s20a) rather than a fifth hand-written line.
- **0005 (rescue).** A `classify` on read-error codes needs `Win32Code`
  (s11); the parametric fault sites and their table are 0005's (it has the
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
  variant forbids. Only its origin becomes a `Cause` (s11a).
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
- No phantom `SrcSpace`/`DstSpace` tag on positions: method dispatch erases
  it at the endpoint boundary, and plan has three cross-space operations,
  not one (s22).

## A. Compile-time enforcement

**A1 — the shipped exe keeps its runtime checks (s2).** Unit tests build
without `-d:release`; the shipped exe builds with it. The exe therefore runs
code with checks (bounds, overflow, range) that the tests never had to
satisfy, and devdesc indexes driver-returned buffers (`devdesc.nim`) while
the engine and operands do int64 offset and size math (the multiplications in
`operands.toPlanRequest`, `operands.nim:355` onward, and the sums in
`plan.nim`). Fix:

```nim
# nim.cfg  (no @if release: both unit builds and the exe carry the checks)
--boundChecks:on
--overflowChecks:on
--rangeChecks:on
--objChecks:on
--fieldChecks:on
--stacktrace:off
```

The compiler's own `config/nim.cfg` loads before the project `nim.cfg`, so
these lines override its release defaults; the project `nim.cfg` also applies
to the tests by parent lookup, so unit and release builds carry identical
checks (fact a).

```nim
# windd.nim
var code: int
try: code = runCli(commandLineArgs())
except Exception as e:      # a Defect, or a CatchableError that escaped cli
  say(sErr, "windd: internal error: " & e.msg)   # through output.nim
  code = exitCode(ecInternal)
interruptDone()
quit code
```

`except Exception` sits around `runCli` only; a Defect inside a destroyer is
still fatal. "Assertion" means `doAssert`/`raiseAssert` only: `assert` is
compiled out under `-d:release`, and the cfg does not enable `--assertions`.
Accepted trade-off: with overflow checks on, a corrupt driver extent in
`windd list` (devdesc `i64At` feeding the inventory sums) becomes exit 6 where
today it prints partial data. s2 fixes it by validating or saturating those
sums in inventory, so `list` keeps its "partial information is still the
answer" policy (`cli.nim:203`). Evidence: `src/windd.nim:8`
(`interruptDone()`), `devdesc.nim:156,196`. Measure with `bench/checks.ps1`
(baseline at s0b, delta at s2). If the cost is unacceptable, hot kernels get a
local `{.push boundChecks: off.}` (compose; 0004's hash loop) and the global
checks stay. Eases 0002 (cleanup always runs) and 0004/0005 (offset math on
untrusted sizes).

**A2 — `raises: []` per module (s1, s5, s6).** Every module but `cli.nim`
(the shell) starts with `{.push raises: [].}`. Closure aliases are typed
`{.closure, raises: [], gcsafe.}` (R1h3 does Observer and BufAlloc; s6b the
interrupt handler). strictEffects is on per module, starting with plan, admit
and operands. The rule on `Result`: `.get` and `.value` on an err raise
`ResultDefect`, a Defect, which `raises: []` allows; `tryValue` and `expect`
raise `ResultError` and are already compile errors under `raises: []`. So
there is no grep; the rule is "check before `.get`", enforced by review, and
a `.get` on an err is a Defect that exits 6.

```nim
{.push raises: [].}
type Observer* = proc (ev: XferEvent) {.closure, raises: [], gcsafe.}
```

Evidence: `engine.nim` (Observer, BufAlloc), `alignedbuf.nim`
(`newAlignedBuf`), `interrupt.nim`. Eases 0003 (callbacks from a completion
loop cannot throw) and 0002 (a lock-release path with no hidden exit).

**A3 — purity made real (s1, s3, s4).** The primary rule is `{.push raises:
[], tags: [].}` plus `func` on the pure set: stdlib `getEnv` and file I/O
carry effect tags, and an `importc` without tags is caught by `func`'s
noSideEffect unless marked (probe first, fact o). Three modules claiming
purity are not: `admit -> spelling -> wide -> win32` (`spelling.nim:78`
`fullPath` is `GetFullPathNameW`); `trace` imports `probe` for the `Probed`
type, writes a `File` (raising IOError) and calls `getEnv` (`trace.nim:22`,
`tracerFromEnv`); `errors.wantsElevationHint` (`errors.nim:68`) takes an
effectful closure. Fix: `classify` returns a variant and the caller resolves
the path (s3b); `Probed` moves to a pure `probetypes.nim` and the Tracer sink
and `tracerFromEnv` move to cli or a writer, which swallows IOError (s3c); the
hint splits (s3a).

```nim
func elevationHintApplies*(code: uint32; deviceEndpoint: bool): bool
# one combined helper in win32error.nim uses it:
#   elevationHintFor(code, dev): Option[string]   # and not processIsElevated()
```

A poison import stays as a cheap second layer:

```nim
# win32.nim, wide.nim
when defined(winddPure):
  {.error: "impure module reached from a pure unit".}
```

Each pure module in `rules.list` is `nim check`ed with `-d:winddPure` by
`t_compile_rules`; no test files move. `t_summary_render` imports `outcome`
instead of `engine`; `t_plan_edges` splits into pure plan vectors and engine
vectors; the pure list includes `t_nobuf`, `t_elevation_hint` and
`t_volume_map` where their modules are pure. Eases 0002 (the guard engine is
pure by construction) and 0004 (hash state machine testable without a handle).

**A4 — `func` on the pure set (s7, s8).** The pure functions named in the
slices become `func`, so a side effect in them is a compile error (this
needs strictFuncs off globally, hence per-module use). Blocker:
`summary.nim:13` `snprintf` is an `importc` without `noSideEffect`; drop it
for `formatFloat` if every summary vector stays bit-exact, else mark it and
move it to `win32.nim` or a `cstd.nim`. `compose` (a proc in `plan.nim:112`)
stays a `proc` (it mutates through a `ptr`). Eases 0003 (ring arithmetic
provably effect-free).

**A5 — `requiresInit` and warnings (s9, s10).** `{.requiresInit.}` on
`Progress` (default `intervalNs = 0` divides by zero in `due()`; its fields
are private, so no one can write a literal around it). It does not stop
`CopyPlan(len: 5)` (public fields), and Transfer has no unit field, so the
zero-unit protection is `Unit` in s22a (a stored shift or divide-based form,
plus `requiresInit`). Targeted `--warningAsError` is scoped to src/windd with
per-module `{.warning[X]: on/error.}` pragmas (or a dedicated `nim check` pass
over `src/`), never editing `src/vendor`; s10's first commit is a survey of
counts per module, and `tools/container.ps1`'s `--hints:off` (lines 47 and 84),
which overrides `nim.cfg`, is replaced by named `--hint:X:off` flags or the
hint-as-error rule is dropped. `compiles` negative tests (`OsHandle` is not
copyable). Note: UnsafeSetLen interacts with 0003's slot arrays.

## B. Win32 vocabulary

The block's order is fixed: s14a (the mechanical split of `win32.nim`) first,
then codes, handles, flags, the ioctl vocabulary.

**B0 — split `win32.nim` (s14a).** Pure `win32types.nim` (types, constants,
layout asserts) and the `importc` half using `{.push stdcall.}` or
`{.push dynlib.}` blocks; no `importc` macro. A mechanical move, first,
because every later Win32 slice edits one half.

**B1 — distinct handle kinds (s12a-d).** Today `Handle = pointer`
(`win32.nim:5`) and `OsHandle` (`win32io.nim:14-27`) guards both NULL and -1,
so `closeHandle(findHandle)` compiles. The failure sentinels differ:
`FindHandle` and `DevInfo` fail with `INVALID_HANDLE_VALUE` (-1)
(`win32inventory.nim:123`, `:285`), files -1, events and tokens NULL. The
owner is the existing `OsHandle`, generalised per kind (overloaded `close` and
`valid` per kind; no concept). `EventHandle` absorbs R1h's `Waitable` (one
type; a kind-erased `toWait` view for `WaitForMultipleObjects`);
`Overlapped.hEvent` (`win32.nim:10`) is an `EventHandle`.

```nim
type
  FileHandle*  = distinct pointer   # invalid = INVALID_HANDLE_VALUE
  FindHandle*  = distinct pointer   # invalid = INVALID_HANDLE_VALUE
  DevInfo*     = distinct pointer   # invalid = INVALID_HANDLE_VALUE
  EventHandle* = distinct pointer   # invalid = NULL
proc close*(h: var Owned[FileHandle])
```

Order: s12a EventHandle, s12b FindHandle and DevInfo, s12c token and std
handles, s12d FileHandle last and alone (one atomic change across about nine
modules). Eases 0002 (volume enumeration holds find, file and device-info
handles together) and 0003 (per-buffer `EventHandle`s).

**B2 — `Cause`, `wincodes.nim` (s11a-c).** Three slices, in this order:

- s11a `Cause = oNone | oWin32(Win32Code) | oNt(NtStatus) | oOwn(OwnReason)`
  with the two NTSTATUS producers (`probe.nim:18`, `win32handle.nim:74`),
  `errors.$` and the elevation check. This fixes F31 alone and has a unit
  vector. `oOwn` absorbs `ekTargetChanged` (ErrorKind is removed) and gives
  `Ioctl.call`'s short reply an honest reason.
- s11b `wincodes.nim`: `Win32Code = distinct uint32`, `NtStatus = distinct
  int32`, one spelling of each code, adopted at `nobuf.nim:14-15`,
  `nullendpoint.nim:14`, `faults.nim:39`, `errors.nim` and the `win32Error`
  funnel; `getLastError` returns `Win32Code` at the one producer.
- s11c `Win32Code` through devquery `IoctlResult`, `AllocResult`/`BufAlloc`,
  engine `allocFailure`, win32inventory, the `ERROR_*` constants, and R1h's
  literals (995, 996, 997, 1168, `ERROR_HANDLE_EOF`, `STATUS_PENDING`) in
  win32io, devquery and win32handle.

Every Win32-layer Result carries `Cause`, not `Win32Code`. A `classify` with
an exhaustive `case` on read-error codes is 0005's.

```nim
const errInvalidParameter* = Win32Code(87)
type Cause* = object
  case origin*: Origin
  of oNone: discard
  of oWin32: win32*: Win32Code
  of oNt: nt*: NtStatus
  of oOwn: own*: OwnReason
```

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
`getInfoEx[T]` and `ntQueryInfo[T]` returning `Cause`, guarded by
`when not compiles(cls(T)): {.error.}`. s13b depends on s11c.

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
with eight equality vectors against the literals it replaces (8 literals:
`win32.nim:197-201`, `:244-245`, `:289`). s14c `Ioctl[I, O]` and `call` on
R1h's overlapped ioctl, with void-input and void-output overloads
(`FSCTL_ALLOW_EXTENDED_DASD_IO` is void/void, as are 0002's lock and
dismount); the three fixed-size consumers today are
`IOCTL_DISK_GET_LENGTH_INFO` (`win32device.nim:80`),
`IOCTL_STORAGE_GET_DEVICE_NUMBER` (`win32inventory.nim:158`) and
`FSCTL_ALLOW_EXTENDED_DASD_IO` (`win32device.nim:99`); a short reply is
`Cause` `oOwn`. s14c depends on s12d. s14d `sdkLayout` puts `offsetOf` asserts
beside the `sizeof` asserts for consumed fields of hand-laid structs.

```nim
func ctlCode(dev, fn, meth, acc: uint32): uint32 =
  (dev shl 16) or (acc shl 14) or (fn shl 2) or meth
type Ioctl[I, O] = distinct uint32
proc call[I, O](h: FileHandle; c: Ioctl[I, O]; inp: I): Result[O, Cause]
```

Variable-length replies keep the bytes path into devdesc. Eases 0002 (every
volume FSCTL is one `Ioctl` row).

**B5 — devdesc by field name (s15).** Fixed-header descriptors read fields
from a declared object, so minimum-length rules derive from the struct:
`present(limit, T, f)` / `read(b, T, f)` templates over `offsetOf`, living in
`devdesc.nim` or a pure `layout.nim` (devdesc does not import win32, so s15
runs independently of s14); `copyMem` into typed fields (buffers are
unaligned); BOOLEAN and bitfield members read as bytes. The five fixed-header
descriptors only, no descriptor macro. Evidence: `devdesc.nim` (the parsers'
hand-written length constants). Eases 0002 (the guard reads bus type and
removable flag from parsed fields).

## C. Domain type model

**C1 — one refusal leaf and the operand table (s17a-b, s16, s18).**
`refusal.nim` holds `Why`, `Feature`, `Refusal` and `render`. Refusal reasons
are values: `Refusal` is `{why: Why, role: Option[Role], spelling}`; `Why`
keeps only the arms today's refusals produce (0002 adds guard arms with their
producer), a variant only where a reason carries data, with an exhaustive
`render`; one golden-render test keeps the text byte-identical. s17a converts
plan's refusals, s17b admit's and spelling's. `Feature` covers only the
non-value features (stdin, stdout, device target, pipe); the value-like
"planned" strings are rows of the operand table (D1). Eases 0002 s2 (the
guard engine returns `Why` values and tests them exhaustively) and 0006 (`-`
becomes a Feature row that is removed, not a string hunt).

```nim
type Feature* = enum fStdin, fStdout, fDeviceTarget, fPipe
const featureInfo: array[Feature, tuple[rfc: string, what: string]] = ...
```

**C2 — `Unit`, `Len`, `Pos` (s22a-c, s23a-b).** The phantom
`SrcSpace`/`DstSpace` tag is dropped: method dispatch erases it at the
endpoint boundary, and plan has three cross-space operations, not one.
Instead `Pos`/`Len` are untagged and affine (`Pos - Pos -> Len`, `Pos + Len ->
Pos`, no `Pos + Pos`), and the role mix-up is prevented structurally:
`Transfer = {src: ReadWindow, dst: WriteWindow, ...}`, two distinct object
types. `Len` is for file-space byte counts only; buffer sizes and window
lengths stay `int`. `Unit` is stored so a zero or unset Unit cannot silently
mask to 0 (a stored shift, or divide-based forms) and carries `requiresInit`,
so objects containing it must initialise it, including Endpoint subclasses
that assign `geo` after construction (`win32file.nim:224`,
`win32device.nim:113`, FaultEndpoint, the test endpoints).
`toUnit(uint32): Option[Unit]` replaces `devdesc.isUnit` and its call sites
(`devquery.nim:49,54,58`, `win32file.nim:67`, `win32inventory.nim:113`).

```nim
type Pos* = distinct int64
type Len* = distinct int64
func `+`*(p: Pos; n: Len): Pos
func `-`*(a, b: Pos): Len
```

Split: s22a `units.nim` and `Unit` replacing `isUnit`; s22b `Pos`/`Len` in plan,
PlanRequest, Geometry/EndpointInfo and cli; s22c engine and test literals;
s23a endpoint and engine (Io offsets, Observer), s23b the adapters that build
an `OVERLAPPED`, both after R1h. Note for 0004: verify re-reads the target as
a source; `Pos` is plan-relative, so there is no conversion problem without
tags. Explicit `$` keeps trace output unchanged. Evidence: `plan.nim:42-43`,
`engine.nim:53-67`. Eases 0003 (offset mix-ups in concurrent `Io`) and 0005
(run arithmetic).

**C3 — plan variants (s24).** `EofPolicy` collapses to a two-member enum,
`eofTruncate | eofKeep`, replacing `notrunc: bool` (`plan.nim:14`, `:46`);
`truncateTo` (`plan.nim:47`) is deleted, since its value is always `dstOff`.

```nim
type EofPolicy* = enum eofTruncate, eofKeep
```

`Transfer` stays one type with `case staging: sDirect | sStaged`, `targetReads`
only in `sStaged`, replacing the `staged()` predicate over four fields; the
`strictCaseObjects` guards in engine are planned in the slice. Enum prefixes
avoid new `ek*`/`ev*` clashes (`eof*`, `te*` or pure enums). A pure refactor
under the plan unit tests. Eases 0003 (barrier transfers are a variant, not a
predicate).

**C4 — `Extent` (s25).** `Extent = exKnown(Len) | exUnbounded` (files and
devices are known; nul is unbounded) replaces `Geometry.length: Option[int64]`
(`endpoint.nim:22`), `oldLen = length.get(0)` (`plan.nim:182`) and `srcEnd =
int64.high` (`plan.nim:184-186`); `srcEnd` becomes a derived `Len`.
`maxTransfer` (`endpoint.nim:24`) gets a named `unlimited` cap: it is a cap,
not a length. `exUnknown`, `AccessPattern`, the `plan()` refusal of skip/seek
on a sequential endpoint, and optional progress totals move to RFC-0006 s1,
which has the producer.

**C5 — operands (s26, s3b).** `Quantity {n, bytes}`: `skip_bytes`,
`count_bytes` and `seek_bytes` fold into `Quantity` in parse's epilogue
(`operands.nim` after the operand loop, ~`:258`), so those flags never exist
after parse; no distinct `BlockSize`. `Operands` is a variant on action
(`aHelp` and the like carry no copy payload). `EndpointSpec = esPath(raw) |
esDisk(DiskNumber) | esVolume(VolumeRef)` is s3b's, from a pure `classify`,
with `qualify(spec, full)` after the caller resolves; `VolumeRef = letter |
guid` (`vol:X` and `vol:{GUID}` are parsed today, `spelling.nim:61-70`), and
`DiskNumber` is a parser-validated `range[0..9999]`. For 0002: guards key on
the device number read from the opened handle, never the spec. For 0003:
`bs=auto`.

**C6 — small ones (s27a-c).** `Outcome = {bytesIn, bytesOut, ending: ended |
stopped | failed(err)}` (a flush failure is already an `opFlush` error, and
"first failure wins" gives the truth table, so `copyClass` takes one value);
`probe.filesystemObject: Option[bool]` (`probe.nim:22`) to an enum;
`PlanRequest.transferSize` without the 0 sentinel (`plan.nim:13`). Prefixed
enum clashes (`hk*`, `ek*`) are renamed in the slice that touches that enum,
never as a mass rename. `EndpointKind` is not derived from (Route,
DeviceKind): there is no consumer. `wide.fullPath` as a Result is in s3b.

## D. One source of truth

**D1 — operand enums and the table (s18).** Each enum-valued operand (Conv,
IFlag, OFlag, Status) is a string-valued enum listing EVERY known spelling
(supported, planned and out of scope), with one table that drives parsing, the
refusal text and the help:

```nim
type IFlag* = enum
  ifSkipBytes = "skip_bytes", ifCountBytes = "count_bytes",
  ifDirect = "direct", ifFullblock = "fullblock", ifNocache = "nocache"
type Support* = enum supported, planned, outOfScope   # planned carries (rfc, topic)
const ifTable*: array[IFlag, tuple[doc: string, support: Support]] = [...]
func parseFlags*[T: enum](s: string): Result[set[T], string]  # strict
```

`parseFlags` is strict, not `parseEnum`; `flagNoun(T)` overloads keep "invalid
input flag", "invalid output flag" and "invalid conversion"; `status=` is a
single-value mode. `Feature` covers only non-value features. A `Switch` enum
plus doc table covers `--help`, `--version` and `--transfer-size` (0002 adds
`--yes` and `--allow-fixed` as rows). Help is hand-wrapped: byte-identity is
achieved by doc strings that carry their line breaks (relocated, not
reflowed). It replaces the five copied split loops (`operands.nim:278,331`
show the `of "skip_bytes"` arms), the private `Owner` type
(`operands.nim:173-179`) and the strings at `operands.nim:193`; shrinks
`acceptedOperands` to the non-enum operands; and turns the e2e "every help
example parses" (`tests/e2e/t_operands.nim:535-540`, 29 spawns) into a pure
unit test. An operand value with no table row is a compile error. Order: this
slice before the Feature slice (s16). Eases every RFC that adds an operand:
one enum row, one doc row.

**D2 — string enums for case-to-words (s19).** `ObjectKind`
(`endpoint.nim:14-15`; the case is `trace.probeLine`, `trace.nim:43`),
`IdSource` (`identity.nim:8`; `sourceName` `:56`), `BusType`
(`inventory.nim:64`; `busName` `:137`, 20 arms), `Role` (`errors.nim:7`; trace
spelling `src`/`dst` plus `roleNoun: array[Role, string]` for prose). A unit
test asserts that `$member` equals the trace contract words. `WinddError.$` is
left alone.

**D3 — `TraceEvent` (s20a, s20b).** `evProbe | evOpen | evXfer | evFlush`
with `render` and `emit` in `src` replacing the `*Line` procs; cli emits via
`render`. The parser lives in `tests/support` (a test-only consumer), not in
src. There is no `parse(render(e)) == e` claim (`OpenInfo.identity` renders
lossy): the parser reads a line into a typed key/value record, and render is
tested against the hand-written goldens in `t_trace.nim`, which stay the
independent oracle (otherwise a render bug and a parse bug would cancel). The
RFC-0001 Trace kind list is checked against `ObjectKind` by a unit test.
Helper consolidation extends the existing `tests/support/spawn.nim` (`Run`
copied in several e2e files, `scratch` in eight) as a separate test-only
slice, s20b, early. Eases 0004 (verify events are a new variant arm,
compile-checked at every `render`).

**D4 — `ExitClass` (s21).** `ExitClass` stays a plain enum, so its ordinals
are contiguous and it indexes arrays; `exitCode` stays the one exhaustive
`case` from class to code, and is the only place a code is written.
`exitDoc: array[ExitClass, string]` generates help's exit table, each line
`exitCode(c)` beside `exitDoc[c]` (`errors.nim:33-48` today,
`help.nim:82-89`). A new class (0004's verify) then fails to compile until it
has both a code and a line. Making the ordinals equal the codes was
considered and rejected: it buys nothing over the `case`, and it would force
either a placeholder class for exit 5 (no producer until 0004) or
renumbering an agreed exit. e2e tests keep literal ints. Named op sets
(`setupOps`, `offsetOps`) beside `IoOp` in `errors.nim:6`.

**D5 — fault site table: deferred to RFC-0005.** Parametric faults give the
site table a consumer and a counting hook. s2's Defect fault marker stays.

**D6 — one SI/IEC prefix table.** Low value; only if touched while doing
another slice. Not scheduled.

## Unverified Nim facts

None of these was checked against the compiler (there is no toolchain on the
host). Each is probed in the container by the slice that relies on it,
before that slice writes code; a failed probe is recorded in the slice's
body and the stated fallback applies.

| | Fact | First probed by | Fallback |
|---|---|---|---|
| a | The compiler's own `config/nim.cfg` loads before the project `nim.cfg`, so the check lines override its release defaults. Probe: with the lines absent, the seam release exe wraps on overflow (the premise); with them present it exits 6 | s2 | pragmas, or `--define` the full set |
| b | `raises: []` ignores Defects | s1 | `except Exception` stays only at the shell; the rule is unchanged |
| c | `checkMethodEffects` enforces an explicit base `raises` on overrides | R1h (0001 review), not this RFC | n/a |
| d | `{.borrow.}` on generic distinct types | s12a (then s22a) | inline bodies |
| e | `offsetOf` over a typedesc template parameter | s14d | per-struct asserts, no generic template |
| f | `requiresInit` on a distinct type (`Unit`) and on private-field objects inside `Result` | s9 and s22a | `Option`-free ctor helpers; drop the pragma on that type |
| g | `{.nodiscard.}` on a `Result` alias | s6b | per-proc `nodiscard` |
| h | `strictCaseObjects` accepts an `and` guard chain | s10 (then s24) | nest the guards |
| j | A Defect propagating through `raises: []` frames under `--mm:orc`'s default exception mode still reaches `except` in `windd.nim` (goto-exceptions may skip error checks after raise-free calls) | s1, before s2 | `--exceptions:setjmp`, or no `raises: []` in the release build |
| k | `execCmdEx("nim check ...")` works inside the container test runner | s1 | `dev.ps1` runs the compile-fail fixtures as a script step |
| l | A Defect unwinding runs destructors (the scope of the exit-6 promise) | s2 | the promise shrinks to message, exit 6 and `interruptDone()` |
| m | gcsafe closure aliases that capture cli locals | s6b | the closure becomes a top-level proc over a global |
| n | A `func` can call the vendored results constructors | s7 | a local wrapper marked `{.noSideEffect.}` |
| o | `importc` procs without a `tags` pragma are or are not rejected under `tags: []` | s1 | mark each importc used by a pure module, or move it out |

(`i`, the `requiresInit`-on-a-case-object fact, is dropped: s9 no longer
touches `Transfer`.)

## Exit table change

RFC-0001's table (0 success, 1 refusal, 2 setup failure, 3 mid-copy, 4
interrupted) is a contract. s2 adds a row and amends RFC-0001's exit table
text in the same commit:

| Exit | Meaning |
|---|---|
| 6 | internal error: a Defect (bounds, overflow, range, `doAssert`) or a CatchableError that escaped the shell reached the top; the message says so; the target may be partial; `interruptDone()` ran, and the engine's drain completed (R1h3 makes the drain a try/finally, so no in-flight I/O outlives its buffer) |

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
  changes. s3c moves `tracerFromEnv` and the file sink (same variable, same
  read-once rule, IOError swallowed); s19-s20a change how lines are produced
  (`render`), not their text. The golden literals in `t_trace.nim` and the e2e
  decodes are the oracle and are not regenerated. If a slice needs a trace
  change, it states it and amends the RFC-0001 Trace contract in the same
  commit.
- **Exit codes** (`0001` exit table). Adds exit 6 (s2) and nothing else;
  0-4 keep their meanings. `copyClass` keeps its truth table (3 beats 4;
  flush failure is 3) through s27a's Outcome change.
- **Help.** Gains one exit line (s2). s18 and s21 generate the flag and exit
  sections and s16 the "Not supported" section from tables; the generated
  text must equal the current text byte for byte, pinned by s0a's goldens.
- **Refusals and error text** (`render`, FormatMessage text). Unchanged,
  except s11a: an NTSTATUS error renders as an NTSTATUS, which fixes F31.
- **Summary and progress.** Unchanged (s8 proves the `snprintf` change
  bit-exact or keeps the call).

## Testing

- **Compile-failure tests.** `tests/unit/t_compile_rules.nim` (s1) reads
  `src/windd/rules.list`, lints each listed module for its pragma lines, and
  mutates a copy of each real module (a raising proc for `raises`, an
  effectful call for `func`/`tags`, an `import windd/win32` for the pure set),
  runs `nim check` with a timeout, and asserts failure with the expected
  message. Plain fixtures remain only for compiler facts. Fixtures and
  mutated copies are `cf_*.nim` under `tests/compilefail/`, so
  `tools/container.ps1` (which discovers `t_*.nim` recursively) never runs
  them as tests.
- **Goldens.** s0a commits help, refusal, trace and summary goldens from the
  pre-0007 exe; later slices assert byte-identity against them.
- **Container gate per slice; host gates at named points.** The container
  gate runs for every slice. `host.yml` is dispatch-only by project
  practice, so it is dispatched at named points: after s2, after the Win32
  block (s11-s14 family), and after s23 and s25.
- **Unit.** The pure tests compile with `-d:winddPure` from `t_compile_rules`;
  none moves.
- **Bench.** `bench/checks.ps1` (s0b) records a baseline; s2 records the
  delta, to show the retained runtime checks cost (A1).

## Order

The sequence (a topological order; slices on one line may be reordered):

1. s0a, s0b, s20b
2. s1, s2
3. s3a, s3b, s3c; s5a, s5b, s5c; s6a, s6b, s6c; s7, s8; s4 (the second
   layer); s9; s10
4. Win32 block: s14a, s11a, s11b, s11c, s12a, s12b, s12c, s12d, s13a, s13b,
   s14b, s14c, s14d; s15 (independent of s14, may run any time after s5b)
5. Domain block: s21, s18, s17a, s16, s17b, s19, s20a, s22a, s22b, s22c,
   s23a, s23b, s24, s25, s26, s27a, s27b, s27c
6. s28 (docs) last

Hot files serialise their slices (one open branch at a time): `errors.nim`
(s3a, s5a, s8, s11a, s11b, s19, s21, s27a), `plan.nim` (s5b, s7, s17a, s22b,
s24, s25, s26, s27c), `operands.nim` (s7, s18, s16, s26), `win32.nim` (s14a
first, then s11c, s12a-d, s13a-b), `endpoint.nim` (s6a, s19, s22a, s23a, s25).

Dependencies: s2 needs s1 (fact j); s4, s5, s6 need s1's module list; s11b
needs s11a; s11c needs s11b; s13b needs s11c; s14c needs s12d and s11c; s16
needs s18 and s17a; s22b needs s22a; s22c needs s22b; s23a and s23b need
s22c.

R1h dependencies: s11c needs R1h2 (the literals), s12a needs R1h2
(`Waitable`), s14c needs R1h2 (the overlapped ioctl), s23a and s23b need R1h3
(the engine slots and Observer). Everything before s11c is independent of R1h
except where the slice says otherwise.

## Out of scope

R1h (overlapped `Io`; 0001 review). Volume typestate (0002). `Digest`
variant (0004). `runs: seq[Run]` and parametric faults with their site table
(0005). `Extent.exUnknown` and `AccessPattern` (0006). Any feature, operand or
output change. Macros, threads and channels (see Global verdicts).
