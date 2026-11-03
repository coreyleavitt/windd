+++
type    = "review"
id      = "0001-review"
title   = "RFC-0001 copy engine — code review ledger"
state   = "floor"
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

- Round 1: full surface at b4d3c91. Six sonnet reviewers (engine
  correctness, Win32 boundary, security, design, liveness, test harness),
  three adversarial verifiers over every High and the doubted Mediums.
- Round 1 gate: container suite 34/34 at 21869a3 (from a worktree at that sha);
  host.yml dispatched at 21869a3 (run 40578353607).
- Round 2: re-review of the round-1 fix delta `2c864a9..21869a3` against the
  surface; reviewers: engine and overlapped I/O, Win32 boundary, security,
  design, liveness, test harness.

Mandate (Corey, 2026-10-27): fix through Medium (F1-F26), Lows recorded and
deferred. F2: reshape `Io` now (overlapped-capable open, an event per record,
a non-blocking poll, records reused, a real out-of-order test), not an RFC
text correction.

Verdict column: CONFIRMED (verifier traced it), PLAUSIBLE (mechanism holds,
trigger not reproduced), reviewer (not independently verified; Low only).

## Round 1 fix plan

Container-using agents run one at a time (one container build at a time);
the host/CI agent runs beside them in its own worktree. Order (each merged
into main before the next starts):
1. R1a: F1, F14 — errors as values everywhere (fallible allocation, `ioctl`
   as a Result, no `raiseAssert` interface bases, error types).
2. R1b: F3 — cli decomposition: pure admission table, failure classes with
   one `exitCode` mapping, target-changed as a kind, one dst probe.
3. R1c: F6, F7, F8 — identity model and the same-file and cap policies in
   `plan()`.
4. R1d: F4, F9 — plan owns the merge reads and compose; the source read is
   clamped to the source's end.
5. R1e: F5, F13, F15 — device-query module, pure descriptor parsers with
   size asserts, one handle-info query, file unit validated, query phases.
6. R1f: F10, F12 — `openOnce` split with a typed open failure; endpoints
   describe themselves and one reporter writes open lines; RFC sentence on
   refusals.
