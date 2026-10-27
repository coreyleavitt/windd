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
id    = "s1"
title = "Effects are compiler-checked on the real build: {.push raises: [].} and strictEffects on plan, admit and operands, with a compile-failure test that a raising proc in a pushed module is rejected"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Produces the load-bearing property first. Modules: plan.nim, admit.nim, operands.nim (one push line each, plus whatever the compiler then forces), nim.cfg. t_compile_rules.nim runs `nim check` (execCmdEx) over fixtures in tests/compilefail/ and asserts a non-zero exit and the expected message; the first fixture is a module under the same push that raises. Unchanged behaviour: every existing unit and e2e gate. Probes first: facts (b) and (k)."

[[slice]]
id    = "s2"
title = "The shipped exe keeps its runtime checks, and a Defect is a reported internal error with exit 6"
state = "pending"
gate  = "tests/e2e/t_internal_error.nim"
body  = "Modules: nim.cfg (`@if release:` boundChecks, overflowChecks, rangeChecks, objChecks, fieldChecks on; stacktrace off; never -d:danger), src/windd.nim (`except Defect` around runCli: print `windd: internal error: <msg>`, call interruptDone(), exit 6), errors.nim (ExitClass ecInternal = 6 and the reserved ecVerify = 5, see Exit table), plus a seam-only fault marker in faults.nim that triggers a Defect (an index past a runtime-sized seq, an int64 overflow) so the e2e has a producer. The e2e runs the release seam exe: bounds and overflow Defects both exit 6 and the message names no stack; without the cfg lines the overflow case wraps silently and the test goes red. Keeps --panics:off. Help gains one exit line. Measure bench/*.ps1 before and after and record the delta here. Probe first: fact (a)."

[[slice]]
id    = "s3"
title = "Purity made real, part 1: move the four impurities out of the pure modules"
state = "pending"
gate  = "tests/unit/t_spelling.nim"
body  = "spelling.fullPath (GetFullPathNameW, spelling.nim:78) moves to the caller, which resolves and passes the string in; Probed and ObjectKind move to a new pure leaf probetypes.nim so trace stops importing probe; tracerFromEnv (trace.nim:22, getEnv) moves to cli.nim; errors.wantsElevationHint splits into a pure `elevationHintApplies(code, deviceEndpoint)` and the caller adding `not processIsElevated()`. Modules: spelling.nim, trace.nim, errors.nim (+ new probetypes.nim, cli.nim call sites). Output byte-identical; existing t_spelling, t_trace, t_elevation_hint and all e2e unchanged, with unit vectors added for the injected resolution and the split predicate."

[[slice]]
id    = "s4"
title = "Purity made real, part 2: a poison import makes a pure module that reaches win32 fail to compile"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Modules: win32.nim and wide.nim (`when defined(winddPure): {.error: \"impure import in a pure module\".}`), dev.ps1 (tests under tests/unit/pure/ compile with -d:winddPure). The twelve pure unit tests (admit, compose, devdesc, errors_render, identity, inventory_render, operands, plan_edges, progress, summary_render, spelling, trace) move to tests/unit/pure/ and must still pass. Compile-failure fixture: a pure-set module importing win32 under -d:winddPure is rejected. Mutation: re-adding the getEnv or fullPath dependency in s3's modules turns a pure test red at compile time. Optional escape if the poison import proves too coarse: a Win32Effect tag with `tags: []` on the pure set."

[[slice]]
id    = "s5"
title = "{.push raises: [].} on every remaining pure-side module, closure types typed"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Modules (one push line each, fixes the compiler then forces): errors, identity, devdesc, progress, summary, compose, inventory, trace, spelling, outcome, probetypes, faults. The compile-failure fixture set grows one case per module family. Mechanical; split by module family if the forced fixes sprawl past three modules. Output unchanged."

[[slice]]
id    = "s6"
title = "{.push raises: [].} on the I/O side and the shell boundary typed: Observer, BufAlloc, the cli progress lambda, AlignedBuf =destroy, the interrupt handler; no .value/tryValue/expect in src/windd"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Every module except cli.nim. Types the closure aliases `{.closure, raises: [], gcsafe.}` (engine.nim Observer and BufAlloc, endpoint.nim, alignedbuf.nim, interrupt.nim). A dev.ps1 grep check fails the build on `.value`, `tryValue` or `expect` under src/windd (src/vendor/ excluded). Assumes R1h (0001 review) landed: endpoint bases already carry `raises: []`, so checkMethodEffects (fact c) is R1h's probe, not repeated here. The fixture asserts an Observer that can raise is rejected."

[[slice]]
id    = "s7"
title = "func on the pure planning core: plan, admit, operands, devdesc"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "plan roundUp/floorTo/ceilTo/finalEof/windowBytes/staged/plan/skipWarning, admit, devdesc parsers, operands.parse/parseGnuSize become `func`. compose stays a proc (it mutates through ptr). The transfers iterator is marked noSideEffect. Fixture: a func calling an effectful proc is rejected. Behaviour unchanged."

[[slice]]
id    = "s8"
title = "func on the rest of the pure set, and the snprintf importc made effect-honest"
state = "pending"
gate  = "tests/unit/t_summary_render.nim"
body  = "errors exitCode/failureClass/copyClass/tidyMessage/$, identity, progress tick/finish, summary. Blocker: summary.nim:13's snprintf importc lacks noSideEffect; first try dropping it for formatFloat (accepted only if every t_summary_render vector is bit-exact), else mark it noSideEffect and move it into win32.nim or a cstd.nim. Modules: summary.nim, errors.nim, progress.nim (identity is a one-line change). Summary and progress output byte-identical."

[[slice]]
id    = "s9"
title = "{.requiresInit.} on the types whose default is a divide-by-zero"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Progress (intervalNs = 0 divides by zero in due()), CopyPlan, Geometry, EndpointInfo, Transfer (unit = 0 divides in div/mod). Not Identity, Outcome, WinddError or OpenInfo. Modules: progress.nim, plan.nim, endpoint.nim. Fixture: `var p: Progress` is rejected; a `compiles` negative test that OsHandle is not copyable. Probes first: facts (f) and (i)."

