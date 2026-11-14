+++
type    = "review"
id      = "0002-review"
title   = "RFC-0002 safe device writes — code review ledger"
state   = "floor"
profile = "rfc-flow@6"
+++

# RFC-0002 safe device writes — code review ledger

RFC: `docs/rfc/0002-device-writes.md` (id 0002). Wiring precondition:
`0002/wiring = proven` at 11eb106 (four audits; host.yml run 43031532221 green).

## Surface (fixed for the whole loop)

- Range: `011c889..27a9656` (RFC-0002 ready, to the wiring close).
- Paths: the files that range changes under `src/windd.nim`, `src/windd/**`,
  `tests/**`, `tools/**`, `dev.ps1`, `.github/workflows/**`.
- Excluded: `src/vendor/`, and `docs/` other than as the contract the code
  is measured against.

Status values: open | fixed | deferred | wontfix | refuted | out-of-scope.

## Rounds

- Round 1: full surface at 27a9656. Six sonnet reviewers: property 2
  correctness (guard, facts, inventory), property 1 correctness (the write
  session, lock, cli), security, design and ergonomics, liveness, tests and
  host harness.
- Round 1 verification: no reviewer reported a Critical or High. The control
  loop checked the Mediums against the code; results are in the Status column.

- Round 1 fixes: five worktree agents, merged at c910fc2 (delta 520e29b..c910fc2). F8, F9, F10 and F12 (design refactors of the write session) followed, serialized, as worktree agents: F8 in two parts (8664a3b, bd5cdcd), F9 707e055, F10 ec15b18, F12 2700c35. Two certify runs found five unit tests still reading the pre-F8 route (1e222d4, 7d8ef27). Main 7d8ef27 is CERTIFIED (20.5 min, WINDD_TEST_TIMEOUT_SEC=900): every round-1 Medium is fixed.
- Round 2: delta 520e29b..7d8ef27, judged against the surface. Main e030b62 (the t_guards type fix on top) is CERTIFIED (32.6 min, run with WINDD_TEST_TIMEOUT_SEC=900: the host was loaded by other work, and t_compile_rules overran the flat 300 s at any sha, 27a9656 included, at 336 s against 167 s when it certified; full rules sweep 807 s inside its own 924 s bound).
- Round 2 fixes: R1 790709c, R3/R10/R13 bf5a292, R4 6b716f2, R5 38c3b13, R6/R7/R11 56b4e09, R8 d3b19e9. A certify of d3b19e9 failed on the t_compile_rules position-swap anchor that R8 moved; 4ced3a9 restored the anchored line (same value). Main 4ced3a9 is CERTIFIED (18.3 min, WINDD_TEST_TIMEOUT_SEC=900).
- Round 3: delta 7d8ef27..4ced3a9, judged against the surface.
- Round 3 fixes: T2 09a6055, T6/T7/T9/T11 d64826b, T1/T3/T4/T8 1e10b8e, T5/T10 92bf1e1 (worktree agents, merged). Main 2a2d6df is CERTIFIED (16.9 min, WINDD_TEST_TIMEOUT_SEC=900).
- Round 4 (operator checkpoint): delta 4ced3a9..2a2d6df, judged against the surface.
- Round 4 checkpoint: Corey chose to keep looping with full rounds. Round 4 fixes: U5/U6/U8 452bac8, U1/U3/U4 82b40f4, U2/U7/U9 76d70ce, re-export 26f4561. Main 43543a7 is CERTIFIED (16.3 min, WINDD_TEST_TIMEOUT_SEC=900).
- Round 5: delta 2a2d6df..43543a7, judged against the surface.
- Round 5 fixes: V4/V5 a051168, V1/V2/V3/V6 d660da3. Main c7d1737 is CERTIFIED (15.3 min, WINDD_TEST_TIMEOUT_SEC=900).
- Round 6: delta 43543a7..c7d1737, judged against the surface.
- Round 7: delta c7763de..37ded5c, judged against the surface.
- Round 8: delta 6bbe511..cfbe91e, judged against the surface.
- Round 9: delta 0e5558c..d8187f1 (the round-8 fixes, and the strict-mode fix found by host.yml run 43140775891), judged against the surface with host.yml run 43145205499 (d8187f1, all 16 gates pass) as evidence.
- Round 10: delta f358c58..c358ec0, judged against the surface with the host.yml run at its head as evidence.
- Low sweep (operator: "yup fix lows now"): all 44 open Lows dispositioned, fixes merged 2fc2e4f..45359f7 (fixed, or wontfix/deferred with a reason in the row). Certify and host.yml run 43547242868 at 45359f7.
- Round 11: delta 8aed457..45359f7 (the Low fixes), judged against the surface: no Low fix may introduce a Critical, High or Medium. 45359f7 CERTIFIED (18.2 min). Two Mediums (AB1, AB2).
- Round 12: delta 45359f7..419e628 (the round-11 fixes): 0 Critical, High or Medium.
- Verify-only (AC1-AC5): delta bd2deb5..4a8898b plus 12f47c6, every AC row confirmed fixed. One Medium: 12f47c6 relaxed s11's reader assert to near-vacuous (host.yml run 43547242868 had failed on the reads after the dismount, which are expected); 935bde9 asserts instead that the reader is running as the write starts. Certify 419e628 CERTIFIED (14.8 min). host.yml run 43551474317 at 4a8898b passed (the SMB vector's first run). The sweep closes at 1ee9f90: CERTIFIED (19.8 min), host.yml run 43565084712 passed.

## Round 1 findings (surface at 27a9656)

### Medium

