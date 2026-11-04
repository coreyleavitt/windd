+++
type    = "review"
id      = "0007-review"
title   = "RFC-0007 base hardening — code review ledger"
state   = "floor"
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
- Round 1 verification: three adversarial verifiers. D1 (compose's pointer
  writes in a pure module) and D2 (scheduleNeeds' three-window lemma), both
  rated High, came back Low and refuted; the lemma holds and t_plan_needs
  pins it over a 10,000-case grid. S1 (trace guard) holds in part: the `\??\`
  gap is real, and the followed link is a recorded decision (F38).

## Round 1 findings (surface at 619272a)

### Medium

| # | Source | File | Issue | Status |
|---|---|---|---|---|
| M1 | security, win32 | src/windd/tracewriter.nim:23-34, :53 | WINDD_TRACE is guarded by spelling only: `\??\PhysicalDrive0` passes isDeviceEndpoint and the CRT append open reaches the device; the copy target is classified from its handle (probe.classifyHandle), the trace file is not. Verifier: Low (an env var the operator sets; links are a recorded decision). | fixed (t_tracewriter: `NUL` and NT-prefix device spellings refused, a regular file appended through the handle; t_spelling NT prefix) |
| M2 | liveness | bench/checks.ps1:130-139, :155 | DoD item 4's 5% bound is printed, never enforced: the script exits 0 at any regression, and -Rounds 1 passes against "at least 5". | fixed (checks.ps1 fails above -Bound, default 0.05 from DoD item 4, and refuses -OtherTree under 5 rounds; the refusal was run, the bound runs in the DoD bench) |
| M3 | engine | src/windd/operands.nim:430-439, :563-566 | The comment says a count past any source is clamped; parseNumber refuses one past int64 first (exit 1), so only the block-size multiply is clamped. | fixed (comment states the clamp and the refusal; t_operands pins the clamp and "number too large" for count past int64) |
| M4 | engine | src/windd/engine.nim:376-380; errors.nim:16, :122-130 | A failed pre-copy truncate (opSetEof before any byte moves) exits 3, whose text says "mid-copy; the target is exactly the confirmed prefix"; class 2 is "before any byte moves". | fixed (WinddError.beforeCopy set by the engine on the pre-copy truncate, read by failureClass; t_engine_aligned: pre-copy set-end exit 2, post-loop set-end exit 3) |
| M5 | harness | tests/unit/t_compile_rules.nim:773-851 | firstProc, blockBody and insertEffect parse Nim signatures by hand to place the in-place mutant; insertRaise returns silently when none is found, leaving only the appended mutant, and nothing flags the loss. | fixed (the parsers are deleted; `pushProblem` holds one push, no closing pop, no routine above it, and the push lint self-tests show each red) |
| M6 | harness, design | t_compile_rules.nim:1053-1096; src/windd/endpoint.nim:35, :135-152 | FileOff is held by a token lint (fileOffEscapes) and Io.start is public, so any holder of an Endpoint can start an untyped I/O at any offset; checksOffProblems misses `{.push boundChecks=off.}`. A typed seam (private start, opaque FileOff) holds it with the compiler. | fixed (compiler: t_compile_rules block xferSeam, Xfer is requiresInit with private fields and no exported constructor, plus its open-type control; the checks lint is an exact list over the normalised pragma text, self-tested per switch and spelling) |
| M7 | harness | t_compile_rules.nim:1192-1200; .github/workflows/host.yml | Sweep parallelism is min(cores, 4) and its bounds come from the dev machine; a 2-core runner roughly doubles 435 s toward the 1000 s bound and the 120 s per-check wall-clock deadline. | fixed (Get-RulesSweepBoundSec scales a worker-second cost by the container's workers, covered in tests/host/Tools_selftest.ps1; the per-check deadline is a hang detector from a recorded reading; the harness prints workers and the longest check) |
| M8 | harness | t_compile_rules.nim:2439-2478 | The shipped block has no rule-removed control: its three mutants are never shown to compile with the pushes stripped. | fixed (the shipped block compiles its three mutants with errors.nim's pushes stripped, as a mustPass job) |
| M9 | harness | tests/unit/t_stop_wait.nim:102,131,221,279,295; t_interrupt_handler.nim:146,265 | Ordering by fixed sleeps ("the wait has taken the stop's wake by now"); a loaded runner takes another path or fails. | fixed (t_stop_wait: the two refused-wait presses start on the wait's own poll count, asserted; the three entry-only cases use a handshake plus a named entryGraceMs, stated as weaker; t_interrupt_handler: awaitInCall on GetThreadIOPendingFlag replaces the sleeps) |
| M10 | design | src/windd/errors.nim, refusal.nim, openplan.nim, engine.nim:46-52 | Four error vocabularies (WinddError, Refusal/Why, OpenFailure, Verdict) overlap; engine.allocFailure rebuilds a Cause by hand (a missing Cause.withText); Why carries a spelling in some arms while rendering adds one by role. | fixed (a: t_errors_render "withText" pins Cause.withText, which replaces the allocFailure rebuild; b: Why carries no spelling, so a refusal names its operand by its Refusal.role alone through render, checked by t_refusal_text "a refusal names its operand by its role" and the byte-identical refusal texts of t_refusal_text, t_admit, t_spelling, t_plan_refusal_text, t_golden, t_golden_trace and e2e t_errors; WinddError, OpenFailure, Verdict, Ending and Refusal stay distinct) |
| M11 | design | src/windd/errors.nim:20; units.nim:23 | Role (rSrc, rDst) and Space (spSrc, spDst) are parallel enums with no link; Endpoint.role is a runtime value. | fixed (one Role enum is the Pos parameter; each issuer asserts e.role == R, tests/unit/t_issue_end.nim) |
| M12 | design | src/windd/win32file.nim:25-77 | OpenHooks is eight closure fields, a test seam the production open path calls on every open. | fixed (OpenHooks is empty unless -d:winddUnitHooks or -d:winddNobufSeam; cf_release_hooks refused under release flags in t_compile_rules) |
| M13 | design | src/windd/openplan.nim:60-69, :193-231 | OpenFacts is a bag of Options whose legal combinations are implicit; the driver loop re-asks. | fixed (OpenFacts is gone: start and afterBase/afterOpen/afterLeaf/afterReprobe take typed answers and Need carries its own context; t_open_plan) |
| M14 | design | src/windd/openinfo.nim:20-35, :95-140; plan.nim:72 | Extent and TransferLimit are bespoke two-arm variants with their own algebra (lessUnit, smaller, admits, clampedTo); roundUp and roundedUp live in plan and openinfo beside units.roundedDown. | fixed (units.nim owns floorTo, ceilTo, roundedDown, roundedUp, tested in t_units; Extent and TransferLimit are Bound[tag], one algebra, held by t_plan_edges and t_engine_aligned) |

### Low

| # | Source | File | Issue | Status |
|---|---|---|---|---|
| L1 | design (D1, verified) | src/windd/plan.nim:91-92, :181-194 | compose writes through raw pointers in a pure module; safety is by construction from Transfer; the RFC (line ~1217) says compose "stays a proc", it is a func. | fixed (compose is a func over var openArray with range checks: t_compose "does not fit its buffers"; RFC text now matches) |
| L2 | design (D2, verified) | plan.nim:158-198; tests/unit/t_plan_needs.nim:18-44 | scheduleNeeds re-derives the iterator's answer; holds, grid-tested; the grid lacks unit 1024 and a bounded srcEnd. | fixed (t_plan_needs grid has unit 1024 and bounded srcEnds) |
| L3 | design | src/windd/units.nim:25-40 | Unit takes a dozen borrows; a zero Unit is a runtime Defect. | fixed (Unit is distinct range[512..65536]: t_units "cannot be made", not compiles(Unit(0)); borrows trimmed to the uses; narrowed: an unset Unit field is still zero) |
| L4 | design | src/windd/endpoint.nim | The forward-to-inner decorator is written by hand in every base method. | fixed (narrowed: the base methods already forward to `inner` when set, so a decorator overrides only what it changes; Nim has no macro-free way to remove the one forwarding line per method, and the pattern is stated once in the comment above the methods) |
| L5 | design | src/windd/engine.nim (copy) | 150 lines, a leave flag and 14 `ending = ...; break` exits; the single exit is held by prose. | fixed (copy runs the plan through `step`, which returns the ending that stops the loop; the loop has one break and one finally; t_engine_aligned, t_engine_slots, t_plan_engine, t_copy_edges and t_compile_rules pass unchanged) |
| L6 | design | src/windd/refusal.nim | Rendering and wording tables live in the module the planner imports. | wontfix (RFC-0007 C1 locks Why, Refusal and render in one leaf, "one refusal leaf" in 0007-base-hardening.md; a split contradicts it) |
| L7 | liveness | plan.nim:230-231; openinfo.nim:81 | wNoLength and the unbounded source arm have no product producer (stdin is RFC-0006). | wontfix (stdin and the unknown-length source are RFC-0006 s1 scope; the arm stays for that producer, now commented at the site) |
| L8 | liveness | t_compile_rules.nim:1068-1085 | DoD item 2's build-flag equivalence is a text match on container.ps1, not the flags nim ran with. | fixed (narrowed: the container-exported WINDD_BUILD_FLAGS and nim.cfg are compiled against a static canary in t_compile_rules; the release-vs-seam difference stays a text match, stated in DoD 2) |
| L9 | liveness | src/windd/interrupt.nim:73 | cancelRounds* is exported for tests only. | fixed (cancelRounds exists only with -d:winddUnitHooks, as stopwait's marks do; t_report_region builds with it) |
| L10 | win32 | src/windd/wide.nim:54 | CommandLineToArgvW returning nil reads as no arguments. | fixed (t_wide: argsFromArgv(nil) is afNoCommandLine with the code; main exits 6 with the message) |
| L11 | win32, security | src/windd/win32handle.nim:157-160 | queryIdentity sizes its retry from FileNameLength with no cap (a hostile redirector can ask for 4 GiB). | fixed (t_low2_win32: retryNameBuffer is none above 65534 bytes; the identity is then unverifiable) |
| L12 | win32 | src/windd/win32io.nim:47-50 | DWORD(len) rests on the caller's dwordBound invariant. | fixed (t_overlapped: dwordLen is a named Defect outside a DWORD) |
| L13 | win32 | win32io.nim:58, :76-77 | ERROR_HANDLE_EOF maps to a 0-byte success for writes too. | fixed (t_overlapped: readsToEnd is true for a read only) |
| L14 | win32 | src/windd/devquery.nim:107,112 | addr buf[0] on an empty openArray. | fixed (t_devquery_fallbacks: an empty buffer is a refusal on both callBytes forms) |
| L15 | win32 | src/windd/win32handle.nim:40 | cancelIoEx(h, nil) cancels every I/O on the handle; settled's precondition is unstated. | fixed (narrowed: settled states its precondition, one operation in flight on the handle) |
| L16 | win32 | src/windd/output.nim:40 | One WriteConsoleW call, result ignored; long text can be cut. | fixed (writeAllConsole loops until all units are written or a call fails; no console in the container to show it) |
| L17 | win32 | src/windd/interrupt.nim:117-119 | CTRL_CLOSE_EVENT: returning TRUE lets the system end the process before main's flush. | fixed (narrowed: the handler waits at most 4.5 s and the system then ends the process; comment and RFC-0001 say so) |
| L18 | engine | operands.nim:112; plan.nim:74, :104-111 | Overflow safety at maxByteOffset 2^62 rests on the endpoint set (no unbounded readable source). | fixed (plan clamps source length and len to maxCopyBytes 2^61; t_plan_edges "source longer than any real one") |
| L19 | engine | src/windd/progress.nim:51 | The interval clamp leaves little int64 headroom. | fixed (maxProgressIntervalMs one year; t_progress "interval at the clamp") |
| L20 | security | tools/certify.ps1:12-18 | Predictable worktree path; $Sha not validated (a leading `-` is an option). | fixed (certify.ps1 refuses a leading `-` and any non-revision, resolves with --end-of-options, requires a 40-hex id, and uses a random worktree and log name; checked by negative runs) |
| L21 | security | src/windd/win32file.nim (established) | File-versus-device rests on name and standard info failing on raw devices; no second check on the write handle. | fixed (narrowed: no further query separates a raw device from a file; verifyIsFile says so) |
| L22 | harness | t_interrupt_handler.nim:183-193, :265-275 | Absence asserted over fixed windows with no readiness handshake. | fixed (t_interrupt_handler: absence watched only after awaitInCall, over absenceWindowMs = 10 x interrupt.cancelPeriodMs) |
| L23 | harness | tests/unit/t_operands.nim:734-737 | The RFC digits in the expected help line come from the same table as help. | fixed (t_operands: the help line's RFC numbers are literals) |
| L24 | harness | tests/unit/t_issuer_callers.nim:12-24 | Token grep for "only the engine calls the issuers"; weak comment strip. Goes with M6. | fixed (t_issuer_callers deleted with M6: `start` needs an `Xfer` only the issuers make, so the call sites are the compiler's; that the engine alone calls the issuers is narrowed out of the RFC row) |
| L25 | harness | src/windd/rules.list | One global row (plan.nim) stands for all 21 pure modules. | fixed (narrowed: the one global row proves the compiler holds the rule under the noSideEffect push, which the effect rows and pushProblem apply on every pure module; stated in rules.list and the RFC) |
| L26 | harness | t_compile_rules.nim:539-546 | runsRulesSweep is a line match; a disabled step passes. | fixed (host.yml step is checked as an exact config: run line exact and no if: or continue-on-error: key; unit-tested) |
| L27 | harness | dev.ps1 | An ambient WINDD_RULES_FULL=1 turns `dev.ps1 test tests` into a full sweep that times out. | fixed (dev.ps1 sets WINDD_RULES_FULL from the command alone, Get-RulesFullFor; tests/host/Tools_selftest.ps1) |

### Refuted / downgraded

- D1 (High to L1): compose's writes are bounded by Transfer's construction and the engine's read check (engine.nim:169); a design preference.
- D2 (High to L2): the three-window lemma holds for every input; t_plan_needs compares scheduleNeeds with the full iterator walk over a 10,000-case grid.
- S1 link half: following a link at a file path is the recorded decision (tracewriter.nim:27-28, 0001-review F38); only the `\??\` and handle-classification half stands (M1).

## Round 2 (delta eb3a604..a2a3c08, the round-1 fixes)

Mandate (operator, round 1): fix all 14 Mediums in the loop. Round 1's fixes
landed as 14 commits; the round gate at a2a3c08 was NOT certified: one file
failed, t_compile_rules, on R2-H1. Four sonnet reviewers re-reviewed the delta
(correctness, security, design, liveness and tests). Security found nothing
exploitable. Every finding below was induced by a round-1 fix.

### High

| # | Source | File | Issue | Status |
|---|---|---|---|---|
| R2-H1 | liveness (confirmed by the gate) | tests/unit/t_compile_rules.nim:359-360, ~1250 | M6's xferTree matches a multi-line needle against endpoint.nim; the CRLF gate worktree never contains it, and the doAssert kills the harness before any row runs. | fixed (xferTree reads endpoint.nim with CRLF folded; certified by the round gate in a CRLF worktree) |

### Medium

| # | Source | File | Issue | Status |
|---|---|---|---|---|
| R2-M1 | design, correctness | src/windd/setback.nim:28-49; refusal.nim (render, appendsSpelling) | M10b moved the spelling rather than removing it: Setback.sbRefused carries an endpoint string rendered as both src and dst, and appendsSpelling is a hand-kept partition of WhyKind parallel to render's case. render with no role renders an empty name (an IndexDefect on name[0] for wDriveRelative). | fixed (t_compile_rules whyEnum mutant: one `render` case holds each kind's words; t_stop_class and t_refusal_text: Setback and Refusal render from caller-given spellings; a refusal with no side is only `refusal(UnsidedKind)`) |
| R2-M2 | design | src/windd/endpoint.nim (holdEnd, issuers); units.nim imports errors for Role | M11 ties the issuer to the endpoint's end with a doAssert on every issue; a type minted once at open (distinct source and target endpoints) would hold it. Role sits in errors.nim, so the pure leaf units.nim pulls in errors. | fixed (the end is the type `Ended[R]`, minted once by `asEnd`; `t_compile_rules` block `endSpaces` refuses a wrong-end endpoint at an issuer, rule-removed control; `t_issue_end` pins the mint; Role is the leaf role.nim) |
| R2-M3 | design | src/windd/errors.nim:53, :170; engine.nim:113-115 | M4's beforeCopy is a public mutable bool on every WinddError; the exit class should follow from the value's own identity (a distinct op or phase), not a flag a producer can forget. | fixed (the class follows the op: opTruncate is in setupOps and issueTruncate is the only maker; t_errors_render op-based class and text, t_engine_aligned exit 2 vs 3, t_compile_rules issuer tags) |
| R2-M4 | tests | tests/unit/t_stop_wait.nim (pokeAfterEntry, completeLate, pressInRefusedWait); t_stop_device.nim:103 | Two waits still order by a 100 ms grace sleep and can silently cover the already-complete path; pressInRefusedWait couples to the poll cadence; t_stop_device keeps a sleep(300) "let the thread reach the wait". | fixed (t_stop_wait, t_stop_device: helpers act on stopwait.marks, counted by awaitOrStop under -d:winddUnitHooks only; no grace sleep, no cadence count) |

### Low

| # | Source | File | Issue | Status |
|---|---|---|---|---|
| R2-L1 | design | src/windd/win32file.nim:95-107 | The release flavour restates seven hook wrappers beside the injectable record; nothing checks the two agree. (The liveness half, "the release open path never runs in the container", is refuted: the e2e copy tests run WINDD_EXE, the release exe, on real files.) | fixed (both flavours call the same real* procs, so a signature drift fails to compile in the record flavour or the release wrappers; t_target_pin OpenHooks) |
| R2-L2 | security, correctness | src/windd/tracewriter.nim (openTrace) | The trace file is opened with append access, OPEN_ALWAYS, before it is classified: a link to a device gets a write-access open (closed unwritten), and a missing file is created. | fixed (t_tracewriter: openTrace classifies an existing path through a FILE_READ_ATTRIBUTES open before any append open; directory and NUL refused) |
| R2-L3 | correctness | src/windd/tracewriter.nim (write) | One failed open silences the tracer for the run; the CRT version retried each line. | fixed (decided: one failed open silences the run, RFC-0001 Trace states it; t_tracewriter) |
| R2-L4 | design | src/windd/endpoint.nim | Io duplicates Xfer's fields with a bare int64 offset; probeXfer takes any kind. | fixed (narrowed: Io cannot hold an Xfer, which is requiresInit and so refuses the Win32Io and ManualIo constructors; Io's bare offset is the same tag-erased type Xfer holds. probeXfer keeps both kinds: the open probes a read and a write) |
| R2-L5 | design | t_compile_rules.nim:620-646 | The routineKeywords line check is a lexical guess the appended mutant already covers. | fixed (narrowed: the routine-above-the-push line check is removed; the push claim is the single push line, the push/pop stack and the appended mutant, and a routine above the push is stated as outside it) |
| R2-L6 | design | src/windd/openplan.nim | Need does not tie an ask to its one answer function; afterLeaf takes state back from the driver. | fixed (narrowed: LeafAsk carries the leaf ask whole and afterLeaf reads it back; pairing ask to answer function stays the drivers exhaustive case, stated in openplan.start; t_open_plan) |
| R2-L7 | design | src/windd/openinfo.nim | Bound's generic algebra has one user per tag; TransferLimit.bytes is int64 against an int I/O length. | fixed (generic Bound split into Extent and TransferLimit; TransferLimit.bytes is int; t_units) |
| R2-L8 | tests | t_interrupt_handler.nim | absenceWindowMs = 10 cancel periods traces to no contract. | fixed (narrowed: no contract states a cancel-latency bound; the window is stated in t_interrupt_handler as several handler periods, a heuristic) |
| R2-L9 | tests | dev.ps1, tools/container.ps1, gate.ps1 | The 924 worker-second cost is one machine's reading; ProcessorCount and countProcessors are not cross-checked. | fixed (dev.ps1 states the constant's provenance and re-measure; container.ps1 exports its worker count and t_compile_rules fails on a disagreement) |
| R2-L10 | liveness | bench/checks.ps1 | The bound runs only by hand (DoD item 4); the RFC should say the gate does not hold it. | fixed (RFC DoD item 4 says no gate holds it and it is run by hand at close-out) |
| R2-L11 | tests | tests/unit/t_tracewriter.nim | The NUL block's tail asserts nothing. | fixed (t_tracewriter: the NUL tracer is shown to create nothing) |

## Round 3 (delta 0c3ec0c..46b45e7, the round-2 fixes)

Two sonnet reviewers re-reviewed the delta (correctness and security; design,
liveness and tests). Security found nothing. The round gate at 46b45e7 was NOT
certified: six files failed to compile (a pure-typed inventory callback reached
R2-M4's unit-build mark, a global write) and t_low2_win32 rendered a Setback
through the system `$` after R2-M1 removed its own. Both were fixed at dd84fbe:
the mark casts off its side effect, and `$` on a Setback or Refusal is an
`{.error.}` overload.

### Medium

| # | Source | File | Issue | Status |
|---|---|---|---|---|
| R3-M1 | design | src/windd/endpoint.nim:194-198 | `Ended[R] = distinct Endpoint` can be minted by any module with a plain conversion `Ended[rDst](e)`, skipping asEnd's role check; "minted once, by asEnd" is not held. | fixed (t_compile_rules mintSeam: `Ended[rSrc](e: x)`, a default `Ended` and a conversion are refused outside endpoint.nim; control opens the type) |
| R3-M2 | design, correctness | src/windd/refusal.nim:72 | `UnsidedKind = range[wTransferTooSmall .. wOverlap]` is whatever WhyKind's declaration order puts between two members: a sided kind inserted there becomes constructible with no side and renders an empty operand; no row holds the order. | fixed (`when` error in refusal.nim holds the span equal to `unsidedKinds`; t_compile_rules whySpan refuses an inserted kind; `aboutSide` asserts the kind is sided) |

### Low

| # | Source | File | Issue | Status |
|---|---|---|---|---|
| R3-L1 | design | src/windd/endpoint.nim:227-236 | issueTruncate relabels setEof's opSetEof after the fact; issueEof and issueTruncate differ only by that relabel. | fixed (issueEof and issueTruncate are thin names over one private setEnd taking a SetEndOp range; t_issue_end, t_engine_aligned, t_compile_rules endIssuerTags) |
| R3-L2 | design | src/windd/cli.nim (report, reportTargetOpen, reportProbe) | Each takes both `spelling` and `ops: Spellings`; the spelling is ops[role]. | fixed (report, reportTargetOpen and reportProbe take the role and read the spelling from ops; t_errors and t_golden pass) |
| R3-L3 | tests | src/windd/cli.nim:86,100 | No unit test mints each product endpoint kind (file, null, decorated) through asEnd. | fixed (t_issue_end mints a source file, a target file, the null and a decorated endpoint through asEnd) |
| R3-L4 | tests | src/windd/stopwait.nim (mkPlainSettle) | The mark fires for both "no wake" and "not pending"; t_stop_wait's comment overstates what it distinguishes. | fixed (mkPlainSettle split into mkNoWake and mkSettled; t_stop_wait asserts mkNoWake) |
| R3-L5 | correctness | src/windd/refusal.nim, setback.nim | A defaulted Refusal or a Setback(kind: sbRefused) with no refusal renders an unsided default; no product path builds one. | fixed (Refusal is requiresInit, so a defaulted Refusal and a Setback(kind: sbRefused) without one are refused by the compiler; t_stop_class and t_refusal_text compile and pass) |

## Round 4 (delta 46b45e7..6120360, the round-3 fixes and the round-2 gate fixes)

One sonnet reviewer covered correctness, security, design, tests and liveness.
The round gate certified 6120360 (69 + 1 files, full sweep 192 of 192 rows in
291 s on 2 workers). Floor reached: 0 Critical, High or Medium inside the surface.

### Refuted

| # | Source | Issue | Status |
|---|---|---|---|
| R4-M1 | correctness | `Result[Ended[R], Setback]` with a requiresInit payload was unverified. | refuted (the certified gate at 6120360 compiles and runs cli's open paths) |

### Low

| # | Source | File | Issue | Status |
|---|---|---|---|---|
| R4-L1 | correctness | src/windd/stopwait.nim:70-73 | The mark's cast hides only noSideEffect; a gcsafe callback reaching it would still see the global. | fixed (the mark casts gcsafe as well as noSideEffect; the global is an atomic array; t_stop_wait, t_stop_device pass) |
| R4-L2 | correctness | src/windd/refusal.nim:128-131 | aboutSide's doAssert is a runtime backstop; no producer passes an unsided kind, which the call sites in wide.nim and openplan do not state. | fixed (narrowed: the unsided-kind assumption is stated at the producer sites in wide.nim and win32file.nim; the doAssert stays the backstop, since a Why is a runtime-kinded value) |
| R4-L3 | design | refusal.nim:170, setback.nim:41 | The two `$` {.error.} overloads differ in form (func vs proc) and their comments say "the fields" loosely. | fixed (both $ overloads are func, comments say the generic object $; t_compile_rules and t_refusal_text pass) |
| R4-L4 | tests | t_compile_rules.nim:320-323 | whySpan has no in-block control inserting after wOverlap; its comment calls the unmutated tree the control. | fixed (whySpan control: the same member after wOverlap compiles, mustPass job) |
| R4-L5 | tests | t_compile_rules.nim:1378-1381 | mintTree replaces every `e: Endpoint` field while asserting only that one exists. | fixed (mintTree asserts the field occurs exactly once) |
| R4-L6 | tests | t_compile_rules.nim:390 | The conversion mutant matches only "Ended" in the error text. | fixed (the conversion mutant matches the conversion error text, "but expected 'Ended[rSrc]'") |

## Close

Floor at round 4, 6120360. Trend of in-scope Critical/High/Medium per round:
round 1, 14 Medium; round 2, 1 High and 4 Medium; round 3, 2 Medium plus two
gate failures; round 4, none. Every finding after round 1 was induced by the
previous round's fixes. The Lows above and the open Lows of rounds 1 to 3 remain.

## Low-fix pass (delta b1c6e7e..076ed2e)

The operator asked for every open Low fixed. Six batches closed them (fixed,
narrowed or wontfix with the decision cited). A regression review of the delta
found nothing above Low; the gate at 076ed2e failed one file (t_devquery_fallbacks:
L3's change dropped `==` on Unit, which Option[Unit] needs), restored at the
next commit.

| # | Source | File | Issue | Status |
|---|---|---|---|---|
| R5-L1 | tests | t_compile_rules.nim pushProblem | R2-L5's narrowing leaves a routine above the push held by no rule. | wontfix (owner direction: no lexical lint of Nim source; the narrowed claim is in the harness header and RFC row 799) |
| R5-L2 | tests | t_compile_rules.nim workflowSweepRuns | `- run: pwsh dev.ps1 rules` is not recognised; a nested `- ` list under `with:` mis-bounds a step. | fixed (t_compile_rules sweep-runner lint cases: `- run:` first key, nested list under with:) |
| R5-L3 | correctness | src/windd/plan.nim:232-247 | count= above 2^61 is clamped to maxCopyBytes with no message. | fixed (narrowed: the clamp is unreachable for a known-length source and a huge count is deliberate GNU behaviour, RFC-0007 operands row; plan comment says so) |
| R5-L4 | correctness | src/windd/plan.nim compose | The new doAsserts are reachable only from a hand-built Transfer. | wontfix (a caller-contract assertion; plan and windowAt construct every product Transfer) |
| R5-L5 | correctness | src/windd/engine.nim step | A direct transfer passes `stageData.toOpenArray(0, srcLen-1)` with stageData nil. | fixed (a direct transfer passes an empty view, not a slice of nil; t_engine_aligned) |
| R5-L6 | correctness | src/windd/output.nim writeAllConsole | A partial WriteConsoleW write can start the next chunk inside a surrogate pair. | fixed (wide.chunkLen and resumeAt, t_wide) |
| R5-L7 | correctness | src/windd/win32handle.nim queryIdentity | An over-long name discards the already-read file id; the refusal is safe, only conservative. | wontfix (refusing an identity it cannot fully read is the conservative side; the name length is a hostile or broken redirector) |
| R5-L8 | tooling | tools/certify.ps1 | Random-suffixed logs accumulate in temp; a failed worktree add can leave a directory. | fixed (certify prunes to 20 logs and removes a partial worktree directory; negative check only) |