[[slice]]
id    = "s10"
title = "Per-module strictDefs and strictCaseObjects, and targeted warnings as errors, in nim.cfg so unit builds and the exe agree"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "First run `nim --warning:list` in the container and record the exact names this Nim 2.2.10 accepts. nim.cfg then sets --warningAsError for ProveInit, UnsafeDefault, UnsafeSetLen, Uninit, CaseTransition, ResultShadowed, UnreachableCode, CStringConv, PtrToCStringConv, Deprecated, UnusedImport and --hintAsError for XDeclaredButNotUsed; strictDefs and strictCaseObjects are per-module pragmas on the pure set, never on src/vendor/results.nim and never global. Modules: nim.cfg plus the fixes the warnings force (budget three; split if more). Probe first: fact (h)."

[[slice]]
id    = "s11"
title = "wincodes.nim: Win32Code and NtStatus as distinct types with typed constants, and a Cause on WinddError (fixes F31)"
state = "pending"
gate  = "tests/unit/t_errors_render.nim"
body  = "New pure leaf wincodes.nim: `Win32Code = distinct uint32`, `NtStatus = distinct int32`, one spelling of 87, 5, 1117, 33 and the rest. Replaces the ERROR_* constants and literals in nobuf.nim (nobuf.nim:14-15), errors.nim and memendpoint.nim. WinddError.code: uint32 becomes `Cause` (oNone | oWin32(Win32Code) | oNt(NtStatus)); `$` and the elevation check switch on the origin, so an NTSTATUS can no longer be rendered through FormatMessage as a Win32 code. ekTargetChanged folds into op or cause if clean (medium confidence; leave it if not). WinddError stays flat. Unit vector: an NtStatus value renders as its NTSTATUS text, not a Win32 message. Rendered output otherwise byte-identical."

[[slice]]
id    = "s12"
title = "Distinct handle kinds: FileHandle, FindHandle, DevInfo, EventHandle and the token, each with its own owner and failure sentinel"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Modules: win32.nim and win32handle.nim (the types and owners), with the call sites in win32inventory.nim, interrupt.nim and win32file.nim/win32device.nim adjusted (budget: split FileHandle from the three non-file kinds if the second group exceeds three modules). Each kind has its own close and its own invalid value (-1 for files, NULL for find/devinfo/event/token). Fixture: `closeHandle(findHandle)` is rejected; the unit test asserts the sentinels per kind. Behaviour unchanged. Probe first: fact (d)."

[[slice]]
id    = "s13"
title = "Flag and class types for CreateFileW and the info classes, with a generic getInfoEx[T] that takes the size from sizeof T"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Access, ShareMode, FileFlags as distinct DWORD types with `or` borrowed within a type only (FILE_FLAG_WRITE_THROUGH == GENERIC_READ bitwise; createFileW takes five DWORDs), a Disposition enum, ExInfoClass, NtFileClass and NtFsClass enums (FileStorageInfoClass and FileModeInformationClass are both 16, for different APIs), `cls(_: typedesc[T])` binding class to struct, and `getInfoEx[T](h): Result[T, Win32Code]`. Modules: win32.nim (or win32types), win32file.nim, devquery.nim. Fixture: passing an Access where FileFlags is expected is rejected. Trace output unchanged (the mode DWORD is still the raw value)."

[[slice]]
id    = "s14"
title = "Compile-time ctlCode, phantom Ioctl[I, O] with one fixed-size call path, win32types split, and offsetOf layout asserts"
state = "pending"
gate  = "tests/unit/t_devicecap.nim"
body  = "`func ctlCode(dev, fn, meth, acc)` replaces the 10 hex IOCTL literals (devquery.nim); `Ioctl[I, O] = distinct uint32` with `call[I, O](h, c, inp): Result[O, Win32Code]` handling fixed-size replies and the short-reply check once; variable-length replies keep the bytes path into devdesc. win32.nim splits into pure win32types (types, constants, ctlCode) and the importc declarations, using `{.push stdcall.}`/`{.push dynlib.}` blocks, no importc macro; header-importc structs are not adopted. A `sdkLayout` template puts `offsetOf` asserts beside the existing `sizeof` asserts for consumed fields of hand-laid structs. Modules: win32.nim/win32types.nim, devquery.nim, win32device.nim. Unit vector: every ctlCode result equals the literal it replaces. Probe first: fact (e)."

[[slice]]
id    = "s15"
title = "devdesc reads fixed-header fields by name from a declared object; minimum lengths derive from the struct"
state = "pending"
gate  = "tests/unit/t_devdesc.nim"
body  = "`present(limit, T, f)` and `read(b, T, f)` templates over offsetOf (needs s14's sdkLayout), for the five fixed-header descriptors only; no descriptor macro. Modules: devdesc.nim, win32types.nim. Every existing t_devdesc vector passes unchanged; a new vector truncates each descriptor one byte short of each field and asserts the field is absent (Option), never 0."

[[slice]]
id    = "s16"
title = "A shared Feature enum with a featureInfo table replaces the eight hand-written \"planned: RFC-NNNN\" strings"
state = "pending"
gate  = "tests/unit/t_operands.nim"
body  = "`Feature` enum, `planned(f)` and a featureInfo table (owner RFC, wording) replace the strings at operands.nim:193, 317, 320, spelling.nim:51, admit.nim:17, 34 and help.nim:72-77 and the private Owner type; help's `Not supported` prose is generated from the table. Modules: operands.nim, admit.nim, spelling.nim, help.nim (+ new features.nim); budget: land operands+features first if four is too many. Refusal text byte-identical (the table reproduces each current string); a unit test asserts every Feature has an owner RFC id and a help line."

