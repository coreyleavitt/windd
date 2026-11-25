# Performance log

## Purpose

windd's throughput is gated against diskspd: RFC-0003 D-cost-target requires
windd at the same shape to keep pace with diskspd on the same device, and
D-default-target requires the same of windd at default operands against the best
diskspd cell on that device. This directory is the durable record of those
measurements, the host they ran on, how to run them again, and what each run did
and did not establish. The design and the slice-by-slice narrative stay in
`docs/rfc/0003-throughput.md` (section "Measurements"); this log does not repeat
it. Raw data is in `docs/perf/data/`.

## Host

- CPU: Intel Core i7-13800H, 6 performance and 8 efficiency cores, 20 threads.
- OS: Windows 11 26200 (25H2).
- Disk 0: KIOXIA KXG80ZNV1T02 NVMe, 953.9 GiB, the system disk. Its adapter
  limits a transfer to 512 KiB.
- Disk 1: a 3.58 GiB USB Bulk-Only Transport flash stick ("Flash Drive"), about
  20 MB/s read and 10 MB/s write. Its transfer limit is 64 KiB. A bench session
  wipes it.
- diskspd 2.3.0 (`bench\tools\diskspd`, not committed).
- A laptop: AC and battery runs are both possible and differ (see Findings).

## Method

- A cell is windd against diskspd on one device, one shape, at least 5
  interleaved repeats each (`bench/Compare.psm1`, tested by
  `tests/host/compare_selftest.ps1`).
- The pass rule, per D-protocol, uses the ranges of the repeats and not their
  medians: windd min / diskspd max >= 0.95 passes; windd max / diskspd min
  < 0.95 fails; anything else is inconclusive. An inconclusive cell is rerun up
  to 3 times, and then it becomes a task for Corey.
- MB/s is 10^6 bytes per second.
- windd's figure is the "done" line of its trace (`WINDD_TRACE`): bytes out over
  the copy loop's nanoseconds. diskspd's is its own bytes over seconds from
  `-Rxml`.
- The device's maximum transfer clamps windd's 1 MiB default to 512 KiB on the
  NVMe and 64 KiB on the stick, so cells named "1M" run at the clamped size, and
  diskspd runs at windd's traced shape.
- A verdict names the windd sha: every run needs a `windd.exe` built from a
  clean HEAD (`windd --version` ends in `-g<sha>` and not `-dirty`).
- The host state (Windows Search, Defender real-time, AC or battery) is recorded
  with each cell; it moves the figures, as the Findings show.

## How to rerun

All of these run from an elevated shell on the bench host, against the
container-built `bin\windd.exe` (`dev.ps1 build`), on a clean tree. None runs in
the container or in CI.