7. R1g: F11, F24 — fault decorator in place of seam conditionals; seam exe
   out of `bin\`; release-ignores-markers covers `.flushfail.`.
8. R1h: F2 — overlapped-capable `Io` and a real out-of-order test. Held
   (2026-10-27, Corey asked for a Nim-idiom architecture pass before 0002):
   the pass's dispatch, buffer-ownership and concurrency lens feeds this
   brief. Design settled from that lens (Corey accepted): methods kept with
   `raises: []` bases; manual-reset event per record; every data handle
   overlapped and every query on it overlapped-safe; `start` returns
   done/pending with `poll`/`cancel`; records and buffers made once, owned
   by engine slots, one drained exit; payload-view `Observer`; a stop event.
   Split into three sequential fix slices: R1h1 overlapped handles and the
   query ripple; R1h2 the Io interface, `t_overlapped.nim` and a manual
   endpoint; R1h3 engine slots, drained exit, Observer, stop event. The
   pass's other candidates went to RFC-0007 (base hardening), which blocks
   0002.
9. R1i: F16, F20, F21, F22, F26 — container harness and missing tests
   (R1i1: F16, F20, F21, F22; R1i2: F26).
Beside them, R1x (host/CI, no container): F17, F18, F19, F23, F25.

## High

| id | status | verdict | finding |
|----|--------|---------|---------|
| F1 | fixed (7c35193) | CONFIRMED | Window allocation failure is an uncaught defect. `alignedbuf.nim:19` raises `OutOfMemDefect`; `engine.copy` allocates window + stage of `windowBytes(p)` (up to ~4 GiB each for `bs=4G` on a >=4 GiB source); nothing catches it. Exit 1 ("nothing written") with a Nim trace, a new target already created by OPEN_ALWAYS. Same path for `win32file.nim:114` probe buffer. Three lenses. |
| F2 | fixed (69680eb, e6fbf09, 2bd973d; gate 2bd973d 34/34) | CONFIRMED (RFC contradiction) | RFC "Endpoints" says `GetOverlappedResult(bWait=TRUE)` lets "one adapter serve both" 0001's sync engine and 0003's overlapped executor, and 0003 says it "replaces only the executor". False: handles open without `FILE_FLAG_OVERLAPPED` (flags hardcoded, `win32file.nim:48-50`, `win32device.nim:~156`), `Io` has no event (`endpoint.nim:36-40`, `win32io.nim:46-48`), `finish` blocks, `newIo` allocates per transfer, and Mem/Null complete inside `start` so the s2 out-of-order test cannot prove it. Wrong spec assumption: escalated. |
| F3 | fixed (7893464) | CONFIRMED | `cli.runCli` (`cli.nim:39-215`) carries the admission tables, open dispatch, identity checks and exit classes inline; exit 1/2 are literals while `errors.exitCode` covers only 0/3/4; `cli.nim:155` picks the exit class by `f.error.msg == targetChangedMsg`; device-target refusal text duplicated (81, 109); dst probed twice on the device path (79, 101). Violates "pure logic free of I/O" (CLAUDE.md). |

## Medium

| id | status | verdict | finding |
|----|--------|---------|---------|
| F4 | fixed (5914e49) | PLAUSIBLE | `plan.nim:112` rounds `srcLen` up to `max(src.unit, dst.unit)` with no clamp to the source end: a 512-sector device of length 4096k+512 copied to a 4K-unit target reads 3584 bytes past the device end. Volumes likely clip short (tolerated by the exact-read rule); a disk may fail the read with a non-EOF code (exit 3). Fix: clamp the read to the source's own unit-rounded end. |
| F5 | fixed (4565c36) | CONFIRMED | File unit from `FileStorageInfo` is not validated (`win32file.nim:99`; devices use `isUnit`): 0 gives DivByZero/OOM defects, non-power-of-two breaks alignment. A failed `FileStorageInfo`/size/basic query returns with `phase = phTransfer`, so `fallsBack` never offers the buffered reopen for a redirector that rejects the class. |
| F6 | fixed (e8a1727) | PLAUSIBLE | Same-file check compares `FileIdentity` with `==` including `source` (idFileId vs idIndex) and serial width (`plan.nim:64`, `endpoint.nim:19-26`): one file reached through an asymmetric provider pair is not refused and the source is overwritten. Fix: compare the common denominator. |
| F7 | fixed (e8a1727) | CONFIRMED | Cap refusal lives in `engine.copy` (`engine.nim:38-47`), reports `opOpen` and exits 3, while the exit table says a planner refusal is 1, nothing written; `plan()` receives no caps. The RFC's "0002 deletes one planner refusal" is stale. |
| F8 | fixed (e8a1727) | CONFIRMED | `Option[FileIdentity]` none means device, nul, or unverifiable; `IdSource.idNone` never constructed; same-file policy split between `cli.nim:170,173` and `plan.nim:64`; `Geometry` carries identity. |
| F9 | fixed (5914e49) | CONFIRMED | Engine recomputes merge arithmetic (`need`, `tailAt`, min-bytes, compose; `engine.nim:74-120`) that is pure and belongs to the plan; 0003's executor would duplicate it. `needsTargetRead` re-walks the schedule. |
| F10 | fixed (ecbb8a7) | CONFIRMED | Open-line descriptor assembled by hand at 3-4 sites in `cli.nim` from concrete fields (kind as string); flush traced inside adapters, open traced by cli; trace is a global env side channel re-read per event. |
| F11 | fixed (1f713e8) | CONFIRMED | Seam markers are string tests spliced into `openOnce`/`finish`/`flush` (`win32file.nim:21-28,53-55,118-121,195-206,216-220`); `.ioref.`/`.midfail.`/`.flushfail.` are decorator behaviour; `MemEndpoint.failAt/writeLog/onWrite` are public test fields on a shipped type; the seam exe is written into `bin\` beside the release exe. |
| F12 | fixed (ecbb8a7) | CONFIRMED | `openOnce` is ~125 lines (open, reclassify, geometry, write probe, mode readback, identity) and returns its failure phase through a `var` out-parameter. The RFC sentence "a refusal leaves the target untouched" is overstated: a refused copy still creates a missing target and touches an empty one's mtime (verifier: content unchanged; data-loss claim refuted). |
| F13 | fixed (22b99d2, 4565c36) | CONFIRMED | Placement and duplication: `win32inventory` imports the `win32device` adapter for generic ioctl helpers; FileModeInformation query + error duplicated (`win32file.nim:135-142`, `win32device.nim:193-200`); device-type tables split (`probe.nim:26-30`, `isCdromType`); `list` sizes disks by GEOMETRY_EX while copy uses GET_LENGTH_INFO; `Hint` and `DeviceKind` parallel enums bridged in cli; identity queried up to three times per target; `probe.nim` holds identity helpers; `win32io` holds error/elevation helpers. |
| F14 | fixed (7c35193) | CONFIRMED | Error typing leaks: four error types flattened to strings in cli; `opList` in the copy error type; `complain` re-stamps role; `ioctl()` returns bool and callers read `getLastError()` later; abstract `raiseAssert` bases mean a missing `setEof`/`flush` override is a runtime crash, not a compile error. |
| F15 | fixed (22b99d2) | CONFIRMED | Kernel descriptor decoding is inline in I/O procs and untested in the container (`win32device.nim:93,97,112,138`; `win32inventory.nim:91-287`); hand-laid structs in `win32.nim` have no `static: doAssert sizeof`; `ioctl` ignores the returned byte count, so a short adapter descriptor makes MaximumTransferLength 0 = unbounded. |
| F16 | fixed (38394de) | CONFIRMED | Gate builds from a `git worktree` get version `0.0.0-0-g` silently: `container.ps1` `Get-Version` runs git with errors ignored and the worktree's `.git` file points at a host path the container cannot see; tests compare the exe only with the compiled-in constant. host.yml unaffected. |
| F17 | fixed (r1x; host run 40555086207) | CONFIRMED | Host scripts accept any existing `bin\windd.exe`; a local run (task t1) can certify a stale build. CI builds fresh in the same job. |
| F18 | fixed (r1x; host run 40555086207) | CONFIRMED | host.yml passes with zero scripts matched, requires no per-script PASS marker, uploads artifacts only on failure (never on timeout/cancel), and 7 x 10-min script timeouts exceed the 45-min job. |
| F19 | fixed (r1x; red runs 40554957233, 40555066288) | CONFIRMED | s28's host mutations (S-denied vector with `isDeviceEndpoint` forced true; dst hint dropped) were never measured red, though the scripts' comments claim it; the container no-hint vectors in `t_errors.nim:271-318` cannot fail under the elevated token; the mutation table has no s27/s28 rows. |
| F20 | fixed (38394de) | CONFIRMED | `t_status.nim` tests 2 and 4 cannot fail the way their comments say (copies finish inside the default interval; the `ms <= 0` branch is never exercised); the ConPTY `f.len >= 3` frame count is timing-dependent; `t_interrupt` races a fast disk (fails loudly, not vacuously). |
| F21 | fixed (38394de) | CONFIRMED | Skips count as passes: the 8.3 vector (`t_operands.nim:~620`) discards the `fsutil` failure and `skip()`s; the file-symlink vector (`t_endpoints.nim:~587`) passes when symlink creation fails. |
| F22 | fixed (38394de) | CONFIRMED | No e2e `waitForExit` has a timeout and `docker run` has none, so a hung windd hangs the gate; `t_list`/`t_errors` drain stderr before stdout (help is 3730 bytes today, a latent deadlock); `conpty.nim:149` `joinThread` unbounded. |
| F23 | fixed (r1x; host run 40555086207) | CONFIRMED | `samefile_fat.ps1` leaves the VHD mounted if the volume wait throws after `Mount-DiskImage` (`$attached` set too late); `Dismount-TestVhd` treats a failed query as detached. |
| F24 | fixed (1f713e8) | CONFIRMED | Release-ignores-markers vector omits `.flushfail.` (`t_nobuf_fallback.nim:~100/509`). |
| F25 | fixed (r1x; host run 40555086207) | CONFIRMED | `windd list` disk columns (BUS, REM, LOG, PHYS, MAXXFER) and the `diskExtents` success path are unasserted on the host (`list_e2e.ps1` asserts number, size and the fixture volume only); no s15 mutation row. |
| F26 | fixed (21869a3; gate 21869a3 34/34) | CONFIRMED | RFC promises with no test: interrupt at an unaligned edge finishes the fix-up; `.midfail.` target leaves exactly the confirmed prefix (exit asserted, contents not); share modes (second writer blocked); `con`/`com1` names and paths over MAX_PATH; character-device refusal (`probe.nim:105`, only a pipe tested). |

## Low

| id | status | verdict | finding |
|----|--------|---------|---------|
| F27 | fixed (58153d2; t_progress) | reviewer | `WINDD_PROGRESS_INTERVAL_MS=9223372036854775807` overflows `initDuration` (`cli.nim:~389`). |
| F28 | refuted (matches GNU human.c float path) | reviewer, unverified | `humanReadable` non-exact path may print `0.0 kB/s` for sub-1-unit rates (`summary.nim:89-95`); check GNU human.c. |
| F29 | refuted (matches GNU parse_integer and xstrtol) | reviewer | `parseGnuSize`: `9223372036854775808z` says too large not invalid; `512cB` accepted. |
| F30 | fixed (ba34095; t_low2_win32) | reviewer | `openZero` reads `GetLastError` after a destructor runs (`win32inventory.nim:44-48`). |
| F31 | fixed (RFC-0007 s11a1; t_errors_render, t_elevation_hint, t_low2_win32, goldens error-nt-status and error-nt-access-denied-device; the hint on an NT denial is proven through the funnel) | reviewer | NTSTATUS rendered as a Win32 code `(error 3221225506)`, and an NT access denial never gets the hint (`win32file.nim:140`, `win32device.nim:197`, `probe.nim:36`). |
| F32 | fixed (58153d2; t_spelling) | reviewer | `isDeviceEndpoint` treats `\\?\C:` (no separator) as a file (`spelling.nim:43-46`). |
| F33 | fixed (58153d2; t_spelling) | reviewer | `disk:007` not normalised to `PhysicalDrive7` (`spelling.nim:54-59`). |
| F34 | fixed (58153d2; t_wide) | reviewer | Lone surrogates in operands become U+FFFD; refuse with `WC_ERR_INVALID_CHARS` (`wide.nim`). |
| F35 | fixed (ba34095; t_low2_win32) | reviewer | `streamName` truncates names over ~1022 chars (`probe.nim:56-71`). |
| F36 | fixed (58153d2; t_inventory_render) | reviewer | Inventory cuts strings by byte and passes bytes >= 0x80 as raw chars (`inventory.nim`, `win32inventory.nim:58-65`). |
| F37 | wontfix (nothing is written before classification and the pin check; a zero-access open then a second open adds a race of its own) | reviewer | Target opened read/write by name before handle classification (nothing written; reopen-after-classify or `FILE_FLAG_OPEN_REPARSE_POINT`) (`win32file.nim:51-85`). |
| F38 | fixed (c9a40a0; t_trace; device-namespace target refused, links still followed; the reopen item was stale) | reviewer | `WINDD_TRACE` target unconstrained and re-opened per event (`trace.nim:44-50`). |
| F39 | fixed (59cc143; HostGuards_selftest) | reviewer | Demote output dir under `C:\ProgramData` with inherited ACL, read and recursively deleted by the elevated script (`Demote.psm1`). |
| F40 | fixed (59cc143; HostGuards_selftest; an inert ACE naming a dead SID can remain after a killed run) | reviewer | A killed host run leaves `windd-test-user` and inheritable ACEs; `Test-PubliclyReadable` prefix match has no separator boundary; `Grant-DemotionAccess` always creates the user; `Invoke-Demoted` swallows timeouts and retries. |
| F41 | fixed (59cc143; HostGuards_selftest, host fixture runs) | reviewer | VHD fixture formats disk `$n` without re-checking it is the VHD (`New-FixedVhd.ps1`). |
| F42 | fixed (59cc143; host.yml pinned, Dockerfile by digest) | reviewer | host.yml: no `permissions:` block, `persist-credentials` default, actions pinned by tag; Dockerfile base pinned by tag, not digest. |
| F43 | fixed (0955f5c; tests/support/scratch.nim; trailing removeFile calls remain, backed by exit cleanup) | reviewer | Cleanup (`removeFile`, `icacls /remove`) not in `defer`/`finally` in several e2e tests. |
| F44 | fixed (59cc143; collision was latent, no run was masked) | reviewer | `dev.ps1`/`container.ps1`: unit and e2e `t_operands.nim` share a nimcache and exe name; discovery only `t_*.nim`; `StartsWith($repo)` accepts a sibling dir; missing docker throws raw. |
| F45 | fixed (c9a40a0; t_interrupt_handler) | reviewer | Ctrl handler's blocking wait and CTRL_CLOSE bound have no discriminating vector (`interrupt.nim:23-24`). |
| F46 | fixed (0955f5c; .swap. e2e) | reviewer | `targetChangedMsg` race and the identity-mismatch arm have no producer in any test (`win32file.nim:78-86`). |
| F47 | fixed (cd549ba; refactor under green; plan.nim branches are live; no-length branch goes with RFC-0007 s22b) | reviewer | Dead code: `wantsElevationHint(code, false, ...)` constant false (`win32file.nim:69`); `plan.nim:57-60` no-length source and third cap refusal reachable only from units; `classifyHandle`'s unused `path`. |
| F48 | fixed (0955f5c; t_devquery_fallbacks; answering geometry and alignment arms and CD-ROM need a real device, left to host gates) | reviewer | Untested fallbacks: device `sectorSize` geometry/FileStorageInfo branches, `adapterMaxTransfer` failure arm, CD-ROM source (`dkCdrom`). |
| F49 | deferred (constraint recorded in RFC-0005) | reviewer | `CopyPlan` is one contiguous extent; RFC-0005's range list breaks the confirmed-prefix invariant (more than "widen plan"). |
| F50 | fixed (cd549ba; PolicyBits is CopyPolicy; the ok* members are ob* and string-valued: RFC-0007 s19a, t_trace; hint: RFC-0007 s3b2; the kind names stay with RFC-0007 D2, which forbids a mass rename) | reviewer | Naming: `ok*` enum members vs `ok()`, two `kind`s, two `hint`s, `PolicyBits` not a bit set. |

## Refuted / downgraded

- Design D9 "a refused copy modifies the target": refuted for content (the
  write probe leaves an empty target empty; a non-empty target is only
  read). Residue (creation, mtime) kept as part of F12.
- Severity adjustments by verifiers: D2 (exit literals) folded into F3;
  D5 (cap refusal) Medium-High -> Medium (F7); D3 is an RFC contradiction,
  not a current defect (F2 stays High as a wrong spec assumption).

## Round 2 (delta `2c864a9..21869a3`)

Six sonnet reviewers (engine and overlapped I/O, Win32 boundary, security,
design, liveness, test harness). No Critical or High. Mandate unchanged:
fix through Medium; Lows recorded and deferred.

### Medium

| id | status | verdict | finding |
|----|--------|---------|---------|
| F51 | fixed (575efec; t_cancel_real, t_engine_slots) | reviewer (design, security) | `cancelWin32Io` and `waitAny` `doAssert` on an unexpected failure (`win32io.nim`); raised inside the engine's `finally` drain it skips `drain(dst)`, so a pending write can outlive its buffer and record (use-after-free). Make `cancel` total (record the failure, let `finish` settle) and drain each slot independently. |
| F52 | fixed (aca5495; t_interrupt_handler, t_stop_wait, t_stop_class, e2e t_interrupt hang) | reviewer (liveness, Win32) | Ctrl+C is swallowed outside the engine's read wait: the handler blocks on `finished` (INFINITE) and returns 1, while probe/open, `devquery.ioctl` (`getOverlappedResult` wait), `setEof`, `flush` and a write `finish` never look at the stop flag; before the handler existed Ctrl+C killed the process. The duplicated main-thread handle meant for `CancelSynchronousIo` has no caller. |
| F53 | fixed (aca5495; stop.nim) | reviewer (design) | Stop is carried as two parameters (`stop: ptr Atomic[bool]`, `stopWake`) that admit invalid combinations; one `StopSignal` value. |
| F54 | fixed (fe4b6a0; t_target_pin) | reviewer (security) | An absent target is never pinned to the probe: `verifyProbedFile` runs only when `probedId.isSome`, and the write open is `OPEN_ALWAYS` following reparse points, so a leaf (or a probed file whose id query failed) swapped between probe and open is created or overwritten elsewhere with the elevated token. Open `CREATE_NEW` when the probe saw `okAbsent`; refuse when the probe saw a file with no id. (A swapped parent directory remains F37.) |
| F55 | fixed (575efec; t_engine_slots poll log) | reviewer (liveness) | `Endpoint.poll` has no production caller (tests only). |
| F56 | fixed (575efec t_cancel_real; aca5495 e2e .hang. source) | reviewer (liveness, harness) | No test fails if the stop event's wiring (`cli` passing `stopWaitable()`, the handler's `setEvent`) or the real `Win32File.cancel` is removed: `t_interrupt` stops on the loop-top flag, `t_overlapped`'s cancel check passes with a no-op cancel. |
| F57 | fixed (7995297; t_admit) | reviewer (design) | `Route` is shared by both roles, so `cli.openSource`/`openTarget` regained `raiseAssert` arms for combinations `admit` makes unreachable (F14 regression in kind). |
| F58 | fixed (7995297; t_admit, e2e refusal text unchanged) | reviewer (design) | The target's spelling refusal is decided twice (`cli.runCopy` early, then inside `admit`), the second unreachable. |
| F59 | fixed (7995297; t_nobuf decorated notice) | reviewer (design) | `cli` reads `Win32File.buffered`/`bufferedWhy` and composes the notice, past `OpenInfo`; a decorated endpoint hides it. |
| F60 | fixed (a6cb28e; OverlappedEndpoint) | reviewer (design) | The overlapped transfer methods are hand-forwarded in `win32file`, `win32device` and `faults`; one intermediate base. |
| F61 | fixed (a6cb28e; t_nobuf copyFacts and idempotent finish) | reviewer (design) | `faults.withFaults` copies Endpoint fields by hand (a new field is dropped in the seam build), and `FaultEndpoint.finish` returns a substituted error without re-settling `io.res` (breaks idempotent finish). |
| F62 | fixed (5330993; WinddBuild_selftest) | reviewer (harness) | `dev.ps1` sets `WINDD_ALLOW_DIRTY=1` in the caller's process and never restores it; host scripts run later in the same shell accept a dirty exe. |

### Low (deferred)

| id | status | verdict | finding |
|----|--------|---------|---------|
| F63 | fixed (cd549ba; engine allocation test) | reviewer | Stage buffer always allocated (`wmax + unit`) even when nothing stages. |
| F64 | refuted (stale: initInterrupt returns the event failure) | reviewer | `stopEvent` creation failure unchecked (falls back to loop-top stop). |
| F65 | fixed (cd549ba) | reviewer | `ERROR_IO_INCOMPLETE` unused. |
| F66 | fixed (0955f5c; .swap. e2e) | reviewer | `ekTargetChanged` has no e2e through the real entry. |
| F67 | fixed (ba34095; t_spelling) | reviewer | Reserved-name reroute builds `.\C:\x\com1` on OS builds that map directory-qualified names; the `nul.txt` comment is stale and the null-device rule depends on `GetFullPathNameW`'s OS-specific mapping. |
| F68 | fixed (59cc143; Tools_selftest) | reviewer | `tools/version.ps1` and the gate timeout have no self-test; `version.ps1` silently accepts non-matching tags. |
| F69 | fixed (ba34095; t_target_pin) | reviewer | Zero-write probe can clobber a file grown between `readInfo` and the probe. |
| F70 | fixed (ba34095; t_low2_win32, same defect as F35) | reviewer | `queryIdentity` drops a `:stream` suffix past ~1024 chars (false refusal only). |
| F71 | fixed (ba34095; t_low2_win32; the IOSB stays caller-owned on a refused wait) | reviewer | `win32handle.settled` ignores a failed wait and may read a pending IOSB. |
| F72 | fixed (ba34095; t_low2_win32, same defect as F30) | reviewer | `win32inventory.openZero` returns before the caller reads `GetLastError`. |
| F73 | fixed (cd549ba; t_plan_needs, FileOptions; Io state and the endpoint.nim split: RFC-0007 s33; truncateTo deleted: RFC-0007 s24) | reviewer | `Io` protocol leaks (public state, `stDone` without settling); engine imports win32 for the wait; `endpoint.nim` mixes interface and vocabularies; `truncateTo` policy split between plan and engine; `needsTargetRead` walks the whole schedule; `openFile` positional bools; `windd list` error path. |
| F74 | fixed (59cc143; per-file timeout, mutex, Mount-TestVhd, conpty; t_status item stale; spawn had no realistic leak; t_overlapped_handle still needs elevation) | reviewer | Harness: `list_e2e` IEC tolerance a whole unit; `check` inside `t_manual_wait.fleet`; `t_status` interval tests unanchored; `dev.ps1` needs `#requires -Version 7`; `Mount-TestVhd` leaves the image attached on timeout; no per-test-file timeout; `StartsWith($repo)`; nimcache has no lock; `conpty`/`spawn` error-path leaks; `t_overlapped_handle` needs elevation. |