[[slice]]
id    = "s17"
title = "Structured Refusal: {why, role, spelling} with an exhaustive render, so 0002's guard engine can return reasons as values"
state = "pending"
gate  = "tests/unit/t_plan_edges.nim"
body  = "`Refusal` becomes `{why: Why, role: Option[Role], spelling}`; `Why` is an enum, a variant only where a reason carries data (same file, guards later), with an exhaustive `render`. Modules: plan.nim, admit.nim, cli.nim (render call). Every existing refusal message is asserted byte-identical through render; adding a Why without a render arm is a compile error (case exhaustiveness)."

[[slice]]
id    = "s18"
title = "Operand flags and conversions are string-valued enums; one generic strict parser, generated help, and the help-example check as a pure unit test"
state = "pending"
gate  = "tests/unit/t_operands.nim"
body  = "IFlag/OFlag/Conv become string-valued enums (the parse spelling is $member); `const ifDoc: array[IFlag, string]` and its siblings carry the help text; one `parseFlags[T: enum]` replaces the five copied split loops (strict: not strutils.parseEnum, which normalises case and underscores and would accept `skipbytes`); help iterates the enums and acceptedOperands shrinks to the non-enum operands; number operands stay a case or small table. The e2e `every help example parses` (t_operands.nim:535, 29 spawns) becomes a pure unit test. Modules: operands.nim, help.nim, tests. Help text byte-identical; a unit vector asserts `skipbytes` and `SKIP_BYTES` are refused."

[[slice]]
id    = "s19"
title = "String enums where a case maps members to words: ObjectKind, IdSource, BusType, Role"
state = "pending"
gate  = "tests/unit/t_inventory_render.nim"
body  = "trace.nim:147 ObjectKind, identity.sourceName, inventory busName (20 arms), and Role (trace spelling `src`/`dst` plus `roleNoun: array[Role, string]` for prose). WinddError.$ is left alone. Modules: trace.nim, identity.nim, inventory.nim (Role in probetypes or plan as it lives today). Output byte-identical; t_trace and t_inventory_render vectors unchanged."

[[slice]]
id    = "s20"
title = "TraceEvent sum type with exhaustive render and parseTrace, and tests/support/e2e.nim absorbing the helpers duplicated across 11 e2e files"
state = "pending"
gate  = "tests/unit/t_trace.nim"
body  = "`TraceEvent` (evProbe | evOpen | evXfer | evFlush) in a pure module with `render` and `parseTrace`; cli emits via render. New tests/support/e2e.nim re-exports parseTrace and absorbs scratch/run/Run/field/linesOf, deleting the 11 copies. A roundtrip unit test (parse(render(e)) == e). The golden string literals in t_trace.nim and the e2e decodes stay hand-written as the independent oracle; the RFC-0001 Trace kind list is checked against ObjectKind by a unit test, not a static. Modules: trace.nim, cli.nim, tests/support/e2e.nim. WINDD_TRACE output byte-identical."

[[slice]]
id    = "s21"
title = "ExitClass values are the exit codes; help's exit table is generated; named op sets beside IoOp"
state = "pending"
gate  = "tests/unit/t_errors_render.nim"
body  = "ExitClass gets explicit contiguous values and `exitCode = ord`; `exitDoc: array[ExitClass, string]` generates help's exit table (ecVerify has no line until 0004 produces it); e2e tests keep literal ints as the oracle. setupOps and offsetOps named beside IoOp in endpoint.nim. Modules: errors.nim, help.nim, endpoint.nim. Help text byte-identical. Probe first: fact (j)."

[[slice]]
id    = "s22"
title = "Unit, Len and Pos[S] in plan and engine, with one named translate where source and target spaces meet"
state = "pending"
gate  = "tests/unit/t_plan_edges.nim"
body  = "New units.nim: `Unit` (distinct int, smart constructor `toUnit(n)`, power of two 512..64K, mask-based floor/ceil, replaces isUnit call sites), `Len` (distinct int64), `Pos[S]` over SrcSpace/DstSpace (Pos+Len -> Pos, Pos-Pos -> Len, no Pos+Pos, no mixing spaces), explicit `$` so trace output is unchanged. `translate` is the one place the spaces meet, in the plan.nim transfers iterator. Modules: units.nim, plan.nim, engine.nim. Plain int stays for RAM indices; not applied in summary, progress or the operands parser. Fixture: adding a SrcSpace Pos to a DstSpace Pos is rejected. Minimal fallback if friction is disproportionate: Unit + Len + Pos without the space tag (recorded here, decided at this slice). Probe first: fact (d)."

[[slice]]
id    = "s23"
title = "Unit, Len and Pos at the endpoint boundary: Io offsets, Geometry, Observer, and the adapters that build an OVERLAPPED"
state = "pending"
gate  = "tests/e2e/t_copy_aligned.nim"
body  = "Applies s22's types in endpoint.nim (Io offsets, Geometry, Observer) and where adapters build an OVERLAPPED (win32io.nim, win32file.nim, win32device.nim, memendpoint). Builds on R1h's overlapped Io. Unchanged e2e; trace byte-identical. If more than three adapters are touched, land endpoint.nim plus one adapter family per commit."

[[slice]]
id    = "s24"
title = "Plan variants: EofPolicy and a staging-tagged Transfer"
state = "pending"
gate  = "tests/unit/t_plan_edges.nim"
body  = "`EofPolicy` (truncateAt(Pos) | neverShorten(oldLen)) replaces `truncateTo: Option` plus `notrunc: bool` (plan.nim:46-47, two fields for one fact; engine.nim:53); Transfer becomes `case staging: sDirect | sStaged`, replacing the `staged()` predicate over four fields; `targetReads` stored field dropped if derivable. Pure refactor under the plan unit tests: every vector and the e2e vectors pass unchanged. Modules: plan.nim, engine.nim. Probes first: facts (h) and (i) (requiresInit from s9 meets the variant)."

