# RFC-0001 copy engine — handoff

- **Stage:** 4 code review, at the round 4 checkpoint (ledger `docs/rfc/0001-review.md`; surface `cb82218..b4d3c91`)   •   **Round:** 4 reviewed at `84c66fd..1a3b3da`, F89-F98 open (Medium); rounds 1-3 fixed. Gate at 1a3b3da: container 42/42, host run 40610349586 success
- **Decision 2026-10-27 (Corey):** GNU compatibility covers what scripts observe (exit codes, summary, record counts, when a warning fires); diagnostic wording is windd's own (RFC §Operand grammar, f94cfae).
- **Hub:** windd is joined to https://quipu.leavitt.dev/p/windd (credential 1, slug in quipu.toml); `git push` updates it.
- **Resume:** Corey's close-or-loop answer at the round 4 checkpoint decides the next step; then fix per the ledger through serial sonnet worktree agents, gate from `git worktree add <scratch>/gate <sha>` with `pwsh -NoProfile -File dev.ps1 test tests` plus `gh workflow run host.yml --ref main`. At the floor: `quipu audit 0001/review floor --owner corey --reason ... --ledger 0001-review`, `quipu set 0001-review/state floor`. Close-out (stage 5) still needs Corey's tasks t1 (local elevated run of tests/host/*.ps1, required by the DoD) and t2 (s15 Listing review).
- **Open forks:** the round 4 close-or-loop checkpoint. Owed by Corey: tasks t1 and t2 in the fence.

## Wiring re-audit (2026-10-27, at bf9981e)
Two Fable lenses (W1-W5 device path; W6-W7 plus proof chain and
regressions). Verdict: W1-W7 all CLOSED, each with a named assertion that
goes red without its wiring; the load-bearing property runs end to end
(file in the container, vol:X and disk:N on the host). No unwired
capability. Coverage, ledger and doc follow-ups became s27 (container) and
s28 (host); Corey's owed work is now tasks t1 (local elevated run) and t2
(s15 Listing review). Host run 40473698730 dispatched at bf9981e (first
host proof for s25/s26). `wiring` closes via `quipu audit` after s27/s28
land and a host run at their merge is green.

## Wiring audit (2026-10-26, at 5258eb6)
Three read-only Fable lenses (copy path; listing, errors and help; proof
chain), consolidated and checked against the code by the control loop.
Each gap is a slice row in the fence with its file:line evidence:
- W1 s20: the probe's access-denied error on a device spelling has no
  elevation hint (two lenses found it independently).
- W2 s21: device_e2e never decodes the target handle's mode (the DoD says
  every handle); the transfer-cap oracle is windd's own maxxfer; the
  extended-DASD mutation was never measured red.
- W3 s22: direct flags documented as no-ops, false since s19; make them
  forbid the fallback (GNU semantics).
- W4 s23: an empty or new target is never probed, so the s19 fallback
  cannot serve the common case.
- W5 s24: a superfloppy `\\.\X:` volume is classified disk by partition
  offset and skips the extended-DASD FSCTL.
- W6 s25: skip past EOF does not warn (RFC says it does); the flush trace
  precedes the real flush; no flush on exit 3; source open line lost on a
  target open failure.
- W7 s26: cRead/cWrite enforce nothing; exitCode(outcome) missing; list
  hides a failed device-descriptor query; RFC Modules sketch is stale.
Live and covered (no finding): every operand and flag, Geometry fields,
same-file check, trace keys, s18 interrupt on every exit path, final-length
rule on exit 0/3/4, seam isolation from the release exe, test discovery in
the container and host.yml, no swallowed host assertion, --version thread.
Hand-offs to /zero-tech-debt: `PolicyBits.status` (written, never read;
cli reads `a.status`), `WAIT_OBJECT_0` (declared, unused).
Owed by Corey before `wiring` can close per the DoD: one local elevated
run of tests/host/*.ps1.

## Environment probe (ran 2026-10-26, before s0)
- Windows engine: Docker Desktop 29.2.1 exposes it at
  `npipe:////./pipe/docker_engine_windows` (the `desktop-windows` context's
  `dockerDesktopWindowsEngine` pipe does not exist here). `docker info`
  OSType windows, default isolation hyperv, host build 26200. dev.ps1 must
  pick the endpoint by probing OSType, not by context name.
- Image present and current; `nim c` of a probe in the container: OK
  (Nim 2.2.10, ~20 s cold including container start).
- NO_BUFFERING, aligned 4096 write OK and unaligned 100-byte write refused
  with 87 on all three: container TEMP
  (`C:\Users\ContainerAdministrator\AppData\Local\Temp`), `C:\`, and the
  `C:\app` bind mount. Scratch disk is usable for s3.
- Devices in the container: `\\.\PhysicalDrive0` absent (error 2);
  `\\.\C:` opens and answers GET_LENGTH_INFO but ReadFile fails with 50. No
  container-side device-read check is possible; s8 on the host is the gate.

## Stage 3 working notes (2026-10-26)
- Slices go to Sonnet agents, briefed from the control loop with design
  decisions settled. Briefs live in the session scratchpad; the facts that
  matter are recorded here and in the commits.
- Elevation: this host shell is not elevated, and Windows sudo is disabled.
  Host gates (s7, s8, s9, s15, s17) are proven on the GitHub `windows-2025`
  workflow (host.yml, s9). Corey runs `tests/host/*.ps1` once locally,
  elevated, for the definition of done (a task owed by Corey, at the end).
- Endpoint classification follows `docs/research/0001-endpoint-classification.md`.
  Observed in the container: `\\.\C:`, the Volume{GUID} path and a symlink
  to `\\.\C:` all report DeviceType 7, and the step-2 queries fail with
  0xC0000010.
- Corrections made during implementation:
  - s4: the Transfer gains `dstSkip`.
  - s5: notrunc with nothing confirmed leaves the target untouched; an
    explicit count is clamped to the source's end (GNU); the planner keeps
    srcLen within src.maxTransfer.
  - s3/s4: Win32File maxTransfer is capped at the largest unit multiple
    that fits in a DWORD.
- quipu `observe` has only a pytest adapter, so its "gate unobserved"
  warnings on Nim and PowerShell gates are expected.
- Agent traps: unittest `check` inside a helper proc does not fail the
  test; bash heredocs and sed mangle backslashes (use Write/Edit); use
  `gh api` for GitHub queries. PowerShell: a function returning a
  one-element array unrolls to a scalar (return `, @(...)`), and `[a..b]`
  slicing of payload-sized arrays hangs (use the byte helpers in
  New-FixedVhd.ps1). Nim `Stream.readAll` on a chatty child stderr pipe can
  hang in the container (t_status.nim drains with `readStr`).
- CI (host.yml): the runner admin has no split token and UAC is off, so
  de-elevation falls through to a temporary standard local user
  (`token=localuser`, CreateProcessWithLogonW). Each host script has a
  10-minute timeout, the job 45 minutes.
- Additions beyond the slice rows: the trace `open` line carries
  `maxxfer=` (s8) and `id=fileid|index|none` (s12 follow-up, FAT/exFAT
  identity fallback, `tests/host/samefile_fat.ps1`); `open` lines are
  written before planning so refusals keep them.
- Known GNU differences kept on purpose (s10, s11, s13 commits list them):
  progress redraws only on a console, at most one line per interval, and
  no extra progress line after conv=fsync.
- s11: the summary on exit 3 is asserted by s16's lock vector (done).
- s16: the mutation table now says s5 guards the final-length rule's
  existence and s16's notrunc lock vector its value (b5d9b64); removing
  the final setEof is unobservable on the exit-3 path.

## Current position (2026-10-27 03:15, 20 of 20 done; s20-s26 added by the wiring audit)
- Done: s0-s19. s18 (e20f6e6) and s19 (bbf9c36) were certified at 72be29f
  (run 40437321331). s15 landed as 6bbaee4: container gate green from a
  worktree (24 test files), host run 40441610540 green (LIST-E2E and every
  HOST-GATE PASS).
- s19 notes: the seam build `bin\windd-nobufseam.exe` (`-d:winddNobufSeam`,
  markers `.nobuf.`, `.probefail.`, `.midfail.`, and `.ioref.` from s23) is
  the producer; the release exe is asserted to ignore the markers. The
  notice line is suppressed only under `status=none`. Since s23 every
  unbuffered endpoint with data is probed by a one-unit read (a short read
  at EOF is fine), and an empty target by a one-unit zero write followed by
  setEof(0); an empty source is not probed.
- s18 notes: conv=fsync still flushes on an interrupted copy; an interrupt
  before the engine starts exits 4 with 0 bytes.
- s15 root cause (diag run 40440012984 on the deleted branch diag-s15):
  `CreateFileW` with access 0 asks for SYNCHRONIZE | FILE_READ_ATTRIBUTES,
  checked against the volume device object's SD. Mount-DiskImage attaches
  with no SD, so the fixture's volume device carried the image file's DACL
  `O:BAG:SYD:(A;;FA;;;SY)(A;;FA;;;BA)(A;;FA;;;LA)` (the disk kept the default
  `(A;;FX;;;WD)...`), and the demoted user was refused every open of it
  (0, FILE_READ_ATTRIBUTES, READ_CONTROL, `E:\`, the volume interface).
  Granting Users on the image, or attaching with C:'s device SD, made the
  zero-access open succeed. Fix: volumes that refuse the open are mapped
  from the object namespace (QueryDosDeviceW `Volume{GUID}` ->
  `\Device\HarddiskVolumeN`, joined with the `\Device\HarddiskN\PartitionM`
  links and IOCTL_DISK_GET_DRIVE_LAYOUT_EX); pure join `extentsByPartition`
  in inventory.nim, unit test tests/unit/t_volume_map.nim. The fixture's
  admin-only ACL is now the documented vector. RFC §Listing amended: "zero
  access needs no elevation" holds for disks and default volumes only.
- Then: stage 3.5 `/wiring-audit docs/rfc/0001-copy-engine.md`, stage 4
  `/code-review`, stage 5 close-out. Corey owes one local elevated run of
  `tests/host/*.ps1`. Host C: has ~7 GB free; below ~1 GB the container
  fails opens with error 1167.
- Open forks: none.

## Series
- 0001 copy engine (ready); 0002 device writes, 0003 throughput, 0004
  integrity, 0005 rescue, 0006 streams/images (all seed). Each goes through
  the full flow on its own once 0001 lands.

## Slices (0001, after round 2: 20; wiring audit: 27)
- [x] s0 toolchain skeleton, --version constant
- [x] s1 exe resources (rc, manifest, VERSIONINFO, static CRT check)
- [x] s2 pure aligned engine over Mem/Null endpoints
- [x] s3 walking skeleton E2E, kernel-readback unbuffered proof (property: files)
- [x] s4 pure edges
- [x] s5 edges E2E
- [x] s6 endpoint classification (zero-access device probe)
- [x] s7 host VHD fixture builder (FIXTURE-SELFTEST: PASS on windows-2025, run 40405453355 at 6bccb92)
- [x] s8 device reads E2E (property complete; DEVICE-E2E: PASS, run 40411281356 at e60d37e)
- [x] s9 CI host leg: windows-2025 workflow + ci_probe.ps1 (CI-PROBE token=localuser, run 40409501000 at e7cce51)
- [x] s10 operand grammar (pure)
- [x] s11 summary
- [x] s12 operands E2E
- [x] s13 progress
- [x] s14 inventory model + render (pure)
- [x] s15 windd list (host, de-elevated token; LIST-E2E: PASS, run 40441610540 at 6bbaee4)
- [x] s16 errors, exit 2/3
- [x] s17 elevation hint (host, self-demoting; UNELEVATED-ERRORS: PASS, run 40432157931 at 893252e)
- [x] s18 interrupt (exit 4)
- [x] s19 no-buffering-refused fallback
- [x] s20 W1 elevation hint on a denied device probe (host, UNELEVATED-ERRORS: PASS, run 40459686780 at f6c4429; RED run 40458781674: three demoted volume hint vectors FAIL)
- [x] s21 W2 device gate: target mode, independent cap oracle, DASD mutation measured (host: DEVICE-E2E: PASS, run 40458899629 at the same script, before the docs-only squash (d536c9b); DASD mutation red, run 40458888728: the five volume vectors fail with exit 3 short read, disk vectors stay ok; dst-assertion RED run 40458883199)
- [x] s22 W3 direct flags forbid the fallback (container: t_nobuf_fallback green; ignoring srcDirect in cli turns the iflag=direct vectors red)
- [x] s23 W4 short and empty targets probed (container: t_nobuf_fallback green; restoring the size >= unit condition turns the .ioref. absent-target vector red, exit 3)
- [x] s24 W5 volume vs disk by the extents ioctl (unit: deviceKind truth table; host: GLOBALROOT volume kind=volume and Partition0 kind=disk vectors; disk only on positive evidence, neither signal is a volume; extentsAnswered=false alone stays green, since the fixture partition is not at 0 (run 40468025864); extentsAnswered=false plus wholeDiskLayout=true turns the GLOBALROOT volume vector red, exit 3 source shorter than planned (run 40468031495); full host.yml green 40467857514)
- [x] s25 W6 skip warning, flush trace and exit-3 flush, source open line
- [x] s26 W7 caps enforced, pure exitCode, list descriptor failure, Modules sketch
- [x] s27 re-audit follow-ups, container side (`.flushfail.` seam and exit-3 flush vector; probe-denied file source vector, whose hint false side is not killable in the elevated container; list size beside a problem; mutation rows s20-s26; Trace and Modules doc fixes; nits)
- [x] s28 re-audit follow-ups, host side (`evidence=` on the device open line: unit rows per signal, container `\\.\C:` is `extents` locally and `none` on the runner, so the container test accepts either; host: GLOBALROOT volume asserts extents, Partition0 asserts layout; demoted `of=` device vector and demoted S-denied file source vector in unelevated_errors.ps1; green host run 40478175416 at fc4a7d9 (container 24 files, all seven host gates))

## Open forks (awaiting Corey)
- none.

## Key decisions
- Build base `ghcr.io/coreyleavitt/nim:2.2.10-windows` (Corey). Docker
  Desktop Windows-containers mode; podman cannot run Windows images.
- d2: host scripts run locally elevated and on GitHub; round 2 pins
  `windows-2025` (image is ltsc2025, runners are process-isolation only).
- Round 1: RMW edges with zeroed pad; always unbuffered; pure plan ->
  schedule; kernel readback via WINDD_TRACE; listing via GEOMETRY_EX;
  transfer size decoupled from bs; container scratch disk.
- Round 2 (Fable lenses; decision d3):
  - One `Endpoint` type with caps and start/finish `Io` records (serves the
    sync engine and 0003's overlapped executor; Mem/Null are the second and
    third consumers before Win32File freezes it). Errors as values via
    vendored nim-results.
  - Transfers are target-aligned, self-describing windows (srcSkip,
    headMerge/tailMerge, payload); one exact-read rule.
  - GNU truncate-before-write (`setEof(dstOff)` after planning), final length
    from the confirmed prefix on every exit path; `open` never truncates.
    Checked against coreutils: GNU keeps bytes below seek (the depth lens
    claimed they are zeroed; that was wrong and not applied).
  - Device-target refusal by zero-access probe of the opened object's device
    type, not by spelling (GLOBALROOT and symlink bypasses).
  - Device sources moved ahead of the operand grammar (s8 at slice 9 of 20);
    s3 carries an interim spelling guard so the exe never writes a disk.
  - Transfer size = max(ibs, obs, 1 MiB), capped; buffered fallback only on
    open/probe failure, never mid-copy; trace is a key=value contract with
    the raw mode DWORD.
  - Observer is `blockDone(dstOff, len)` in 0001; 0004 widens it to the
    payload view. Range-list plan left to 0005; preallocation to 0003.
  - Every host script runs elevated; s15/s17 demote to the token s9's probe
    selects (UAC linked token, else SAFER basic user).
  - Siblings updated: 0003 (start/finish, merge barrier), 0004 (widened view,
    refuse compressed/EFS verify), 0005 (Endpoint wrapper, range-list plan).