Out of scope (recorded, not counted): NTSTATUS in `WinddError.code` (F31,
RFC-0007 s11a1); unpaired surrogates in argv; `deviceTypeClass` default;
`fsutil` without timeout in `bigfile.nim`; un-cancellable hung writes (by
contract).

### Round 2 fix plan

Serial, one container agent at a time, each merged before the next:
1. R2a: F51, F55, F56 (cancel part) — total cancel, independent drains,
   engine polls before waiting, a real pending-read cancel test.
2. R2b: F52, F53, F56 (stop part) — `StopSignal`, `CancelSynchronousIo` on
   the duplicated main thread, stop-aware `ioctl` wait, a second Ctrl+C
   escalates to the default handler, tests that pin the wiring.
3. R2c: F54 — target pinned to the probe.
4. R2d: F57, F58 — role-specific routes, one dst refusal.
5. R2e: F60, F61 — overlapped base, decorator forwarding and re-settle.
6. R2f: F59 — buffered notice through `OpenInfo`.
7. R2g: F62 — dirty-build env not leaked (no container).

Round 2 gate: container suite 39/39 at 84c66fd (gate worktree); host.yml run 40596008381 at 84c66fd success.

## Round 3 (delta `21869a3..84c66fd`)

Five sonnet reviewers (engine/cancel/stop, Win32 and target open, security,
design, liveness and tests). No Critical or High. Most findings are defects
in the round-2 fixes, chiefly F52's main-thread `CancelSynchronousIo`, which
reaches any synchronous call rather than only the pre-copy ones.