[[slice]]
id    = "s25"
title = "Extent replaces Geometry.length's Option and the three sentinels; AccessPattern for 0006 streams"
state = "pending"
gate  = "tests/unit/t_plan_edges.nim"
body  = "`Extent` (exKnown(Len) | exUnknown | exUnbounded) replaces `length: Option[int64]` (endpoint.nim:22), `oldLen = length.get(0)` (plan.nim:182), `srcEnd = int64.high` (plan.nim:186) and `maxTransfer = int.high` (endpoint.nim:24). `AccessPattern = apRandom | apSequential` (not `Access`: that name is B3's flag type); plan() refuses skip/seek on a sequential endpoint. progress and summary take an optional total at their boundary. Modules: endpoint.nim, plan.nim, win32file.nim. Lands before RFC-0006."

[[slice]]
id    = "s26"
title = "Operands: Quantity for skip/seek/count, BlockSize, an Operands variant on action, and EndpointSpec keeping the disk number"
state = "pending"
gate  = "tests/unit/t_operands.nim"
body  = "`Quantity {n, bytes}` for skip/seek/count, resolved once in toPlanRequest, so ifSkipBytes/ifCountBytes/ofSeekBytes stop being flags (operands.nim:359 is the consumer); `BlockSize` distinct; `Operands` a variant on action (copy payload only for aCopy); `EndpointSpec` = esPath | esDisk(DiskNumber) | esVolume(VolumeRef), DiskNumber = range[0..9999] validated by the parser. Note for 0002: guards key on the device number read from the opened handle, never the spec. Modules: operands.nim, admit.nim, spelling.nim. Needed by 0002 s4 (volume targets); that slice is the deadline. Operand behaviour byte-identical."

[[slice]]
id    = "s27"
title = "The small ones: Outcome as one sum, probe.filesystemObject as an enum, wide.fullPath as a Result, PlanRequest.transferSize without a 0 sentinel, prefixed enum clashes"
state = "pending"
gate  = "tests/unit/t_errors_render.nim"
body  = "`Outcome` ends as `ended | stopped | failed(err)` with flushFailed, so copyClass takes one value (errors.nim, outcome.nim, summary); `probe.filesystemObject: Option[bool]` (probe.nim:22) becomes an enum; `wide.fullPath` tuple becomes a Result; `PlanRequest.transferSize` (plan.nim:13, 0 = default) becomes a type; hk*/ek* prefixed enum clashes renamed or {.pure.}; consider deriving EndpointKind from (Route, DeviceKind). Modules by commit, three at most each. errors.copyClass truth table unchanged."

[[slice]]
id    = "s28"
title = "Fault site table: sites[Fault] derives runtimeFaults, and every site has a consumer"
state = "pending"
gate  = "tests/unit/t_faults.nim"
body  = "`sites: array[Fault, set[Site]]` with Site = siOpen | siProbe | siUnit | siTransfer | siFlush | siAlloc in faults.nim; runtimeFaults derived from it; a unit test fails when a Site has no consumer. Parametric faults wait for 0005. Modules: faults.nim, seam.nim."

[[item]]
id       = "ecverify-reserved"
title    = "Exit 5 is held for RFC-0004, but ExitClass must be contiguous: reserve ecVerify now?"
question = "ExitClass values are the exit codes and the enum is used as an array index (exitDoc), so it cannot have a hole. The internal-error class takes 6 because RFC-0004 will take 5. Does 0007 declare an unproduced ecVerify = 5 now, or does the internal error take 5 and RFC-0004 be renumbered?"
state    = "open"
owner    = "corey"
kind     = "design"
recommendation = "ecverify-reserved.A"
lean     = "RFC-0001 already says in its exit contract that 0004 takes exit 5, and scripts will key on 6 from the day it ships. A reserved enum member costs one unproduced line that the exitDoc generator omits, and moves no published number."

[[option]]
id    = "ecverify-reserved.A"
of    = "ecverify-reserved"
title = "Declare ecVerify = 5 (reserved, no help line, never produced) and put ecInternal at 6"
cost  = "One enum member with no producer until RFC-0004 lands; a dormant-substrate smell that a unit test (every class except ecVerify has a producer) has to carve out."

[[option]]
id    = "ecverify-reserved.B"
of    = "ecverify-reserved"
title = "ecInternal = 5, and RFC-0004's verify mismatch moves to 6"
cost  = "Edits RFC-0001's published exit contract sentence and RFC-0004's s2 title; no dormant member."

[[claim]]
id    = "ecverify-reserved.c1"
of    = "ecverify-reserved.A"
text  = "Nim rejects an enum with holes as an array index type, so a sparse ExitClass (0..4, 6) cannot index exitDoc."
basis = "told"

[[claim]]
id    = "ecverify-reserved.c2"
of    = "ecverify-reserved.B"
text  = "RFC-0001 states RFC-0004 will take exit 5, and RFC-0004 s2 names exit 5 for a verify mismatch, so B edits two documents already agreed."
basis = "read"
ev    = "docs/rfc/0001-copy-engine.md#L866"
+++

# RFC-0007 — Base hardening: make the compiler enforce the base's rules before device writes land

**Depends on:** RFC-0001, past its review floor (see Gating). **Blocks:**
RFC-0002, and through it 0003-0006.

## Summary

RFC-0001 built a correct base. Its rules, though, are held by convention and
by tests that build differently from the shipped exe: modules that claim to
be pure import Win32, the shipped exe runs with runtime checks the unit tests
never saw, a `Handle` is one `pointer` for five kinds of kernel object, an
error code is a bare `uint32` that is sometimes an NTSTATUS (finding F31),
and the same fact (a flag name, an exit code, a trace kind, a "planned"
RFC) is spelled in two or three places. This RFC moves those rules into the
type system and the build, in 28 small slices, with no change to what the
tool prints except where a slice says so.

It adds no feature. It is the last RFC that may reshape the base cheaply:
after 0002 the base carries destructive writes, and each of 0003-0006 builds
on the vocabulary fixed here.

## Gating