- The RFC-0003 session: `pwsh -NoProfile -File bench\session.ps1`. Groups are
  `s2`, `s12`, `s19`, `s20`, `disk0` (not in the default set), `gate` and `s10`.
  Output is `bench\results\session-<stamp>\` with `transcript.txt` and
  `summary.md`. `-Quiesce` stops Windows Search and turns Defender real-time off
  (by preference and by policy) for the session and restores both afterwards.
  `-Only` with a list needs the `-Command` form, since `-File` passes a comma
  list as one string:
  `pwsh -NoProfile -Command "& .\bench\session.ps1 -Only s20,disk0 -Quiesce"`.
  The stick is wiped.
- One cell at a time: `bench\compare.ps1`, exactly one of `-Regrid`, `-Shape`,
  `-Default`, each on a cell such as `-Cell disk:0`, with `-ToFile` and
  `-FromFile` for the copy cells. See its header for the operands.
- The factorial bench: `pwsh -NoProfile -File bench\factorial.ps1` (battery
  block first by default, then AC; the script asks for the charger to be moved
  and checks). `-PowerBlocks battery` or `ac` runs one block. Output is
  `bench\results\factorial-<stamp>\` with `factorial.csv`, `factorial.log` and
  `report.md`. The analysis alone, which needs no elevation:
  `bench\factorial.ps1 -Analyze a.csv,b.csv`, or `-AcFrom a.csv -BatteryFrom b.csv`
  to take the AC rows from one run and the battery rows from another.
  `tests/host/factorial_selftest.ps1` checks the analysis on canned rows.
- The power-request check: `tests\host\awake_e2e.ps1` (a 40 GiB copy of disk 0 to
  nul while `powercfg /requests` is read).

## History

One row per bench session or factorial run. Verdicts are D-protocol's. The
`summary.md` of each session is in `data/`. A bench session that left no
summary (2026-11-22 15:12) is not listed.

| date | run | windd | host state | cells and verdicts |
|---|---|---|---|---|
| 2026-11-21 | session-20261121-170053 ([summary](data/session-20261121-170053-summary.md)) | 0.0.0-748-g47084dd | AC; Search and Defender on | s2 grids: disk:0 best 4M x 8 at 5,083.5 MB/s; the stick flat at 20.3 MB/s. Red baseline (default-target, disk:0 to null at depth 1): FAIL, 0.235 and 0.252, as predicted in kind. The s12, s19 and s10 steps errored on two bench-script bugs (fixed in 48696a2); device_write_e2e PASS. |
| 2026-11-21 | session-20261121-193642 ([summary](data/session-20261121-193642-summary.md)) | 0.0.0-749-g48696a2 | AC; Search and Defender on | s12 disk:0 to null depth 1: inconclusive after 3 reruns (0.921 and 1.001). s12 file to stick PASS (0.959, 1.012); stick to file PASS (0.964, 0.971). s19 depth 2 FAIL (0.862, 0.946); depth 8 PASS (1.013, 1.046). disk:0 to a file 841 MB/s (ungated). s10 recorded: the cancel never aborted the write. |
| 2026-11-22 | session-20261121-214031 ([summary](data/session-20261121-214031-summary.md)), started 2026-11-21 21:40 | 0.0.0-754-gfa68f1a | battery; Search and Defender on | s20 disk:0 to null FAIL (0.672, 0.849; medians 3,652.9 against 5,181.4 MB/s); the stick to null, file to stick and stick to file PASS. disk0 rerun: depth 1 FAIL (0.765, 0.940), depth 2 and depth 8 inconclusive after 3 reruns. |
| 2026-11-22 | factorial run 1 ([csv](data/2026-11-22-factorial-run1.csv), [log](data/2026-11-22-factorial-run1.log)) | 0.0.0-755-g5b1469c | AC block, then battery block; seed 402191 | 2 x 2 x 2 x 2, 8 runs per cell. AC block clean. The battery block entered Modern Standby (Kernel-Power 506 and 507, 21:25:10 to 22:01:25); run 117 stalled about 31 minutes at 31 MB/s, so its battery rows are confounded. |
| 2026-11-23 | factorial battery rerun ([csv](data/2026-11-23-factorial-battery-rerun.csv), [log](data/2026-11-23-factorial-battery-rerun.log)) | 0.0.0-755-g5b1469c | battery, system and display kept awake; 0 standby events; seed 442368 | The battery block alone, 8 runs per cell. With run 1's AC rows it gives [the report](data/2026-11-23-factorial-report.md). |
| 2026-11-23 | session-20261123-123931 ([summary](data/session-20261123-123931-summary.md)) | 0.0.0-760-g1b2e38e | AC; started quiet, Search back on from the second cell and Defender from the fourth | s20: disk:0 to null PASS (0.991, 1.000); stick to null PASS; stick to file PASS; file to stick inconclusive after 3 reruns (0.915, 1.021). disk:0 to null depth 1 PASS (0.971, 1.019); depth 2 inconclusive after 3 reruns (0.941, 1.033); depth 8 PASS. s26 host half PASS. |
| 2026-11-23 | session-20261123-165244 ([summary](data/session-20261123-165244-summary.md)) | 0.0.0-762-g2c07946 | AC; `-Quiesce` | Aborted by a script bug (a `$quiesce` variable assigned over the `-Quiesce` switch) before any cell ran. The restore was verified: Search and Defender were back as before. No verdicts. |
| 2026-11-23 | session-20261123-165425 ([summary](data/session-20261123-165425-summary.md)) | 0.0.0-763-gffcaf50 | AC; `-Quiesce`, quiet for every cell | All seven cells PASS: s20 disk:0 to null (0.990, 1.001), stick to null (0.988, 1.018), file to stick (0.969, 1.021), stick to file (0.989, 1.003); disk:0 to null depth 1 (0.997, 1.041), depth 2 (0.975, 1.065), depth 8 (1.007, 1.024). Defender real-time stayed off after the restore (see Confounders). |

## Findings

From the factorial bench (run 1's AC rows with the battery rerun; disk:0 to
null, 512 KiB x depth 8, 8 runs planned per cell; full tables in
[the report](data/2026-11-23-factorial-report.md), regenerated 2026-11-24).
Method, from `bench/Factorial.psm1`: the intervals are 95% percentile
block-bootstrap intervals of a mean difference (4000 resamples), resampling
whole sub-blocks (power x Defender state x sub-block), the unit the design
randomises. There are 2 sub-blocks per Defender state, so each interval is 2
blocks against 2 and coarse: close to the range of the block-mean
combinations. 32 intervals are reported and the 95% ones are unadjusted, so
about 1.6 would exclude 0 by chance alone (the report's Bonferroni column
equals the 95% interval here). Rows where the Defender state read back
(DefenderSeen) disagreed with the one set are left out: 20 of the 64
Defender-off runs read back on, so the off cells have 5 or 6 runs.

- Windd minus diskspd: 3 of the 8 power x Defender x affinity cells have an
  interval that excludes 0. CPU 0, Defender on, AC: -8 MB/s ([-13, -2]).
  Floating, Defender off, AC: -7 ([-9, -1]). CPU 0, Defender on, battery: +79
  ([16, 143]). CPU 0, Defender off, AC is -22 ([-70, 3]) and includes 0, as do
  the other four cells (differences -6, +20, +16, -3). On AC every difference
  is -22 to -6 MB/s on rates of about 5,120 to 5,250. The factorial cannot
  show there is no shortfall: with two blocks against two the intervals are
  coarse, and the battery ones span tens to a hundred MB/s.
- Battery power lowers both tools: the battery-minus-AC differences run from
  -110 to -449 MB/s, with the larger drops when floating (windd -279 to -423;
  diskspd -283 to -449) than when pinned (windd -110 to -205; diskspd -148 to
  -292). Every one of these intervals excludes 0.
- On AC, floating is faster than pinning to CPU 0 for both tools: windd +54
  (Defender on) and +126 (off), diskspd +53 and +111 MB/s, every interval
  excluding 0. On battery floating minus CPU 0 is negative in all four cells
  (windd -163 and -43, diskspd -104 and -24), and two of those intervals
  include 0.
- Defender real-time on against off, on battery: windd -24 (CPU 0) and -144
  (floating), both intervals including 0; diskspd -87 (CPU 0) and -166
  (floating), both excluding 0, Defender on lower. On AC the two pinned cells
  read 71 MB/s (windd) and 57 MB/s (diskspd) higher with Defender on, intervals
  excluding 0, which is the wrong sign for a Defender cost and is not
  interpreted here; the floating AC cells show no difference (-0 and -1). The
  on cells have 8 runs and the off cells 5 or 6 after the exclusion, and this
  design cannot separate these from drift between sub-blocks.
- Position in the round. Averaged over all 108 kept runs the four positions are
  5,093, 5,040, 5,055 and 5,080 MB/s, with no consistent trend. In
  run 1's AC block the four positions were within 12 MB/s of each
  other, and run 1's battery block showed position 1 lowest (3,930, then 4,449,
  4,777, 4,622), but that is the block the standby stall confounds, and the
  rerun showed no such pattern (4,973, 4,836, 4,921, 4,926). No warm-up effect
  is established.
- compare.ps1 ran diskspd at its default affinity, CPU 0, while windd
  floats, until code review round 1 (2026-11-24, F19) added -n so both float.
  The factorial pairs the tools at the same affinity, so it does not measure that
  pairing. It shows floating faster than CPU 0 for both tools on AC (by 53 to
  126 MB/s), so a floating windd against a pinned diskspd is not a neutral
  pairing on AC, and on battery the sign is the other way. The data does not
  say why affinity moves a tool's figure. What the factorial did not do is
  reproduce the 2026-11-22 battery session's shortfalls, which were larger:
  windd's median was 3,653 MB/s against diskspd's 5,181, below every run kept
  in the factorial's battery block (the slowest was 3,960 MB/s). That session
  had Search and Defender on and varied nothing, so its cause is not
  established here.
- The quiesced AC session (2026-11-23 18:58) passed every cell, including the
  two (file to stick; disk:0 depth 2) that had been inconclusive on the same
  build family earlier that day under a noisier host. That the host was quiet is
  the one difference recorded between those runs; the runs also differ in build
  (760 against 763), so the evidence does not isolate it.

## Confounders and lessons

- Modern Standby. On battery, with the display timed out, a long copy can be
  suspended: run 1's battery block was in standby from 21:25:10 to 22:01:25 and
  one copy stalled about 31 minutes. Unless something holds a power request, the
  figures from such a run are not usable. windd now holds a system power request
  while copying (s26, checked by `tests\host\awake_e2e.ps1`), and the factorial
  bench holds one itself (SetThreadExecutionState, system and display) and
  counts Kernel-Power 506 and 507 events at the end.
- Windows restarts Windows Search and turns Defender real-time protection back on
  during a session: the 2026-11-23 12:39 session began quiet and was not by the
  second and fourth cells. `session.ps1 -Quiesce` disables the Search service,
  sets the Defender preference and the policy value, re-checks before every
  compare cell and restores both in a `finally`. Run unquiesced, a session only
  records the state as warnings.
- Defender after a long quiesce. After the ~2 hour `-Quiesce` session of
  2026-11-23, restoring the policy and the preference left
  `RealTimeProtectionEnabled` False through 60 seconds of retries and a
  `gpupdate`; Defender reported real-time off for several minutes before
  reading on again. A short aborted session restored it at once. `session.ps1`
  now warns and names the Windows Security toggle and a reboot as the remedies.
  Check `Get-MpComputerStatus` after a quiesced session.
- diskspd pins to CPU 0 by default; `compare.ps1` passes -n (since 2026-11-24)
  so it floats like windd. See Findings for the size of that on this host. The
  factorial bench runs both tools both ways.
- Writes to the system disk are not usable as references: diskspd itself moved
  from 1,048 to 4,936 MB/s between neighbouring cells in the RFC's spike, which
  is why write and SATA cells wait for a fast non-system drive.
- Earlier windd-only slowdowns in sessions coincided with battery power, running
  Search and Defender, and the pinned-against-floating pairing. No run varied
  each of those separately outside the factorial, so none is named as the cause.
- Bench-script bugs cost runs twice (2026-11-21 session 1, 2026-11-23 16:52).
  PowerShell variable names are case-insensitive: a variable may not share a
  parameter's name in another case.

## Open items

- t-fast-drive: a fast non-system drive for the write cells and target-state
  figures, and SATA (s22 to s25 wait on it).
- The tasks in the RFC-0003 fence (t-s12-disk0-null, t-s20-file-to-stick and
  t-s19-depth2 each have a passing rerun recorded for Corey to close).
- The 2026-11-22 battery session's shortfall (windd 3,653 against diskspd 5,181
  MB/s) is not reproduced or explained; a battery session with the host kept
  awake and quiet would test it.
- The factorial's Defender-on-faster result on AC pinned to CPU 0 (windd +71,
  diskspd +57 MB/s) is an unexplained reading from 2 blocks against 2; a rerun
  with more rounds would show whether it stays.