| # | Lenses | Where | Finding | Status |
|---|---|---|---|---|
| F1 | guard, liveness, security | win32system.nim:217-222, sysfacts SystemFacts.host | Only the first VHD host volume is kept (`hosts.get[0]`). A differencing-VHD boot chain with a parent on another disk leaves that disk unguarded. An all-empty-name reply reads as "not VHD-booted". | fixed ac34428: host is Option[seq[string]]; every host entry resolved; all-empty names unread (t_system_facts, t_guards) |
| F2 | guard | sysfacts.nim:79-81 winPath, win32system pagefileVolumes/dumpVolume | A `\??\Volume{G}\pagefile.sys` entry becomes the relative path `Volume{G}\...`, which GetVolumePathNameW resolves against the cwd: the pagefile is attributed to the wrong volume. | fixed 834061e: winPath maps \??\Volume{; pure resolvablePath; any other shape is unread (t_system_facts) |
| F3 | security | holderwords.nim:60-80, inventory render mount points | Holder image names and handle paths (chosen by any user process) and mount points print raw: C0/C1, ESC and bidi controls reach the elevated console. | fixed 0a2d252: pure printable.nim on holder words, mount points, problems, interface names (t_printable, t_holderwords, t_inventory_render) |
| F4 | design, write | cli.nim:335, devicewrite updateFailedLine | The failed partition-table update warning is suppressed under status=none (exit 0, no signal), and says "written and flushed" even when the flush failed. The status=none suppression is what the RFC states (0002:793). | fixed 2060bba + RFC 4b835da: printed under every status=, worded by writtenAndFlushed (t_device_write_session) |
| F5 | design | devicewrite.nim:342, withHolders, win32lock lockFailure | The holder walk scans every member volume but words the result under the busy one; the error names the GUID path the user never typed. | fixed 361f2ca: walk gets the busy member only; lockFailure names memberWord (t_device_write_session); the operator kept the "locking target E:: ..." wording (2026-11-11) |
| F6 | tests | mutation.yml:95-96 | Any non-zero exit prints KILLED: a build, fixture or precondition failure reads as a measurement. | fixed b3bc4d2: expect input; KILLED needs the FAIL marker and the vector; else INCONCLUSIVE (10 harness cases) |
| F7 | tests | device_guard_e2e.ps1:679-695, 815 | When the renumber race does not reproduce, the pin vector is a Skip and the run still passes on CI. s28 chose to report the race state in the marker. | fixed d2d00c2: up to 5 swap attempts, then Skip-OrFail (operator: bounded retries) |
| F8 | design | guard Clearance, admit DstKind, openplan DevicePlan.volume, devicewrite Session.volume, win32lock LockOn.lent | "Is a volume target" is encoded five ways with runtime invariants and `doAssert false` arms (cli.openTarget). A case-object Clearance and a dsDevice route remove them. | fixed 8664a3b + bd5cdcd: Clearance is a case object (ckDisk/ckVolume; extent and member for a volume only); DevicePlan holds one WriteTarget; DstRoute is dsStream(StreamRoute) or dsDevice(TargetKind), and openTarget takes a StreamRoute, so the doAssert arm is gone; Session.volume gone; win32lock lockSet/lockLent, a lent lock of one member by construction (t_target_join, t_admit, t_win32lock, t_device_write_session); 1e222d4 repairs t_probe_shield and t_target_pin |
| F9 | design | devicewrite.nim (stillConfirmed, memberWord, lockedLine, withHolders, steps 2 checks), probe.diskPinThroughDisk vs devicewrite.realPinOfDisk | Pure decisions sit in an I/O module; the disk-pin-by-number read exists twice. | fixed 707e055: pure writecheck.nim (stillConfirmed, lockedLine, withHolders, holdersEvent, writtenAndFlushed, updateFailedLine, diskPinMatches, volumeExtentMatches; 7 rules rows; t_writecheck in pureTests); one pin read by number, win32inventory.readDiskPinOf, used by probe and the session (the probe now opens through openZero) |
| F10 | design | devicewrite DeviceOpener (10 ops), writeSession (14 params), blocking vs cli.blockingStep | The session's seams are too fine; one template is duplicated. | fixed ec15b18: writeSession(c, job: WriteJob, stop, tr, phase, ports: SessionPorts) from 14 parameters; DeviceOpener is the write handle's 8 ops, DiskReads the reads by number; one `blocking` template in stop.nim (t_device_write_session, t_stop_signal, t_device_target_stop) |
| F11 | design | refusal.nim:256-273, guard unreadOf | Unread refusals never say which fact or volume was unread, so the user has no pointer. | fixed dc434cd: Unread carries the disk problem, the volume and its problem, or the fact role (t_guards) |
| F12 | design | openplan.sizeCheck | sizeCheck fabricates an EndpointInfo that can drift from the real open's. | fixed 2700c35 + RFC 485032c: one size rule, plan.fitsRefusal, called by plan at step 3 and before the prompt with guard.capacity; openplan.sizeCheck and its fabricated EndpointInfo deleted; a stream bounded by count= is now refused before the prompt too (t_plan_refusal_text, t_device_write_session; s31 mutation re-measured KILLED in capacity) |
| F13 | tests | tests/host/*.ps1 | Shared helpers are copied across four scripts and have drifted (Invoke-Windd init, Complete-Run, Get-PromptToken). | fixed 1bd813d: tests/host/HostRun.psm1 + HostRun_selftest; host.yml step 80, job 145 min |
| F14 | tests | device_guard_e2e.ps1:553-572 | A killed run leaves CrashControl\DedicatedDumpFile changed (local runs only; runners are disposable). | fixed 359f388: restore sidecar written before the change, restored at start and in finally, type kept |
| F15 | tests | t_dd_differential.nim:155-170, 243-258 | Two model deviations take windd's own parse as the oracle. | fixed cd3e668: literal refused list; hand table for B suffixes; kB=1024 mutant gives 26 mismatches |

### Low

| # | Lenses | Where | Finding | Status |
|---|---|---|---|---|
| L1 | write | holders.nim:237-260, 318-343 | An abandoned worker can duplicate from an already-closed process handle after a stop. | fixed 416ef6a (handles of abandoned workers kept open until exit) |
| L2 | write | holders.nim:244-250 | A finished worker still running for 200 ms counts as stalled. | fixed 416ef6a (a worker past its last item is joined, not stalled) |
| L3 | security | holders.nim:300-337 | No total budget on the holder walk. | fixed 416ef6a (10 s walk budget; outOfTime said in the words; t_holders, t_holderwords) |
| L4 | guard, security | diskpin.nim:46-56 | Blank or cloned same-size disks with an empty serial share a pin and a token. | fixed 8b7d8c1 (no Win32 fact tells such disks apart: isWeak(pin), and the prompt says so; token unchanged under d3; t_disk_pin, t_confirm) |
| L5 | guard | guard.nim:155-158 | Source-on-target is disk-wide for a volume target. | fixed 8b7d8c1 (a volume target checks only its member; disk handles and disk writes stay disk-wide; t_target_join) |
| L6 | guard | devquery readVolumePin | A spanned vol: target is refused as unread rather than spanned. | fixed 8b7d8c1 (ProbedExtent: a spanned probe is refused as spanned after the roles; t_target_join, t_disk_pin) |
| L7 | guard | guard.nim:98, 104 | IS_WRITABLE odd errors, and offline disks, read as unread. | wontfix: offline and read-only disks were already excused (writableUnread, t_guards); an odd IS_WRITABLE error stays unread on purpose, since unknown writability must not read as writable |
| L8 | guard | devdesc readExtents | A count/extents mismatch in a successful reply is not a problem. | fixed 8b7d8c1 (a count/entries mismatch is a problem; t_inventory_render) |
| L9 | liveness | refusal.nim:18, 168 | The `rfc0002` PlannedRfc arm has no authoring site. | fixed 7cf9c32 (the authorless rfc0002 arm deleted) |
| L10 | liveness | holderwords.nim:32 | HoldersReport.debugPrivilege is read by nothing in the product. | fixed 416ef6a (debugPrivilege removed; a refused open is already reported as uninspectable) |
| L11 | liveness | cli.nim:330, devicewrite setupFailure | The removable-media policy hint can attach to a failed setup ioctl. | fixed 8941b2d (the hint applies only to a failed write-open; t_device_write_session) |
| L12 | liveness | operands.nim:493 | --yes and --allow-fixed are silently ignored for file and nul targets. | wontfix: the target kind exists only after the probe, and the help labels both switches device-only; refusing would break uniform scripts |
| L13 | liveness, design | help.nim:73, errors exitDoc | The lock schedule is repeated as literals. | fixed 7cf9c32 (help built from lockplan; exitDoc names no schedule; t_errors_render) |
| L14 | design | cli.nim list branch, conv=excl check, list tracer not closed | Session logic in cli. | fixed 8941b2d, 5ca7319 (windd list in listdisks with a closed tracer; conv=excl on a device refused at admission; t_admit, t_listdisks) |
| L15 | design | guard unreadOf vs inventory volumeSet | Unread and spanned checks duplicated. | fixed 34e90bc (volumesUnread and spansAny shared by guard and volumeSet) |
| L16 | design | win32file place helpers | Misplaced helpers; the grow-and-retry loop four times. | fixed 12def34 (place helpers in win32place; one readWide template) |
| L17 | design | help.nim | "(RFC-0002)" in end-user help. | fixed 7cf9c32 (help heading names no RFC; t_errors_render) |
| L18 | design | guard token, prompt to stderr | Weak token for same-model sticks; prompt invisible with stderr redirected. d3 is settled. | wontfix: the token and the stderr prompt are decision d3 |
| L19 | design | devicewrite Session.holding, wTargetChanged words | Redundant flag; the words do not say nothing was written. | fixed 8941b2d, 0925c7f (holding flag dropped; the refusal reads 'target changed while opening, so nothing was written: <target>', verified for files and devices) |
| L20 | security | win32file placeOfHandle | A source over loopback SMB is not matched to its volume (lock fails busy instead). | fixed 12def34 (a loopback share is read as its exported local path via NetShareGetInfo level 2, unread when it cannot be resolved; pure parse in placepath, t_place_path; host path not exercised) |
| L21 | tests | device_write_e2e.ps1:508, 662; device_guard_e2e.ps1:767 | `-notmatch` with an empty GUID is vacuous. | fixed c1a6166, 1b5c4bf (an empty GUID throws or fails the vector) |
| L22 | tests | device_write_e2e.ps1:479 | The background reader's result is not asserted. | fixed c1a6166 (the reader job's counts are asserted) |
| L23 | tests | device_contention_e2e.ps1:79 | maxAttempts duplicated. | fixed c1a6166 (maxAttempts read from lockplan's backoffMs length, an exact-token check) |
| L24 | tests | dd_differential.ps1:178-210 | The host gate also runs windd and ignores its differences. | fixed c1a6166 (windd runs in the differential only with -Compare; its differences are judged by t_dd_differential) |
| L25 | tests | counter.nim | "Nothing calls fetchAdd" is held by prose only. | fixed 4790c0f (the claim is narrowed: no Nim feature holds a cross-module call ban) |
| L26 | tests | t_compile_rules.nim:79-80, 566-590, 2736-2761 | awaitingCaller is an empty mechanism. | fixed 4790c0f (the empty mechanism deleted) |
| L27 | tests | device_guard_e2e.ps1:15-17, unelevated_errors.ps1:159-166 | Stale comments. | fixed c1a6166, 1b5c4bf |
| L28 | tests | t_engine_fuzz.nim:373-380 | The fuzz gate does not assert a non-empty corpus. | fixed 4790c0f (the gate fails on an empty corpus) |

## Round 12 findings (delta 45359f7..419e628, the round-11 fixes): the floor again

Three sonnet reviewers (correctness and security, design, liveness and tests). No Critical, High or Medium. A failed computer-name read fails closed (the share is not local, the place is unread, the guard refuses).

| # | Source | File | Issue | Status |
|---|---|---|---|---|
| AC1 | security, liveness | device_guard_e2e.ps1 SMB vector | Low. A LanmanServer the test started is left running; a share created by a throwing New-SmbShare is not removed; no start-up sweep of a share left by a killed run. | fixed 817a230; the LanmanServer stop runs even when the start times out (935bde9) |
| AC2 | design, liveness | devicewrite isCreateRefusal | Low. Still keyed on an empty context; a contextless sector-size failure passes it (harmless: the hint needs a Win32 cause). | fixed c632d15: `createRefused` is stamped in `deviceOpenFailure` and the hint keys on it; t_low2_win32 asserts the stamp |
| AC3 | design | devdesc fileDeviceDisk*, devquery peSpanned words, guard oneVolume | Low. A test-motivated export (FILE_DEVICE_* belong in win32types); the extent words spelled again in devquery; oneVolume's "one place" comment overclaims (win32lock and inventory build the set too). | fixed c632d15: FILE_DEVICE_* in win32types, one `spannedWords`, `oneVolume` exported from inventory and used by guard and win32lock |
| AC4 | design, liveness | win32place computerName | Low. A third grow loop; the DNS-name arm and the growth path covered nowhere. | fixed c632d15: computerName reads through `readWide` with a pure `nameCount`; the DNS arm and a real growth stay host-only (accepted) |
| AC5 | liveness, tests | t_trace title, contention e2e, HostRun selftest, t_writecheck | Low. A stale title (five counts); no live trace asserts outoftime=; a selftest row that passed before the delta; Test-ElevationRefusal misses Win32Exception code 5; VolumePin inequality on its three fields is not tested directly. | fixed 817a230, c632d15 |

## Round 11 findings (delta 8aed457..45359f7, the Low fixes)

Four sonnet reviewers (correctness, security, design, liveness and tests). No Critical or High; no reviewer found a path where a Low fix admits a write that was refused before. Two Mediums.

| # | Source | File | Issue | Status |
|---|---|---|---|---|
| AB1 | design, security, liveness | HostRun.psm1 ConvertTo-DumpVolumeRef; HostRun_selftest.ps1 | Medium. windd now matches `Volume{` without case (R16), the host mirror still matches it with case, and a selftest row pins the old reading: a lowercase `volume{` dump value makes Get-DumpDisk throw where windd reads the volume. | fixed 079edaa (case-insensitive prefix, four selftest rows) |
| AB2 | liveness | win32place placeOfNt/shareLocalPath; no tests/host vector | Medium. The loopback SMB resolution (L20) runs on no host: only its pure parse is tested, so the Mup path form, the ShareInfo2 read and the source-on-target refusal through a share are unproven. | fixed 079edaa (device_guard_e2e shares a fixture directory, reads it through 127.0.0.1 and the computer name, asserts the source-on-target refusal; fails on CI without SMB) |
| AB3 | design, liveness | t_compile_rules.nim ~1563 | Low. The vendor-lint suite header was deleted with the awaiting-caller suite. | fixed 63b91d2 |
| AB4 | liveness | writecheck holdersEvent | Low. outOfTime is not in the holders trace event. | fixed 63b91d2 |
| AB5 | liveness | t_engine_fuzz gate | Low. The corpus assert passes with only the .head file. | fixed 63b91d2 (cases counted via loadCorpus) |
| AB6 | design | nullendpoint.nim:15, cli.nim:100, win32file bufferedUnit | Low. One Unit(512) and a stale comment missed; an alias of an alias. | fixed 63b91d2 |
| AB7 | design, correctness | guard.nim guard, volumes*; listdisks guardWords; devicewrite write-open hint; devquery readVolumeExtent words | Low. A dead jkSpanned arm after its assert; the one-member set built twice; a pure function in an I/O module; the hint keyed on an empty context; a wrong word for a short extents reply. | fixed 63b91d2 |
| AB8 | security, correctness | placepath isLoopbackServer, win32place | Low. COMPUTERNAME read from the environment (false refusal only). | fixed 63b91d2 (GetComputerNameExW) |
| AB9 | tests | t_writecheck, test constants, holders/holderwords/win32lock layout, t_holders | Low. Operator-only tests with stale titles; FILE_DEVICE_DISK duplicated; layout; the in-flight abandon branch untested. | fixed 63b91d2, except the in-flight abandon branch: wontfix, no seam holds a worker at the deadline without a production test hook |
| AB10 | security, liveness | device_guard_e2e.ps1 probe vectors, scratch key, race retry; HostRun Test-ElevationRefusal | Low. Vectors gated on probes only; no start-up removal of a stale scratch key; a later clean miss masks an earlier setup failure; the elevation fallback matches any "administrator". | fixed 079edaa |

Out of scope: a constant placeholder serial pins as strong; unreadRow(0) for a target with no device number (predates the delta); netapi32 loaded by default search order (needs write access to the exe directory); concurrent e2e runs share the live sidecar path.

## Round 10 findings (delta f358c58..c358ec0, with host.yml run 43151053959): the floor

Four sonnet reviewers, with the elevated run's transcript as evidence (run 43151053959 at 4da56cd, all 16 gates pass; every vector of the delta ran and can fail, including RemoveFailed, both RestoreFailed vectors, the Restore vector and the strict-mode smoke rows). No Critical, High or Medium in any lens. Trend of in-scope Mediums per round: 15, 8, 7, 5, 4, 6, 2, 2, 3, 0.

### Low

| # | Lens | Where | Finding | Status |
|---|---|---|---|---|
| AA1 | correctness, design | HostRun.psm1:186-192 ConvertTo-DumpDriveLetter | Its comment claims dumpVolume's reading, but it accepts `\\?\E:\x` and drive-relative `E:foo` (Nim refuses both as unresolvable) and returns none for `Volume{GUID}` paths (Nim resolves them); the `%VAR%` row never meets the real read, which expands. The vectors write only `X:\` values, so no run reaches the differences. | fixed 1b5c4bf (ConvertTo-DumpVolumeRef follows dumpVolume: None, Unread, Letter, Guid; 26 selftest rows) |
| AA2 | liveness, design, correctness | HostRun_selftest.ps1:141-149, case row; device_guard_e2e.ps1 RestoreFailed vectors | The unelevated Get-HostedRoles smoke row skips a strict-mode throw as well as access denied (the elevated CI row is a hard check); the case-preservation row cannot fail (Check compares with -ne); the RestoreFailed vectors assert no reason and run outside the $dumpRegChanged envelope (only a regression ignoring -Setter would alter HKLM). | fixed 1b5c4bf (only an elevation refusal skips; -cne; RestoreFailed reasons asserted inside the envelope) |
| AA3 | design | device_guard_e2e.ps1:439, 697-720, 808 | A probe body reads $Path by dynamic scope where Invoke-ProbeVector shadows it (equal today); the default -Setter wraps the function in a scriptblock; the Restore vector skips silently when the probe shape fails (the shape vector already failed the run); a non-String Original is restored by no vector. | fixed 1b5c4bf (path passed explicitly; default setter is the function; skips said; every Original kind restored on a scratch HKCU key) |

## Round 9 findings (delta 0e5558c..d8187f1, with host.yml run 43145205499)

Four sonnet reviewers, with the elevated run's transcript as evidence. host.yml run 43140775891 at adf09e3 failed on a strict-mode defect no review round had found (Get-DumpDisk read a property of Get-ItemProperty's $null under HostRun.psm1's Set-StrictMode Latest, introduced in 1bd813d); d8187f1 fixed it and run 43145205499 passed all 16 gates, every sidecar vector included. No Critical or High; no other strict-mode defect found in the four strict modules. Trend of in-scope Mediums per round: 15, 8, 7, 5, 4, 6, 2, 2, 3.

### Medium

| # | Lenses | Where | Finding | Status |
|---|---|---|---|---|
| Z1 | design, security, correctness | device_guard_e2e.ps1:742-769 | The Restore vector writes a probe Original into HKLM while the live sidecar holds {Original=$dumpBefore, Set=$dumpSet}: a hard kill in that window leaves a value neither side covers, so the next start-up refuses the sidecar and the registry stays at a dead fixture path. Use values the live sidecar covers (Original=$dumpSet, Set=$dumpBefore). | fixed 0e06ac3: the Restore vector runs {Original=$dumpSet, Set=$dumpBefore} against $dumpBefore, so every value it can leave is one the live sidecar covers; one counted Vector line |
| Z2 | liveness | HostRun.psm1:185-205; HostRun_selftest.ps1 | No selftest calls the module's I/O functions (Get-DumpDisk, Get-HostedRoles) under its strict mode; the d8187f1 class was found only on elevated hardware. Factor the value-to-letter parse pure and selftest it; add an unelevated smoke call. | fixed 0e06ac3: pure ConvertTo-DumpDriveLetter with ten selftest rows; unelevated smoke rows call Get-DumpDisk and Get-HostedRoles under the module's strict mode |
| Z3 | liveness, correctness | device_guard_e2e.ps1:449-455 | RestoreFailed and RemoveFailed, the outcomes that decide whether the recovery record is kept, have no vector. | fixed 0e06ac3: Restore-DumpFileFromSidecar takes -Setter; vectors drive RestoreFailed (a throwing and a no-op setter) and RemoveFailed (a Read/Read handle held), each asserting the sidecar kept, no aside, registry unchanged |

### Low

| # | Lens | Where | Finding | Status |
|---|---|---|---|---|
| Z4 | security, correctness, liveness, design | device_guard_e2e.ps1 probe vectors and restore | The NotAdminOnly vector writes the host's real value into the Users-readable file (the value is already Users-readable in HKLM, so no disclosure; the comment is wrong); `if ($bad)` reads an empty exception message as success; the held-exclusively reason matches the registry-unreadable words too; probe files left by a kill are cleared only by the next probing run; the Restore vector's gating and the probe helpers' dynamic scope are implicit; no non-String Original is restored by a vector. | fixed 0e06ac3: the NotAdminOnly vector writes probe states; an explicit failed boolean; a unique held-exclusively reason; stale probe files cleared at initialisation (with a vector); probe helpers take paths and expected state as parameters |

## Round 8 findings (delta 6bbe511..cfbe91e)

Four sonnet reviewers over a host-script-only delta. No Critical or High; design found no Medium, and correctness found exactly-once counting on every path. Trend of in-scope Mediums per round: 15, 8, 7, 5, 4, 6, 2, 2; both are in the start-up restore, one predating the delta (the restore never verified what it wrote) and surfaced by it.

### Medium

| # | Lenses | Where | Finding | Status |
|---|---|---|---|---|
| Y1 | security, liveness, correctness | device_guard_e2e.ps1:344-347, 420-458 | The start-up Restore branch does not read back what it wrote, and Set-DumpFileState removes an absent Original with -ErrorAction SilentlyContinue: a failed removal reports Restored and deletes the sidecar, the only record, while the registry keeps the Set value. No vector reaches the Restore branch. | fixed 2ab3bc4: the restore reads back and requires Original, else RestoreFailed with the sidecar kept in place for a retry; Set-DumpFileState's removal is loud (absent is success); a vector drives the Restore branch inside the $dumpRegChanged envelope. Elevated path unrun |
| Y2 | liveness, correctness | device_guard_e2e.ps1:436-447, 645-662 | The Unreadable, NotAdminOnly and Invalid outcomes of the restore are driven by no vector, and the Refuse vector asserts no reason, so it passes for an Invalid probe (e.g. a fixture root with no drive letter). | fixed 2ab3bc4: vectors drive Invalid (garbage, bad shape), Unreadable (FileShare.None) and NotAdminOnly (a Users allow rule), each asserting its reason; the no-match vector asserts its reason; the probe shape is asserted up front. Elevated path unrun |

### Low

| # | Lens | Where | Finding | Status |
|---|---|---|---|---|
| Y3 | security, design, correctness, liveness | device_guard_e2e.ps1 restore and probe vectors; HostRun_selftest.ps1 | The probe vectors use the live recovery sidecar path (a kill mid-vector locks later runs out); vector 1 can leak a .refused- file; Test-Path gates the no-sidecar case; Action 'Refused' for a failed cleanup and the "was refused" banner after a real restore; a second Kind switch builds messages; Get-DumpFileState unguarded at start-up; the selftest's valid-text row checks only Kind. | fixed 2ab3bc4: probe vectors use a separate sidecar path and clear their asides; Test-SidecarPresent replaces Test-Path; RemoveFailed and RestoreFailed actions; the banner words from the outcome; the start-up registry read is guarded; the selftest checks State |

## Round 7 findings (delta c7763de..37ded5c)

Four sonnet reviewers. No Critical or High. Security found no Medium: every input to the HKLM write is admin-gated, only Original is ever written back, and no guard path mints a clearance for a target it did not judge or narrows to another volume. Correctness found every probe shape refused with the same words and order and the same clearance as at c7763de, and neither doAssert reachable. Trend of in-scope Mediums per round: 15, 8, 7, 5, 4, 6, 2; both are in round-6 host-script fixes, and the Nim side has none.

### Medium

| # | Lenses | Where | Finding | Status |
|---|---|---|---|---|
| X1 | design, liveness | device_guard_e2e.ps1:380-387, 413-440 | Restore-DumpFileFromSidecar parses and validates the sidecar on its own path, separate from the read-back Read-DumpSidecarState, and runs only after a killed run: its Unreadable/NotAdminOnly arms, decision call and Restore/RemoveOnly/Refuse branches are dark on every run. One typed read (Ok/NotAdminOnly/Unreadable/Invalid plus State) shared by both, with the disposition policy pure and selftested; a vector drives the start-up restore every run (RemoveOnly, and a Refuse variant). | fixed 7d74073: one typed read (Read-DumpSidecarChecked: Ok/NotAdminOnly/Unreadable/Invalid plus State) for the read-back and the restore; pure ConvertFrom-DumpSidecarText and Get-DumpSidecarDisposition in HostRun.psm1, selftested; the restore returns an outcome and the caller counts once; two vectors drive it every run (RemovedOnly, Refused). Elevated path unrun |
| X2 | design | device_guard_e2e.ps1:631-645 | The value recorded as Set and the value written to the registry take different paths (Set-ItemProperty by hand); the restore decision depends on them agreeing. Apply with Set-DumpFileState $dumpSet. | fixed 7d74073: the set value is applied with Set-DumpFileState $dumpSet |

### Low

| # | Lens | Where | Finding | Status |
|---|---|---|---|---|
| X3 | design, liveness | guard.nim:202-231, 301-304, 86-92 | guard expresses probe = none by copying the row to blank its pin; narrowed is a pass-through to mintVolume, which rebuilds a set guard already built. | fixed 34e90bc (withoutPin gone; narrowed inlined) |
| X4 | liveness, design | HostRun_selftest.ps1:71-90; HostRun.psm1:283; device_guard_e2e.ps1:639-642 | The decision table misses Original absent with a third current, non-String kinds, and Original == Set; Test-DumpFileState exported for the module only; a host DedicatedDumpFile outside the accepted shapes fails the read-back without saying so. | fixed 1b5c4bf (table rows added; Test-DumpFileState selftested; an unaccepted host value is named up front) |
| X5 | correctness, security | device_guard_e2e.ps1:668-679, Restore branch | A failed Write-DumpSidecar leaves no sidecar, and the finally's -ErrorAction Stop delete counts a second, misleading failure; a failed delete after a real restore prints "registry left alone"; the finally rewrites HKLM when the run never touched it. | fixed 7d74073: the finally deletes the sidecar only if present, restores the registry only when the run changed it ($dumpRegChanged), and words a failed delete after a restore truthfully |

## Round 6 findings (delta 43543a7..c7d1737)

Four sonnet reviewers. No Critical or High; the correctness lens found no behaviour difference for any probe shape, and the security lens found no path that plants or steers what the elevated run writes to HKLM, and none that mints a clearance for a target the guard did not judge. Trend of in-scope Mediums per round: 15, 8, 7, 5, 4, 6; all six are in round-5 fixes or the surface code they touched. The control loop read guard.nim:200-321 and holds W1 and W2.

### Medium

| # | Lenses | Where | Finding | Status |
|---|---|---|---|---|
| W1 | design | guard.nim:290-301 narrowed, 218-220 | join finds the volume and discards it; narrowed looks it up again and keeps an unreachable refusal ("not among the disk's volumes"), the kind of net V1 removed; guard keeps another (`vs.isErr` after an ok verdict). | fixed 82b5642: the jkVolume join carries its VolumeInfo; narrowed is total and mintVolume builds the member through inventory's memberOf (shared with volumeSet); guard's vs.isErr net is a doAssert, true by construction |
| W2 | design | guard.nim:280, 316 | "The probe read no pin" is carried by join clearing the row's pin and guardTarget passing a fabricated `DiskPin()` that is never compared; the invariant lives only in comments. Have guard take the probe's pin as an Option. | fixed 82b5642: guard takes probe: Option[DiskPin]; none is judged as a row with no pin (same words, same order); join no longer edits the row; DiskPin() gone |
| W3 | liveness | device_guard_e2e.ps1:404-466 | Every host run writes the sidecar and removes it unread: writer (explicit owner, protected DACL), single-handle reader, ACL check and shape regex are never joined, so a disagreement surfaces only after a killed run. Read back what was written, every run. | fixed 7aebe3d: the sidecar is read back through the real reader and shape check right after it is written, every run, before the registry is touched. Elevated path unrun |
| W4 | liveness | device_guard_e2e.ps1:323-325 | The stale .part removal (V5) has no vector; it runs only as a no-op. | fixed 7aebe3d: a vector plants a stale .part and asserts Initialize-DumpSidecarDir removes it. Elevated path unrun |
| W5 | design | device_guard_e2e.ps1:403-425 | Read-DumpSidecarText returns one string for reparse, ACL and I/O problems; the restore prefixes all with "not admin-only" and moves a good sidecar aside on a sharing violation. Return a typed result. | fixed 7aebe3d: Read-DumpSidecar returns Kind Ok/NotAdminOnly/Unreadable; only reparse or ACL problems are renamed aside, an unreadable one fails loudly in place |
| W6 | security | device_guard_e2e.ps1:418-442, 658 | A stale sidecar (a failed SilentlyContinue delete, or a killed run) restores its original unconditionally, reverting a DedicatedDumpFile the operator changed since. Record the value the run set; restore only when the current value is that or the original, else refuse and rename aside; make the delete loud. | fixed 7aebe3d: the sidecar records Original and Set; Get-DumpRestoreDecision (HostRun.psm1, selftested) restores only when current equals Set, removes when it equals Original, else refuses and renames aside; the post-run delete is loud. An old flat sidecar is refused (manual one-time cleanup) |

### Low

| # | Lens | Where | Finding | Status |
|---|---|---|---|---|
| W7 | correctness, liveness, security | guard.nim:81 mintDisk; guard.nim:317-321, 248 | mintDisk's doc does not name its assert (true by construction); jkUnread and jkDisk are never told apart; unreadRow does not assert a non-empty problem. | fixed 34e90bc (jkUnread folded into jkDisk with a problem; unreadRow asserts it) |
| W8 | design | guard.nim guard*; t_target_join.nim:51, 84, 147, 168 | guard is exported only for tests/support/confirmed.nim and t_confirm.nim; stale suite titles; a lone `"changed" notin w`. | fixed 34e90bc (guard private behind guardTarget; titles and lone check repaired) |
| W9 | design, security | device_guard_e2e.ps1:279, 309-317, 395-413, 460-466, 292, 324, 378 | One ACL policy stated three times; a detached comment; an unresolvable SID throws outside the refusal; a concurrent run deletes another's .part; the shape regex refuses a bare drive root; a sidecar from before a051168 is refused (owner was the elevated user), a one-time manual restore. | fixed 1b5c4bf, except the pre-a051168 sidecar: wontfix, it is moved aside loudly and the one-time manual restore is the right outcome |

## Round 5 findings (delta 2a2d6df..43543a7)

Four sonnet reviewers. No Critical or High; the correctness lens found no real run whose exit, message, trace or write differs from 2a2d6df except the deliberate changes, and no `$` on a Printable that can fall back to the object default. Trend of in-scope Mediums per round: 15, 8, 7, 5, 4; all four are in round-4 fixes (V4 was introduced by the control loop's U6 brief, which asked for the elevated user's SID to be accepted as owner).

### Medium

| # | Lenses | Where | Finding | Status |
|---|---|---|---|---|
| V1 | design, liveness | guard.nim:324-329 | The no-extent net after `guard` is unreachable (a problem row never yields ok) and untested: deleting it leaves every test green. Make the case total so it cannot be written. | fixed d660da3: a private join returns the row with jkUnread/jkDisk/jkVolume (only jkVolume carries a non-optional extent); guardTarget cases on it after guard, so the no-extent net no longer exists; precedence unchanged |
| V2 | design | guard.nim:254-255, 303-306 rowFor/targetRow | rowFor takes kind and gt that must agree (gt = guardTargetOf(probed, kind)); a mismatched pair compiles. targetRow is a test-only shim, so the tests prove the helper, not guardTarget. | fixed d660da3: join takes the kind alone; rowFor, targetRow and guardTargetOf removed; t_target_join goes through guardTarget |
| V3 | design | guard.nim:81-84 mintDisk | mintDisk overwrites `vs.disk = disk.number`, masking a volume set built for another disk instead of making the mismatch impossible or loud. | fixed d660da3: mintDisk asserts volumes.disk == disk.number instead of overwriting |
| V4 | security | device_guard_e2e.ps1 ~280, 292 ownerSids / Get-AdminOnlyProblem | Accepting the elevated user's SID as owner also applies to the directory: a non-elevated same-user process can pre-create %ProgramData%\windd-e2e, protect its DACL and plant a sidecar that passes every check; a user-owned file can also be rewritten between check and read. | fixed a051168: owner must be SYSTEM or Administrators for directory and file; the sidecar is created admin-owned with a protected DACL and read through one handle verified with FileShare.Read. Elevated paths unrun |

### Low

| # | Lens | Where | Finding | Status |
|---|---|---|---|---|
| V5 | security | device_guard_e2e.ps1:372, 420-431 | The widened shape regex is looser than the stated shapes; the sidecar write is not flushed before the rename; a stale .part is never removed. | fixed a051168: anchored shape regex (no UNC), flushed before the rename, stale .part removed after verification |
| V6 | correctness, liveness | guard.nim:288-297, refusal.nim:98-100; device_guard_e2e.ps1:620/870 | Stale comments naming targetRow; Unread.item doc; a failed restore counts twice. | fixed d660da3, a051168: comments reworded; the failed restore counts once |
| V7 | design, liveness | printable.nim, holderwords.nim:66-91, re-exports, lockFailure(string); DiskInfo vendor/product/serial; HostRun counting | Printable has no typed slice (re-sanitise idiom); three re-exports plus direct imports; the type ends at message assembly; precondition counting stays with callers (list_e2e counts no skip). | fixed 2896fb6 (Printable slices; typed disk strings and lock member; list_e2e counts its skip); wontfix: the re-exports follow Nim's $ lookup and the type ends at byte output, both stated in printable.nim |
| V8 | security | printable.nim U+FE00-FE0F, U+E0100-E01EF | Variation selectors are invisible, so two names can look identical; allowing them only after a non-ASCII base would narrow it. Deliberate (U7). | wontfix: deliberate under U7 |

## Round 4 findings (delta 4ced3a9..2a2d6df), operator checkpoint

Four sonnet reviewers. No Critical or High; the correctness lens found no real run whose exit, message, trace or write differs from 4ced3a9 except the deliberate changes. Every Medium is in a round-3 fix (trend of in-scope Mediums per round: 15, 8, 7, 5; fix-induced: round 3 7 of 7, round 4 5 of 5). The control loop checked U5 at device_guard_e2e.ps1:585 (the in-run restore re-reads the file it just wrote).

### Medium

| # | Lenses | Where | Finding | Status |
|---|---|---|---|---|
| U1 | design | guard.nim:264-266, 292-319 clearedFor | The volume-without-extent case is checked twice with two wordings; clearedFor is exported for one test. Pass the GuardTarget case value (non-optional extent) into narrowing so the net cannot be written. | fixed 82b40f4: guardTarget computes guardTargetOf once; one refusal wording; narrowing takes the GuardTarget case value; clearedFor removed, its test goes through guardTarget |
| U2 | design, security | printable.nim, refusal.nim:97 Unread.item, inventory.nim:184-196 volumeSpelling, memberWord/imageWord | T5 holds only the record fields: `Printable(raw)` is a public conversion, Unread.item is string fed `$t.problem`, the sinks return string, volumeSpelling's GUID branch is unsanitised. | fixed 76d70ce: Printable is an object with a private field (printable, printables, lit only); Unread.item, memberWord, volumeSpelling, imageWord are Printable; the GUID branch is sanitised; not-compiles test has a positive control per negative. Follow-up: inventory, refusal and holderwords re-export printable so `$` never falls back to the object default |
| U3 | design, correctness | guard.nim:34-36, 78-88; cli.nim:336; devicewrite.nim:287, 307, 372 | The disk number is held three times in one Clearance (body disk, target.disk, volumes.disk); consumers pick arbitrarily. | fixed 82b40f4: one stored copy (private diskNo) read through diskNumber accessors by every consumer; the constructors set the other records from the same value |
| U4 | liveness | plan.nim:266-270 | T2's wNoLength-before-wTransferTooSmall order has no test. | fixed 82b40f4: t_plan_edges pins wNoLength before wTransferTooSmall |
| U5 | liveness, security | device_guard_e2e.ps1:569-586, 389-411 | The in-run restore re-reads the sidecar and can refuse it (owner policy, a legitimate value outside the shape, truncation), leaving DedicatedDumpFile on the test path while the run continues. Restore from the in-memory value; stop on a refusal. | fixed 452bac8: the in-run restore uses the in-memory value, verifies it, stops the run on failure; the start-up validator accepts \??\, UNC and %VAR% forms. Unrun: needs an elevated host |

### Low

| # | Lens | Where | Finding | Status |
|---|---|---|---|---|
| U6 | security, liveness | device_guard_e2e.ps1:309, 414-419, 571, 285 | Create swallows its error; $env:ProgramData from the requester; an exit leaks $tmp; the sidecar is not written atomically; the owner check could accept the elevated user. | fixed 452bac8: create error shown, CommonApplicationData, $tmp cleaned on early exit, atomic sidecar write, elevated-user owner accepted |
| U7 | security, correctness | printable.nim:25 | U+0890-0891 and U+FFFE/FFFF missing; U+1D159 is not Default_Ignorable; variation selectors (U+FE0F after emoji) now print as `?`. | fixed 76d70ce: variation selectors printable (operator call by the control loop: they cannot move the cursor and follow emoji); U+0890-0891, U+FFFE-FFFF hostile; U+1D159 dropped |
| U8 | design, liveness | HostRun.psm1:204-221, list_e2e.ps1:308 | Write-PreconditionMiss detached Get-PromptToken's header, has no selftest, and leaves counting to callers. | fixed 452bac8: headers separated; HostRun_selftest covers Write-PreconditionMiss |
| U9 | design, liveness | printable.nim:112-118, t_inventory_render.nim:549-554, openplan.nim:150-156 | Unused Printable operators; one positive control for four not-compiles checks; the write plan carries the whole target. | partly fixed 76d70ce (unused Printable operators removed, positive controls added); the write plan still carries the whole target (open) |

## Round 3 findings (delta 7d8ef27..4ced3a9)

Four sonnet reviewers: security, design, liveness, write-session correctness. No Critical or High. The correctness lens found every round-2 refactor equivalent to 7d8ef27 except the deliberate changes. The control loop checked T1 at guard.nim:302, T3/T4 in openplan.nim:118-126 and devicewrite.nim:193-310,371, T6 at device_guard_e2e.ps1:274,501, and T7 at MutationVerdict.psm1:42-44 (exit 0 with a PRECONDITION line cannot occur, since Skip-OrFail fails the run, so the rule matters only to KILLED).

### Medium

| # | Lenses | Where | Finding | Status |
|---|---|---|---|---|
| T1 | correctness | guard.nim:302 guardTarget | `gt.isNone` with an ok clearance returns the whole-disk clearance for a volume request; 7d8ef27 refused it as unread. Unreachable today (targetRow refuses first), but the net fails open. | fixed 1e10b8e: guardTarget refuses through clearedFor, a volume with no extent is refused as unread (t_target_join) |
| T2 | design | plan.nim spanOf/fits/plan, cli.nim confirmCleared | `fits` takes three loose CopySpan fields; plan recomputes the unit and CopySpan.dstOff restates r.dstOff. | fixed 09a6055: fits(span, capacity); plan takes unit and length from spanOf alone. Order change: with an open-length source and no count, wNoLength now precedes wTransferTooSmall (no endpoint opens with an open length yet) |
| T3 | design | openplan.nim:118-126 WriteTarget, guard.nim ClearanceTarget | WriteTarget restates ClearanceTarget plus the disk number; the disk number has about three sources. | fixed 1e10b8e: WriteTarget deleted; ClearanceTarget carries disk for both kinds; the write plan holds it |
| T4 | design | devicewrite.nim:193, 280-310, 371 | Per-kind dispatch is three adjacent cases on one kind in steps, plus cleanup taking (kind, disk) loose. | fixed 1e10b8e: step 2 is one case per kind; the lock stays its own case because step 3 sits between; cleanup takes the ClearanceTarget |
| T5 | design, liveness | inventory/holderwords/printable producers | R7 is held by convention: display-only fields are plain strings on public records, so a new producer that skips `sanitized`/`holderOf`/`unreadableOf` is silent. Hold it by type. | fixed 92bf1e1: Printable distinct string (printable, printables, lit for static text) types the display-only fields; a raw assignment fails to compile (t_inventory_render not-compiles test); no rules.list row (needs a new mutation kind) |
| T6 | security, liveness | device_guard_e2e.ps1:274, 312-352, 501 | The dump sidecar lives in %TEMP% under a fixed name: a same-user planted, well-formed file is restored to HKLM; a refused sidecar is then overwritten at line 501 and the original value lost. | fixed d64826b: sidecar in %ProgramData%\windd-e2e, created admin-only and verified (owner, protected ACL, allow rules, no reparse) before use; a refused sidecar is renamed aside and the run stops; %VAR% values accepted. Unrun: needs an elevated host |
| T7 | liveness | MutationVerdict.psm1:42-44 | A PRECONDITION line anywhere voids a proven KILLED (the race vector can print one on any runner); only SURVIVED needs every vector to have run. | fixed d64826b: PRECONDITION blocks only SURVIVED; selftest case flipped to KILLED (red first), exit 0 with a precondition is INCONCLUSIVE |

### Low

| # | Lens | Where | Finding | Status |
|---|---|---|---|---|
| T8 | correctness, security | guard.nim targetWords | The prompt prints a letterless volume's raw guidPath, not memberWord. | fixed 1e10b8e: targetWords uses memberWord |
| T9 | security | device_guard_e2e.ps1:331-333 vs 303-304 | The validator accepts a DWord the restore's [int] cast throws on, outside a try. | fixed d64826b: DWord range-checked to Int32; the restore is wrapped |
| T10 | security | printable.nim:18-24 | Default-ignorable code points (U+034F, U+17B4-5, U+180B-D, variation selectors, U+1D159) pass printable; spoofing only. | fixed 92bf1e1: the hostile set covers Default_Ignorable_Code_Point (t_printable) |
| T11 | liveness | list_e2e.ps1:308 | A runner precondition prints `FAIL role disk GUARD vectors ran`, the R3 class in a second script. | fixed d64826b: Write-PreconditionMiss in HostRun.psm1, used by list_e2e and device_guard_e2e |
| T12 | correctness, design | devicewrite cleanup, writecheck volumeExtentMatches/diskPinMatches, guard verdict/volumeSet, DevicePlan wrappers, Clearance.volumes vs target.member, Unit(512) x3 | Polish. | fixed 7498f39, 44a2581 (shallow match helpers gone; clearance volume set derived; defaultUnit); wontfix: devicewrite cleanup (done by T4), DevicePlan wrappers (they carry the confirmation invariant) |

## Round 2 findings (delta 520e29b..7d8ef27)

Four sonnet reviewers: security, design, liveness, write-session correctness. No Critical or High. The correctness lens found every refactor equivalent to 520e29b except the deliberate changes. The control loop checked R1 in sysfacts.nim:176-179 and R3 against mutation.yml and device_guard_e2e.ps1:136-139.

### Medium

| # | Lenses | Where | Finding | Status |
|---|---|---|---|---|
| R1 | security, liveness | sysfacts.nim:176-179 parseHostVolumes | One empty HostVolumeName among named ones is dropped, so a partly unnamed chain reads as complete; only an all-empty reply is unread (F1 incomplete). | fixed 790709c: any unnamed entry makes the fact unread (t_system_facts, red then green) |
| R2 | liveness | win32system.nim:212, win32types.nim:440 | Unverified: whether GET_STORAGE_DEPENDENCY_FLAG_HOST_VOLUMES alone returns every host of a differencing chain; every multi-host test is a hand-built buffer. | deferred: the docs list only NONE, HOST_VOLUMES and DISK_HANDLE (no parents flag) and give each entry an AncestorLevel, which suggests one reply carries the ancestors, but do not say so (learn.microsoft.com virtdisk GET_STORAGE_DEPENDENCY_FLAG, STORAGE_DEPENDENCY_INFO_TYPE_2). Proving it needs a host that native-boots a differencing VHD chain, which no runner has. Parked as RFC-0002 item vhd-chain-hosts. |
| R3 | liveness | device_guard_e2e.ps1:136-139, mutation.yml verdict | A Skip-OrFail precondition miss prints `FAIL <name> ...`, which the verdict reads as KILLED when `expect` names that vector (the race row after 5 misses). The verdict logic has no test in the repo; F6's "10 harness cases" were never committed. | fixed bf5a292: Skip-OrFail prints PRECONDITION on CI and still fails; tests/host/MutationVerdict.psm1 Get-MutationVerdict, used by mutation.yml; MutationVerdict_selftest (17 checks) in host.yml; host step 85, job 150 min |
| R4 | design | guard.nim TargetKind/ClearanceKind, openplan WriteTarget.kind, guardTarget's kind default, mint(Option), extent/member asserts | Disk-or-volume is still three enums, guardTarget defaults to a disk, and the clearance accessors hold "ask kind first" at runtime. | fixed 6b716f2: one TargetKind (probetypes); Clearance.target is a public case view, no asserting accessors; mintDisk/mintVolume; guardTarget takes the kind, no default; volumeExtentMatches takes the extent |
| R5 | design | openplan DevicePlan disk()/volume() Options, devicewrite dplan.disk.get(default), DeviceOpener.open's disk, lockLent(disk, member) | The read and write plans share one type, so the write plan's disk is an Option with an "unreachable" default; the disk number has five sources. | fixed 38c3b13: DeviceWritePlan is its own type with a non-optional WriteTarget; DeviceOpener.open takes the write plan, no disk; Session.disk gone; lockLent keeps (disk, member) so a lent lock stays one member by construction |
| R6 | design | guard.nim:217, writecheck.nim:54; unreadOf, volumeSet, unmappedUnread | "Volume holds exactly this extent" and "this volume is unread" are each written two or three times. | fixed 56b4e09: inventory.holdsExactly and inventory.isUnread, used by guard and writecheck |
| R7 | design | printable call sites (inventory, holderwords, refusal) | Sanitising is by hand at about 15 sinks (twice in one render, only one branch of volumeSpelling); a missed sink is silent. Apply it where system text enters (the info/holder constructors) or by type. | fixed 56b4e09: display-only system text is sanitised at entry (sanitized, unreadableOf, holderOf, addPath, uninspectableOf, called by win32inventory and holders); identities stay byte-exact and are shown through memberWord/volumeSpelling, which sanitise; sink calls removed |
| R8 | design | plan.fitsRefusal (5 loose args), copyLen, cli sector derivation | The shared rule recomputes what plan already has; factor it as fits(dstOff, len, unit, capacity). | fixed d3b19e9: plan.spanOf (one derivation of offset, length, unit, source end) and plan.fits (the rule and its words); guard.unit; a grid of 11,520 cases proves plan and the pre-prompt check agree in the same words |

### Low

| # | Lens | Where | Finding | Status |
|---|---|---|---|---|
| R9 | correctness | cli.nim:253-255 | Before the prompt only the size rule runs now, not all of plan (wSourceIdentityUnverifiable, wCannotRead, wTransferTooSmall come at step 3, before any open for write). | wontfix: the confirmCleared doc and RFC step 9 already say only the size rule runs before the prompt |
| R10 | security | device_guard_e2e.ps1:269, 304-314 | The dump restore sidecar in %TEMP% is read and written to HKLM unvalidated by the next elevated run. | fixed bf5a292: the sidecar is validated (kind allow-list, drive-absolute value) before any restore |
| R11 | security | holderwords.nim:66-70 | Holder paths are not length-capped; Hangul fillers and U+2800 pass printable. | fixed 56b4e09: holder paths capped at 120 runes with ~; Hangul fillers and U+2800 are hostile |
| R12 | liveness | plan.nim:213-216 | The count=-bounded stream refusal is reached by no product endpoint yet (RFC-0006 stdin). | deferred: reached only once RFC-0006 adds stdin; tracked in RFC-0006 slice s1a |
| R13 | liveness | device_e2e.ps1:67-82, samefile_fat.ps1 | F13 incomplete: device_e2e keeps its own Invoke-Windd; samefile_fat keeps local copies. | fixed bf5a292: device_e2e and samefile_fat use HostRun through Initialize-HostRun |
| R14 | liveness | device_guard_e2e.ps1:561-579 | A transient failure on race attempt 1 fails the run without a retry. | fixed 1b5c4bf (a failed race setup is retried; Get-RaceAttemptNext selftested) |
| R15 | design | devicewrite DeviceOpener doc, steps' repeated stop handling, LockRun.busy index, updateFailedLine bool, writecheck shallow helpers, admit importing guard for TargetKind, refusal ukDisk/ukVolume re-split, win32system hostVolume name, plan copyLen comment | Polish. | fixed 7498f39, 44a2581 (opener doc, shared stop handling, updateFailedLine, hostVolumeDevices, busy member by value); wontfix: admit already imports probetypes, the ukDisk/ukVolume split is refused by strictCaseObjects, copyLen no longer exists |
| R16 | security | sysfacts winPath/resolvablePath | Case-sensitive Volume{ match fails closed on a lowercase entry (availability only). Out of scope: a pagefile on a VHD-mounted volume does not mark the VHD's host disk. | fixed 12def34 (Volume{ matched without case; t_system_facts); the VHD pagefile sentence is out of scope |