This RFC starts after the RFC-0001 review reaches its floor. The corpus has
no way to express "review round N cleared" as a `blocked_by` target (only
document ids), so the fence says `blocked_by = ["0001"]` and the floor is
stated here: the 0001 review ledger (`docs/rfc/0001-review.md`) has no open
finding above its floor, and R1h has landed.

**R1h is not in this RFC.** The overlapped-capable `Io` reshape (finding F2),
including `raises: []` on the endpoint bases, lands in the 0001 review. 0007
assumes it landed: s6 does not repeat its checkMethodEffects probe (fact c),
and s23 applies the position types to the overlapped `Io` it produces.

0002 is blocked by this RFC (its `blocked_by` gains `0007`).

## Load-bearing property

**The compiler, not convention, enforces the base's rules on the real
build.** A raising proc in a `raises: []` module, a pure module reaching
Win32, a handle of the wrong kind, a source-space position added to a
target-space position, and an unhandled operand-flag spelling are each a
compile error on the build that ships, and each is pinned by a
compile-failure test, so removing the rule turns a gate red.

The slice that produces it first is **s1**: `{.push raises: [].}` and
strictEffects on plan, admit and operands in the exe build, with a
`nim check` fixture that a raising proc is rejected. Everything later
widens the set of rules and modules the compiler holds.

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
  skip the unlock. Volume targets (its s4) need `EndpointSpec` (s26).
  Guards must key on the device number read from the opened handle, never
  the spec.
- **0003 (throughput).** The ring of in-flight `Io` records does offset
  arithmetic on source and target positions concurrently; `Pos[S]`/`Len`
  (s22-s23) make a mixed-space offset a compile error. `requiresInit` and
  `Unit` stop a zero unit reaching a div/mod in the hot path (s9, s22).
- **0004 (integrity).** Exit 5 enters a contiguous `ExitClass` whose help is
  generated (s2, s21); the Digest variant stays deferred to 0004. Trace
  gains a `TraceEvent` with a roundtrip test (s20) rather than a fifth
  hand-written line.
- **0005 (rescue).** A `classify` on read-error codes needs `Win32Code`
  (s11); the `Extent` model (s25) replaces the sentinels a run plan would
  otherwise inherit; the parametric fault sites wait on s28's table; the
  `runs: seq[Run]` plan stays deferred.
- **0006 (streams, images).** Unknown-length streams need `Extent` and
  `AccessPattern` (s25) and plan() refusing skip/seek on a sequential
  endpoint; `-` and the stream features are `Feature` rows (s16), not new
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
  variant forbids. Only its origin becomes a `Cause` (s11).
- **`--mm:orc` and `--panics:off`.** `--panics:on` turns a Defect into an
  abort that skips 0002's lock and dismount cleanup.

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
| Parametric faults | 0005 |
| SI/IEC prefix table shared by operands and summary (D6; summary stops at Y while the parser accepts R/Q) | only if touched; not scheduled |

**Do not.**

- No `range[]` for sizes: `RangeDefect` fights errors-as-values. It is used
  only for parser-validated values (`DiskNumber`).
- No variant for `WinddError`.
- No `distinct` inside summary, progress or help formatting; convert at
  their boundary.
- No `strictNotNil`.
- No blanket `warningAsError`; the list is targeted (s10).
- No global `strictFuncs`/`strictDefs`: per module, never the vendored
  `results.nim`.
- No `-d:danger`.
- No `strutils.parseEnum` for operands: it normalises case and underscores
  and would accept `skipbytes`.
- No header-importc structs.

## A. Compile-time enforcement

**A1 — the shipped exe keeps its runtime checks (s2).** Unit tests build
without `-d:release`; the shipped exe builds with it. The exe therefore runs
code with checks (bounds, overflow, range) that the tests never had to
satisfy, and devdesc indexes driver-returned buffers (`devdesc.nim`) while
plan and operands do int64 offset math (`plan.nim:152`, `:162`). Fix:

```nim
# nim.cfg
@if release:
  --boundChecks:on
  --overflowChecks:on
  --rangeChecks:on
  --objChecks:on
  --fieldChecks:on
  --stacktrace:off
@end
```

```nim
# windd.nim
try: code = runCli()
except Defect as d:
  stderr.writeLine "windd: internal error: " & d.msg
  code = exitCode(ecInternal)
interruptDone()
quit code
```

`except Defect` sits around `runCli` only; a Defect inside a destroyer is
still fatal. Evidence: `src/windd.nim:8` (`interruptDone()`), `plan.nim:152`.
Measure with `bench/*.ps1` before and after; record the delta in this RFC.
Eases 0002 (cleanup always runs) and 0004/0005 (offset math on untrusted
sizes).

**A2 — `raises: []` per module (s1, s5, s6).** Every module but `cli.nim`
(the shell) starts with `{.push raises: [].}`. The closure aliases are typed
`{.closure, raises: [], gcsafe.}`, as are `AlignedBuf`'s `=destroy` and the
interrupt handler. strictEffects is turned on per module, starting with
plan, admit and operands. Rule, enforced by a grep in `dev.ps1`: no
`.value`, `tryValue` or `expect` under `src/windd`.

```nim
{.push raises: [].}
type Observer* = proc (ev: XferEvent) {.closure, raises: [], gcsafe.}
```

Evidence: `engine.nim` (Observer, BufAlloc), `alignedbuf.nim`
(`newAlignedBuf`), `interrupt.nim`. Eases 0003 (callbacks from a completion
loop cannot throw) and 0002 (a lock-release path with no hidden exit).

**A3 — purity made real (s3, s4).** Three modules claiming purity are not:
`admit -> spelling -> wide -> win32` (`spelling.nim:78` `fullPath` is
`GetFullPathNameW`); `trace` imports `probe` only for the `Probed` type and
calls `getEnv` (`trace.nim:22`, `tracerFromEnv`); `errors.wantsElevationHint`
(`errors.nim:68`) takes an effectful `elevated` closure. Fix: the caller
resolves the path; `Probed`/`ObjectKind` move to a pure `probetypes.nim`;
`tracerFromEnv` moves to cli; the hint splits.