### Medium

| id | status | verdict | finding |
|----|--------|---------|---------|
| F75 | fixed (f440e97; t_interrupt_handler region, e2e .stall.) | reviewer (engine, security, liveness; from F52) | The Ctrl+C cancel is not scoped. `CancelSynchronousIo` hits whatever the main thread is in: the write probe's restoring `setEof(0)` (leaves a unit of zeros, the message saying so is dropped), the engine's final `setEof`/flush (the event is set before the cancel, so the woken main thread reaches them first), and the summary/message write. Conversely a press during the pre-copy phase that lands between calls is only seen at the loop top, after `setEof(truncateTo)` has already truncated an existing target; and `win32handle.settled` waits INFINITE, unreached by either wake. |
| F76 | fixed (f1986ed; t_stop_class, t_stop_wait, t_engine_slots) | reviewer (engine, design; from F52/F53) | "Aborted by the stop" is inferred at report time from code 995 plus the live global flag (`errors.abortedByStop`), not recorded where the abort happened: an independent 995 on a write (never cancelled) or read becomes exit 4 "interrupted" if Ctrl+C was pressed before the report; `win32device.bailOnStop` fabricates a 995; the device queries fold an abort into "not answered"; the stop signal is read from the global in `complain`/`report` but passed as a value elsewhere, with `noStop()` defaults on copy-path procs; `copyClass` and `runCopy` classify the flush twice. |
| F77 | fixed (3a4c5c4; e2e .blockopen. CancelSynchronousIo, .hang. trace sync, installInterrupt checked) | reviewer (liveness) | No test reaches `CancelSynchronousIo` through `windd.exe`, and the cli's stop classification (complain, report, copyClass, flushAborted) can be disabled with every test green; `installInterrupt`'s `DuplicateHandle` is unchecked and untested; the `.hang.` e2e syncs on `sleep(500)` and can pass through the loop-top flag. |
| F78 | fixed (3a4c5c4; t_stop_device oplock ioctl and settled) | reviewer (liveness) | The stop plumbing in `devquery.ioctl` and `openDevice` is untested (removing `stop` from any call stays green), and the `t_stop_wait` header wrongly says a pending ioctl cannot be constructed (`FSCTL_PIPE_LISTEN` on an overlapped pipe server pends). |
| F79 | fixed (c44da01; t_target_pin dangling link) | reviewer (Win32, security; from F54) | A dangling symlink typed as `of=` probes absent, then `CREATE_NEW` + `FILE_FLAG_OPEN_REPARSE_POINT` collides with the link: refused as "target changed" with no reason, though nothing raced. Refusing is right; the diagnosis is wrong and the RFC does not say it. |
| F80 | fixed (c44da01; t_open_plan matrix) | reviewer (design, Win32, security, liveness; from F54) | The target open matrix (role x disposition x probe) is a tuple-case plus post-hoc conditionals inside `openHandle`/`openOnce`, untestable without a file; `openFile(probed = Probed())` defaults to "file, no identity", a trap; `Probed` carries members the open ignores. The "now a reparse point" attribute check compares a handle that followed links, so it never sees a symlink/junction swap (the identity compare does), is untested, and can falsely refuse a file a sync engine turns into a placeholder. |
| F81 | fixed (503dfc8; t_faultmethods, t_nobuf facts) | reviewer (design, liveness; from F61) | Endpoint facts are held three times (base fields, adapter fields, `OpenInfo` via `describe`); the decorator still hand-forwards methods, so a base method added later is served by the not-implemented default in the seam build only; the `fields` count check fails on a legitimate new field instead of pinning the method set. |
| F82 | fixed (503dfc8; t_admit, e2e t_endpoints ordering) | reviewer (design; residue of F58) | The target device refusal still has two routes: `spellingRefusal` (Option) before any probe, plus a probe taken only for its trace line, while `admitTarget` produces the same text for `okStorageDevice`; the ordering contract is implicit. |