```nim
func elevationHintApplies*(code: Win32Code; deviceEndpoint: bool): bool
# caller: if elevationHintApplies(c, dev) and not processIsElevated(): ...
```

Then a poison import makes the rule a compile error:

```nim
# win32.nim, wide.nim
when defined(winddPure):
  {.error: "impure module reached from a pure unit".}
```

The twelve pure unit tests move to `tests/unit/pure/` and compile with
`-d:winddPure`. Eases 0002 (the guard engine is pure by construction) and
0004 (hash state machine testable without a handle).

**A4 — `func` on the pure set (s7, s8).** The pure functions named in the
slices become `func`, so a side effect in them is a compile error (this
needs strictFuncs off globally, hence per-module use). Blocker:
`summary.nim:13` `snprintf` is an `importc` without `noSideEffect`; drop it
for `formatFloat` if every summary vector stays bit-exact, else mark it and
move it to `win32.nim` or a `cstd.nim`. `compose` stays a `proc` (it mutates
through a `ptr`). Eases 0003 (ring arithmetic provably effect-free).

**A5 — `requiresInit` and warnings (s9, s10).** `{.requiresInit.}` on
Progress (default `intervalNs = 0` divides by zero in `due()`), CopyPlan,
Geometry, EndpointInfo and Transfer (unit 0 divides in div/mod); not
Identity, Outcome, WinddError or OpenInfo. Per-module `strictDefs` and
`strictCaseObjects`, and targeted `--warningAsError` (list in s10) plus
`--hintAsError:XDeclaredButNotUsed`, in `nim.cfg` so unit builds and the exe
agree; `nim --warning:list` is run first. Optional `Win32Effect` tag with
`tags: []` if the poison import proves too coarse. `compiles` negative tests
(`OsHandle` is not copyable). Eases 0003 (a zero-initialised ring slot is
unrepresentable).

## B. Win32 vocabulary

**B1 — distinct handle kinds (s12).** Today `Handle = pointer`
(`win32.nim:5`) and `OsHandle` guards both NULL and -1, so
`closeHandle(findHandle)` compiles. Each kind gets its own type, close and
failure sentinel.

```nim
type
  FileHandle*  = distinct pointer   # invalid = INVALID_HANDLE_VALUE
  FindHandle*  = distinct pointer   # invalid = NULL
  DevInfo*     = distinct pointer
  EventHandle* = distinct pointer
proc close*(h: var Owned[FileHandle])
```

Eases 0002 (volume enumeration holds find, file and device-info handles
together) and 0003 (per-buffer `EventHandle`s).

**B2 — `wincodes.nim` (s11).** A pure leaf: `Win32Code = distinct uint32`,
`NtStatus = distinct int32`, typed constants, one spelling of 87, 5, 1117,
33. Replaces `ERROR_*` and the literals in `nobuf.nim:14-15`, `errors.nim`
and `memendpoint.nim`. Fixes F31 (an NTSTATUS rendered as a Win32 code) by
construction. A `classify` with an exhaustive `case` on read-error codes is
0005's, not this RFC's.

```nim
const errInvalidParameter* = Win32Code(87)
```

**B3 — flag and class types (s13).** `Access`, `ShareMode`, `FileFlags`
distinct, with `or` borrowed within a type only (`FILE_FLAG_WRITE_THROUGH`
equals `GENERIC_READ` bitwise; `createFileW` takes five DWORDs); a
`Disposition` enum; `ExInfoClass`, `NtFileClass`, `NtFsClass` enums
(`FileStorageInfoClass` and `FileModeInformationClass` are both 16, for
different APIs); class bound to struct by `cls(_: typedesc[T])`.

```nim
proc getInfoEx*[T](h: FileHandle): Result[T, Win32Code] =
  var v: T
  if getFileInformationByHandleEx(h, cls(T), addr v, sizeof(T).DWORD) == 0:
    return err lastError()
  ok v
```

Evidence: `win32file.nim`, `devquery.nim`. Eases 0002 (`WRITE_THROUGH` is
added to the open flags without touching the access argument).

**B4 — `ctlCode`, `Ioctl[I, O]`, layout asserts (s14).**

```nim
func ctlCode(dev, fn, meth, acc: uint32): uint32 =
  (dev shl 16) or (acc shl 14) or (fn shl 2) or meth
type Ioctl[I, O] = distinct uint32
proc call[I, O](h: FileHandle; c: Ioctl[I, O]; inp: I): Result[O, Win32Code]
```

replaces the 10 hex IOCTL literals (`devquery.nim`), handling fixed-size
replies and the short-reply check once; variable-length replies keep the
bytes path into devdesc. `win32.nim` splits into pure `win32types` and the
`importc` declarations using `{.push stdcall.}`/`{.push dynlib.}`, no
`importc` macro. `template sdkLayout` puts `offsetOf` asserts beside the
`sizeof` asserts for consumed fields of hand-laid structs. Eases 0002 (every
volume FSCTL is one `Ioctl` row).

**B5 — devdesc by field name (s15).** Fixed-header descriptors read fields
from a declared object, so minimum-length rules derive from the struct:
`present(limit, T, f)` / `read(b, T, f)` templates over `offsetOf`; the five
fixed-header descriptors only, no descriptor macro. Evidence: `devdesc.nim`
(the parsers' hand-written length constants). Eases 0002 (the guard reads
bus type and removable flag from parsed fields).

**B6 — `Cause` (s11).**

```nim
type Cause* = object
  case origin*: Origin
  of oNone: discard
  of oWin32: win32*: Win32Code
  of oNt: nt*: NtStatus
```

replaces `code: uint32` on the flat `WinddError`; `$` and the elevation
check switch on the origin. `ekTargetChanged` folds into `op` or cause if
clean (medium confidence). Evidence: `errors.nim:68` (the elevation check
reads the code as Win32).

## C. Domain type model

**C1 — structured refusals and the Feature table (s16, s17).** `Refusal`
becomes `{why: Why, role: Option[Role], spelling}` with an exhaustive
`render`; `Why` is an enum, a variant only where it carries data (same file,
guards later). A shared `Feature` enum with `planned(f)` and a `featureInfo`
table replaces the eight hand-written `planned: RFC-NNNN` strings
(`operands.nim:193,317,320`, `spelling.nim:51`, `admit.nim:17,34`,
`help.nim:72-77`) and the private `Owner` type; help's "Not supported"
prose is generated from it.

```nim
type Feature* = enum fStdin, fStdout, fNoerror, fSync, fDeviceTarget, ...
const featureInfo: array[Feature, tuple[rfc: string, what: string]] = ...
```

Eases 0002 s2 (the guard engine returns `Why` values and tests them
exhaustively) and 0006 (`-` becomes a Feature row that is removed, not a
string hunt).

**C2 — `Unit`, `Len`, `Pos[S]` (s22, s23).** `Unit` (distinct int, smart
constructor, power of two 512..64K, mask-based floor/ceil), `Len` (distinct
int64), `Pos[S]` over `SrcSpace`/`DstSpace`.

```nim
type Pos*[S] = distinct int64
func `+`*[S](p: Pos[S]; n: Len): Pos[S]
func `-`*[S](a, b: Pos[S]): Len
func translate*(p: Pos[SrcSpace]; shift: Len): Pos[DstSpace]
```

No `Pos + Pos`, no cross-space mixing; one named `translate` where source
and target meet (the `transfers` iterator in `plan.nim`). Applied in plan,
engine, endpoint (Io offsets, Geometry, Observer) and the adapters that
build an `OVERLAPPED`; plain `int` for RAM indices; not in summary, progress
or the operands parser; explicit `$` so trace output is unchanged. Fallback
if friction is disproportionate: Unit + Len + Pos without the space tag.
Evidence: `plan.nim:42-43,152-187`, `engine.nim:53-67`. Eases 0003 (offset
mix-ups in concurrent `Io`) and 0005 (run arithmetic).

**C3 — plan variants (s24).** `EofPolicy` replaces `truncateTo: Option` and
`notrunc: bool`, two fields for one fact (`plan.nim:46-47`):

```nim
type EofPolicy* = object
  case kind*: EofKind
  of ekTruncateAt: at*: Pos[DstSpace]
  of ekNeverShorten: oldLen*: Len
```

`Transfer` becomes `case staging: sDirect | sStaged`, replacing the
`staged()` predicate over four fields; stored `targetReads` dropped if
derivable. A pure refactor under the plan unit tests. Eases 0003 (barrier
transfers are a variant, not a predicate).

**C4 — `Extent`, `AccessPattern` (s25).** `Extent = exKnown(Len) |
exUnknown | exUnbounded` replaces `Geometry.length: Option[int64]`
(`endpoint.nim:22`), `oldLen = length.get(0)` (`plan.nim:182`), `srcEnd =
int64.high` (`plan.nim:186`) and `maxTransfer = int.high`
(`endpoint.nim:24`). `AccessPattern = apRandom | apSequential` for 0006
streams; plan() refuses skip/seek on sequential. progress and summary take an
optional total at their boundary. The name is `AccessPattern` because B3's
`Access` is the Win32 access-mask type (the inputs used `Access` for both).
Eases 0006 before it is written.