### Low (deferred)

| id | status | verdict | finding |
|----|--------|---------|---------|
| F83 | fixed (c9a40a0; t_stop_signal; interruptDone race fixed by reasoning, no deterministic test; globals: RFC-0007 s30a, one private `Interrupt` object) | reviewer | `interrupt.nim` state is loose globals; `interruptDone` closes `mainThread` racing the handler's read; `stopSignal()` before init yields a wake-less signal; `initStop`'s assertion text. |
| F84 | fixed (RFC-0007 s29a, the awaitRead fallback; t_stop_wait, t_engine_slots; finishWin32Io item wontfix: unreachable, a test passed on the old code) | reviewer | `waitFailed` paths: `awaitRead` falls back to a stop-blind `finish`; `finishWin32Io` settles a record whose `GetOverlappedResult` failed without re-checking it is no longer pending (no realistic trigger). |
| F85 | fixed (c9a40a0; HangIo removed; the wait: RFC-0007 s29a; Waitable move and stop's import: RFC-0007 s12a; free procs serve the pre-endpoint probe) | reviewer | `win32io` keeps free procs beside `OverlappedEndpoint` for the pre-endpoint probe; `HangIo` reimplements event creation; `awaitRead`/`awaitOverlapped` duplicate wait-with-stop; `stop.nim` imports `endpoint` for `Waitable`. |
| F86 | fixed (58153d2; t_nobuf; bufferedWhy left: keeping the code would change pinned notice text) | reviewer | `bufferedNotice` has two overloads with different newline rules; `bufferedWhy` keeps only the message. |
| F87 | fixed (ba34095; t_target_pin, t_open_plan; link:stream refused, excl delete race, RFC documents identity-less refusal; buffered CREATE_NEW retry left: no known filesystem triggers it) | reviewer | Target open edges: the buffered retry of a `probedAbsent` target after a `phOpen` fallback repeats `CREATE_NEW`; `conv=excl` racing a delete leaves an empty file; an identity-less provider (some SMB/WebDAV) refuses an existing target with no documented escape; `of=link:stream` lands on the link object. |
| F88 | fixed (0955f5c; t_stop_wait, t_cancel_real, t_engine_slots; handler leak stale; windd list ignoring the stop is by design since F102) | reviewer | Tests: vacuous `t_stop_wait` flag-only case; `t_cancel_real` bad-handle case never finishes the record; no engine `waitFailed` test; `t_interrupt_handler` leaks handles; temp dirs and junctions left by `t_target_pin`; `windd list` ignores the stop. |

### Round 3 fix plan

Decisions (control loop):
- F75: a cancellable region. The main thread marks the pre-copy phase (probe and open of both operands, device queries) as cancellable; the handler, holding the region lock, calls `CancelSynchronousIo` only while the main thread is inside it, so a cancel can never reach the copy's finalisation, the write probe's restore, or the report. The write probe (write + restore) is a non-cancellable sub-step. The stop is checked when the region closes, before the target is opened for writing and before `setEof(truncateTo)`, so an aborted run never creates or truncates the target. `settled` waits on {handle, stop wake} inside the region. Ctrl+C contract: opening and reading stop; writes, the final length fix and the flush complete; a second press forces.
- F76: an `ekStopped` error kind built where the abort is observed (the region wrapper, the engine's cancelled read, a device query that saw the stop); writes and allocation never produce it; device queries return an abort as an error; one `StopSignal` per run, passed explicitly (no defaults on copy-path procs; `windd list` names `noStop`); `copyClass(copyErr, flushErr, earlyEnd)` classifies each error once.
- F80: a pure `openPlan(role, disposition, pin)` with `TargetPin = absent | present(id, attrs)` required for the target; the reparse attribute check is removed (the identity compare covers swaps).

Serial agents:
1. R3a: F75.
2. R3b: F76.
3. R3c: F77, F78 (+ the `.hang.` sync from F77).
4. R3d: F79, F80.
5. R3e: F81, F82.

Round 3 gate: container suite 42/42 at 1a3b3da (gate worktree); host.yml run 40610349586 at 1a3b3da success.

## Round 4 (delta `84c66fd..1a3b3da`)

Five sonnet reviewers (engine/cancel/stop, Win32 and target open, security,
design, liveness and tests). No Critical or High; no unintended-write path.
F89-F94 are defects in the round-3 fixes (F75, F76, F79, F80); F95-F98 are
design findings on the round-3 refactors. Round 4 is the checkpoint.

### Medium

| id | status | verdict | finding |
|----|--------|---------|---------|
| F89 | fixed (4cdf08e; t_interrupt, t_interrupt_handler) | reviewer (engine, security, liveness; from F75) | A press that lands between two pre-copy calls cancels nothing (one `CancelSynchronousIo` per press) and nothing checks the stop before the next call, so the target open still runs and creates the file, and a blocking next call (dead share, oplock) is not interrupted; the second press then kills the process, possibly inside the shielded write probe. |
| F90 | fixed (ab38ead; t_probe_stop, t_interrupt) | reviewer (liveness, Win32, engine; from F75) | The source read probe in `probeUnbuffered` is an overlapped read waited in `GetOverlappedResult(bWait=TRUE)`: neither `CancelSynchronousIo` nor the stop reaches it, contrary to the region's stated coverage. |
| F91 | fixed (4cdf08e; t_interrupt, t_target_pin) | reviewer (engine, security; from F75/F76) | A stop that aborts the target open after `CREATE_NEW` created the file leaves an empty target unreported ("interrupted while opening" only); the RFC says the message says so. |
| F92 | fixed (ab38ead; t_target_pin) | reviewer (design, Win32, engine, security; from F79) | The dangling-link re-probe in `openHandle` swallows its error: a stop (or any probe error) during it is reported as "target changed" (exit 1) instead of exit 4 or the real error. |
| F93 | fixed (4cdf08e; t_report_region) | reviewer (design, engine, security, liveness; from F75) | The cancellable region wraps all of `openOperands`, so `report`/`usageFail` and the trace writes run inside it and a press can cancel a diagnostic. |
| F94 | fixed (ab38ead; t_open_plan, t_target_pin) | reviewer (design, Win32; from F54/F80) | A target whose identity cannot be read is reported as `ekTargetChanged` ("target changed while opening") although nothing changed; and with `conv=excl` on an existing file the refusal pre-empts the RFC's exit 2. |
| F95 | fixed (RFC-0007 s29a, the wait, and s29b, the conversion; t_stop_wait, t_stop_class; deferred there by Corey's decision at the round 4 checkpoint) | reviewer (design) | The stop-aware wait is implemented three times (`awaitRead`, `awaitOverlapped`, `settled`) and the stop-to-error conversion is scattered (`observed`, `ioctlFailure`, hand-written `cancelledByStop` blocks, a repeated "stopped propagates" ladder in the device queries, role hard-coded `rSrc`). |
| F96 | fixed (RFC-0007 s31; deferred there by Corey's decision at the round 4 checkpoint) | reviewer (design) | `OpenPlan` is a configuration record (three redundant booleans) while the decision table (error code x leaf facts -> changed / refused / error) still lives in `openHandle`, untestable without I/O. |
| F97 | fixed (RFC-0007 s30a, the region and shield are a value reached through `StopSignal`, the raw procs unexported, `nonCancellable` deleted, and s30b, the test that fails if the shield is removed; t_stop_signal, t_interrupt_handler, t_probe_shield; deferred there by Corey's decision at the round 4 checkpoint) | reviewer (design, liveness) | The region and shield are process globals reached by `win32file` importing `interrupt`, while the stop is otherwise a passed value; the raw enter/leave procs are exported, the `nonCancellable` template is unused, and no test fails if the shield is removed from `probeUnbuffered`. |
| F98 | fixed (RFC-0007 s32; deferred there by Corey's decision at the round 4 checkpoint) | reviewer (design, liveness) | `Endpoint.facts` is public and mutable (tests mutate it) and copied by value into the decorator; the decorator contract is pinned by text-scanning `endpoint.nim` for `{.base`, and the `fHang` forwarding branches are uncovered. |

### Low (deferred)

| id | status | verdict | finding |
|----|--------|---------|---------|
| F99 | fixed (cd549ba; targetPin raiseAssert: RFC-0007 s31) | reviewer | `admitTarget(Option[ObjectKind])` guarded by `doAssert`; `targetPin`'s `raiseAssert`; cli's `Result[_, int]` "already reported"; defaulted parameters before a required `stop`. |
| F100 | fixed (cd549ba; the first encoding, `ekStopped`, gone: RFC-0007 s29b; the second, `Outcome.stopped`, is now one arm of `Outcome.ending`: RFC-0007 s27a; `interruptedText` is gone and `interruptedWhileOpening` has its producer in `Setback.$`) | reviewer | Stopped has two encodings (`Outcome.stopped`, `ekStopped`); `interruptedText` arms and the stopped-flush `copyClass` arm have no producer but are pinned by tests. |
| F101 | fixed (ba34095; t_low2_win32; FileIdInfo cancel has no test; settled cannot be bounded while the request is pending) | reviewer | `queryIdentity`'s `FileIdInfo` cancel falls through to the index identity; `settled` can hang if the cancel does not take and reads the IOSB on `WAIT_FAILED`; `conv=excl` racing a delete leaves an empty file. |
| F102 | fixed (cd549ba; t_cli_install) | reviewer | `installInterrupt` failure is fatal also for `--help`/`--version`/`list` and possibly no-console runs; `windd list` swallows the first press and exits 0. |
| F103 | fixed (0955f5c; dangling-link e2e, stall waits on the stop; left: ioctl pre-issue path, handler negative waits, observed at Nt sites, each needing a signal no seam gives) | reviewer | Tests: `observed` at probe/openDevice and the Nt call sites unpinned; no e2e for the dangling-link refusal; `t_stop_device` ioctl case may pass via the pre-issue check; temp files and links left; negative waits anchored by a 20-retry positive case; `.blockopen.`/`.stall.` timing margins; near-tautological facts test; order-pinning logs. |

### Checkpoint trend

| round | in-scope C/H/M | from the previous round's fixes |
|-------|----------------|----------------------------------|
| 1 | 26 | n/a |
| 2 | 12 | most (not counted one by one) |
| 3 | 8 | all (F75-F78 from F52, F79-F80 from F54, F81 from F61, F82 from F58) |
| 4 | 10 (6 defects, 4 design) | 6 defects + the design findings on the round-3 refactors |

### Round 4 fix plan

Corey's decision at the checkpoint: fix the defects F89-F94, defer the design findings F95-F98 to RFC-0007, then a verify-only round 5 of the fix delta.

Decisions (control loop):
- F89, F93: the cancellable region narrows from all of `openOperands` to each blocking call (a probe, an operand open), with the stop checked before each. Reports, usage failures and trace lines run outside it, so a press cannot cancel a diagnostic and a stop seen before the target open never creates the file. While the region is open the handler repeats `CancelSynchronousIo` on a short period until the main thread is done, closing the gap between a check and the call it guards.
- F90: the source read probe waits on {io.wake, stop}, cancels and finishes, through an existing stop-aware wait and not a fourth copy.
- F91: an open that created the target and then failed on a stop says so ("the empty target ... was created").
- F92: the re-probe's error is returned.
- F94: unreadable identity becomes `ekTargetRefused`; conv=excl needs no pin, so an existing target gets the RFC's exit 2.

Serial agents:
1. R4a: F89, F93, F91.
2. R4b: F90, F92, F94.

Round 4 gate: container suite 44/44 at b0ff1a7 (gate worktree); host.yml run 41176011838 at b0ff1a7 success.

## Round 5 (verify-only, delta `1a3b3da..b0ff1a7`)

Two sonnet reviewers, read-only, one claim at a time for F89-F94 from the real entry point. No Critical, High or Medium: every fix does what it claims, except that an unidentified conv=excl target has no end-to-end vector (no seam fakes a no-identity probe; pinned by the plan table and unit tests through the real `openTargetFile`). The review is at its floor.

### Low (deferred)

| id | status | verdict | finding |
|----|--------|---------|---------|
| F104 | fixed (0955f5c; t_probe_stop) | reviewer | `t_probe_stop` "a read that completed before the stop": the stop is set before the open, so the outcome depends on a disk read not being cancelled. It can flake if the cancel lands, and it passes with F90 removed. Fix: a `probeHandle` pipe already holding a unit, so the read completes at issue. |
| F105 | fixed (0955f5c; t_target_pin) | reviewer | The buffered-reopen `identityUnreadable` refusal has no test; reverting it to `ekTargetChanged` stays green. |
| F106 | fixed (ba34095; t_target_pin) | reviewer | `Opened.created` comes from the probe alone: conv=excl where the file vanished after the probe, then a stop after the open, omits the empty-target note. |
| F107 | fixed (ba34095; t_device_target_stop; exit 1 at both timings) | reviewer | A refused device target (`of=disk:0`, `vol:X`) with a press during its zero-access probe drops the stop and prints the usage refusal, while an earlier press exits 4: the exit depends on timing. |
| F108 | fixed (0955f5c; t_report_region; a trace append cannot be made to block, so that item has no pin) | reviewer | `t_report_region` pins only the probe-failure report; the target-open report, usage failures and trace lines are unpinned. No e2e reaches a stop aborting the buffered reopen itself. |
| F109 | fixed (cd549ba; t_plan_refusal_text; text only, no end-to-end path) | fix agent L2 | A plan-level refusal after the open created the target leaves an empty file and no note saying so. |

### Environment note

During this round the host ran out of commit charge (a Python process unrelated to this work held 57 GB private), so three container starts failed with "insufficient system resources". On the next run `t_interrupt` wedged in the existing `extendSparse` setup of the conv=notrunc vector, before any windd process started and with no scratch progress for 10 minutes. The cause was not established. The immediate rerun and the full gate both passed. If it recurs, look at `extendSparse`'s `execCmdEx("fsutil ...")`, which has no timeout.

### Trend

| round | in-scope C/H/M | from the previous round's fixes |
|-------|----------------|----------------------------------|
| 5 | 0 | 0 (5 Low) |

## Low-findings round (Corey's request, after the floor)

Corey asked for the deferred Lows to be fixed now. Serial batches, each on its own branch:

| batch | findings |
|-------|----------|
| L1 parsing and text | F27, F28, F29, F32, F33, F34, F36, F86 |
| L2 Win32 and open edges | F30, F35, F37, F67, F69, F70, F71, F72, F84, F87, F101, F106, F107 |
| L3 cli, engine and types | F47, F50, F63, F64, F65, F73, F99, F100, F102 |
| L4 interrupt and trace | F38, F45, F83, F85 |
| L5 tests | F43, F46, F48, F66, F88, F103, F104, F105, F108 |
| L6 tooling and host | F39, F40, F41, F42, F44, F68, F74 |

Left with the document that owns them: F31 (RFC-0007 s11a1); F49 (a constraint on RFC-0005, not a defect in this surface). A verify-only round and the full gate follow the last batch.

## Round 6 (verify-only, delta `b99260c..affa441`, the Low-findings fixes)

Two sonnet reviewers, read-only: product code, then tooling, host scripts and tests. No regression that can write where it should not or lose data; the three-window `needsStage`/`needsTargetRead` shortcut holds. One Medium, in the host scripts.

| id | status | verdict | finding |
|----|--------|---------|---------|
| F110 | fixed (1c19fd0; t_trace) | reviewer, Low | `traceTargetRefused` (F38) tests the raw `WINDD_TRACE` string: `//./PhysicalDrive1` and `/\.\PhysicalDrive1` are not refused, and `CreateFile` treats `/` as `\`, so trace text can reach a device. `faults.nim` has the same check. |
| F111 | fixed (1c19fd0; HostGuards_selftest) | reviewer, Medium | `Remove-DemotionUser` deletes any account named `windd-test-user` with no ownership check: on a machine where the UAC linked token works, `Initialize-DemotionUser` and its description guard never run, then the host scripts' `finally` removes a real account of that name. |
| F112 | fixed (1c19fd0; normal path run; a live Ctrl+C not exercised) | reviewer, Low | Ctrl+C during `dev.ps1 test` releases the lock but may leave the container running on the shared nimcache volume, so a second run can overlap it. |
| F113 | fixed (1c19fd0; Tools_selftest) | reviewer, Low | The `Global\` mutex has the default DACL: after an elevated run, a non-elevated run gets an uncaught `UnauthorizedAccessException` instead of a clear message. |
| F114 | fixed (1c19fd0) | reviewer, Low | `dev.ps1 test <absolute in-repo path>` throws from `Join-Path`; it fails closed with an unhelpful error. |
| F115 | fixed (1c19fd0; t_report_region, red 20 of 20 under the mutation) | reviewer, Low | Removing the settle sleep weakened `t_report_region`: the drain can beat the cancel, so the test may pass with reports cancellable again. |
| F116 | fixed (1c19fd0; t_scratch) | reviewer, Low | `tests/support/scratch.nim` `wide` decodes UTF-8 as Latin-1, so a non-ASCII temp path leaks scratch trees; `scratchDir("", n)` would register the whole temp directory for removal. |

Final gate: container suite 53/53 at 1c19fd0 (gate worktree); host.yml run 41232301636 at 1c19fd0 success, all 10 host gates; host.yml run 41231159364 at affa441 success. No finding is open: 105 fixed, 6 deferred (F31 and F95-F98 to RFC-0007, F49 to RFC-0005), 3 refuted, 2 wontfix (F37, F84). Recounted from the rows after RFC-0007 fixed F31 and F95-F98 (F84 is fixed too, by s29a): 111 fixed, 1 deferred (F49, to RFC-0005), 3 refuted, 1 wontfix (F37).

## Amendments

- Exit 6 joins RFC-0001's exit table (0 success, 1 refusal, 2 setup failure, 3
  mid-copy, 4 interrupted), which keeps its text and its meanings: 6 is an internal
  error, a Defect or a CatchableError that escaped the shell. Added by RFC-0007
  s2b; the row and why 6 are in `docs/rfc/0007-base-hardening.md`, "Exit table
  change".