**C5 — operands (s26).** `Quantity {n, bytes}` for skip/seek/count resolved
once in `toPlanRequest` (`operands.nim:359` is today's flag consumer);
`BlockSize` distinct; `Operands` a variant on action; `EndpointSpec =
esPath | esDisk(DiskNumber) | esVolume(VolumeRef)`, `DiskNumber` a
parser-validated `range[0..9999]`. For 0002: guards key on the device number
read from the opened handle, never the spec.

**C6 — small ones (s27).** `Outcome` as `ended | stopped | failed(err)` with
`flushFailed` so `copyClass` takes one value; `probe.filesystemObject:
Option[bool]` (`probe.nim:22`) to an enum; `wide.fullPath` tuple to a Result;
`PlanRequest.transferSize` 0 sentinel (`plan.nim:13`) to a type; prefixed
enum clashes (`hk*`, `ek*`) renamed or `{.pure.}`; consider deriving
`EndpointKind` from (Route, DeviceKind).

## D. One source of truth

**D1 — operand enums (s18).** String-valued enums so the parse spelling is
the member's `$`:

```nim
type IFlag* = enum
  ifSkipBytes = "skip_bytes", ifCountBytes = "count_bytes",
  ifDirect = "direct", ifFullblock = "fullblock", ifNocache = "nocache"
const ifDoc*: array[IFlag, string] = [...]
func parseFlags*[T: enum](s: string): Result[set[T], string]  # strict
```

Replaces the five copied split loops (`operands.nim:278,331` show the
`of "skip_bytes"` arms), generates help by iterating the enums, and shrinks
`acceptedOperands` to the non-enum operands. The e2e "every help example
parses" (`tests/e2e/t_operands.nim:535`, 29 spawns) becomes a pure unit
test. Eases every RFC that adds an operand: one enum row, one doc row.

**D2 — string enums for case-to-words (s19).** `ObjectKind`
(`trace.nim:147`), `IdSource` (`identity.nim:56`), `BusType`
(`inventory.nim:137`, 20 arms), `Role` (trace spelling `src`/`dst` plus
`roleNoun: array[Role, string]` for prose). `WinddError.$` is left alone.

**D3 — `TraceEvent` (s20).** `evProbe | evOpen | evXfer | evFlush` in a pure
module with exhaustive `render` and `parseTrace`; cli emits via render;
`tests/support/e2e.nim` (new) re-exports `parseTrace` and absorbs the
`scratch`/`run`/`Run`/`field`/`linesOf` helpers duplicated across 11 e2e
files. A roundtrip unit test; the golden strings in `t_trace.nim` and the e2e
decodes stay hand-written as the independent oracle (otherwise a render bug
and a parse bug would cancel). The RFC-0001 Trace kind list is checked
against `ObjectKind` by a unit test. Eases 0004 (verify events are a new
variant arm, compile-checked at every `render`).

**D4 — `ExitClass` (s21).** Explicit contiguous values, `exitCode = ord`,
`exitDoc: array[ExitClass, string]` generating help's exit table
(`errors.nim:35-43` today, `help.nim:84-89`); e2e tests keep literal ints.
Named op sets (`setupOps`, `offsetOps`) beside `IoOp`.

**D5 — fault site table (s28).** `sites: array[Fault, set[Site]]`,
`runtimeFaults` derived, a unit test that every site has a consumer.

**D6 — one SI/IEC prefix table.** Low value; only if touched while doing
another slice. Not scheduled.

## Unverified Nim facts

None of these was checked against the compiler (there is no toolchain on the
host). Each is probed in the container by the slice that relies on it,
before that slice writes code; a failed probe is recorded in the slice's
body and the stated fallback applies.

| | Fact | First probed by | Fallback |
|---|---|---|---|
| a | CLI check flags (`--boundChecks:on`) override `-d:release` | s2 | pragmas, or `--define` the full set |
| b | `raises: []` ignores Defects | s1 | `except Defect` stays only at the shell; the rule is unchanged |
| c | `checkMethodEffects` enforces an explicit base `raises` on overrides | R1h (0001 review), not this RFC | n/a |
| d | `{.borrow.}` on generic distinct types | s12 (then s22) | inline bodies |
| e | `offsetOf` over a typedesc template parameter | s14 | per-struct asserts, no generic template |
| f | `requiresInit` payloads inside `Result` | s9 | `Option`-free ctor helpers; drop the pragma on that type |
| g | `{.nodiscard.}` on a `Result` alias | s6 | per-proc `nodiscard` |
| h | `strictCaseObjects` accepts an `and` guard chain | s10 (then s24) | nest the guards |
| i | `requiresInit` on a case object (s9 puts it on `Transfer`, s24 makes it a variant) | s9 | s9 skips `Transfer`; s24 adds it after |
| j | an enum with holes cannot index an array | s21 | resolves fork `ecverify-reserved` |
| k | `execCmdEx("nim check ...")` works inside the container test runner | s1 | `dev.ps1` runs the compile-fail fixtures as a script step |

## Exit table change

RFC-0001's table (0 success, 1 refusal, 2 setup failure, 3 mid-copy, 4
interrupted) is a contract. s2 adds a row:

| Exit | Meaning |
|---|---|
| 6 | internal error: a Defect (bounds, overflow, range, assertion) reached the top; the message says so; the target may be partial; `interruptDone()` and every destructor on the unwind path still ran |

Why 6: exits 0-4 are taken, and RFC-0001 states RFC-0004 will take 5 for a
verify mismatch, so 5 is spoken for and 6 is the next free code. A distinct
code (not 3) because exit 3 promises "the target is exactly the confirmed
prefix"; a Defect makes no such promise, and a script that retries on 3
must not retry on a bug. It is not a Unix signal-style code (128+n) because
Windows exit codes have no such convention and 70 (`EX_SOFTWARE`) would
leave a gap in the contiguous `ExitClass`. Because `ExitClass` values are
the exit codes (s21) and it indexes `exitDoc`, 5 cannot be a hole: fork
`ecverify-reserved` decides whether `ecVerify` is declared now (recommended)
or the numbers swap.

## RFC-0001 contracts touched

Output stays byte-identical except where a slice says so. Per contract:

- **Trace** (`0001` Trace section, `WINDD_TRACE`). No key, line or value
  changes. s3 moves `tracerFromEnv` (same variable, same read-once rule);
  s19-s20 change how lines are produced (`render`) and add a parser and
  roundtrip test, not their text. The golden literals in `t_trace.nim` and
  the e2e decodes are the oracle and are not regenerated. If a slice needs a
  trace change, it states it and amends the RFC-0001 Trace contract in the
  same commit.
- **Exit codes** (`0001` exit table). Adds exit 6 (s2) and nothing else;
  0-4 keep their meanings. `copyClass` keeps its truth table (3 beats 4;
  flush failure is 3) through s27's Outcome change.
- **Help.** Gains one exit line (s2). s16, s18 and s21 generate the
  "Not supported", flag and exit sections from tables; the generated text
  must equal the current text byte for byte, pinned by a golden comparison
  taken before the slice.
- **Refusals and error text** (`render`, FormatMessage text). Unchanged,
  except s11: an NTSTATUS error renders as an NTSTATUS, which fixes F31.
- **Summary and progress.** Unchanged (s8 proves the `snprintf` change
  bit-exact or keeps the call).

## Testing

- **Compile-failure tests.** `tests/unit/t_compile_rules.nim` runs
  `nim check` over fixtures in `tests/compilefail/` and asserts failure with
  the expected message, one fixture per rule (raising proc under push,
  impure import under `-d:winddPure`, `closeHandle(findHandle)`, mixed-space
  `Pos`, `var p: Progress`, `func` with a side effect). Each fixture has the
  rule removed as a mutation row.
- **Unchanged e2e.** Every existing container e2e and the host gates pass at
  every slice; that is the proof that "no behaviour change" holds.
- **Unit.** The pure tests move under `tests/unit/pure/` and compile with
  `-d:winddPure`.
- **Bench.** `bench/*.ps1` before s2 and after s10, recorded here, to show
  the retained runtime checks cost (A1).

## Out of scope

R1h (overlapped `Io`; 0001 review). Volume typestate (0002). `Digest`
variant (0004). `runs: seq[Run]` and parametric faults (0005). Any
feature, operand or output change. Macros, threads and channels (see Global
verdicts).
