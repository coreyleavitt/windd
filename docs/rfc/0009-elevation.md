+++
type       = "rfc"
id         = "0009"
title      = "RFC-0009 — Elevation: fail fast with the command that works, then obtain the token once and keep the user's console"
state      = "in-progress"
profile    = "rfc-flow@6"
wiring     = "unproven"
review     = "unreviewed"
size       = "m"
value      = "high"
blocked_by = ["0002"]

[[slice]]
id    = "s2"
title = "Spike, host: a hidden `runas` relaunch of windd attaches to the parent's console, reads the token, prints progress, takes Ctrl+C, and pulls the parent's redirected handles"
state = "done"
gate  = "bench/relaunch_spike.ps1"
body  = "Settled facts a to e before relaunch.nim was written. The spike is a standalone exe, bench/attachspike.nim, built by bench/build_attachspike.nim (its container gate compiles it, answers --version and refuses a bad command line); it is not a `-d:winddSpike` build of windd, so the product's rules rows are unchanged. It does what the relaunched child (s3c-child) does: FreeConsole, AttachConsole(pid), for each handle value that is not 0 OpenProcess(PROCESS_DUP_HANDLE) on the parent and DuplicateHandle the value into itself and SetStdHandle; for a 0 value (a console handle, which cannot cross processes) it reopens CONIN$ or CONOUT$ and SetStdHandle's that, because after AttachConsole the std handles were stale; then it prints a line to stdout and stderr, reads one line with ReadConsoleW, prints GetConsoleScreenBufferInfo's width, ticks in 200 ms steps, installs a console control handler that exits 4, and logs its cwd and the value of WINDD_TRACE beside the exe. The parent is bench/relaunch_spike.ps1 (pwsh with a C# body), run from an unelevated shell, so it needs no Demote.psm1: it starts the child with ShellExecuteExW `runas`, SW_HIDE, SEE_MASK_NOCLOSEPROCESS|SEE_MASK_NOASYNC, its own pid and its std handle values (0 for a console handle), lpDirectory set to a chosen cwd, holds a handler that returns TRUE for Ctrl+C, waits on hProcess and prints the child's code and logged facts. It is an operator script, because the dialog is. Vectors, under conhost, Windows Terminal and ptyrun's ConPTY: the child's lines appear in the parent's console; a typed line reaches the child; the width is the console's; Ctrl+C reaches the child (exit 4) and the parent survives its wait and reads the code; with stderr redirected to a file the child's stderr lands in that file and its stdout reaches the console; a declined dialog gives FALSE with 1223; the child's cwd is lpDirectory and WINDD_TRACE is or is not inherited. The outcome is in \"s2 outcome\" below, including that the std handles were stale after AttachConsole and that reopening CONIN$ and CONOUT$ and SetStdHandle'ing them is required of the child (s3c-child). Needs: none. Gate: bench/relaunch_spike.ps1."

[[slice]]
id    = "s1-probe-wire"
title = "Probe, dev host and operator: the facts the wire and the parent check lean on: the parameter limit, lpParameters byte-exactness, the child's parent and process group, a Zone.Identifier-tagged exe, the same-user SID, drive-letter visibility on a split token"
state = "done"
gate  = "bench/relaunch_spike.ps1"
body  = "Small, no product code. bench/relaunch_spike.ps1 (s2's parent) gains a `-Probe wire` mode; bench/attachspike.nim gains the log lines the probes need. Facts, each naming what it moves: m (lpParameters at the 32767 UTF-16 unit limit, counted over the whole line with the quoted exe path: the length at which ShellExecuteExW fails and with which code; fixes the ldTooLong threshold in s3a); q (lpParameters arrive byte-exact through ShellExecuteExW: a probe line holding `%1`, `%*`, `%TEMP%`, a trailing backslash before a closing quote, a quoted argument with spaces and non-ASCII text; the child logs GetCommandLineW and the parent compares; it fixes whether tailAfterProgram needs any escaping before s3a's vectors are written); l (the child logs its own parent pid from NtQueryInformationProcess ProcessBasicInformation, which must be the caller's, so appinfo parents the `runas` child to the caller, and whether it is in the caller's process group or job via IsProcessInJob; moves the parent check in attachToParent, s4a's stop channel and the process-group flag of the seam launcher in s3c-seam and s5b); j (MOTW: a copy of attachspike.exe tagged with a Zone.Identifier stream, ZoneId=3, started by `runas`: whether a security-warning or SmartScreen dialog is added; if so s3c-parent passes SEE_MASK_NOZONECHECKS); t (same user: the elevated child of a split-token administrator reads a TokenUser SID string equal to its parent's, so s3e's compare says `same` and prints no note); k, the drive-letter half (a mapped network drive and a subst drive made in the unelevated shell: whether the elevated child of a split-token administrator sees the letter, with and without EnableLinkedConnections; the predicate the parent will use, `the letter is not globally defined`, tested by opening `\\\\?\\GLOBALROOT\\GLOBAL??\\X:` and `\\\\?\\Global\\X:` from the parent against what the child then sees; and what QueryDosDeviceW returns for each, which fixes the prefix substitution of s3a). Every operator table records EnableLUA, ConsentPromptBehaviorAdmin, ConsentPromptBehaviorUser and PromptOnSecureDesktop beside the OS build and the terminal. Results go in the facts table. Needs: s2. Runs: dev host and operator. For s3a, s3c-parent, s3c-child, s3c-seam, s3e, s4a and s5b. Gate: bench/relaunch_spike.ps1 -Probe wire."

[[slice]]
id    = "s1-probe-env"
title = "Probe, dev host and operator: the environment facts: `runas` without a desktop, consent focus, close delivery across the two processes, whether the consent dialog times out, a Break handler across the console switch"
state = "done"
gate  = "bench/relaunch_spike.ps1"
body  = "Small, no product code; the `-Probe env` mode of bench/relaunch_spike.ps1. Facts: i (`runas` from an OpenSSH session and from a non-interactive scheduled task: what ShellExecuteExW returns and whether any dialog or desktop exists; by ssh into the dev host and `schtasks`; the product's pre-check makes it independent of the answer, so this records it and tells s4b whether a schtasks wrapper can drive the no-desktop vector, with which stdio and under which account); n (hwnd = GetConsoleWindow() in SHELLEXECUTEINFOW: whether the consent prompt comes to the foreground under Windows Terminal and conhost or stays a flashing button; operator; it decides whether the notice keeps its flashing-button clause); r (close delivery order across the two processes: closing the console window under conhost, closing a Windows Terminal tab, and ClosePseudoConsole, with the attached elevated child mid-copy: whether the attached child gets CTRL_CLOSE_EVENT, whether the unlock lands, whether any process outlives the other; fixes s4a's t_console_close relaunch vector); v (whether a pending consent dialog times out by itself, after how long and with which ShellExecuteExW result; it bounds how long an abandoned dialog of section B4 can stay up); w (a minimal CTRL_BREAK handler registered before FreeConsole and AttachConsole: whether it is still registered and called after the console switch; fixes the first step of attachToParent). Results go in the facts table. Needs: s2. Runs: dev host and operator. For s3c-child, s4a and s4b. Gate: bench/relaunch_spike.ps1 -Probe env."

[[slice]]
id    = "s1-probe-o"
title = "Probe, standard-user account: over the shoulder, Administrator protection, an explicit-credential share, and ConsentPromptBehaviorUser=0"
state = "done"
gate  = "bench/relaunch_spike.ps1"
body  = "Operator, from a local standard-user account, with the dev host's administrator credentials for the dialog. o: the child enables SeDebugPrivilege, opens its parent for PROCESS_DUP_HANDLE, QUERY_LIMITED_INFORMATION and SYNCHRONIZE, attaches, and reads its own TokenUser SID string; it also tries OpenProcessToken on the parent and records whether that is denied across accounts even with SeDebugPrivilege enabled, which is the reason the product does not call it and carries the parent's SID on the wire instead (section B5). p: Administrator protection on build 26200 (whether the feature is available and how it is enabled, as the dev host offers it): the elevated child's TokenUser and TokenElevationType against the parent's (the feature is described as running every elevation as a system-managed shadow administrator with a different SID, so the compare would say `other` for a user approving their own prompt; unmeasured until this row runs), whether attach, the std-handle DuplicateHandle and the SeDebug open work, what sudoStateOf sees (the HKLM value and the exe), and the exact note text that results. Where the host does not offer the feature, fact p is recorded as not measured and the DoD 4 row as not available. k, the credential half: a share connected with `net use /user:` explicit credentials in the standard user's session, named by its UNC spelling in the elevated child: which account it authenticates as. u: with ConsentPromptBehaviorUser=0 (auto-deny for standard users), what ShellExecuteExW returns and with which code; s1a-ii's launchFailureWords gains the code if it is not one of its four. Results go in the facts table. Needs: s2. Runs: a standard-user account and operator. For s3e and s5c. Gate: bench/relaunch_spike.ps1 -Probe o."

[[slice]]
id    = "s1-probe-o-u"
title = "A standard user's launch refused by ConsentPromptBehaviorUser=0 says so: 1223 is not a declined prompt there"
state = "in-progress"
gate  = "tests/unit/t_cli_install.nim"
body  = "Fact u measured 1223 for the auto-deny, with no prompt shown, where the RFC had assumed an unknown code. On a 1223 launch outcome the parent asks the elevation port (read only on that path) whether ConsentPromptBehaviorUser is the DWORD 0 and its own TokenElevationType is default (a standard user); if so, launchError says the elevation was refused by policy without a prompt, with 1223 beside the words, and the trace outcome is `policy-refused`. Any other reading keeps the declined words. Unit rows in t_sudo_advice and t_cli_install (the injected port); the end-to-end check is the s5c `uzero` row, which asserts the words from a standard-user account. Needs: s1-probe-o. For s5c."

[[slice]]
id    = "s1-probe-ct"
title = "Probe, container: the session and window-station facts of a process in the Windows container under ConPTY"
state = "done"
gate  = "bench/relaunch_spike.ps1"
body  = "s, the container half: one run of attachspike.exe's session log line through dev.ps1, under tests/e2e/conpty.nim: GetConsoleMode on stdin and stderr, ProcessIdToSessionId, whether GetProcessWindowStation has WSF_VISIBLE, whether GetConsoleWindow is NULL, and which `Session` sessionOf gives. It is a record, not a dependency: the seam's `.limited.` marker fakes the token and the desktop legs and leaves the console legs real (s3c-seam), so no container row depends on the answer. Results go in the facts table. Needs: s2. Runs: the container. For the record only. Gate: bench/relaunch_spike.ps1 -Container."

[[slice]]
id    = "s1-probe-runner"
title = "Probe, runner: `runas` on the UAC-off runner, and the runner's session facts"
state = "done"
gate  = "bench/relaunch_spike.ps1"
body  = "f: `runas` on the windows-2025 runner, elevated with UAC off. A host.yml workflow_dispatch step builds bench/attachspike.exe (bench/build_attachspike.nim) and runs bench/relaunch_spike.ps1's `-Runner` mode under ptyrun, because host steps have no console (host.yml:123-125) and the child must have one to attach to; the mode accepts an elevated shell, uses its own marker, and asserts the child starts with no dialog and attaches. One dispatch, CI being dispatch-only; the script is under bench/, so host.yml gains a step and no exact-set entry. s, the runner half: the same session log line as s1-probe-ct, from the runner's host-gate shape (pwsh with redirected handles) and from under ptyrun. Results go in the facts table. Needs: s2. Runs: the runner (one dispatch; nobody at a dialog). For s5b only. Gate: bench/relaunch_spike.ps1 -Runner."

[[slice]]
id    = "s1a-i"
title = "Pure verdict: uac.nim (TokenState, Session, sessionOf, Standing, ElevatePolicy, RunOrigin, Denied, needs, recourse, elevation, relaunchable, elevatedOf) and its truth tables"
state = "done"
gate  = "tests/unit/t_elevation_hint.nim"
body  = "The first /tdd slice. Container only; no I/O; no other slice needed. New module src/windd/uac.nim (pure, classified here; named so that it is not an inflection of elevation.nim): `TokenState = enum tkElevated, tkLimited, tkUnknown`; `func elevatedOf(t: TokenState): bool` (tkUnknown is true, as today); `Session = enum seInteractive, seNoConsole, seNoDesktop` with `func sessionOf(stdinCon, stderrCon: bool; sessionId: uint32; winstaVisible: bool): Session` (neither stdin nor stderr a console: seNoConsole; else session 0 or a window station that is not visible: seNoDesktop; else seInteractive; there is no hasConsole leg, a console stream implies it); `Standing = object token: TokenState; session: Session; stdinConsole: bool`; `ElevatePolicy = enum epAsk, epDeny`; `RunOrigin = enum orUser, orRelaunched` (not `Origin`, which errors.nim:21 already names); `Denied = enum dnySwitch, dnyNoConsole, dnyNoDesktop, dnyRelaunched`; `SideNeed = object device, probeDenied, opens: bool`; `func needs(token: TokenState; src, dst: SideNeed): set[Role]` (empty unless tkLimited; rDst when the target is a device; rSrc when the source is a device and its probe was denied or it does not open); `func recourse(origin: RunOrigin; policy: ElevatePolicy; session: Session): Result[void, Denied]`; `ElevationVerdict`, an object variant `evProceed | evRelaunch | evDenied(about: Role, why: Denied)`; `func elevation(needs: set[Role]; token: TokenState; recourse: Result[void, Denied]): ElevationVerdict` with `about = if rDst in needs: rDst else: rSrc`; `func relaunchable(token: TokenState; origin: RunOrigin; policy: ElevatePolicy; session: Session): bool` (tkLimited, orUser, epAsk, seInteractive: what cli knows before the first probe, section B8). The two truth tables are section B1's. There is no answerability input: guard.nim gains `func answerable*(yes, stdinConsole: bool): bool` beside `answer` in this slice (pure, one row each way in t_elevation_hint), and cli applies it before a relaunch (s3c-parent). Tests: tests/unit/t_elevation_hint.nim gains recourse over every origin, policy and session; elevation over every token, every subset of {rSrc, rDst} and both recourse outcomes; needs over every token and SideNeed combination; relaunchable; elevatedOf; sessionOf over each branch, with three explicit console vectors (`2>NUL` alone is seInteractive, `<NUL` alone is seInteractive, both is seNoConsole) and session 0. rules.list: uac.nim in the pure set (poison, tags, effect, strict) and a raises row; t_elevation_hint stays in `pureTests`. Needs: none. Runs: container. Gate: tests/unit/t_elevation_hint.nim."

[[slice]]
id    = "s1a-ii"
title = "Pure texts: sudoadvice.nim (SudoState, RegRead, sudoStateOf, sudoAdvice, the denial and launch-failure words, the two carriers) and the multi-line hint rule"
state = "done"
gate  = "tests/unit/t_sudo_advice.nim"
body  = "Container only; no I/O. Fact g (the sudo registry state) is folded in here and has no probe slice: sudo's own source (microsoft/sudo helpers.rs `get_allowed_mode`, read for c8) settles it, because the Policies value `HKLM\\SOFTWARE\\Policies\\Microsoft\\Windows\\Sudo\\Enabled` is a cap, not an override (the mode is the minimum of the setting and the policy, each clamped to 3; a policy of 0 is disabled by policy; an absent setting is disabled; an absent policy is 3; any other read failure of the policy is disabled by policy), and the dev host holds both keys with no `Enabled` value under either, so a registry probe would add nothing; the vectors are the source's own cases. New module src/windd/sudoadvice.nim (pure, classified here): `SudoState = enum ssAbsent, ssDisabled, ssPolicyOff, ssNewWindow, ssInputClosed, ssInline`; `RegRead = rrAbsent | rrValue(v: uint32) | rrFailed`; `sudoStateOf(exePresent: bool; policy, setting: RegRead): SudoState`; `sudoAdvice(s: SudoState; invocation: string): seq[string]` (the lines of section B7, computed once per run by the caller and passed on); `denialWords(why: Denied): string`; `launchFailureWords(code: uint32): string` (1223, 1260, 225, 8235 and other, section B6). Only the carriers are exported to the product: `func deniedError(about: Role; why: Denied; advice: seq[string]): WinddError` and `func launchError(about: Role; code: uint32; advice: seq[string]): WinddError`, both op opOpen with an oOwn cause or the Win32 code, so errors.exitCode gives 2 with no new arm (ExitClass has no 5 and gains none, errors.nim:46-53); the module returns the error and cli wraps it into a Setback, because setback.nim imports stop, which imports win32, and a pure module may not import it. The state, the advice function and the words are exported for the tests and for cli's one advice computation only. errors.nim gains only the rendering rule for a multi-line `WinddError.hint` (its doc comment, held by t_errors_render); `elevationHint` stays for `list` and the goldens that hold it (section B7). Tests: tests/unit/t_sudo_advice.nim (new, in pureTests): the sudoStateOf vectors named above; sudoAdvice over every SudoState with a pasteable invocation, one holding `&`, `|`, `^` or a double quote, and one invoked as `.\\windd.exe`; denialWords for every Denied; launchFailureWords; both carriers' exit class (2) and words; tests/unit/t_errors_render.nim the hint rule and one vector for the opOpen rendering of a denial (`opening target disk:2: needs administrator rights; ...`). rules.list: sudoadvice.nim in the pure set and a raises row. Needs: s1a-i (Denied). Runs: container. Gates: tests/unit/t_sudo_advice.nim and tests/unit/t_errors_render.nim."

[[slice]]
id    = "s1b-0"
title = "Refactor under green: the run's ports and parameters move to ports.nim and one `Run` value, and the probe becomes a port"
state = "done"
gate  = "tests/unit/t_cli_install.nim"
body  = "No behaviour change. `RunPorts` and `realPorts` move from devicewrite.nim into a new src/windd/ports.nim, so the device session never imports relaunch types; `DevicePorts` stays in devicewrite.nim, which exports a `realDevicePorts()` (the body realPorts builds inline today, devicewrite.nim:185-233) for ports.nim to call. `RunPorts` gains a `probe` port: probe.nim:115 is called directly today and `OpenHooks.refuseProbe` is a different probe (a fault hook), so the per-side admit of s1b-i-b has nothing to fake until this exists; the real port is probe.nim's proc. runCli's loose parameters (`installStop`, `budget`, `ports`; cli.nim:427-429) fold into one `Run` value in cli.nim (`installStop` becomes a `RunPorts` port), which later gains `ambient` (s3b-i) and `provenance` (s3c-child). The runCli callers pass a `Run`: t_cli_install, t_cli_file_copy.nim:69, t_device_target_stop.nim:43 and :51, t_report_region.nim:59 and tests/support/golden_vectors.nim:69 (tests/support/runcopy.nim is not one). rules.list: ports.nim is classified here (a raises row; Windows I/O). Every golden is byte-identical: t_golden and t_golden_trace run in this slice and name that. Needs: none. Runs: container. Gate: tests/unit/t_cli_install.nim, with t_golden and t_golden_trace unchanged."

[[slice]]
id    = "s1b-i-a"
title = "Under green: the token state and the standing from the host, and the Win32 declarations they need"
state = "done"
gate  = "tests/unit/t_low2_win32.nim"
body  = "No behaviour change. src/windd/elevation.nim: the token query becomes `processTokenState(): TokenState` (a failed query is tkUnknown, which proceeds as today), and `standing(): Standing` over it and the session predicates (GetConsoleMode on stdin and stderr, as output.nim:56, :69 and :106 do, never GetFileType: NUL is a character device; ProcessIdToSessionId; GetUserObjectInformationW on GetProcessWindowStation with UOI_FLAGS and WSF_VISIBLE). `Elevated = proc(): bool` stays the seam of `list`, the inventory and devicewrite (elevation.nim:35, DevicePorts.elevated, win32inventory.nim, listdisks.nim): its real implementation `processIsElevated` becomes `elevatedOf(processTokenState())`, so no consumer's signature moves and the tests that pass an `Elevated` proc (t_inventory_fallback, t_low2_win32.nim:61-78, t_device_write_session.nim:217 and :239) are untouched. Only the verdict takes a `Standing`. win32.nim and win32types.nim gain ProcessIdToSessionId, GetProcessWindowStation, GetUserObjectInformationW (with UOI_FLAGS, USEROBJECTFLAGS and its layout assert) and GetSystemDirectoryW (for sudo.exe's path in s1b-i-c). Tests: t_low2_win32 gains rows that processTokenState and standing answer in the container without failing and that processIsElevated agrees with elevatedOf of the token state. Every golden is byte-identical. This slice starts the edits to elevation.nim that must land before 0008 s3. Needs: s1a-i. Runs: container. Gate: tests/unit/t_low2_win32.nim, with t_inventory_fallback, t_golden and t_golden_trace unchanged."

[[slice]]
id    = "s1b-i-b"
title = "Under green: the per-side admit result through the probe port, and the deferred tracer"
state = "done"
gate  = "tests/unit/t_cli_install.nim"
body  = "src/windd/admit.nim (pure, already classified) gains the per-side admit result and its two decisions: `SideAdmit`, admitted(probed) or denied(error), where the denied arm carries the probe's WinddError (the value cli's reportProbe wraps into a Setback today; admit.nim is pure and cannot import setback.nim) and exists only for a probe that failed with access denied on a device spelling; `func deviceSide(spec): bool`, which is spelling.nim's isDeviceEndpoint with tailIsFile applied, so `\\\\.\\C:\\dir\\f` (a device by spelling.nim:74) is a file here and an ACL-denied file under that spelling never raises a prompt; conv=excl on a device is decided from the spelling when the target probe was denied; and `func sideNeed(admit, opens): SideNeed` for uac.needs. src/windd/cli.nim: admitOperands probes through the `probe` port and returns both sides' SideAdmit; a denied source does not end admission: the target is still probed and admitted; nothing is reported or emitted inside admission. In this slice the consumer is total and unchanged in effect: both sides admitted proceeds; otherwise the first denied side, source then target, is reported through reportProbe as today (cli.nim:132, :145), so every output is byte-identical. The deferred tracer (section B8): before the first probe cli computes `relaunchable` from the standing port, the origin and the policy; not relaunchable, the tracer is created exactly as today and the probe lines are emitted live; relaunchable, tracer creation is deferred until after both admits and the probe lines are emitted then from the admit values (a probe line carries no timestamp, trace.nim:160-163, so the bytes are the same). tracewriter.nim does not change: no held state, no new proc. Until s3c-parent the policy cli passes is the constant epDeny (there is no launcher to ask), so relaunchable is false in the product and the rule is exercised by t_cli_install's fake ports with epAsk injected through the unit hook. Tests: t_cli_install gains rows through runCli with a fake probe port and fake standing: a denied source still probes the target; the denied side reported is the source when both are denied; `\\\\.\\C:\\dir\\f` denied is an ordinary `opening source` error 5; with a relaunchable standing the trace of a completed copy is byte-identical to the live one; a stop between the probes on the relaunchable path leaves no trace file. Needs: s1a-i, s1b-0, s1b-i-a. Runs: container. Gate: tests/unit/t_cli_install.nim, with t_golden and t_golden_trace unchanged (and t_tracewriter if the slice turns out to touch tracewriter.nim)."

[[slice]]
id    = "s1b-i-c"
title = "Fail fast, wired in the container: the needs, the verdict in cli.runCopy, the sudo state, the denial with the command that works, the `elevate verdict=denied` trace line"
state = "done"
gate  = "tests/unit/t_cli_install.nim"
body  = "The first producer of the load-bearing property: an unelevated device run ends before any open, listing or prompt with the command that works. src/windd/ports.nim: `ElevationPorts = object standing: proc(): Standing; sourceOpens: proc(spec: OpenSpec; probed: Probed): bool; sudo: proc(): SudoState`, and the type `Launcher = proc(exe, params, cwd: string; hwnd: pointer): Result[ProcessHandle, uint32]`, wire-agnostic, with no field of that type yet (s3c-parent adds `launch`; there is no nil launcher and no mapping from one). `sourceOpens` is a measurement only: one GENERIC_READ open-and-close through the device open plan (openplan.devicePlan, openplan.nim:158), false on error 5. src/windd/elevation.nim: the real `sourceOpens`, and `sudoState()` (RegGetValueW reads of the setting and the policy value in win32system's pattern, plus GetFileAttributesW on sudo.exe under GetSystemDirectoryW, into sudoStateOf). src/windd/cli.nim: after both admits runCopy asks `sourceOpens` for an admitted source whenever the token is tkLimited, with no device test of its own (the device test is admit.deviceSide, in pure code, and uac.needs ignores the answer for a side that is not a device), then computes `needs`, `recourse` and `elevation`. The consumer is total: evProceed needs both sides admitted, else it reports the first denied side (source, then target) through reportProbe and withAdvice, as today, which is the path of tkElevated and tkUnknown with a denied probe; evDenied is wrapped into a Setback at the report layer from `deniedError(about, why, advice)`; evRelaunch cannot arise yet, because the policy passed is the constant epDeny until s3c-parent, and the denial therefore says `elevation is turned off for this run`. `withAdvice(e, advice)` substitutes the advice lines for errors.nim's bare `elevationHint` in the late backstop's hint; the sudo port is asked once, and only on a path that prints advice. The invocation is the raw GetCommandLineW text until s3b-i makes it `Ambient.invocation`. src/windd/trace.nim (TraceEventKind, trace.nim:38) gains `teElevate`, rendered here as `elevate verdict=denied why=<name>` with the names `switch`, `no-console`, `no-desktop`, `relaunched`; a denial's trace is the probe lines of the admitted sides (none for a denied probe) and then that line; tests/support/trace_parse.nim and trace_vectors.nim gain the vectors. Goldens: no existing error golden moves (error-nt-access-denied-device.txt, list-unclipped.txt and list-wide.txt render values built with the constant, golden_vectors.nim:193 and :331, and do not pass the cli report layer); new goldens are added, one per Denied (error-denied-switch.txt and the others). Tests: t_cli_install gains rows through runCli with fake ElevationPorts: tkLimited with a need is denied with exit 2, the Denied words and the `elevate verdict=denied why=switch` line; tkUnknown and tkElevated proceed; tkElevated and tkUnknown with a denied probe report that side as today; a denied source still probes the target; conv=excl on a device, an absent source and a nul source end in admission with their own exit class (a usage or admission refusal is exit 1, a failed probe exit 2) and never reach the verdict; `sourceOpens` is not asked when the token is not tkLimited; the sudo port is not called on proceed. The host gate tests/host/unelevated_errors.ps1 (its `disk:N` source block, :86-90 at 5defe13, and the volume blocks) is red from this slice until s1b-ii lands; the two land back to back and CI is not dispatched between them. The rules sweep gains rows across s1a-i to here: the worker-seconds constant at dev.ps1:60 is re-measured in this slice. Needs: s1b-i-b, s1a-ii. Runs: container. Gate: tests/unit/t_cli_install.nim, with t_golden and t_golden_trace."

[[slice]]
id    = "s1b-ii"
title = "Fail fast, on the host: the demoted vectors take the verdict"
state = "done"
gate  = "tests/host/unelevated_errors.ps1"
body  = "tests/host/Demote.psm1 gains an env parameter so WINDD_TRACE reaches a demoted run. tests/host/unelevated_errors.ps1: the `$hint` constant is replaced by the oracle's strings (`administrator rights` and the sudo advice computed from the same registry values as the host's oracle, the minimum of the setting and the Policies value); the vectors that assert `opening source` or `opening target`, `(error 5)` and the old hint are rewritten to the verdict (exit 2, the deny words, the sudo advice and the `elevate verdict=denied why=switch` trace line, no `(error 5)`): the `disk:N` and `\\\\.\\PhysicalDriveN` source block, the volume source block (vol:X, `\\\\.\\X:`, `\\\\?\\Volume{GUID}`) and the volume target block; the `$hint` negatives of the elevated runs and of the S-denied file (which stays an `opening source` error 5 with no advice, because a file is not a device) re-point to the new advice words; the S-denied file block's other vectors are unchanged; the header's mutation record is rewritten. New vectors: a demoted `if=<file> of=disk:N` (exit 2, no disk block, one `probe` line for the file source, no `open`, stderr naming the host's sudo advice); a volume source whose probe is denied (exit 2 with the same words as the disk spelling, no `probe` line for the denied side), so `vol:X` and `disk:N` on one VHD behave alike; one demoted vector whose invocation holds a quoted path with a space, which must take the plain-words advice (the allowlist fallback of section B7); and the ssPolicyOff words: the script sets `HKLM\\SOFTWARE\\Policies\\Microsoft\\Windows\\Sudo\\Enabled` to 0 and restores the prior state in try/finally, and asserts `sudo for Windows is disabled by policy` in between. ssAbsent is the windows-2025 runner's row (Server has no sudo.exe), and the script says so; the dev host's row is whatever its state is. The demoted runs assert `elevation is turned off for this run`, the interim reason (s1c-ii keeps it true by the switch). Needs: s1b-i-c. Runs: elevated host (and the runner). Gate: tests/host/unelevated_errors.ps1."

[[slice]]
id    = "s1c-i"
title = "`--no-elevate` in the container: the switch, the synopsis, the goldens"
state = "done"
gate  = "tests/unit/t_golden.nim"
body  = "A small slice before the relaunch so that the relaunch slices move no help text. src/windd/operands.nim: `--no-elevate` is a Switch (never takes a value) whose switchRows entry has a usage token (`[--no-elevate]`, like `--yes`), and CopyOperands carries `elevate: ElevatePolicy` (epAsk by default, epDeny with the switch); cli's verdict call site keeps passing the constant epDeny until s3c-parent reads the field. src/windd/help.nim: one line in the operands list, which help builds from switchRows (help.nim:27), `--no-elevate  never ask for elevation: an unelevated device run is denied with the command that works`. The synopsis is built from switchRows (operands.nim:341, :352), so the goldens that print it move: help.txt and the 20 refusal-operands goldens that begin `usage: windd` (21 files, listed by `grep -l '^usage: windd' tests/golden`; had the usage token been empty, operands.nim:344 would skip it and only help.txt would move). The slice regenerates them and says so. tests/unit/t_operands.nim gains the switch rows (accepted, no value, last wins). windd has no shell completion and no did-you-mean (t_completions is the I/O completion-queue suite), so there is no completion row. The rules.list rows for operands.nim and help.nim are unchanged. Needs: s1b-i-c. Runs: container. Gate: tests/unit/t_golden.nim, with t_operands."

[[slice]]
id    = "s1c-ii"
title = "`--no-elevate` on the host: the switch on every demoted device copy"
state = "done"
gate  = "tests/host/unelevated_errors.ps1"
body  = "tests/host/unelevated_errors.ps1 only: every Invoke-Demoted copy that names a device passes `--no-elevate`, so that no later slice raises a dialog from the host gate; the demoted file copies (the S-denied file block) need no switch, because a file never reaches a relaunch. The rule is stated in the script's header: a demoted device run passes `--no-elevate` unless the vector is about the session (s4b's no-desktop vector is the one exception). ci_probe.ps1 and list_e2e.ps1 demote `whoami` and `list`, which never reach the verdict, and are untouched. The vectors keep asserting `elevation is turned off for this run`, now by the switch and no longer by the interim constant. Needs: s1c-i, s1b-ii. Runs: elevated host (and the runner). Gate: tests/host/unelevated_errors.ps1."

[[slice]]
id    = "s5a-i"
title = "Driver, container: ptyStart takes optional std handles for the child"
state = "done"
gate  = "tests/e2e/t_pty_std.nim"
body  = "tests/e2e/conpty.nim's ptyStart sets STARTF_USESTDHANDLES with the child's three handles INVALID_HANDLE_VALUE and passes bInheritHandles FALSE (conpty.nim:108-127), so a row with a redirected stream cannot be built. ptyStart gains optional std handles: when any is given, the handles are made inheritable, listed in a PROC_THREAD_ATTRIBUTE_HANDLE_LIST slot of the attribute list that already carries the pseudoconsole, and bInheritHandles is TRUE, so exactly those handles cross; with none given the call is byte-for-byte today's. The alternative, a `cmd /c ... 2>file` wrapper, is not chosen: it puts cmd.exe between the test and the process whose handles are the subject. ptyStart widens its command line byte-wise (conpty.nim:125-126), which this slice leaves alone: no vector in this RFC passes non-ASCII text through ptyStart (the non-ASCII wire vectors go through argsFromLine and the product launcher). Tests: a new container row, tests/e2e/t_pty_std.nim: a child started with stderr on a file writes there and not to the pty; with stdin from a file it reads the file; with none given the existing e2e suite is unchanged. Needs: none. Runs: container. Gate: tests/e2e/t_pty_std.nim."

[[slice]]
id    = "s3a"
title = "The wire, pure: relaunchwire.nim (the header, the entry, the ends, the pre-launch check), ambient.nim, and a line splitter in wide.nim, with path and quoting vectors read back through CommandLineToArgvW"
state = "done"
gate  = "tests/unit/t_relaunch_wire.nim"
body  = "New module src/windd/relaunchwire.nim (pure, classified here: the pure rules.list set plus a raises row; the name replaces round 1's relaunchargs.nim): `Relaunch = object parent (pid and creation time); std (per stream a `StdSource` variant `sdConsole | sdAbsent | sdParent(value: ParentHandle)` with `ParentHandle` a distinct uint); stop (a StdSource-shaped field for the stop event value: sdAbsent until s4a); cwd; tracePath; progressInterval: Option[uint32]; parentSid: Option[string]` (absent until s3e); `func header(r: Relaunch): string` (the one `--elevated=<fields>` argument and the two quoted path arguments, cwd and trace path); `func entry(args: seq[string]): Result[Entry, UsageError]` with `Entry = enUser(args) | enElevated(relaunch, userArgs)` (the one parse: a malformed hidden line is a usage error, never a Defect; the user's arguments are positional after the header, so `--` or `--elevated` as a user argument is no special case); `func tailAfterProgram(commandLine: string): string` (the raw GetCommandLineW text after the program token, byte for byte). The ends: `AttachStep`; `AttachFailure = object step: AttachStep; err: uint32` (a Win32 error; an NTSTATUS is converted by the caller first); `func attachExit(f: AttachFailure): uint32`, `0xE000_0000 or (step shl 16) or (err and 0xFFFF)`, with a static assert that `high(AttachStep) < 0x43`, which keeps every code below 0xE0434352 and 0xE06D7363 (the CLR and C++ exception codes), and one that no ExitClass code and no 0xC000013A falls in the range; `func childEnd(raw: uint32): ChildEnd` (ceExited(class) derived from the ExitClass enum, ceKilled for 0xC000013A, ceNotAttached(step, err), ceNoResult for any other code); `Launched = object case kind of lkNotStarted: code: uint32 of lkEnded: raw: uint32`; `func parentEnd(l: Launched; stopped: bool): ParentEnd`, the whole end decision of the parent: mirror(class), killed(status) when the stop is set and the child ended with 0xC000013A, stopped (a stop with no child: exit 4, beating a decline or a failed launch), notStarted(code) for cli to turn into launchError, and failed(words) for a child that could not attach (`the elevated run could not attach (step, error N)`) or ended without a result (`the elevated run ended without a result (code N)`, which is also what 0xC000013A gives when the parent's stop is not set). The pre-launch check: `LaunchDenied = enum ldTooLong, ldDriveRelative, ldSessionDrive, ldCwdMismatch, ldCwdTooLong`; `func launchable(lineUnits: int; paths: seq[OperandPath]; parentCwd, crossedCwd: string; sessionDrives: set[char]): Result[void, LaunchDenied]` (section B5: the whole line, the quoted exe path included, must be at most 32766 UTF-16 units (fact m, measured); an esPath operand that is drive-relative; one that is absolute on a per-session drive; one whose full path resolved against the parent cwd differs from its resolution against the crossed cwd under the same lexical rules; a crossed cwd longer than SetCurrentDirectoryW takes); `func crossedPath(path: string; dosTarget: string): Option[string]`, the QueryDosDevice prefix substitution for a subst or mapped drive (fact k), lexical, resolving no junction; `launchDeniedWords` and `func launchDeniedError(about: Role; d: LaunchDenied): WinddError` (op opOpen, exit 2, no sudo advice: sudo would meet the same path). New module src/windd/ambient.nim (a pure leaf, the full pure set, no Win32 import, no environment read): `Ambient = object tracePath, invocation: string; progressInterval: Option[uint32]`, its pure constructor, and `func ambientOf(r: Relaunch; tail: string): Ambient` (the child's: the trace path and interval from the wire, the invocation the image name and the user's tail, never the hidden header). The read of the two environment variables is not here: `ambientFromEnv` lives in cli.nim (s3b-i). The wire carries cwd, trace path and progress interval; `invocation` is derived, never crossed. The user's operands are never rewritten (the tail stays byte-exact); only the cwd and the trace path cross rewritten. src/windd/wide.nim gains `argsFromLine(line: string): Result[seq[string], ArgsFailure]`, which splits a given line with CommandLineToArgvW (argsFromArgv, wide.nim:75, takes an ArgvPtr, and commandLineArgs, :94, reads only the process's own line, so a test has no way in today). Tests: tests/unit/t_relaunch_wire.nim (pure, in pureTests): round trip of every field including an absent trace path, progress interval, stop and parentSid; user arguments that are `--`, `--elevated`, empty, spaced, quoted; tailAfterProgram over a plain line, a quoted program with trailing text (`\"a b\"c`), an unterminated quote, leading whitespace, tabs and an empty line; childEnd over 0..6, the attach range, 0xC000013A, 259 and 0xC0000005; attachExit round-tripped through childEnd for every step; parentEnd over every Launched and both stop states; launchable over each arm, with the path vectors `\\x` (root-relative, resolved against each cwd's drive), `..\\..\\x` climbing past a subst root, a junction cwd (untouched: no resolution), a subst trace path, `D:img`, and the 32767 boundary; crossedPath over a subst target, a redirector target and a letter with no target; launchDeniedWords (the words say the drive letter is not visible to the elevated run and never name a `UNC spelling`). One non-pure container test, tests/unit/t_relaunch_cmdline.nim, feeds every header and path vector through argsFromLine and compares, which is the proof that the quoting is the reader's. rules.list rows and the pureTests entry for relaunchwire and ambient. Needs: s1-probe-wire (facts m and k, and fact q for the tail). Runs: container. Gates: tests/unit/t_relaunch_wire.nim and tests/unit/t_relaunch_cmdline.nim."

[[slice]]
id    = "s3b-i"
title = "Ambient by value, first half: runMain, the Ambient in Run, the tracer and the progress meter, with no behaviour change"
state = "done"
gate  = "tests/unit/t_golden.nim"
body  = "`Run` gains `ambient`. src/windd/cli.nim: `runMain(args)` replaces the isMainModule dispatch's call into runCli (windd.nim keeps its try/except shell and exit-code mapping and calls runMain), and holds the one `case entry(args)`; in this slice entry is always enUser. `ambientFromEnv` in cli.nim is the one place that reads WINDD_TRACE and WINDD_PROGRESS and the raw GetCommandLineW text (cli.nim is exempt from the pure rows; ambient.nim stays pure). The tracer is `newTracer(ambient.tracePath)` and the progress meter takes `ambient.progressInterval`, so two of the three environment reads that exist today go: tracewriter.nim:87 and cli.nim:173. `withAdvice` and the denial take `ambient.invocation`. No rules.list row holds `no getEnv outside cli.nim`: t_compile_rules has no such rule kind (knownRules, t_compile_rules.nim:79), so the claim is narrowed to what the compiler holds, that the pure set cannot read the environment (the existing tags rows), and the removal of the three impure reads is held by review, here and in s3b-sink. Every golden is byte-identical: t_golden and t_golden_trace run in this slice and name that. Needs: s3a, s1b-i-c. Runs: container. Gate: tests/unit/t_golden.nim, with t_golden_trace byte-identical."

[[slice]]
id    = "s3b-sink"
title = "Ambient by value, second half: the TraceSink through the seam and the fault hooks"
state = "done"
gate  = "tests/e2e/t_golden_trace.nim"
body  = "faults.nim's WINDD_TRACE read (faults.nim:59-70, `appendToTrace`, the read at :67) goes, the third and last of the impure environment reads: seam.nim's four procs (fileHooks, decorate, allocatorFor, newQueue) gain a `TraceSink` parameter that cli builds once from the Ambient (a sink that opens, appends and closes per line through tracewriter.openTrace, as appendToTrace does), and faults.nim passes it to `faultTrace`. TraceSink is test and CI surface only: a product build passes it and nothing writes through it. Modules: seam.nim, faults.nim, cli.nim. Every golden is byte-identical, the seam build's included: t_golden_trace and the seam-build e2e tests run in this slice and name that. Needs: s3b-i. Runs: container. Gate: tests/e2e/t_golden_trace.nim, with t_nobuf_fallback unchanged."

[[slice]]
id    = "s3c-decl"
title = "The Win32 declarations of the relaunch, with the SHELLEXECUTEINFOW layout assert"
state = "done"
gate  = "tests/unit/t_low2_win32.nim"
body  = "Declarations only, so the two halves that follow change no shared file but cli.nim. win32.nim and win32types.nim gain importc for what does not exist yet: ShellExecuteExW (shell32, which win32.nim:336 already loads) with SHELLEXECUTEINFOW, its masks (SEE_MASK_NOCLOSEPROCESS, NOASYNC, FLAG_NO_UI, NOZONECHECKS) and its layout assert; CoInitializeEx (ole32: win32.nim's `{.push dynlib.}` resolves a library at startup, not on first call, so ole32 loads eagerly in every run, an accepted cost that this RFC states plainly); GetProcessTimes, GetExitCodeProcess, GetConsoleWindow, FreeConsole, AttachConsole, SetStdHandle, SetCurrentDirectoryW, NtQueryInformationProcess (ntdll, with PROCESS_BASIC_INFORMATION and its layout assert) and RtlNtStatusToDosError; GetDriveTypeW; and CreateProcessW with STARTUPINFOW and PROCESS_INFORMATION for the seam launcher of s3c-seam, declared here with the other importc and not in a module of its own, because CLAUDE.md puts every importc in win32.nim. Already declared and reused: OpenProcess, DuplicateHandle, GetConsoleMode, GetFileAttributesW, RegGetValueW, QueryFullProcessImageNameW (win32.nim:209), QueryDosDeviceW (win32.nim:176), GetCurrentDirectoryW, GetCommandLineW, WaitForSingleObject, WaitForMultipleObjects, CreateEventW, SetConsoleCtrlHandler. The SID declarations are s3e's. Tests: t_low2_win32 gains a row per new struct size and one call each of GetConsoleWindow and GetProcessTimes on the test process. Needs: s1b-i-a (the same two files). Runs: container. Gate: tests/unit/t_low2_win32.nim."

[[slice]]
id    = "s3c-parent"
title = "The parent half: relaunch.nim, the Launcher port, the evRelaunch arm, the answer check, the typed pre-launch denials, the notice, the mirrored end"
state = "done"
gate  = "tests/unit/t_relaunch_wait.nim"
body  = "src/windd/ports.nim: ElevationPorts gains `launch: Launcher` (never nil; the real one is relaunch.nim's ShellExecuteExW launcher), and cli's verdict call site stops passing the constant epDeny and reads `CopyOperands.elevate`: the interim wording ends here. src/windd/operands.nim gains the one table of path-bearing operands (`if=` and `of=` today; RFC-0005 and RFC-0006 will add more), in the slice that reads it. src/windd/relaunch.nim, I/O only (a raises row): `proc relaunch(c: Capture; tail: string; launch: Launcher): Result[Launched, WinddError]` takes the capture (`capture(a, drives)`, which cli makes once, checks with `launchable`, and passes on, so the line launched is the line checked). `capture` reads the std handles and their sources (sdConsole is GetConsoleMode succeeding, never GetFileType), the parent's creation time by GetProcessTimes, the cwd and the trace path, each crossed through crossedPath when its drive is per-session (QueryDosDeviceW), builds the Relaunch (stop sdAbsent and parentSid absent in this slice); `relaunch` builds the line, calls the launcher with hwnd = GetConsoleWindow(), waits on the process and returns `Launched`; a NULL hProcess on TRUE is a setup failure. The real launcher: CoInitializeEx, then ShellExecuteExW `runas`, SW_HIDE, SEE_MASK_NOCLOSEPROCESS|SEE_MASK_NOASYNC|SEE_MASK_FLAG_NO_UI (and SEE_MASK_NOZONECHECKS if fact j says so); the priority class does not cross `runas` and is not carried. src/windd/cli.nim, the evRelaunch arm, in order: when rDst is in the needs and `answerable(yes, standing.stdinConsole)` is false the run ends with the existing `Refusal(wNoTerminal)` about rDst, the same words and exit 1 as an elevated run gives (guard.nim:433-438), and the launcher is not called; then `launchable(...)`, whose LaunchDenied is reported through launchDeniedError (exit 2) with the trace line `elevate verdict=denied why=too-long|drive-relative|session-drive|cwd-mismatch|cwd-too-long`; then the pre-launch notice, one text, `windd: needs administrator rights; approve the elevation prompt (it may be a flashing taskbar button)` (the clause goes if fact n shows the prompt takes the foreground), to stderr when stderr is a console, else to CONOUT$ (seInteractive guarantees one of stdin and stderr is a console, so there is no third arm); then `relaunch`, and `parentEnd(launched, stopped = false)` decides the exit (the stop input is wired in s4a; until then a press reaches both processes natively and a second press ends as `without a result`). `elevation()` and `launchable()` are the only deciders of whether a launch happens. The parent opens no tracer and no queue on evRelaunch (newQueue and the waker move below the verdict); only on a wNoTerminal refusal, a LaunchDenied, a declined or a failed launch does it open one and write the probe lines of the admitted sides and then, for the last three, `elevate verdict=denied why=<arm>` or `elevate outcome=declined|failed code=N` (trace.nim's teElevate gains the outcome rendering here). Tests: tests/unit/t_relaunch_wait.nim with a test Launcher (it starts the test exe in a child that exits with a chosen code, or never starts): the mirrored code for each exit class; a code outside the table and a crash status (exit 2, `the elevated run ended without a result (code N)`); an attach code, with the ceNotAttached words, and a ceNoResult code with its words; a launcher that reports 1223 and one that fails (launchError, exit 2, the trace's `elevate outcome=` line); launchFailureWords wired for 1260, 225 and 8235. t_cli_install rows with a launcher that fails the test if called, over each denial knowable before the launch: conv=excl on a device, an absent source, a nul source, the wNoTerminal refusal, and each LaunchDenied arm; a row that `--no-elevate` gives dnySwitch and its words; the notice golden (one file), on stderr and, with stderr redirected, on the console. The host gate's demoted device runs pass `--no-elevate` since s1c-ii, so nothing on the host changes. rules.list: relaunch.nim's raises row. Modules: relaunch.nim, ports.nim, operands.nim, cli.nim, trace.nim. Needs: s3a, s3b-i, s3c-decl, s1c-i, s1c-ii, s1-probe-wire (fact j). Runs: container. Gate: tests/unit/t_relaunch_wait.nim, with t_cli_install."

[[slice]]
id    = "s3c-child"
title = "The child half: attach.nim, Provenance, the hidden entry in runMain, the Attacher seam, the child's first trace line"
state = "done"
gate  = "tests/unit/t_cli_install.nim"
body  = "src/windd/attach.nim (a raises row; Windows I/O): `attachToParent(r: Relaunch): Result[Attached, AttachFailure]`, in this order (section B5): ignore Ctrl+C with SetConsoleCtrlHandler(nil, TRUE), which survives the console switch (fact w: a CTRL_BREAK handler registered before FreeConsole does not, so none is registered here); open the parent with PROCESS_DUP_HANDLE, QUERY_LIMITED_INFORMATION and SYNCHRONIZE into an Owned; check the parent: its pid is the child's own parent pid (NtQueryInformationProcess, the NTSTATUS converted by RtlNtStatusToDosError before it is encoded), its creation time matches, and its image is the child's own file by identity (QueryFullProcessImageNameW, then win32handle.queryIdentity, win32handle.nim:160); only then FreeConsole and AttachConsole, and at once the minimal CTRL_BREAK handler (fact w: only a handler registered after AttachConsole is called; a Break between the two ends the child with 0xC000013A, which B4 maps to ceKilled), then CONIN$ and CONOUT$ reopened and SetStdHandle'd for each sdConsole stream, DuplicateHandle for each sdParent value, SetStdHandle(nil) for each sdAbsent stream (a pre-switch value must not stand for one), SetCurrentDirectoryW. The child writes nothing on an attach failure: it exits with attachExit and the parent reports. `Attached {.requiresInit.}` owns the parent process handle (and, from s4a, the duplicated stop event); owning handles, it is not copyable and is moved (`sink`) to its consumer. `Provenance = object case origin: RunOrigin of orUser: discard of orRelaunched: attached: Attached`, one variant, so the origin and its evidence cannot disagree; `Run` carries `provenance` and the verdict reads `.origin`. Nim 2.2.10 miscompiles or rejects a requiresInit type inside Option or Result in some positions (the notes at guard.nim:57-62, cli.nim:116-117, copyphase.nim:104-108), so where `Result[Attached, AttachFailure]` trips it the proc takes an out-parameter and the variant is built directly; no `Option[Attached]` appears. src/windd/cli.nim: runMain's `case entry(args)` sends enElevated through an `Attacher` seam, builds `ambientOf(relaunch, tail)`, and runs the user's arguments with provenance orRelaunched, so the verdict denies a non-elevated hidden run with dnyRelaunched and can never relaunch. The child's first trace line is `elevate via=relaunch parent=<pid> user=unknown` (teElevate's third rendering; no SID is compared until s3e). `--elevated` is kept out of help and the synopsis here, in the slice that adds the entry (t_operands and t_golden; windd has no shell completion and no did-you-mean). Tests: t_cli_install gains the hidden-entry rows through a fake attacher, which mints an `Attached` through a -d:winddUnitHooks constructor, as the init rows do for Clearance: a hidden entry with other operands or without its fields is usage; the hidden entry never calls the launcher, even with a tkLimited port; a tkLimited hidden run with a need is denied with the dnyRelaunched words and exit 2; the child's Ambient invocation never holds the header; a failing attacher exits with the attachExit code and writes nothing. rules.list: attach.nim's raises row and the `Attached` requiresInit mutation. Modules: attach.nim, cli.nim, trace.nim. Needs: s3c-parent, s1-probe-wire (fact l), s1-probe-env (fact w). Runs: container. Gate: tests/unit/t_cli_install.nim, with t_operands."

[[slice]]
id    = "s3c-seam"
title = "The relaunch end to end in the container: the seam markers, the container launcher, the seam build, and the seam exe relaunching itself"
state = "done"
gate  = "tests/e2e/t_relaunch_self.nim"
body  = "The second producer of the property, through the real binary. The markers live in faults.nim under -d:winddNobufSeam (not winddUnitHooks; cancelRounds is the unit-only hook) and ride a FILE operand's name: `.limited.` makes the `standing` port answer tkLimited with the desktop legs interactive (a non-zero session, a visible window station) while the console legs stay the real GetConsoleMode answers, so a `2>NUL <NUL` row is a real seNoConsole; `.nodesk.` negates the desktop legs; `.needsrc.` and `.needdst.` name the side that is treated as a device that needs; `.slowlaunch.` delays the launcher (s4a's latched-press row). A marker is read only when the entry is enUser: the hidden entry is always built with the real ports, so no marker reaches the child, and a file copy relaunches in the container. The container launcher is a proc in faults.nim under the same define (faults.nim already carries a winddNobufSeam raises row, rules.list:69, so no new module and no new row): CreateProcessW (declared in win32.nim, s3c-decl) with a hidden console, bInheritHandles FALSE, a scrubbed environment block, a different lpCurrentDirectory, and the process-group flag that mirrors fact l (CREATE_NEW_PROCESS_GROUP when the `runas` child is not in the caller's group), so the cwd, the trace path and the progress interval arrive only through the wire, never by inheritance. tools/container.ps1 builds the seam exe (bin\\seam\\windd.exe) only after the `build` command has exited (:98 against :90), so `dev.ps1 build` does not produce it today: this slice makes it produce it. Container gate, tests/e2e/t_relaunch_self.nim under tests/e2e/conpty.nim (with s5a-i's std handles): a file copy through the relaunch lands byte-exact; redirected stderr lands in its file; an sdParent stdin (from a file) and stdout (to a file) cross (the RFC-0006 `-` source note in Order: nothing more is claimed), and a run whose stderr is absent (a NULL handle, made by a relay process that calls SetStdHandle(STD_ERROR_HANDLE, NULL) and starts the seam exe with the console inherited and no std handles passed) relaunches, completes byte-exact and exits 0, with the child's summary on neither the pty nor a file; the trace has no field for the wire's stream kinds, so the sdAbsent value itself is not read back; `2>NUL` alone and `<NUL` alone relaunch and both together are denied with dnyNoConsole; `.nodesk.` is denied with dnyNoDesktop; a `.needdst.` target with stdin from a file and no `--yes` ends with the wNoTerminal words and exit 1 and no child; the cwd and trace path arrive and the first trace line is `elevate via=relaunch parent=<pid> user=unknown`, with no stderr note; WINDD_PROGRESS set in the parent takes effect in the child although the launcher scrubbed the environment; the pre-launch notice appears once on the console, and with stderr redirected appears on the pty and not in the file; one 32767-unit row; the exit code mirrors; a clean exit leaves no process behind. The parent check is proved by three rows that start bin\\seam\\windd.exe directly with a well-formed header: the right pid with a wrong creation time, a live process that is not its parent, and a pid that names no process; each asserts the AttachStep in the exit code. The literal form \"the exe names itself as the parent\" is not built: a process's pid is unknowable before it starts and its command line is fixed at creation, so a header cannot name the pid of the process it heads; its property (a pid that is not the child's parent is refused at asCheckParentPid) is the not-its-parent row's. A typed line reaching the child is not a row here: only the device confirmation reads stdin (cli.nim:335), so that row is s5b's. Modules: faults.nim, seam.nim, tools/container.ps1. Needs: s3c-child, s3b-sink, s5a-i, s1-probe-wire (fact l). Runs: container. Gate: tests/e2e/t_relaunch_self.nim."

[[slice]]
id    = "s4a"
title = "The stop channel: yieldStop and Yielded, the waiter handler, the launch on a worker thread, watchStops and the watcher's lifetime, the stop's source in the child's trace, ceKilled"
state = "done"
gate  = "tests/unit/t_relaunch_wait.nim"
body  = "src/windd/interrupt.nim is factored (section B4) and exports three names only: `yieldStop`, `Yielded` and `watchStops`; `raiseStop(kind)` (idempotent: the kind, the flag and the event) and `driveStop(bound)` (the cancel and wake rounds until `finished`, interrupt.nim:136-153) are private, and `handleCtrl` (interrupt.nim:102) keeps the `handling` second-press override (:116) and calls both. The parent: `yieldStop(): Result[Yielded, Stopped]` stores waiter mode and then loads the stop flag; the handler calls raiseStop first, unconditionally, and then loads the mode and branches. Each side stores, then loads, both sequentially consistent, so at least one sees the other and no press is lost between them; a stop seen by yieldStop means no launch and exit 4. `Yielded {.requiresInit.}` is minted only by yieldStop and carries the stop event handle (interrupt.nim's existing manual-reset stopEvent, :48) as a field, which is the value relaunch.nim puts on the wire: from this slice `relaunch` takes `y: sink Yielded` and the wire's stop field is no longer sdAbsent. In waiter mode the handler returns TRUE for CTRL_C and CTRL_BREAK without driveStop and FALSE for CTRL_CLOSE; the waiter branch is tested before `handling`. The launch moves to a worker thread: ShellExecuteExW blocks while the dialog is up, so the launcher runs on a worker (CoInitializeEx there) and main waits on {worker, stop event}; on a stop the parent exits 4 at once and abandons the dialog, and a child approved afterwards fails its parent open or check and exits with an attach code nobody reads. `parentEnd` now receives the real `stopped`; a stop beats a decline or a failed launch, and the trace line is `elevate outcome=stopped`. The child: `watchStops(a: sink Attached)` starts one watcher thread whose wait set is {the duplicated parent stop event, the parent process handle, a quit event}; it owns the two handles moved in and closes them after the join; interruptDone sets the quit event before it joins; the three wake reasons are a stop from the parent's event, the parent's death, and quit; it handles one stop and exits: raiseStop(skInterrupt) and driveStop(none) without touching `handling`, which makes `never a second press` structural. The thread proc, like the launch worker, has a top-level guard: windd.nim:16-31 covers main only, and a Defect on either thread exits 6 as on main. Registration is after installStop and initInterrupt (cli.nim:458; initInterrupt resets the state, interrupt.nim:184-193), with a synchronous zero-timeout check of the sources first so a press latched before the child registered is honoured. installInterruptFor's order (interrupt.nim:207-208 clears the ignore, then registers) becomes register, then clear, so no window exists in which Ctrl+C takes the default. The compiler holds only the `Yielded` requiresInit mutation and the raises rows; the handler and watcher discipline is held by review (0007:819 says review; there is no handler-thread row). The relaunched child's trace names the stop's source, `stop via=console|parent-event|parent-death` (a new `teStop` kind in trace.nim, emitted only when the provenance is orRelaunched, so a direct run's trace is unchanged). childEnd's ceKilled: with the parent's stop set and the code 0xC000013A (the child's second press, ended by the default handler) the parent exits with the same status, as a direct run does, with no `without a result` words; without the stop set it is the `without a result` failure. Tests: tests/unit/t_relaunch_wait.nim gains the stop rows: ceKilled with and without the stop set; a stop beating a decline and a failed launch; a stop while the test launcher blocks (exit 4 at once); the waiter handler returns TRUE for CTRL_C and CTRL_BREAK and FALSE for CTRL_CLOSE; the event never trips the hard-kill override; the parent handle signalling raises the ordinary stop; yieldStop after a latched press. Under conpty, in tests/e2e/t_relaunch_self.nim, worded as a file copy can show them (no lock lines): an event-only stop (exit 4, `stop via=parent-event`); the parent killed mid-copy (the child's trace ends with `stop via=parent-death` and its ordinary stop tail, and no process is left); a press latched during a `.slowlaunch.` launch (exit 4, no child); a clean exit with a live watcher (the copy completes, the process exits promptly, no handle or thread is left waiting). tests/e2e/t_console_close.nim gains a relaunch vector (parent death racing the child's own close is safe because the watcher leaves `handling` alone), with fact r as its oracle. Modules: interrupt.nim, relaunch.nim, attach.nim, cli.nim, trace.nim. This slice edits interrupt.nim wherever 0008 s3 has by then moved it. Needs: s3c-seam, s1-probe-wire (fact l), s1-probe-env (facts r and v). Runs: container. Gate: tests/unit/t_relaunch_wait.nim, with t_relaunch_self and t_console_close."

[[slice]]
id    = "s4b"
title = "The failure paths on the host: the no-desktop vector"
state = "done"
gate  = "tests/host/unelevated_errors.ps1"
body  = "tests/host/unelevated_errors.ps1: the no-desktop denial is a vector, a demoted device run started non-interactively through a `schtasks` wrapper (fact i), taking the dnyNoDesktop words and exit 2. It is the one demoted device run without `--no-elevate` (the stated exception to s1c-ii's rule), because the switch would be denied first and the session predicate never asked; it is safe because seNoDesktop is denied before any launch. The wrapper gives the run a console for stderr or stdin (a hidden console window of the task, not three redirected handles), or the run would be seNoConsole and prove the wrong arm; the demotion account needs the `Log on as a batch job` right for the task to start, which the script grants and removes in try/finally; the task has a short timeout and is killed and deleted in finally, so a wrongly raised dialog cannot hang the gate. If fact i says a scheduled task cannot be driven that way, the vector is an operator row in s5c and this slice says so. No demoted vector runs a relaunch unattended, because a demoted run on the runner has no dialog to click; the script states that none expects one. The launch-failure words (1260, 225, 8235) are not host vectors: they cannot be provoked on the runner, so they are the container's, through launchFailureWords and the test launcher (s3c-parent), and best-effort operator rows (s5c). Needs: s3c-parent (the launcher exists, so the vector proves a denial that would otherwise launch; and the script's row order), s1c-ii, s1-probe-env (fact i). Runs: elevated host (and the runner). Gate: tests/host/unelevated_errors.ps1."

[[slice]]
id    = "s3e"
title = "Over the shoulder: SeDebug, the parent's SID on the wire, the three-state compare, the note, the `user=` field"
state = "done"
gate  = "tests/e2e/t_relaunch_self.nim"
body  = "Until this slice the child's line says `user=unknown`, nothing is compared and SeDebugPrivilege is not enabled for the attach. The parent (relaunch.nim) puts its own user SID string (TokenUser of its own token, ConvertSidToStringSidW) in the wire's `parentSid`; the field is advisory: it feeds one note and one trace field and gates nothing. The child (attach.nim) reads its own TokenUser SID string and compares through a pure `func userMatch(wire: Option[string]; own: string): UserMatch` in relaunchwire.nim: `same`, `other`, and `unknown` only when the field is absent or malformed. The child never calls OpenProcessToken on its parent (across accounts it is likely denied even with SeDebugPrivilege; fact o records it). SeDebugPrivilege is enabled before the parent open: holders.nim's enableDebugPrivilege (holders.nim:157-175) is exported from this slice and made to return bool, because today it discards ERROR_NOT_ALL_ASSIGNED and so cannot say whether the privilege was granted; the AttachFailure words name the privilege when the parent open fails without it. `Attached` carries the match. A pure `otherUserNote(name: string): string` (`windd: running as <name>; files it creates belong to that account`, neutral, because Administrator protection is described as running every elevation as a different, system-managed account; fact p, unmeasured) is printed once when the match is `other` and not otherwise; the first trace line carries `user=same|other|unknown`. The name is the child's own, GetUserNameExW(NameSamCompatible), with the SID string as the fallback; there is no LookupAccountSidW, no bounded wait and no worker thread. win32.nim and win32types.nim gain the TokenUser class constant and TOKEN_USER, ConvertSidToStringSidW, LocalFree if it is not declared, and GetUserNameExW (secur32). Tests: userMatch's unit rows in t_relaunch_wire (same, other, absent, malformed); otherUserNote's unit row (a name, and the SID-string fallback); t_cli_install drives `other` and `unknown` through runMain with the fake attacher (the note printed once for other, not for unknown, the trace field each time); t_relaunch_self's same-user arm now asserts `user=same` and no note. The real `other` arm, two accounts, has no automated proof: it is the operator row of s5c, and this slice says so plainly. Proved here: the compare (t_relaunch_wire), the note and the trace field for other, unknown and same (t_cli_install through the fake attacher), the same-user arm through the real attach (t_relaunch_self: user=same, no note), the parent's capture carrying its own well-formed SID (t_relaunch_wait). Not proved here: the real other arm, and a real open of the parent refused without SeDebugPrivilege. The refusal is the appended step asOpenParentNoDebug (never reordered; the words add `SeDebugPrivilege could not be enabled`). s1-probe-o stays an operator probe and changes no code in this slice. Modules: attach.nim, relaunch.nim, relaunchwire.nim, holders.nim, win32.nim, win32types.nim. Needs: s3c-seam, s4a (the same files), s1-probe-o, s1-probe-wire (fact t). Runs: container; operator for the two-account arm. Gate: tests/e2e/t_relaunch_self.nim (same-user arm), with t_cli_install and t_relaunch_wire."

[[slice]]
id    = "s5a-ii"
title = "Driver, host: ptyrun `--ctrl-c-on TEXT` and `--stderr-file PATH`"
state = "done"
gate  = "tests/host/fixture_selftest.ps1"
body  = "tools/ptyrun.nim gains `--ctrl-c-on TEXT`, which sends Ctrl+C when TEXT appears in the child's output, so a press can land at the prompt and at a mid-copy marker without a timer, and `--stderr-file PATH`, which starts the child with stderr on that file through ptyStart's std handles (s5a-i). No ptyrun unit test exists, so the gate is tests/host/fixture_selftest.ps1, which gains a row each: the press arrives after the text and not before; a child started with `--stderr-file` writes to the file and not the console. Needs: s5a-i. Runs: elevated host (and the runner). Gate: tests/host/fixture_selftest.ps1."

[[slice]]
id    = "s5b"
title = "The plumbing on the host: a windd write through the relaunch with the seam exe, byte-exact, the token typed, the stops taken in the pty console"
state = "done"
gate  = "tests/host/device_relaunch_e2e.ps1"
body  = "A new script, tests/host/device_relaunch_e2e.ps1, registered in .github/workflows/host.yml (the script list at :76-95, with a marker `DEVICE-RELAUNCH-E2E: PASS`): host.yml runs every script with no arguments (:123-125), so a `-ViaRelaunch` mode on device_write_e2e.ps1 would never run. The step arithmetic is 19 scripts x 300 s = 95 minutes inside a 100 minute step limit (host.yml:57-74); one more script is 20 x 300 s = 100 minutes, so the step limit is raised (to 105) and the job's (180 now, to 185) with it, and the comment is rewritten. On the elevated runner the seam exe (bin\\seam\\windd.exe) uses the PRODUCT ShellExecuteExW launcher (only the token, the desktop legs and the need are faked, by the markers; the `.ctlaunch.` marker alone swaps in the container's CreateProcessW stand-in, and every container e2e that relaunches carries it), so the SHELLEXECUTEINFOW fill, the masks, the hwnd and the success arm run in CI when fact f holds; the declined (1223) mapping and the NULL-hProcess arm remain the test launcher's (s3c-parent) and the operator's. tests/host/WinddBuild.psm1 (:58-65, which checks ptyrun beside the exe) checks bin\\seam\\windd.exe too, from this slice. Rows, all through ptyrun: the image written to the fixture VHD, the same byte-exact readback as 0002 s11; the same trace order (`xfer` < every `lock` < `dismount` < `flush` < `update` < every `unlock`) in the file the child wrote, after its `elevate via=relaunch` line; the token typed into ptyrun's console and read by the child (the only proof that a typed line reaches the child); a device source, `if=disk:N of=file`; Ctrl+C at the prompt (`--ctrl-c-on`) exits 4 with no `lock` line and the parent's code 4; a press before the child has attached (at the notice): exit 4 and no `lock`; Ctrl+C mid-copy by `--ctrl-c-after` (`stop via=console`) and by `--break-after` (ptyrun sends CTRL_BREAK to the child's process group only, conpty.nim:243-262; where fact l says the `runas` child is outside that group it reaches the parent alone and the trace says `stop via=parent-event`), each exit 4 with a clean trace tail; a second press mid-copy: both processes end with status 0xC000013A and no `without a result` line; the parent killed mid-copy: the child's trace ends `stop via=parent-death`, `flush`, `update`, `unlock`, and no windd process is left; `--yes` with `--stderr-file` leaving the `locked and dismounted` line and the summary in the file; and the elevated vectors of the existing scripts unchanged. If fact l says the group is shared, `--break-after` reaches both processes, the event path is not isolated on the host, and its proof stays the container's event-only row (s4a); the script says so. tests/host/device_guard_e2e.ps1 gains one row: a system-disk spelling through the relaunch is denied by the child's guard with exit 1 and no `open role=dst`, mirrored by the parent. CI covers the plumbing; it does not cover the integrity crossing or the consent dialog, which the operator run covers. If fact f fails, every row here becomes an operator row of s5c, which mirrors them, and the slice says so. Needs: s4a, s5a-ii, s1-probe-runner (fact f), s1-probe-wire (fact l). Runs: elevated runner. Gate: tests/host/device_relaunch_e2e.ps1."

[[slice]]
id    = "s6"
title = "Words and docs: the exit-table line, the help Notes for the denied cases, the waiting dialog and the second press, and this RFC's facts recorded"
state = "done"
gate  = "tests/unit/t_golden.nim"
body  = "Before the operator run, so the record s5c writes is for the exe that ships the final words. help.nim: the exit-2 doc line gains `an elevation the user declined or that could not start, or a run denied for want of administrator rights`; the Notes gain the denied cases (`no console`, `no desktop`: the prompt cannot be approved there, so the run is denied with the command that works rather than raise a dialog nobody sees), say that a disconnected or locked session passes the check and the prompt then waits until the session returns or Ctrl+C ends the run, and say that a second Ctrl+C through a relaunch ends the elevated child at once and the parent exits with the same status, as a direct run does. The help golden regenerates a second time and the slice says so. The hidden mode stays out of help and the synopsis; it is spelled in this RFC and in relaunchwire.nim's doc comment. docs: this RFC's facts table records the probes' outcomes; docs/rfc/0009-elevation.handoff.md carries the UAC dialog text for the unsigned exe and the MOTW copy and the sudo-state oracle unelevated_errors.ps1 uses, and only links the operator record, whose one home is docs/rfc/0009-operator/ (s5c). Needs: s5b, s3e, s4b. Runs: container. Gate: tests/unit/t_golden.nim."

[[slice]]
id    = "s5c"
title = "The operator run, as a script with a durable record, and the release checklist"
state = "pending"
gate  = "bench/relaunch_operator.ps1"
body  = "Last, after s6, so no later slice changes a file the record certifies. bench/relaunch_operator.ps1 (runner: corey) takes `-Exe` (the release build) and `-Out`, refuses an exe that is not the release build at the given sha (the version string and Assert-WinddBuild) and refuses an elevated shell, walks the DoD 4 rows prompting the operator, and appends to docs/rfc/0009-operator/<sha>-<host>.md (bench/results is gitignored, so the record lives under docs and is committed), keyed by sha, exe SHA-256, OS build, terminal and the UAC values (EnableLUA, ConsentPromptBehaviorAdmin and User, PromptOnSecureDesktop). It opens the record in append mode, so one record spans the administrator's shell and the standard-user account. The record also carries the URL of the host.yml dispatch at the certified sha (DoD 3). Rows: conhost; Windows Terminal; a MOTW-tagged copy (fact j); the dialog's title, publisher line and details text, and whether the details show the operands after the header; consent foreground (fact n); the token typed in the same console; byte-exact readback; Ctrl+C at the prompt and mid-copy; Ctrl+C while the dialog is pending, then approve (exit 4, no `lock` line) and then decline (exit 4); declined; stderr redirected; a mapped-drive operand (the ldSessionDrive words) and a mapped-drive cwd with a relative operand (the copy lands, or ldCwdMismatch); an explicit-credential share (fact k); over the shoulder with `user=other` and the note (fact o); ConsentPromptBehaviorUser=0 where the operator can set it (fact u); Administrator protection, where the host offers it (fact p; recorded as not measured otherwise); the no-desktop denial if s4b made it an operator row; closing the window mid-copy (fact r: the flush, the unlock, no orphan); the launch-failure codes 1260, 225 and 8235, best effort, each recorded as reproduced or not reproducible on this host; s5b's rows, mirrored, if fact f failed; and the sudo advice for each `sudo config` mode run through the release exe with `--no-elevate` (for inline, the printed line is executed and a byte-exact write is required). docs/release-checklist.md is created here: it points at docs/rfc/0009-operator/ as the record, lists the files whose change invalidates it (uac.nim, sudoadvice.nim, elevation.nim, ambient.nim, ports.nim, holders.nim, relaunchwire.nim, relaunch.nim, attach.nim, interrupt.nim, windd.nim, cli.nim's dispatch, the win32 declarations, output.nim's std handles) and carries the antivirus item of section D; DoD 7 points at that file, and the handoff only links the record. Needs: s6, s5b, s3e, s4b, s1-probe-o. Runs: operator. Gate: bench/relaunch_operator.ps1."

[[decision]]
id       = "D-elevation-path"
title    = "An unelevated device run relaunches windd elevated through runas, hidden, and the child attaches to the user's console (elevation-path.C)"
resolves = ["elevation-path"]
state    = "accepted"
body     = "Corey, 2026-11-28, after the s2 spike (8b1f367). Facts a to e held under ConPTY, conhost and Windows Terminal: the hidden runas child FreeConsoles, AttachConsoles to the medium-IL parent, reads a line, writes, reports the width, takes a real Ctrl+C (exit 4) while the parent's TRUE-returning handler survives to read the code, pulls a redirected stderr by DuplicateHandle, and a declined dialog returns 1223. WINDD_TRACE is not inherited through runas, so the env facts cross by value (section B5). B (the handle broker) is not needed; the relaunch slices (s3a to s6) proceed as sliced above."

[[item]]
id       = "elevation-path"
title    = "How does an unelevated windd get an elevated token for a device run: a registered COM elevation-moniker server, a self-relaunch that attaches to the parent's console, a self-relaunched handle broker over a pipe, or the moniker as the broker's transport?"
question = "Windows fixes a token at process creation, so the elevated work happens in a second process. The baseline (the fail-fast slices, s1a-i to s1c-ii) tells the user which command to run. Beyond it: A registers windd.exe in HKLM as an out-of-process COM server and binds `Elevation:Administrator!new:{CLSID}`; B relaunches windd.exe elevated through ShellExecuteEx `runas` in a hidden `--broker` mode that opens and locks the device, re-runs the guard, and DuplicateHandles the write handle into the unelevated parent, which keeps the console and does the copy; C relaunches the same way but the elevated child attaches to the parent's console (FreeConsole, AttachConsole), pulls the parent's redirected std handles, and runs the whole device session itself, which is how sudo for Windows's inline mode and gsudo's attached mode work; D is A's launch with B's pipe and handle passing. Which one, and what must be true for it?"
state    = "resolved"
owner    = "corey"
kind     = "design"
recommendation = "elevation-path.C"
lean     = "The evidence runs against the COM lean, and also against the broker as first choice. A costs an HKLM registration pinned to the exe's path at registration time, so a portable exe cannot keep it; an admin install step and an uninstall; an AppID with an access ACL; COM by hand in Nim (class factory, -Embedding, lifetime); a persistent elevation entry point any medium-IL process can bind to later, prompting the user with windd's friendly name over an `Unknown publisher` line; and it does not give the elevated side a console, so the prompt, the progress and Ctrl+C still need a channel of their own. Handle passing through COM needs a MIDL proxy/stub DLL. B is sound on the sources (the access check is at the open; every control code windd issues is FILE_ANY_ACCESS, checked against the handle; the Vista write block is volume state; a high-IL process may duplicate into a medium-IL one) but costs a wire protocol, a validated pipe, and a split of devicewrite at the copy, to keep the console in the parent. C keeps the console in the parent for about a tenth of that: it is the mechanism Microsoft ships in sudo for Windows and gsudo ships in attached mode, the child is the same windd running the same cli with the same args in the same console, and nothing in RFC-0002's chain moves. C's one unsettled fact is that AttachConsole works from a high-IL process onto a medium-IL process's console, which two shipped tools rely on and no Microsoft page states either way; s2 measures it under conhost, Windows Terminal and ConPTY before a line of relaunch.nim is written. If it fails, B is the fallback and its spike (duplicated device handles at medium IL) is the next slice. What C gives up against B: the copy runs elevated (as it does from an elevated prompt today), and a redirected std handle must be pulled from the parent rather than inherited. What every inline design shares, A included once it has a console: a medium-IL process in the session could drive the console the elevated windd reads from; windd reads one line there, the token, and `--yes` reads none, and a medium process already gains the same by `runas windd --yes` itself, so the UAC consent is the gate in every option, and C shows the real command line in the dialog's details, which A cannot. D adds A's registration to B for a friendlier dialog title; the registration is the cost that decided against A, so D is not recommended."
choice = "elevation-path.C"
reason = "Corey, 2026-11-28, after the s2 spike (8b1f367): an elevated runas child attaches to the medium-IL parent's console under ConPTY, conhost and Windows Terminal; reads, writes, width, Ctrl+C (exit 4, parent survives), a pulled redirected stderr and a declined dialog (1223) all hold. See Facts to probe, s2 outcome."

[[option]]
id    = "elevation-path.A"
of    = "elevation-path"
title = "COM elevation moniker: windd.exe registers itself in HKLM (`/RegServer`, offered from the fail-fast denial's message) as a LocalServer32 with Elevation\\Enabled=1, LocalizedString and an AppID AccessPermission; the unelevated run binds `Elevation:Administrator!new:{CLSID}` and drives the elevated server over COM"
cost  = "An admin-only HKLM registration pinned to one exe path, so a moved or re-downloaded exe is a stale or hijackable server (a user-writable path such as Downloads or winget's default portable directory under %LOCALAPPDATA% registered as an elevated server is replace-the-binary escalation; MSRC does not service UAC bypasses, so it is windd's to avoid, and the avoidance is Program Files, which ends the portable story); an uninstall (`/UnregServer`, also admin); COM in Nim by hand (IClassFactory, IUnknown vtables, CoRegisterClassObject, -Embedding, CoAddRefServerProcess lifetime, CoInitializeSecurity for over-the-shoulder); an automation-compatible interface or a type library for the universal marshaller, or a MIDL proxy/stub DLL for anything else (system_handle needs it: a second binary); the server runs under DcomLaunch with no console, so the prompt, progress and Ctrl+C need AttachConsole, a callback interface or a pipe anyway; the dialog shows LocalizedString over an `Unknown publisher` line and cannot show the operands; a persistent elevation entry point in HKLM that any process in the session can bind to and prompt the user with."

[[option]]
id    = "elevation-path.B"
of    = "elevation-path"
title = "Self-relaunch handle broker: ShellExecuteEx `runas` starts windd.exe hidden in `--broker` mode; over an ACL'd first-instance pipe the broker probes, guards, confirms (the parent asks, the broker checks), opens, pins, locks and lends the write handle by DuplicateHandle; the parent plans, copies, flushes, and keeps the console natively"
cost  = "A wire protocol (a pure framing module), a pipe with mutual validation (pid, image path, user SID, nonce on both sides), and a split of devicewrite's session at the copy (openLease / finishLease) so the broker holds the locks while the parent writes; the guard, the inventory, the system facts and the holder walk run in the broker, and the parent must send the paths for the source-place check and trust nothing back about the machine; one fact to measure first that the sources support but no closed-source storage driver states (duplicated disk and volume handles serve every read, write, flush, IOCTL and FSCTL the copy makes at medium IL); the trace is two processes' events merged in order; a hidden second windd.exe during a device run; over-the-shoulder is refused by the SID check, as sudo refuses it. What it buys over C: the copy runs at medium IL and the parent's std handles are its own."

[[option]]
id    = "elevation-path.C"
of    = "elevation-path"
title = "Self-relaunch, attached: ShellExecuteEx `runas` starts windd.exe hidden in `--elevated` mode with the parent's pid, std handle values, cwd and env facts on its command line; the child FreeConsoles, AttachConsoles to the parent's console, duplicates the parent's redirected handles into itself, and runs the same cli; the parent waits, ignores Ctrl+C, and exits with the child's code (sudo inline's and gsudo attached mode's mechanism, inside windd)"
cost  = "AttachConsole from high to medium IL is undocumented either way and relied on by two shipped tools (s2 measured it under conhost, Windows Terminal and ConPTY); the copy runs elevated, as from an elevated prompt; a redirected std handle is pulled from the parent by value (console handles cannot cross, attach replaces them); cwd and the two env facts are passed explicitly because `runas` does not inherit WINDD_TRACE (s2); a hidden second windd.exe during a device run; the parent is a waiter whose Ctrl+C handler returns TRUE, an exception to the per-call region rule that the RFC states; the WINDD_TRACE file is written by the child with the parent's path. Over-the-shoulder is supported (D-over-the-shoulder)."

[[option]]
id    = "elevation-path.D"
of    = "elevation-path"
title = "Hybrid: the COM elevation moniker launches the elevated windd (a friendly dialog title, a lifetime COM owns), and the one method it exposes takes B's pipe name or C's attach facts; everything else is B or C"
cost  = "All of A's registration costs (HKLM, the pinned path, admin once, the AppID ACL, uninstall) for two benefits only: the LocalizedString on the dialog and the SCM-managed launch; the method call still needs an interface the universal marshaller can carry (IDispatch by hand, or a type library); the dialog cannot show the operands, which `runas` shows in its details."

[[claim]]
id    = "elevation-path.c1"
of    = "elevation-path"
text  = "windd learns it is unelevated only at the write-open: the device route resolves, probes with zero access, opens the source, enumerates, reads the system facts, runs the guard, prints the prompt block and reads the typed token before writeSession's first step fails with error 5 and `run from an elevated prompt`; `list` is documented as needing no elevation and renders `unread` for what it cannot read."
basis = "read"
ev    = ["src/windd/cli.nim#/proc confirmDevice/", "src/windd/cli.nim#/proc writeDevice/", "src/windd/elevation.nim#/proc deviceOpenFailure/", "src/windd/errors.nim#/const elevationHint/", "src/windd/help.nim#/no elevation needed/", "docs/rfc/0002-device-writes.md#/Unelevated, a disk whose properties cannot be read renders/"]

[[claim]]
id    = "elevation-path.c2"
of    = "elevation-path"
text  = "The pre-copy chain is typed so that the one write plan with GENERIC_WRITE for a device comes from a `Confirmed`, minted only by guard.answer from a `Clearance` minted only by guard.guard; both are requiresInit with private fields. Under C the chain runs whole in the elevated child and gains no constructor; under B it would have to be cut at the copy and the parent trusted for the typed answer only."
basis = "read"
ev    = ["src/windd/guard.nim#/type Clearance\\* \\{.requiresInit.\\}/", "src/windd/guard.nim#/type Confirmed\\* \\{.requiresInit.\\}/", "docs/rfc/0002-device-writes.md#/Types: the one write plan for a device needs a `Confirmed`/"]

[[claim]]
id    = "elevation-path.c3"
of    = "elevation-path"
text  = "The holder walk enables SeDebugPrivilege on its own token (best effort) to open every process with PROCESS_DUP_HANDLE; an unelevated token does not hold the privilege, so the walk is only whole in the elevated process, and devicewrite's session, which calls it, runs whole in the child under C."
basis = "read"
ev    = ["src/windd/holders.nim#/proc enableDebugPrivilege/", "src/windd/holders.nim#/result.debugPrivilege = enableDebugPrivilege/", "src/windd/devicewrite.nim#/HolderWalk\\* = proc/"]

[[claim]]
id    = "elevation-path.c4"
of    = "elevation-path"
text  = "The s15/s22 rule: every blocking call of the pre-copy phase is its own cancellable region, the stop is checked before each, and the copy's stop is the engine's. Under C that machinery runs unchanged in the child, which is attached to the console that delivers Ctrl+C; the parent's one blocking call is a wait for the child and is deliberately not a region, because the child must finish its orderly stop first."
basis = "read"
ev    = ["src/windd/devicewrite.nim#/The cancellable region is each blocking call, never the session/", "src/windd/stop.nim#/template blocking/", "src/windd/interrupt.nim#/A second press/"]

[[claim]]
id    = "elevation-path.c5"
of    = "elevation-path.C"
text  = "The host test tree already has what s2 and s5b need: Demote.psm1 produces a non-elevated token and runs a process under it from an elevated shell (linked token, SAFER or a local user), ci_probe selects the strategy, ptyrun drives a ConPTY console, and the windows-2025 runner is an administrator with no split token and UAC off, so a `runas` from an elevated parent there starts the child with no dialog."
basis = "read"
ev    = ["tests/host/Demote.psm1#/run a process under a non-elevated token/", "tests/host/Demote.psm1#/hosts with no split token and UAC off, such as/", "tests/host/ci_probe.ps1#/a non-elevated token can be/", ".github/workflows/host.yml#/The runner is an administrator/", "docs/rfc/0002-device-writes.md#/A host driver for console and Ctrl\\+Break: ptyrun.exe/"]

[[claim]]
id    = "elevation-path.c6"
of    = "elevation-path.C"
text  = "sudo for Windows is this mechanism: the unelevated sudo.exe relaunches itself with ShellExecuteExW `runas` and SW_HIDE into a hidden `elevate -p <parent pid> -n <nonce>` mode (run_handler.rs); the elevated side does `FreeConsole(); AttachConsole(request.parent_pid)` and sets a handler that ignores Ctrl+C (elevate_handler.rs); console handles are replaced by invalid ones because `RPC will explode trying to duplicate the console handle`, and only redirected pipe and file handles cross (run_handler.rs); the elevated side validates the client by pid, image path (`eq_ignore_ascii_case(current_exe)`) and `EqualSid`, which `prevents over-the-shoulder elevation`, and serves one request (rpc_bindings_server.rs, helpers.rs); a declined dialog prints `Operation was cancelled by the user` with ERROR_CANCELLED's HRESULT as the exit code."
basis = "told"

[[claim]]
id    = "elevation-path.c7"
of    = "elevation-path.C"
text  = "gsudo's attached mode is the same: `FreeConsole(); if (AttachConsole(elevationRequest.ConsoleProcessId))` in an elevated service started with Verb=RunAs, over two named pipes under `ProtectedPrefix\\Administrators` (a pipe prefix only administrators can create under, per Forshaw); its default TokenSwitch mode instead replaces the token of a suspended child the unelevated side created, through the undocumented NtSetInformationProcess(ProcessAccessToken) with a SYSTEM token, which is heavier than windd needs; its security page says a medium-IL process can drive or scrape the shared console, and offers a new window or input redirected to NUL as the mitigations. The AttachConsole reference lists three failure modes and says nothing about integrity levels."
basis = "told"

[[claim]]
id    = "elevation-path.c8"
of    = "elevation-path"
text  = "sudo for Windows ships in Windows 11 24H2 and later (Pro, Enterprise, Education, IoT Enterprise), is off by default, is enabled in Settings or with `sudo config --enable <mode>` from an elevated prompt, is not available on Windows Server, publishes no standalone binary, and stores its state in `HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Sudo\\Enabled` (0 disabled, 1 new window, 2 input closed, 3 inline; a Policies key caps it: the mode is the minimum of the two). The default and recommended mode is `forceNewWindow`; the docs say inline lets `an unelevated process ... send input to the elevated process within the same console window or get information from the output`, and point users wanting more to gsudo. windd's confirmation needs inline (input closed cannot type the token; a new window closes with the run and takes the summary with it), so the fail-fast advice (s1a-ii) reads the mode and says what to change."
basis = "told"

[[claim]]
id    = "elevation-path.c9"
of    = "elevation-path"
text  = "ShellExecuteEx with the `runas` verb is the sanctioned way to start an elevated process (CreateProcess returns ERROR_ELEVATION_REQUIRED, 740); SEE_MASK_NOCLOSEPROCESS gives hProcess; a declined dialog is FALSE with ERROR_CANCELLED (1223); SEE_MASK_NOASYNC is required without a message loop; SEE_MASK_FLAG_NO_UI suppresses error dialogs but `Security prompts are exempted`; COM should be initialised first; the child gets a new console by default (SW_HIDE hides it), and nothing documents inheritance of std handles across `runas`."
basis = "told"

[[claim]]
id    = "elevation-path.c10"
of    = "elevation-path.B"
text  = "The access check is at the open and later calls check only the handle's granted mask: Raymond Chen (2020) describes a server that opens a resource with its own privileges and `returns the handle to the client via duplication`; Keith Brown (MSDN Magazine, 2000): a handle opened for write by Alice, duplicated into Bob's process, lets Bob write `regardless of whether Bob had access`, and `No further access checks are performed`; DuplicateHandle cannot widen a file handle and DUPLICATE_SAME_ACCESS copies the mask; the I/O manager sends an IOCTL only to a caller whose handle was opened with the access its code names, and every code windd issues (FSCTL_LOCK_VOLUME, FSCTL_DISMOUNT_VOLUME, FSCTL_UNLOCK_VOLUME, FSCTL_ALLOW_EXTENDED_DASD_IO, IOCTL_DISK_GET_DRIVE_GEOMETRY_EX, IOCTL_DISK_GET_DRIVE_LAYOUT_EX, IOCTL_DISK_UPDATE_PROPERTIES, IOCTL_STORAGE_QUERY_PROPERTY, IOCTL_STORAGE_GET_DEVICE_NUMBER, IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS) is FILE_ANY_ACCESS; the Vista direct-write rules (KB 942448) are volume and handle state, and the fastfat sample's lock, dismount and extended-DASD paths hold no privilege check, while FSCTL_INVALIDATE_VOLUMES does (SeSinglePrivilegeCheck), so `never` is not a general rule and B would still measure its set."
basis = "told"

[[claim]]
id    = "elevation-path.c11"
of    = "elevation-path.B"
text  = "Mandatory integrity control blocks a lower-IL process from opening a higher-IL process for PROCESS_DUP_HANDLE (it is in the generic-write set) but not the reverse; the design paper's fix for the service case is that `the process that initiates DuplicateHandle is at an integrity level higher`; both tokens of a split-token administrator `have the same user SID`, so the DACL admits the high side; objects a high-IL process creates (files, pipes, keys) carry an implicit medium label, so a medium client may open a high broker's pipe and the DACL is what gates it; console handles `can be duplicated for use only in the same process`."
basis = "told"

[[claim]]
id    = "elevation-path.c12"
of    = "elevation-path.A"
text  = "The elevation moniker's registry entries must be in HKEY_LOCAL_MACHINE (`This prevents users from elevating COM classes that they did not also have the privileges to register`; an elevated activation ignores per-user classes); Elevation\\Enabled=1 is required (CO_E_ELEVATION_DISABLED), LocalizedString is required (CO_E_MISSING_DISPLAYNAME) and read through RegLoadMUIString, IconReference shows only for a signed component, the class must run as the activator (CO_E_RUNAS_VALUE_MUST_BE_AAA), an over-the-shoulder server needs an AccessPermission granting INTERACTIVE and SYSTEM, and an already-elevated client gets no dialog; the LocalServer32 is started by the SCM with ` -Embedding`, registers with CoRegisterClassObject, and lives by CoAddRefServerProcess, under DcomLaunch, not the console client."
basis = "told"

[[claim]]
id    = "elevation-path.c13"
of    = "elevation-path.D"
text  = "A Win32 handle crosses an RPC or COM boundary only with MIDL's `system_handle` attribute (`sh_file`: a file or I/O device; same access unless narrowed; same machine; -target NT100), which is not automation-compatible and so needs a MIDL proxy/stub DLL rather than the type-library marshaller; sudo for Windows uses it over raw ncalrpc with a C++ stub project (sudo_rpc.idl: sh_process, sh_pipe, sh_file) and notes that `system_handle(sh_process, PROCESS_QUERY_LIMITED_INFORMATION)` did not work, so it narrows by hand."
basis = "told"

[[claim]]
id    = "elevation-path.c14"
of    = "elevation-path.A"
text  = "UAC is not a security boundary: Microsoft's servicing criteria list it under defense-in-depth with `Intent to service? No`; the dialog for an unsigned exe is the yellow `unsigned or not trusted` one whether the exe is bound by the moniker or started with `runas`, and the prompt is a consent dialog for an administrator in Admin Approval Mode or a credential dialog for a standard user, on the secure desktop; winget installs portable packages to `%LOCALAPPDATA%\\Microsoft\\WinGet\\Packages` by default (user scope) and to `Program Files\\WinGet\\Packages` only with machine scope, so a registered LocalServer32 path for a winget-installed windd is user-writable by default."
basis = "told"

[[claim]]
id    = "elevation-path.c15"
of    = "elevation-path"
text  = "Windows Terminal refuses mixed-elevation tabs for the same reason sudo documents: `any other medium-integrity process could possibly inject input into it or scrape output from it. That's the sole reason we've been given by the windows security team`. Every inline design here (A once it has a console, B, C, D) accepts that exposure; windd's is one line of input, the confirmation token, and none under --yes."
basis = "told"
[[decision]]
id       = "D-over-the-shoulder"
title    = "A relaunch approved with another user's credentials is supported: the child enables SeDebugPrivilege before opening its parent, compares user SIDs, and says once which user it runs as (over-the-shoulder.A)"
resolves = ["over-the-shoulder"]
state    = "accepted"
body     = "Corey chose A from the start (2026-11-28, opening round 2). The standard user on a managed machine is the common corporate case, and refusing it would leave that user on today's path. What makes A safe is already in the design: the parent passes the cwd and the trace path by value and absolutised, denies an operand on a per-session drive with words naming the UNC spelling (B5), and the progress interval crosses by value (Ambient), so nothing depends on the administrator's profile, environment or drive map. The new surface is SeDebugPrivilege enabled in the elevated child before the parent open (the holder walk enables it in the same process anyway), one stderr note and one trace field, and an operator case in DoD 4. Round 2 states what the decision implies: over the shoulder crosses a real boundary, standard user to administrator, so the approving administrator vouches for the exe and the whole line, including the cwd and the trace path, which the child creates and appends in the approver's context at a path the requester chose; when the compare says `other` the trace path is absolute and is shown in the dialog's details (DoD 4 records whether the details still show the operands after the header). The compare is three-state and never fails the attach, the note is neutral because Administrator protection produces the same `other` for a user approving their own prompt (fact p), and the name lookup is bounded (section B5)."

[[item]]
id       = "over-the-shoulder"
title    = "What does the relaunch do when the user who approves the dialog is not the user who ran windd (a standard user typing an administrator's credentials)?"
question = "A standard user (no administrator token) who starts windd gets a credential prompt, not a consent prompt, and the elevated child then runs as a different user. Three things differ. OpenProcess on the parent for PROCESS_DUP_HANDLE needs SeDebugPrivilege enabled in the child, because the parent belongs to another user. Mapped drives and the profile (the environment, %TEMP%, the registry hive) are the administrator's, not the user's. Files the child creates are owned by the administrator. The relaunch as designed attaches by pid and works in that case by accident, which is not a decision. Support it, or refuse it by comparing SIDs as sudo for Windows does?"
state    = "resolved"
owner    = "corey"
kind     = "design"
recommendation = "over-the-shoulder.B"
lean     = "sudo for Windows refuses it for the same reasons; one tested identity; the failure is words, not a half-working run; A can be added later without changing the wire."
choice = "over-the-shoulder.A"
reason = "Corey chose A from the start: the managed-machine standard user is the common case; the cwd, the trace path and the ambient facts cross by value, so the new surface is SeDebug in the child, one note and one trace field (D-over-the-shoulder)"

[[option]]
id    = "over-the-shoulder.A"
of    = "over-the-shoulder"
title = "Support it: the child enables SeDebugPrivilege before OpenProcess, compares its user SID with the parent's and prints one note naming the user it runs as; an operand on a per-session drive is denied in the parent with the UNC spelling (B5)"
cost  = "more surface in the elevated child (SeDebug), a second user's identity in the trace and on created files, an operator vector per behaviour"

[[option]]
id    = "over-the-shoulder.B"
of    = "over-the-shoulder"
title = "Refuse by SID, as sudo for Windows does: the child exits before attaching when its user is not the parent's, and the parent prints that a standard user must run windd from an administrator's elevated prompt"
cost  = "a standard user on a managed machine (the common corporate case) cannot use the relaunch at all and keeps today's path"

[[claim]]
id    = "over-the-shoulder.c1"
of    = "over-the-shoulder"
text  = "s2 never ran over-the-shoulder; the child attached by pid, and the parent was started by the same user whose administrator token the dialog released."
basis = "read"
ev    = ["bench/attachspike.nim#L95-L100"]

[[claim]]
id    = "over-the-shoulder.c2"
of    = "over-the-shoulder"
text  = "Mapped drives are per logon session: a drive mapped by a standard user is not present in the administrator's logon session, so the parent denies an operand on it with words saying the drive letter is not visible to the elevated run; the cwd crosses rewritten by its QueryDosDevice target (B5)."
basis = "inferred"

+++

# RFC-0009 — Elevation: fail fast with the command that works, then obtain the token once and keep the user's console

**Depends on:** RFC-0002 (complete: the guard, the confirmation, the write
session, the lock adapter and the holder walk are what the elevated process
runs; `blocked_by` carries `0002` for the record). **Blocks:** nothing named.
RFC-0008 moves elevation.nim and interrupt.nim under `platform/windows` (0008
s3); **0009 s1b-i-a to s1b-i-c (elevation.nim) land before 0008 s3; s4a edits
interrupt.nim wherever it then lives**, and this RFC's new modules land flat
and are classified as 0008 section E says, so that move stays a `git mv`.

## Summary

A device endpoint (`disk:N`, `vol:X`, `\\.\PhysicalDriveN`,
`\\?\Volume{GUID}`) needs an elevated token, and Windows fixes a token when
the process is created. Today an unelevated `windd if=image.bin of=disk:2`
resolves, probes, opens the source, lists every disk as `unread`, prints the
disk block, asks the user to type the token, and then fails at the write-open
with `access denied` and `run from an elevated prompt` (c1). The holder walk
that names who holds a busy volume also needs SeDebugPrivilege, which only
an elevated token can enable (c3).

This RFC does two things, and the fork is decided. **First, fail fast.** The
run learns it is unelevated after both operands are admitted and before
anything is opened, listed or asked, through one pure verdict (`recourse`
and `elevation`, in uac.nim), and a denial ends with
the command that works: `sudo windd ...` when the host has sudo for Windows
in inline mode, the one-line change when it has sudo in another mode or
disabled, the elevated-prompt words on Windows 10 and Server. **Then the
relaunch (elevation-path = C, D-elevation-path, after the s2 spike).** When
the verdict is relaunch (an unelevated token, a device that needs
administrator rights, an interactive session, no `--no-elevate`), the parent starts windd.exe again through
ShellExecuteEx `runas`, hidden; the elevated child attaches to the parent's
console, pulls the parent's redirected std handles, and runs the whole device
session itself; the parent waits and mirrors the exit code. It is the
mechanism sudo for Windows ships (c6) and gsudo ships (c7), it leaves
RFC-0002's chain whole in one process, and the s2 spike measured it under
conhost, Windows Terminal and ConPTY. A, B and D stay in the fork as the
options weighed and rejected (c10 to c14 hold their evidence). RFC-0002 is
complete, so nothing here waits on it.

It does not sign the exe, ship an installer, or change what an elevated run
does: an elevated run never relaunches and its output is byte-identical. A
standard user typing an administrator's credentials is supported: the child
runs as that administrator and says so (D-over-the-shoulder), and section D
states what that crossing means for the person who approves.

In user-facing text this RFC says `administrator rights`, never `token`
(which is the confirmation token's word), and `denied` or `fails with` for an
outcome that is exit 2, never `refuse`: in this tree a Refusal is exit 1.

## Gating

RFC-0002 is complete (`blocked_by` carries it for the record). The probes
come first and run in parallel with the first product slices, because they
wait on an operator or a dispatch: s1-probe-wire, s1-probe-env, s1-probe-o,
s1-probe-ct and s1-probe-runner (fact g is folded into s1a-ii). The first
product slices are leaves: s1a-i (one new pure module, uac.nim), s1a-ii (one
new pure module, sudoadvice.nim), s1b-0 (the ports move, a refactor under
green), s1b-i-a to s1b-i-c (elevation.nim, admit.nim, ports.nim and cli.nim),
s1b-ii (two host files), s1c-i (operands.nim and help.nim) and s1c-ii (one
host file). The relaunch (s3a, s3b-i, s3b-sink, s3c-decl, s3c-parent,
s3c-child, s3c-seam, s4a) edits cli.nim, windd.nim, interrupt.nim, win32.nim
and win32types.nim, which no other RFC is editing. RFC-0008 moves
elevation.nim and interrupt.nim under `platform/windows` (0008 s3): **0009
s1b-i-a to s1b-i-c (elevation.nim) land before 0008 s3; s4a edits
interrupt.nim wherever it then lives**. The new modules land flat and are
classified as 0008 section E says (uac.nim, sudoadvice.nim, relaunchwire.nim
and ambient.nim pure and core; relaunch.nim, attach.nim and ports.nim Windows
modules). The changes 0008 needs to absorb are listed under Order.

## Load-bearing property

**A run that will need administrator rights finds out after both operands
are admitted and before it opens, lists or asks anything, and the user's next
keystroke is never wasted: where the session cannot approve (no console, no
visible desktop, `--no-elevate`) the run ends there with the command that
would succeed; where it can, the run obtains the rights there, once, and
continues in the user's own console with the confirmation, the progress, the
trace and Ctrl+C unchanged.** An elevated run is unchanged, byte for byte.

| Rule | Slice | Enforced by | Red when removed |
|---|---|---|---|
| An unelevated device run makes no call past the probes and the source access check before it is denied or relaunches: no `open role=src`, no inventory, no prompt in the parent | s1b-i-b, s1b-i-c, s3c-parent | the verdict evaluated in cli.runCopy after both admits; admitOperands returns per-side admit results and reports nothing; the queue and the waker open below the verdict | unelevated_errors.ps1 (demoted vectors: stderr, exit 2, `probe` lines for the admitted sides, no `open`); t_elevation_hint (the truth tables); t_cli_install |
| One verdict decides: proceed, relaunch or denied with a reason, from two pure functions, `recourse` (origin, policy, session) and `elevation` (needs, token, recourse); an unknown token proceeds as today | s1a-i | `recourse()`, `elevation()` and `ElevationVerdict` in uac.nim (the pure rules.list set); `tkUnknown` is a row of the truth table | t_elevation_hint (every combination); t_compile_rules (uac.nim's rows) |
| A denial knowable in the parent never spends a UAC click: conv=excl on a device, an absent source and a nul source end in admission; a target that could not be confirmed ends with the `wNoTerminal` refusal; an over-length line, a drive-relative operand, an operand on a per-session drive, a cwd that would change what a relative operand names and an over-long crossed cwd end as a typed `LaunchDenied`; all before the launch | s1b-i-b, s3a, s3c-parent | admission runs before the verdict; `answerable` (guard.nim) and the pure `launchable()` (relaunchwire.nim) run before `launch`; `elevation()` and `launchable()` are the only deciders of a launch | t_cli_install (a launcher that fails the test if called, over each denial); t_relaunch_wire (launchable's arms); t_relaunch_self (the `.needdst.` row) |
| The denial names a command that works for the host's sudo state, and every elevation failure speaks with the same text | s1a-ii, s1b-i-c | `sudoStateOf` over the registry values and the exe; `sudoAdvice` in sudoadvice.nim is the one text, computed once and passed to the carriers and to `withAdvice` at the cli report layer | unelevated_errors.ps1 (the stderr vector against the same registry oracle, the policy-off row); t_sudo_advice (texts); t_errors_render |
| At most one relaunch per run: recursion is unrepresentable | s1a-i, s3c-child | `Provenance` is one variant whose orRelaunched arm holds the `Attached`, and `recourse()` maps orRelaunched to `dnyRelaunched`; `Attached {.requiresInit.}` | t_elevation_hint (the origin rows); t_cli_install (a hidden entry with a tkLimited port never calls the launcher); t_compile_rules (the init mutation) |
| A relaunch happens only where the dialog can be seen | s1a-i, s1b-i-a, s3c-parent | `Standing.session` from `sessionOf`: stdin or stderr a console (GetConsoleMode), and a visible window station in a non-zero session | t_elevation_hint (the session rows); t_relaunch_self (`2>NUL <NUL`, `.nodesk.`); unelevated_errors.ps1 (the no-desktop vector, s4b) |
| An elevated run never relaunches and prints the same bytes | s1a-i, s1b-i-b | `tkElevated` is evProceed first in the verdict; a run that is not relaunchable creates its tracer exactly as today; the goldens | t_golden, t_golden_trace, device_write_e2e.ps1's elevated vectors |
| The child is the same windd on the same command: the user's arguments are the bytes the parent received, the ambient facts cross by value, the guard, the prompt, the session and the trace are the existing code | s3a, s3b-i, s3c-child | `header`/`entry`/`tailAfterProgram` round-trip; `Ambient` built once, from the environment in the parent (`ambientFromEnv`, cli.nim) and from the wire in the child (`ambientOf`); `runMain` runs the user's arguments after `attachToParent`. The pure set cannot read the environment (the existing tags rows); that no other impure module reads it is held by review | t_relaunch_wire and t_relaunch_cmdline (round trip, `--` and `--elevated` as user arguments, paths through CommandLineToArgvW); t_relaunch_self (byte-exact copy, cwd, trace path, WINDD_PROGRESS with a scrubbed environment) |
| The console is the user's: the child attaches to the parent's console, reopens CONIN$ and CONOUT$, pulls the parent's redirected std handles, and the parent prints nothing after the launch except the translation of a result-less end | s3c-parent, s3c-child, s3c-seam | FreeConsole, AttachConsole(pid), CONIN$/CONOUT$ and SetStdHandle, DuplicateHandle by value; the parent's post-launch path is a wait, `parentEnd` and an exit | bench/relaunch_spike.ps1 (fact a); t_relaunch_self; device_relaunch_e2e.ps1 (the token typed, stderr to a file) |
| A stop is the child's to finish and never a second press: the parent's waiter handler returns TRUE for CTRL_C and CTRL_BREAK and sets the stop event; the child's one watcher thread raises the ordinary stop on the event or on the parent's death and never touches the second-press state | s4a | `raiseStop` and `driveStop` factored from `handleCtrl` and private; `watchStops`; `Yielded {.requiresInit.}` minted by `yieldStop()`; the waiter branch tested before `handling`. The compiler holds the `Yielded` init row and the raises rows; the handler and watcher discipline is held by review | t_relaunch_wait; t_relaunch_self and t_console_close (event-only stop, parent death, close, a clean exit with a live watcher); t_compile_rules (the requiresInit mutation); device_relaunch_e2e.ps1 (the stops, each naming its `stop via=`) |
| One dialog per run; a declined dialog, a failed launch and a result-less end are exit 2 with words, not a new exit-code arm | s1a-ii, s3a, s3c-parent | `deniedError` and `launchError` are WinddError with op opOpen, wrapped into a Setback by cli; `parentEnd` (pure) decides the parent's end; errors.exitCode is unchanged | t_relaunch_wait (a launcher that reports 1223, one that fails, a crash status); t_relaunch_wire (parentEnd) |
| The hidden entry runs only what its header says and attaches only to its own parent: the parent pid is the child's own parent pid, the creation time matches, the image is the same file | s3a, s3c-child, s3c-seam | `entry` fails any other shape; `attachToParent` checks the pid, the creation time and file identity before it touches the console | t_relaunch_wire; t_cli_install (usage rows through a fake attacher); t_relaunch_self (three direct starts of the seam exe with a well-formed header, each asserting its AttachStep) |
| A relaunch approved under another account runs and says so once: one neutral stderr note naming the account, `user=other` in the first trace line; a same-user relaunch prints no note | s3e | the parent's SID string on the wire, compared by the pure `userMatch` with the child's own TokenUser; SeDebugPrivilege enabled before the parent open | t_relaunch_wire (userMatch); t_cli_install (other and unknown through the fake attacher); t_relaunch_self (same user: no note, `user=same`); the operator run (DoD 4, over the shoulder: the only proof with two real accounts) |

Test/CI only: the `Launcher` and `Attacher` seams, the elevation ports'
fakes, the `probe` port's fake, and the `TraceSink` the fault hooks write
through. The seam exe (`-d:winddNobufSeam`) answers `standing` and the need
from markers in a file operand's name (`.limited.`, `.nodesk.`, `.needsrc.`,
`.needdst.`, `.slowlaunch.`), and only when the entry is enUser; the hidden
entry is always built with real ports. There is no switch that forces a
relaunch, force being a port and not an operand. Everything else is code on
the path that ships.

The slice that produces the property first is **s1b-i-c**, in its fail-fast
form. **s3c-seam** produces it in the relaunched form, through the real
binary, in the container. s2 was the spike that decided between C and B.

## Definition of done

From a worktree at the certified sha. Each item names the exe it runs: the
product exe (bin\windd.exe, the container build), the seam exe
(bin\seam\windd.exe, `-d:winddNobufSeam`) or the release exe (the release
build at the sha).

1. Product exe. unelevated_errors.ps1's demoted vectors show: a device run
   denied after the probes with exit 2, a trace with one or two `probe` lines
   as appropriate (a denied volume probe emits none), then `elevate
   verdict=denied why=switch`, and no `open`; stderr matching the host's sudo
   state (the same registry values as the oracle) and, with the Policies
   value set, the policy-off words; `if=<file> of=disk:N` denied likewise
   with no disk block; the volume vectors rewritten (s1b-ii), so `vol:X` and
   `disk:N` on one VHD behave alike; s4b's no-desktop vector (the dnyNoDesktop
   words, exit 2) unless fact i made it an operator row.
2. Product and seam exe, in the container. t_elevation_hint, t_sudo_advice,
   t_errors_render, t_operands, t_relaunch_wire,
   t_relaunch_cmdline, t_relaunch_wait, t_low2_win32, t_pty_std and
   t_cli_install green; t_relaunch_self green under conpty with the seam exe
   (it relaunches itself: byte-exact copy, redirected stderr, std sources,
   cwd, trace path, WINDD_PROGRESS, the parent-check rows, mirrored exit
   code); t_console_close's relaunch vector and the stop vectors green; the
   new goldens (one per Denied, the notice) present; `dev.ps1 rules` green
   with rows for uac.nim, sudoadvice.nim, ambient.nim, relaunchwire.nim,
   ports.nim, relaunch.nim and attach.nim and the `Attached` and `Yielded`
   init mutations.
3. Seam exe, on the elevated runner: a host.yml dispatch at the certified
   sha, whose run URL is in the operator record. device_relaunch_e2e.ps1
   green through the product ShellExecuteExW launcher (the SHELLEXECUTEINFOW
   fill, masks, hwnd and the success arm; only the token, the desktop legs
   and the need are faked): byte-exact readback, the 0002 trace order, the
   token typed in the pty console and read by the child, a device source,
   Ctrl+C at the prompt, before the attach and mid-copy by both the native
   path and the event path, a second press, the parent killed mid-copy,
   stderr redirected to a file carries the child's lines;
   device_guard_e2e.ps1's relaunched system-disk denial; fixture_selftest.ps1
   (s5a-ii's rows). These cover the plumbing; they do not cover the integrity
   crossing or the consent dialog.
4. **The operator run** (s5c, bench/relaunch_operator.ps1, runner corey).
   Release exe, from an unelevated shell, against a fixture VHD, with the
   record at docs/rfc/0009-operator/<sha>-<host>.md keyed by sha, exe
   SHA-256, OS build, terminal and UAC values. Rows: conhost; Windows
   Terminal; a MOTW-tagged copy (fact j): one dialog; the dialog's title,
   publisher line and details text recorded, and whether the details still
   show the operands after the header; consent foreground (fact n); the
   token typed in the same console; byte-exact readback; Ctrl+C at the
   prompt and mid-copy (exit 4, a clean trace tail); Ctrl+C while the dialog
   is pending, then approve, and then decline (exit 4 each, no lock); a
   declined dialog (exit 2 with the words); stderr redirected to a file; an
   operand on a mapped drive (exit 2, the words saying the drive letter is
   not visible to the elevated run) and a mapped-drive cwd with a relative
   operand; an explicit-credential share (fact k); over the shoulder, a
   standard user's shell approved with an administrator's credentials (fact
   o): the copy lands byte-exact, the stderr note names the account, the
   trace line says `user=other`; ConsentPromptBehaviorUser=0 (fact u);
   Administrator protection where the host offers it (fact p: until that row
   runs, what this RFC says about the feature is unmeasured); closing the
   window mid-copy (fact r); the launch-failure codes 1260, 225 and 8235,
   best effort; and the sudo advice for each `sudo config` mode run through
   the release exe with `--no-elevate` (for inline, the printed line is
   executed and a byte-exact write is required). The claim is the hosts
   measured (Windows 11 build 26200, client; conhost and Windows Terminal);
   ConEmu, the VS Code terminal, a legacy conhost and Windows 10 and Server
   are not claimed unless the run adds them. The operator run covers what CI
   cannot, the IL crossing and consent; CI covers the plumbing; neither
   stands in for the other.
5. Dropped: a `bench/checks.ps1` run through the relaunch. checks.ps1 cannot
   target a device and would measure the parent, and the copy is the same
   code in the same kind of process as an elevated run, so there is nothing
   for it to compare.
6. Product exe. t_golden and t_golden_trace byte-identical for every
   elevated run; the help golden moved in s1c-i (21 files) and in s6, and
   each slice says so.
7. docs/release-checklist.md (created in s5c) points at the operator record,
   lists the files whose change invalidates it and carries the antivirus
   item of section D.
8. `/wiring-audit` then flips `wiring`.

## Motivation

- **The token typed for nothing.** The disk block and the confirmation are
  the most careful part of RFC-0002, and today an unelevated user walks
  through all of it to be told to start over. The property puts the
  elevation question where the probes already are.
- **A command, not a hint.** `run from an elevated prompt` tells the user
  what state to be in; `sudo windd if=image.bin of=disk:2` is what to type.
  Where sudo for Windows exists in inline mode it is the one-line fix with
  no install; where it exists in another mode, the hint says the one-time
  change (c8).
- **One process must hold the token; the user's console is in another.**
  Whatever obtains the token, the elevated process starts without the
  user's console (`runas` gives a new one, the COM SCM gives none). The
  prompt, the progress and Ctrl+C either stay in the parent (B) or the
  elevated child attaches to the parent's console (C). Microsoft chose C
  for sudo (c6).
- **Portable single exe.** windd is one file in a zip or a winget portable
  install. An elevated helper that needs a registration pinned to its path
  is not portable, and a registered elevated server in a user-writable
  directory, which is winget's default (c14), is the textbook
  replace-the-binary escalation.
- **The chain stays whole.** Under C, `Clearance` and `Confirmed` are
  minted and consumed in one process, the holder walk runs where its
  privilege is, and the stop machinery is untouched (c2, c3, c4).

## Global verdicts

- **The fail-fast denial ships first and stays.** The verdict's denial, with
  the command that works, is the path for `--no-elevate`, a session with no
  console or no desktop, a
  hidden-mode child that is not elevated, and (as a late backstop in the cli
  report layer) the failed open.
- **One pure verdict, and it returns its reason.** `recourse()` and
  `elevation()` in uac.nim are the only place that decides proceed, relaunch
  or denied (`launchable()`, B5, is the only other decider of a launch); an
  `evDenied` carries the `Denied` reason, so the words come from the verdict
  and no caller guesses them. cli.runCopy asks it once, after both admits.
- **The elevation check sits after both admits, not at resolve.** The probe
  is zero-access and works unelevated; it gives the trace its `probe` lines;
  a source that spells a device costs one more open and close, which is the
  access check. A probe that is denied on a device spelling is an admit
  outcome, not a failure: the other side is still probed, and the verdict
  decides. Denials the parent can know (conv=excl on a device, an absent
  source, a nul source) come first and never spend a UAC click.
- **A device source is measured, not predicted.** One GENERIC_READ open and
  close is the check when unelevated; error 5 is a need. A CD-ROM that opens
  needs nothing; no device-type table exists to go stale.
- **The elevated process runs the guard and mints `Confirmed`.** In no
  option does the unelevated side decide what may be written.
- **The child is told its facts, by value, and the user's operands are never
  rewritten.** The cwd, the trace path and the progress interval cross in the
  `Relaunch` header, from which the child builds its `Ambient`; the user's
  arguments are the bytes the parent received. Only the cwd and the trace
  path are absolutised or rewritten; an operand the child could not resolve
  the same way (drive-relative, on a per-logon-session drive, or relative
  under a cwd whose rewrite would re-point it) is denied in the parent. No environment is written, and nothing `runas` inherits is
  relied on (fact e).
- **The parent is a waiter.** After the launch it reads nothing, and its one
  blocking call, the wait for the child, is not a cancellable region: the
  stop is the child's to finish. It prints one line after the launch only
  when the child ended with no result or could not attach (section B5),
  because then the parent is the only process with a console.
- **Ctrl+C has one handler and one stop channel.** In waiter mode the parent's
  handler returns TRUE and sets the stop event; the child's one watcher
  thread turns the event (and the parent's death) into the ordinary stop. It
  never touches the second-press state, so a signal from the parent is never
  a second press.
- **No registration, no install step, no signature** in this RFC. A later
  RFC may sign the exe; that changes the dialog's colour and nothing here.
- **An elevated run is untouched.** No relaunch, no new line.

**Do not.**

- No `--elevate` operand that takes a value, and no way to force a relaunch
  from an operand or an environment variable: force is a port
  (`ElevationPorts`), and the hidden entry never consults it.
- No hidden mode that accepts an operand other than its header and the
  user's arguments after it, or attaches to a process that is not its own
  parent.
- No pipe, no wire protocol, no handle brokering unless the fork is reopened
  for B or D.
- No COM in the tree unless the fork is reopened for A or D.
- No reliance on `runas` inheriting the environment, the cwd or a std handle.
- No relaunch from a session that cannot show the dialog, and none for a
  target whose confirmation could not be answered.
- No rewrite of a user operand, and no environment read outside
  `ambientFromEnv` in cli.nim (review holds it; the tags rows hold the pure
  set).
- No environment write in the child.

## A. What the sources settle, and what s2 measures

The questions the brief posed, each with its answer and where the citation
lives. The fork's `[[claim]]` rows state the facts and section F lists their
pages; this section reads them.

**A1 — Access checks on duplicated handles (c10, c11).** Settled for B's
purposes better than the brief expected. The security check is made when
the handle is acquired; later operations check the handle's granted mask
(Raymond Chen, 2020, who describes a server returning a handle to a client
by duplication; Keith Brown, 2000, who states the Alice-opens, Bob-writes
case outright). DuplicateHandle cannot widen a file handle. The I/O manager
sends an IOCTL only to a caller whose *handle* was opened with the access
the code's Access field names; every control code windd issues is
FILE_ANY_ACCESS, so none is gated even on the handle's mask, and the one in
the family that is (IOCTL_DISK_SET_DRIVE_LAYOUT_EX, read and write) is still
a handle check. The Vista direct-write block is volume state and handle
state (KB 942448; the fastfat sample's VCB_STATE_FLAG_LOCKED and
CCB_FLAG_ALLOW_EXTENDED_DASD_IO, which live on the file object a duplicate
shares), not the caller's token. The counter-example that keeps this from
being a general rule: FSCTL_INVALIDATE_VOLUMES does SeSinglePrivilegeCheck
in the same sample. NTFS, partmgr, volmgr and disk.sys are closed, so B
would still measure its set in a spike of the shape section B describes.
A high-IL process may open a medium-IL one for PROCESS_DUP_HANDLE (the
reverse is blocked), so the broker is the one that duplicates.

**A2 — The COM elevation moniker (c12, c13).** HKLM only, by design;
Enabled=1, LocalizedString (MUI-resolved), optional IconReference (signed
only); run-as-activator; an AppID AccessPermission for over-the-shoulder;
an out-of-process LocalServer32 the SCM starts with ` -Embedding`, no
console; lifetime by CoAddRefServerProcess; no dialog when the client is
already elevated. A handle crosses only with `system_handle`, which needs a
proxy/stub DLL; sudo uses it over raw RPC with a C++ stub project and had
to narrow a process handle by hand. Registration and removal are admin
operations. Unsettled, and moot unless A or D is chosen: a literal
LocalizedString; whether the server has any console; LRPC throughput for
multi-MiB arrays.

**A3 — Security (c6, c7, c14, c15, section D).** UAC is defense-in-depth,
not a boundary; an unsigned exe gets the yellow dialog under either launch;
a registered server's exe path is the surface A adds; every inline design
shares the console-driving exposure sudo and Windows Terminal describe, and
windd's share of it is one line of input.

**A4 — Ergonomics (c8, c14, section E).** One dialog per run under A, B, C
and D alike; the fail-fast `sudo` advice is zero prompts of windd's own and one of
sudo's; A and D need a first-run install (admin) and an uninstall; B and C
need nothing; winget portable installs land in a user-writable directory by
default, which A cannot safely register.

**A5 — The existing design (c2, c3, c4, section C).** Who confirms, where
the regions are, where the privilege is, and which 0002 properties hold.

**What s2 measured for C (facts a to e):** AttachConsole from the hidden
`runas` child onto the medium-IL parent's console under conhost, Windows
Terminal and ConPTY; a typed line, the width, and Ctrl+C reaching the child
while the parent survives; redirected std handles pulled by value; what the
child inherits. All held (the s2 outcome below). Two shipped tools rely on
the first (c6, c7); no Microsoft page states it. One measured detail is
required of the child: after AttachConsole the std handles were stale, so
the child reopens CONIN$ and CONOUT$ and SetStdHandle's them for each console
stream.

## B. The designs, in windd's terms

**B1 — The verdict.** One pure module, uac.nim, decides, in two functions.

- `TokenState = enum tkElevated, tkLimited, tkUnknown`: the token query
  returns this, not a bool. `tkUnknown` (the query failed) proceeds as today;
  that is a row of the truth table. `elevatedOf(t)` is the bool the `list`
  and inventory consumers keep taking through `Elevated = proc(): bool`,
  whose real implementation becomes `elevatedOf(processTokenState())`; only
  the verdict takes a `Standing`.
- `Session = enum seInteractive, seNoConsole, seNoDesktop`, from the pure
  `sessionOf(stdinCon, stderrCon: bool; sessionId: uint32; winstaVisible:
  bool)`; `Standing = object token: TokenState; session: Session;
  stdinConsole: bool`. It is what the host answers (the `standing` port); the
  verdict never calls the host.
- `ElevatePolicy = enum epAsk, epDeny`: `epDeny` is `--no-elevate`, and it is
  an operand's, nothing else's. `RunOrigin = enum orUser, orRelaunched` is
  where the run came from (`Origin` is taken, errors.nim:21); cli reads it
  from the run's `Provenance` (B3), so it is evidence and not a flag a caller
  passes.
- The needs are a `set[Role]`, from the pure `needs(token, src, dst)` over a
  `SideNeed` per side (device, probeDenied, opens). A device **target**
  always needs administrator rights: the guard needs the inventory, which an
  unelevated token cannot read. A device **source** is measured, not
  predicted: the `sourceOpens` port is one GENERIC_READ open-and-close
  through the device open plan and answers a bool; a device source that does
  not open, or whose probe was denied, needs; a source that opens unelevated
  (a CD-ROM, a readable volume) does not. This deletes fact h and its CD-ROM
  exception: no device-type table decides. The port measures and nothing
  more: whether a side is a device is admit.nim's `deviceSide` (pure), which
  is spelling.nim's isDeviceEndpoint with tailIsFile applied, so
  `\\.\C:\dir\f` (a device by spelling.nim:74) is a file and an ACL-denied
  file under that spelling raises no prompt. A probe that failed with access
  denied on a device spelling (elevationHintApplies, errors.nim:208; the s20
  volume vectors of RFC-0002, where a Mount-DiskImage volume denies the probe
  itself) is an admit outcome, not a failure of the run (B8); that side
  needs, so `vol:X` and `disk:N` on one VHD behave alike.
- `Denied = enum dnySwitch, dnyNoConsole, dnyNoDesktop, dnyRelaunched`;
  `func recourse(origin: RunOrigin; policy: ElevatePolicy; session: Session):
  Result[void, Denied]` says whether this run may ask for elevation at all;
  `ElevationVerdict` is an object variant `evProceed | evRelaunch |
  evDenied(about: Role, why: Denied)`; `func elevation(needs: set[Role];
  token: TokenState; recourse: Result[void, Denied]): ElevationVerdict`, with
  `about = if rDst in needs: rDst else: rSrc`.

`recourse`, rows tried in order:

| # | origin | policy | session | result |
|---|---|---|---|---|
| 1 | orRelaunched | any | any | err(dnyRelaunched) |
| 2 | orUser | epDeny | any | err(dnySwitch) |
| 3 | orUser | epAsk | seNoConsole | err(dnyNoConsole) |
| 4 | orUser | epAsk | seNoDesktop | err(dnyNoDesktop) |
| 5 | orUser | epAsk | seInteractive | ok |

`elevation`, rows tried in order:

| # | token | needs | recourse | verdict |
|---|---|---|---|---|
| 1 | tkElevated or tkUnknown | any | any | evProceed |
| 2 | tkLimited | empty | any | evProceed |
| 3 | tkLimited | not empty | err(why) | evDenied(about, why) |
| 4 | tkLimited | not empty | ok | evRelaunch |

Whether the run can answer the confirmation is not an input of the verdict.
guard.nim owns `func answerable*(yes, stdinConsole: bool): bool` beside
`answer`. Before an evRelaunch is acted on, a run with rDst in its needs that
is not answerable ends with the existing `Refusal(wNoTerminal)` about rDst:
the same words and the same exit 1 an elevated run gives (guard.nim:433-438;
output.nim's readAnswer returns none for a non-console stdin, output.nim:95
and :106), and no click is spent. RFC-0006 may relax `answerable` when it
decides a piped confirmation.

The consumer in cli.runCopy is total. evProceed needs both sides admitted;
if one is not (an elevated or unknown token whose probe was denied), it
reports the first denied side, source then target, through reportProbe and
withAdvice, as today (cli.nim:132, :145). evDenied is the denial of B6.
evRelaunch runs, in order, the answer check above, the pre-launch check
`launchable()` (B5), the notice (B2) and the launch. `elevation()` and
`launchable()` are the only deciders of whether a launch happens.

Until s3c-parent there is no launcher, and no field for one: cli passes the
constant `epDeny` at the one call site, so evRelaunch cannot arise and the
denial says `elevation is turned off for this run`, which is true of the
switch and of a build with no relaunch yet. s3c-parent adds the `launch` port
(never nil) and reads the operand. The check runs after both admits. The
child re-probes and decides again; it is authoritative, and the parent's
`Probed` never crosses.

**B2 — When a relaunch is allowed.** Only when the session is
`seInteractive`: stdin or stderr is a console, **and** the process sits in a
visible window station in a non-zero session (ProcessIdToSessionId is not 0;
GetUserObjectInformationW on GetProcessWindowStation() with UOI_FLAGS has
WSF_VISIBLE). A stream is a console when GetConsoleMode succeeds on it, as
output.nim does (output.nim:56, :69, :106); never GetFileType ==
FILE_TYPE_CHAR, because `NUL` is a character device. Three vectors hold the
console leg: `2>NUL` alone and `<NUL` alone are still interactive, and only
both together are seNoConsole. Otherwise the denial of section B6: no dialog
nobody sees, and scripts, ssh, services and scheduled tasks keep failing
fast (fact i records what `runas` does in an OpenSSH session and a
non-interactive task; the pre-check makes the product independent of it).
ConsentPromptBehaviorUser=0 (auto-deny) is a named failure: ShellExecuteExW
fails and the parent takes the launch-failure words of B6 (fact u records
the code). A disconnected or locked session passes the predicate (it has a
console and a window station), and the consent dialog then waits unanswered
until the session returns; a Ctrl+C on the parent's console ends the wait
(B4). This is documented in the help Notes (s6), not a leg of the predicate.

Before the launch the parent prints one neutral line, one text with one
golden: `windd: needs administrator rights; approve the elevation prompt (it
may be a flashing taskbar button)`; s2 saw two prompts wait unanswered as a
flashing button, and the clause goes only if fact n shows the prompt takes
the foreground. It goes to stderr when stderr is a console, else to CONOUT$:
seInteractive guarantees that stdin or stderr is a console, so the process
has one and there is no third arm. The CONOUT$ case is asserted positively on
the pty (with stderr redirected to a file the line is on the console and not
in the file). SHELLEXECUTEINFOW.hwnd is GetConsoleWindow() so that the
consent can come to the foreground (fact n probes it under Windows Terminal).
The priority class does not cross `runas` and is not carried. Every operator
table records EnableLUA, ConsentPromptBehaviorAdmin,
ConsentPromptBehaviorUser and PromptOnSecureDesktop, because the dialog the
user sees is a function of them. The claim is the hosts measured (Windows 11
build 26200, client).

**B3 — Recursion is unrepresentable.** attach.nim holds one variant,
`Provenance = object case origin: RunOrigin of orUser: discard of
orRelaunched: attached: Attached`, and `Run` carries it: the origin and its
evidence are one value, an orRelaunched run exists only around an `Attached`
that only `attachToParent` can mint (`Attached {.requiresInit.}`; rules.list
holds the init row as for Clearance), and `recourse()` gives `dnyRelaunched`
for it, so `elevation()` can never return evRelaunch there. `Attached` owns
the parent process handle and, from s4a, the duplicated stop event; it is
therefore not copyable and is moved (`sink`) into `watchStops`. Nim 2.2.10
has a hazard with a requiresInit type inside `Option` or `Result` (the notes
at guard.nim:57-62, cli.nim:116-117 and copyphase.nim:104-108), so the
variant, or an out-parameter, is preferred over `Option[Attached]`. The test
attacher mints an `Attached` through a unit hook, as the init rows do for
Clearance. A hidden-mode child that is not elevated (the dialog was answered
by an account that is not an administrator, or the exe was started by hand)
is denied with its own words: `the elevated run did not receive
administrator rights`. The rule is: at most one relaunch per run.

**B4 — The stop channel and parent death.** Today a stop is a flag, a
stop event, a waker post and repeated CancelSynchronousIo until `finished`
(interrupt.nim:102-153: `handleCtrl` sets the flag :120, the event :121, and
loops the cancel and wake rounds). Until s4a the relaunch uses that handler
as it is: both processes get a press natively, the wire's stop field is
absent, and the parent only waits. s4a factors the handler and adds one
source. interrupt.nim exports three names for it, `yieldStop`, `Yielded` and
`watchStops`; everything else below is private.

- **The two halves of a stop.** `raiseStop(kind)` is idempotent: the kind,
  the flag, the event. `driveStop(bound)` is the cancel and wake rounds until
  `finished`. `handleCtrl` keeps the `handling` second-press override
  (interrupt.nim:116, which is the operator insisting) and calls both.
- **The parent yields.** `yieldStop(): Result[Yielded, Stopped]` stores
  waiter mode, then loads the stop flag. The handler calls `raiseStop` first,
  unconditionally, then loads the mode and branches. Each side is a store
  followed by a load, both sequentially consistent, so at least one of them
  sees the other: a press is either seen by yieldStop (no launch, exit 4) or
  handled in waiter mode. `Yielded {.requiresInit.}` is minted only there and
  carries the stop event handle as a field (interrupt.nim's existing
  manual-reset `stopEvent`, interrupt.nim:48), which is the value the wire
  carries.
- **The waiter handler.** In waiter mode the handler tests the waiter branch
  **before** `handling`: CTRL_C and CTRL_BREAK have already raised the stop
  and return TRUE with no `driveStop` (the parent has nothing to cancel);
  CTRL_CLOSE returns FALSE, so the default ends the parent while the child's
  own close-hold (interrupt.nim, RFC-0003) protects the device.
- **Ctrl+C during the dialog.** ShellExecuteExW blocks while the consent
  dialog is up, so the launch runs on a worker thread and main waits on
  {worker, stop event}. On a stop the parent exits 4 at once and abandons
  the dialog. The dialog may still be approved: the child then finds no
  parent to open, or one that fails its check, and exits hidden with an
  attach code nobody reads; it never reaches a device. Fact v records
  whether an unanswered dialog times out by itself. A stop beats a decline
  or a failed launch: exit 4, and the parent's trace line is `elevate
  outcome=stopped`.
- **The child's watcher.** `watchStops(a: sink Attached)` starts **one
  dedicated watcher thread** (chosen over RegisterWaitForSingleObject). Its
  wait set is {the duplicated parent stop event, the parent process handle
  (SYNCHRONIZE), a quit event}, so it has three wake reasons: the parent's
  event, the parent's death, and quit. On either of the first two it calls
  `raiseStop(skInterrupt)` and `driveStop(none)` without touching `handling`,
  and exits: it handles one stop. That is what makes `never a second press`
  structural, not a convention. The watcher owns the two handles moved in
  and closes them after the join; `interruptDone` sets the quit event before
  it joins, so a run that ends with no stop does not leave a thread waiting
  (t_relaunch_self's row `a clean exit with a live watcher`).
- **Defects off the main thread.** windd.nim:16-31 turns a Defect into exit
  6 on main only. The watcher's thread proc and the launch worker's each
  carry the same top-level guard, so a Defect there exits 6 as well.
- **Registration.** After installStop and initInterrupt (cli.nim:458;
  initInterrupt resets the state, interrupt.nim:184-193), with a synchronous
  zero-timeout check of the sources first, so a press latched before the
  child registered is honoured.
- **The child's own handler.** The child ignores Ctrl+C
  (SetConsoleCtrlHandler(nil, TRUE)) before AttachConsole and registers its
  handler before clearing the ignore. installInterruptFor today clears the
  ignore, then registers (interrupt.nim:207-208), which leaves a window in
  which a press takes the default; the order becomes register, then clear,
  for both entries.
- **Parent death.** A parent that dies racing the child's own console close
  is safe, because the watcher leaves `handling` alone: the close handler and
  the watcher both reach `raiseStop`, which is idempotent, and `driveStop` is
  the same loop. The tests add a relaunch vector to
  tests/e2e/t_console_close.nim and fact r records the close delivery order
  across the two processes under conhost, a Windows Terminal tab close and
  ClosePseudoConsole (whether the attached child gets CTRL_CLOSE, whether the
  unlock lands, whether any process survives).
- **The trace names the source.** A relaunched child writes `stop
  via=console|parent-event|parent-death` when its stop is raised (a direct
  run writes no such line, so its trace is unchanged); the event, parent-death
  and latched rows assert it.
- **A second Ctrl+C through the relaunch.** Both processes see the native
  press; the child's `handling` override fires and the default handler ends
  it with 0xC000013A. `childEnd` has a `ceKilled` arm: when the parent's stop
  is set and the code is 0xC000013A, the parent exits with the same status,
  as a direct run does, with no `without a result` words. The same code
  without the parent's stop set is not a press the parent saw, and is the
  `ended without a result` failure, exit 2. s6's help Notes say so.
- **What the compiler holds.** The `Yielded` requiresInit row and the raises
  rows. The discipline of the handler and of the watcher thread (touch
  nothing but atomics, event handles and the stop calls) is held by review:
  RFC-0007 leaves the handler-thread discipline to review (0007:819) and has
  no row for it.
- Fact l probes whether the `runas` child is in the parent's process group or
  job (which would change what a console event reaches); the seam launcher's
  process-group flag mirrors the answer.

**B5 — The wire and the child's result.**

- **The `Relaunch` object** replaces five loose parameters and a `k=v`
  environment run: the parent (pid and creation time, GetProcessTimes, checked
  in the child against pid reuse); per stream a `StdSource` variant
  `sdConsole | sdAbsent | sdParent(value: ParentHandle)` with `ParentHandle` a
  distinct uint; the stop event value (absent until s4a); the cwd; the trace
  path; the progress interval; and the parent's user SID string (advisory,
  absent until s3e). `func header(r)` gives one `--elevated=<fields>`
  argument and the two path arguments (relaunchwire.nim, which round 1
  called relaunchargs.nim). lpParameters is `header & " " &
  tailAfterProgram(GetCommandLineW())`, so the user's arguments are the
  exact bytes the parent received, parsed by the same CommandLineToArgvW in
  the child. `func entry(args): Result[Entry, UsageError]` is the one parse
  (`enUser(args) | enElevated(relaunch, userArgs)`); the user's arguments are
  positional after the header, so `--` or `--elevated` as a user argument is
  no special case, and a malformed hidden line is a usage error, never a
  Defect. The only quoting left is the two paths (the trailing-backslash
  hazard; vectors in s3a). tailAfterProgram has vectors for a plain line, a
  quoted program with trailing text (`"a b"c`), an unterminated quote,
  leading whitespace, tabs and an empty line.
- **Ambient** is a pure leaf, ambient.nim: `Ambient = object tracePath,
  invocation: string; progressInterval: Option[uint32]`, the type and its
  pure constructors and nothing else. In the parent `ambientFromEnv`, in
  cli.nim, reads the two environment variables and GetCommandLineW (the raw
  line) once; in the child the one pure `ambientOf(r: Relaunch; tail:
  string)` builds it from the wire, and `invocation` is the image name and
  the user's tail, never the hidden header. The cwd is not ambient: it is a
  field of `Relaunch`, set once by the child. The three impure environment
  reads that exist today (tracewriter.nim:87, cli.nim:173, faults.nim:67) are
  removed in s3b-i and s3b-sink. No compiler rule holds that: the pure set
  cannot read the environment (the existing tags rows), and that no impure
  module but cli.nim does is held by review. The trace sink faults.nim writes
  through is a `TraceSink` that cli builds from the Ambient and passes through
  seam.nim to the fault hooks (s3b-sink).
- **Paths.** The user's operands are never rewritten: the tail stays
  byte-exact. Only the cwd and the trace path cross rewritten, and only when
  they sit on a per-session drive (a mapped network or subst letter, which
  the elevated token does not see without EnableLinkedConnections; fact k
  fixes the predicate, `the letter is not globally defined`): the letter's
  QueryDosDeviceW target is substituted for the drive prefix, lexically
  (`\??\C:\dir` for a subst, the redirector's `\server\share` for a mapped
  drive), never by a final-path query, so no junction is resolved and the
  path the user named stays the path used. The trace path gets the same
  treatment; today a trace path the child cannot open is dropped silently
  (tracewriter.nim:52-64), which a `Z:\t.log` on a mapped drive would be.
  A UNC cwd carries the relative operands through unchanged. A UNC operand
  authenticates as the elevated user, so the credentials of an explicit `net
  use /user:` do not cross (fact k includes an explicit-credential share).
- **The pre-launch check.** A rewritten cwd changes what some relative
  operands name: `\x` is rooted at the cwd's drive, and `..\..\x` can climb
  past a subst root that the substituted path does not have. So the pure
  `launchable(...)` in relaunchwire.nim returns `Result[void, LaunchDenied]`,
  and each arm is a denial before the launch (exit 2, a trace line `elevate
  verdict=denied why=<arm>`, the launcher not called):

  | LaunchDenied | when | words (first hint line) | why= |
  |---|---|---|---|
  | ldTooLong | the whole line, the quoted exe path, a space, the header and the tail, exceeds 32767 UTF-16 units (fact m) | `the command line is too long to pass to the elevated run` | `too-long` |
  | ldDriveRelative | an esPath operand is drive-relative (`D:img`) | `a drive-relative path cannot be passed to the elevated run; give the full path` | `drive-relative` |
  | ldSessionDrive | an esPath operand is absolute on a per-session drive, or the trace path is and cannot be rewritten | `drive X: is not visible to the elevated run` | `session-drive` |
  | ldCwdMismatch | the cwd crosses rewritten and an esPath operand's full path, resolved against the parent's cwd as the parent would open it, differs from its resolution against the crossed cwd under the same lexical rules | `this directory is on a drive the elevated run cannot see, and <operand> would name a different file there; give the full path` | `cwd-mismatch` |
  | ldCwdTooLong | the crossed cwd is longer than SetCurrentDirectoryW takes | `the current directory is too long for the elevated run` | `cwd-too-long` |

  The words never offer a `UNC spelling` for a subst drive or for `D:img`,
  where there is none. The path-bearing operands (`if=` and `of=` today;
  RFC-0005 and RFC-0006 will add more) are held in one table in operands.nim,
  added in s3c-parent, the slice that reads it. The vectors include `\x`,
  `..\..\x` beyond a subst root, a junction cwd and a subst trace path.
- **The parent's end** is a pure decision in relaunchwire.nim. relaunch.nim
  is I/O only: `proc relaunch(a: Ambient; tail: string; launch: Launcher):
  Result[Launched, WinddError]` (it also takes `y: sink Yielded` from s4a),
  with `Launched = object case kind of lkNotStarted: code of lkEnded: raw` and
  `Launcher = proc(exe, params, cwd: string; hwnd): Result[ProcessHandle,
  uint32]`, wire-agnostic and defined in ports.nim. `func parentEnd(l:
  Launched; stopped: bool): ParentEnd` gives mirror, killed, stopped,
  notStarted(code) (which cli reports through `launchError`) or
  failed(words).
- **The hidden entry** is dispatched in `cli.runMain`, the only place the
  `case entry(args)` lives: `enUser` runs the run with `ambientFromEnv`,
  `enElevated` runs `attachToParent` through an `Attacher` seam, then the
  user's arguments with the child's Ambient. windd.nim keeps its try/except
  shell and calls runMain, so the container drives it with a fake attacher.
  The hidden entry is not a Switch, and is in neither help nor the synopsis
  (windd has no shell completion and no did-you-mean).
- **`attachToParent(r): Result[Attached, AttachFailure]`** (attach.nim, the
  child half; the parent half is relaunch.nim; the names say `attach`
  because `adopt` already means owning a raw handle in win32own and
  interrupt), with `Attached {.requiresInit.}` the evidence the run needs and
  `AttachFailure{step, err}` (pure, in relaunchwire.nim) naming the step and
  the Win32 error. The order: ignore Ctrl+C and register a minimal
  CTRL_BREAK handler (fact w probes that it survives FreeConsole and
  AttachConsole); open the parent into an Owned; check the parent; only then
  touch the console and pull the handles. The parent check: the parent pid is
  the child's own parent pid (ProcessBasicInformation; fact l) and the
  creation time matches; images are compared by file identity: the parent's
  image path from QueryFullProcessImageNameW (win32.nim:209), opened and read
  by win32handle.queryIdentity (win32handle.nim:160), against the child's
  own. Then FreeConsole and AttachConsole; the std handles are stale after
  AttachConsole (s2 outcome), so each sdConsole stream is reopened as CONIN$
  or CONOUT$ and SetStdHandle'd, and each sdParent value is duplicated; then
  SetCurrentDirectoryW.
- **Over the shoulder** (D-over-the-shoulder; s3e). Before the parent open
  the child enables SeDebugPrivilege (holders.enableDebugPrivilege, exported
  and made to return bool: today it discards ERROR_NOT_ALL_ASSIGNED,
  holders.nim:157-175). The parent puts its own user SID string on the wire.
  The child compares its own TokenUser SID string with it through the pure
  `userMatch`: `same`, `other`, and `unknown` only when the field is absent
  or malformed. The child does not call OpenProcessToken on the parent,
  which is likely denied across accounts even with SeDebug (fact o records
  it); the wire's SID is advisory and gates nothing, so a forged one changes
  a note and a trace field. The compare never fails an attach. When it says
  `other` the child writes one neutral stderr line before anything else,
  `windd: running as <name>; files it creates belong to that account`, and
  its first trace line carries `user=other`. The note does not say `approved
  over the shoulder`, because Administrator protection is described as
  running every elevation as a system-managed shadow administrator with a
  different SID, so a user approving their own prompt would also see it
  (fact p; unmeasured until its row runs). The name is the child's own
  account, GetUserNameExW(NameSamCompatible), falling back to the SID string;
  there is no account lookup that can block, and no worker thread. A
  same-user relaunch prints no note and its trace line carries `user=same`;
  `unknown` prints no note and says `user=unknown`, which is also what every
  relaunch says before s3e. The AttachFailure words name the privilege when
  the parent open fails without it.
- **The child's result.** The child reports an attach failure by a reserved
  exit code in the customer-bit range and writes nothing (the parent
  reports): `0xE000_0000 or (step shl 16) or (err and 0xFFFF)`, where an
  NTSTATUS is converted by RtlNtStatusToDosError before it is encoded. A
  static assert holds `high(AttachStep) < 0x43`, which keeps every code
  below 0xE0434352 and 0xE06D7363 (the CLR and C++ exception codes), and one
  holds that no ExitClass code (the enum has no 5, errors.nim:46-53) and no
  0xC000013A falls in the range. `func attachExit(f): uint32` is the inverse
  of `childEnd`, round-tripped in t_relaunch_wire. The parent, the only
  process with a console at that point, translates with `func childEnd(raw:
  uint32): ChildEnd` (pure): `ceExited(class: ExitClass)` derived from the
  enum so later exit codes pass; `ceKilled` for 0xC000013A (B4);
  `ceNotAttached(step, err)`; `ceNoResult` for any other code, including a
  crash status. The last two are exit 2 with `the elevated run could not
  attach (step, error N)` or `the elevated run ended without a result (code
  N)`. This is the stated exception to "the parent prints nothing after the
  launch". A NULL hProcess on TRUE is a setup failure. The old 259
  (STILL_ACTIVE) arm is dead after an unbounded wait and is dropped.

**B6 — The failures are exit 2, not new arms.** A Refusal is `sbRefused`,
which is exit 1 (setback.nim:36-42). The denial, the pre-launch denial and
the declined dialog are failures: a `WinddError` with op opOpen, the role
from the verdict, an oOwn cause (`needs administrator rights`) or the Win32
code of a failed launch, and the sudo advice as the hint, so errors.exitCode
gives 2 with no new arm. sudoadvice.nim and relaunchwire.nim stay pure:
their carriers (`deniedError`, `launchError`, `launchDeniedError`) return
the `WinddError`, and cli wraps it into a `Setback` (setback.nim imports
stop, which imports win32, a poison carrier for a pure module). The advice
lines are computed once per run and passed to the carriers; a pre-launch
denial carries no sudo advice, because sudo would meet the same path.
`wElevationDeclined` is not a Why arm.

The hint's first line is the reason, from `denialWords(why)`:

| Denied | reason (first hint line) | why= |
|---|---|---|
| dnySwitch | `elevation is turned off for this run` (`--no-elevate`; until s3c-parent also the build with no relaunch) | `switch` |
| dnyNoConsole | `this session has no console to approve the prompt at` | `no-console` |
| dnyNoDesktop | `this session has no visible desktop to show the approval prompt on` | `no-desktop` |
| dnyRelaunched | `the elevated run did not receive administrator rights` | `relaunched` |

The pre-launch denials' words are in B5's table. A run that cannot answer
the confirmation is not in either table: it is the `wNoTerminal` refusal,
exit 1 (B1).

`launchFailureWords(code)` is a pure function with a vector per code: 1223
(the prompt was declined), 1260 (a software restriction or AppLocker policy
blocked the elevation), 225 (an antivirus program blocked the file), 8235
(the policy that elevates only signed and validated executables blocked it;
windd.exe is unsigned), and other (`the elevation could not start (error N)`).
The causes of 225 and 8235 are the brief's attributions, told and not
measured; s1a-ii's vectors pin the numbers, s5c has a best-effort row for
each code that records whether the host could reproduce it, and fact u adds
the code of ConsentPromptBehaviorUser=0.

**B7 — The advice text.** `SudoState = enum ssAbsent, ssDisabled,
ssPolicyOff, ssNewWindow, ssInputClosed, ssInline`; the pure
`sudoStateOf(exePresent: bool; policy, setting: RegRead): SudoState` has unit
vectors from sudo's own source (c8; fact g is settled there: the Policies
value is a cap, the mode is the minimum of the setting and the policy, a
policy of 0 is disabled by policy). SudoState, sudoStateOf, the advice, the
words and the carriers live in sudoadvice.nim, not errors.nim and not the
verdict module; errors.nim gains only the rendering rule for a multi-line
`WinddError.hint`: the first line follows `; ` on the message line; each
further line is its own stderr line, indented two spaces, with no trailing
newline; a one-line hint renders as today. `sudoAdvice(s, invocation):
seq[string]` is named so because errors.nim's allocFailure has a parameter
called `remedy`. The lines, by state:

- inline: `run: sudo <invocation>`.
- new window or input closed: `sudo for Windows is on, but its mode cannot
  take the confirmation`, then `from an elevated prompt run "sudo config
  --enable normal" once, then "sudo <invocation>", or pass --yes`.
- disabled: `sudo for Windows is installed but off`, then `from an elevated
  prompt run "sudo config --enable normal" once`.
- policy off: `sudo for Windows is disabled by policy; run windd from an
  elevated prompt`.
- absent: `run windd from an elevated prompt`.

The settings change is given as the `sudo config` command, not a UI path,
which would be English-only.

`invocation` is `Ambient.invocation`: in the parent the raw GetCommandLineW
text, which keeps `.\windd.exe` as invoked; in the child the image name and
the user's tail, never the hidden header. The command is printed as a
pasteable line only when the invocation passes an **allowlist** of
characters: letters, digits, `- _ . : \ / = +` and space; the double quote
is not on it, so a quoted argument (a path with spaces, or a quoted program
token) makes the advice the plain-words branch (`run the same command with
`sudo` in front`). Any other character, `&`, `|`, `^`, `%`, `<`, `>`, `(`,
`;`, `'` or `$`, does the same. No quoting function is needed and `sudoCommand`
is dropped.

The late backstop: errors.nim keeps `elevationHint` (`run from an elevated
prompt`) for `list`'s unread rows and the goldens that hold it
(list-unclipped.txt:10, list-wide.txt:10, error-nt-access-denied-device.txt;
tests t_inventory_fallback, t_inventory_render, t_low2_win32, t_errors). At
the cli report layer `withAdvice(e, advice)` substitutes the advice lines for
that constant in a failed open's hint, asking the sudo port only on a path
that prints advice. No existing error golden moves: they render values built
with the constant (golden_vectors.nim:193 and :331), not through cli; one new
golden is added per Denied, and t_errors_render gains a vector so the opOpen
rendering (`opening target disk:2: needs administrator rights; ...`) is
deliberate.

**B8 — Admission and the trace.** admitOperands returns a per-side admit
result (admit.nim, pure): admitted(probed), or denied, which carries the
probe's error and exists only for an access-denied probe on a device
spelling. Today a denied probe is an admit failure: admitOperands returns at
cli.nim:132 and :136, and tracedProbe (cli.nim:72) emits only on success.
After a denied source the target is still probed and admitted, and conv=excl
on a device is decided from the target's spelling when its probe was denied.
A denied volume probe emits no `probe` line; the trace of a denial holds the
lines of the sides that were admitted.

The tracer buffers nothing and tracewriter.nim does not change. Before the
first probe cli computes `relaunchable` from what it already knows: the token
is tkLimited, the origin is orUser, the policy is epAsk and the session is
seInteractive.

- **Not relaunchable** (every elevated run, every `--no-elevate` run, every
  non-interactive run, every child): the tracer is created exactly as today
  and the probe lines are emitted live. An elevated run's trace is
  byte-identical.
- **Relaunchable**: tracer creation is deferred until after the verdict.
  The probe lines carry no timestamp (trace.nim:160-163), so emitting them
  from the admit values is the same bytes. On evProceed (an unelevated file
  copy, a device source that opens) the tracer is opened and the probe lines
  are written, then the run goes on as today. On evRelaunch the parent opens
  no tracer: the file is the child's. Only when the launch does not happen
  or does not start does the parent open one and write the probe lines and
  then its own line: the `wNoTerminal` refusal (the probe lines only), a
  LaunchDenied (`elevate verdict=denied why=<arm>`), and a declined, failed
  or stopped launch (`elevate outcome=declined|failed|stopped`, with
  `code=N` for the first two); the child never ran, so the file still has
  one writer.
- **What is lost.** On the relaunchable path an exit before the verdict (a
  stop between the probes, a usage refusal, a Defect) leaves no trace file,
  where today it leaves the probe lines written so far. Those are lines a
  relaunchable run would not carry to a child either: the child re-probes
  and writes its own. This is stated, not hidden: it also covers an
  unelevated interactive file copy that is stopped between its two probes.

newQueue and the waker move below the verdict, so the waiting parent holds
no port. A new event kind, `teElevate` in trace.nim (TraceEventKind,
trace.nim:38), renders the `elevate` lines (the key order is a stable
contract, trace.nim:1; tests/support/trace_parse.nim and the trace vectors
gain it): `elevate verdict=denied why=<name>` on a denial, from s1b-i-c on;
the parent's `elevate outcome=...` line (s3c-parent; `stopped` from s4a); and
the child's first line, `elevate via=relaunch parent=<pid>
user=same|other|unknown` (s3c-child; `unknown` until s3e). s4a adds `stop
via=...` for a relaunched child (B4).

**The phases, with the process that runs each step:**

| Step | Parent (medium IL, the console's owner) | Child (high IL, attached to that console) |
|---|---|---|
| 1 resolve, 2 probe both operands, the source access check | yes (the verdict's inputs) | yes, again: the child is the same cli on the same arguments, and authoritative |
| the verdict | evRelaunch: the answer check, `launchable`, one stderr line, `runas`, then waits; evDenied: the denial | `orRelaunched`: evProceed when elevated, else the denial |
| attach | — | ignore Ctrl+C and the Break handler; open the parent; the parent check; FreeConsole; AttachConsole; CONIN$/CONOUT$; DuplicateHandle; cwd; the stop sources and watcher |
| 3 open the source, places; 4 inventory and facts; 5 guard | — | yes |
| 6 confirmation | — (the console is shared; the parent reads nothing) | promptText, ReadConsoleW: the same blocking call and region as today |
| 7 to 16 the session: open, pin, plan, lock and dismount (holder walk on busy), re-check, copy, flush, update, unlock, close | — | writeSession, unchanged |
| 17 summary | — | yes |
| exit | GetExitCodeProcess through `parentEnd`, mirrored | its own |

Ctrl+C: the console delivers it to every attached process; the parent's
waiter-mode handler returns TRUE and sets the event, the child's is
interrupt.nim's. The trace: the child writes the file at the path the parent
passed, so it is one process's, in order.

**B — the handle broker (not chosen).** The same launch; the broker probes
the target, enumerates, reads the facts, re-derives the source places from
paths the parent sends, runs guardTarget, returns the prompt text; the
parent prints it and reads the answer; the broker runs `answer`, opens,
pins, plans, locks and dismounts (holder walk on busy), re-checks, and
DuplicateHandles the write handle into the parent (high to medium, c11);
the parent builds a Win32Device over the duplicate (an `adoptDevice` half of
openDevice: every query is FILE_ANY_ACCESS), plans on the same inputs,
copies, flushes, says Done; the broker updates, releases and exits. It
needs: a pure framing module, an I/O pipe module with mutual validation
(the parent creates the pipe first under a random name with
FILE_FLAG_FIRST_PIPE_INSTANCE, PIPE_REJECT_REMOTE_CLIENTS and a DACL of its
own user SID; the broker checks GetNamedPipeServerProcessId against the pid
on its command line, that process's image path and user SID, and sends a
nonce back; the parent checks GetNamedPipeClientProcessId against the
`runas` process), a split of devicewrite into openLease and finishLease,
pipe waits as overlapped regions, and a spike that issues every code in c10
on a duplicate from a demoted process with two controls (a fresh open from
the demoted side fails with 5; a write inside a mounted volume's extent
before the lock fails with 5). Its advantages over C are real and small:
the copy at medium IL, and the parent's std handles its own.

**A, in the same table,** differs only in the launch column: the SCM
starts the server with ` -Embedding`, the client gets an interface pointer,
and the rows from the confirmation on need either AttachConsole (then it is
C with a registration) or a callback interface (then it is B with COM for
the pipe). Nothing in the table gets simpler.

## C. Interaction with the existing design

- **Who confirms.** The child: the prompt is printed to the attached
  console, the answer is read by the child's ReadConsoleW, and `answer` runs
  where `Clearance` is. The parent reads nothing. RFC-0002's `requiresInit`
  chain (c2) is unbroken and gains no constructor; `Attached` and `Yielded`
  are new evidence types beside it.
- **The guard runs where the facts are readable.** Unelevated, the
  inventory reads `unread` for most disks, which the guard refuses; so the
  guard cannot run meaningfully in the parent. It runs in the child as it
  does from an elevated prompt.
- **Regions.** The child's are the code that exists (c4). The parent's one
  blocking call after the launch, the wait for the child, is not a region on
  purpose: a press must reach the child, which stops in order and exits 4,
  and the parent must still be there to mirror the 4. The waiter-mode handler
  returns TRUE for CTRL_C and CTRL_BREAK and sets the stop event; CTRL_CLOSE
  ends both. Before the launch the parent's probes and access check are
  regions as today.
- **The trace.** One trace file, written by the child at the path the parent
  passed by value. The parent opens no tracer on the relaunch path, so the
  0002 s11 order check runs on the child's file and the `probe` lines in it
  are the child's; the parent writes a trace only when no child ran: its
  probe lines and one line for a pre-launch denial or a declined, failed or
  stopped launch (B8).
- **stdio and RFC-0006.** Redirected stdio crosses by value (`sdParent`); a
  console handle crosses as `sdConsole`: the child reopens CONIN$ and CONOUT$.
  A `-` endpoint, and the confirmation source for a piped stdin, are
  RFC-0006's decisions, not this RFC's. s3c-seam carries one t_relaunch_self
  row with stdin from a file, and this RFC claims nothing more (a note to
  carry into 0006, not an edit made here); `answerable` (B1) refuses a device
  target with neither `--yes` nor a console stdin, as an elevated run does,
  until 0006 decides.
- **The holder walk** runs in the child with SeDebugPrivilege enabled there
  (c3), as it does from an elevated prompt.
- **0002's properties that hold unchanged:** property 1 (lock and dismount
  before the first write, held to the last flush) and property 2 (no write
  to a system-role disk; the pin re-check on the write handle) run in the
  child as the same code; the phase order's four points; the exit table,
  mirrored by the parent; `interrupted before the copy started` for a stop
  before the copy, printed by the child in the shared console.
- **0007's rules.** uac.nim, sudoadvice.nim, relaunchwire.nim and
  ambient.nim are pure of Win32 and of the environment (poison, tags, effect,
  strict rows); relaunch.nim, attach.nim and ports.nim carry raises rows;
  `Attached` and `Yielded` carry init rows. The handler-thread discipline
  (0007 A) is held by review, as 0007:819 says: the waiter handler touches
  nothing but atomics, an event handle and a return value, and the watcher
  thread has no rules.list row. No row holds an impure module off getEnv
  either: t_compile_rules has no such rule kind (knownRules,
  t_compile_rules.nim:79), so the claim is narrowed to the pure set, and the
  rest is review's.
- **0008.** Order: 0009 s1b-i-a to s1b-i-c (elevation.nim) land before 0008
  s3 moves elevation.nim and splits `elevationHintFor`; s4a edits
  interrupt.nim wherever it then lives. `isPrivileged()` is not the contract
  after this RFC; the contract delta is `standing` (token, session and
  whether stdin is a console), `sudoState`, `sourceOpens` (a device open,
  under files/device), `launch`, and the attach half (attach.nim); `Elevated
  = proc(): bool` stays for `list` and the inventory. uac.nim,
  sudoadvice.nim, relaunchwire.nim and ambient.nim are pure and stay core;
  relaunch.nim, attach.nim and ports.nim are Windows modules and move with the
  adapter; the sudo texts sit behind 0008's `words` capability. A POSIX arm of
  the relaunch would be `sudo` or `doas` of the same arguments, which is why
  the wire module is core.

## D. Security

**A's surface.** The registration is a persistent, machine-wide entry point:
any medium-IL process in any session can bind the moniker and the user sees
a consent dialog titled with windd's LocalizedString and no operands. The exe
path is pinned at registration; if it is user-writable (Downloads, winget's
default portable directory under %LOCALAPPDATA%, c14), replacing the file
turns the next consent into an elevated run of something else. Microsoft
does not service UAC bypasses (c14), so this is windd's problem to avoid,
and the only avoidance is installing to a protected directory, which ends
the portable story. The registration itself needs admin; so does removing it.

**C's surface.** A medium-IL process can already `runas windd.exe
if=evil.img of=disk:2 --yes` and show the user a UAC dialog; C adds no
capability to it. What C adds is a hidden mode whose header is a pid and a
creation time to attach to, three std sources whose handle values to
duplicate from that pid, a stop-event value, a cwd, a trace path, a
progress interval and the parent's user SID string (advisory: it feeds a note
and a trace field), and then the user's arguments. `attachToParent` attaches
only to its own parent: the parent pid is the child's own parent pid, the
creation time matches, the image is the same file by identity, and a hidden
line with any other shape is a usage error. The dialog's details show the
exe path and the full command line, operands included, which neither A nor
sudo's own dialog shows. The exposure every inline design shares (c15): while
the elevated child reads the confirmation token from the shared console,
another medium-IL process in the session could type into it or read it;
windd reads one line there, and none under `--yes`. The elevated prompt the
user would otherwise have opened is a high-IL console that medium processes
cannot drive, so a user who cares more about that than about one dialog has
`--no-elevate` and the words.

**What the approver vouches for.** Over the shoulder is not the same
boundary as a same-user relaunch: it crosses a real one, a standard user to an
administrator, and a standard user typing an administrator's credentials
(D-over-the-shoulder) makes the child run as another user. The
administrator who approves vouches for the exe and for the whole line, the
cwd and the trace path included: the trace path is created and appended in
the approver's context, at a path the requester chose (the open is
classified first, as WINDD_TRACE's always was, tracewriter.openTrace, but it
is still the approver's write). The trace path is always absolute on the
wire, so the dialog's details show it whoever approves; DoD 4
records whether the details still show the operands after the header, since
the approver cannot vouch for what the dialog hides. SeDebugPrivilege is
enabled in the child before the parent open, the child names the account it
runs as, and no path depends on the administrator's logon session: the cwd
and the trace path cross by value, and an operand on a per-session drive is
denied in the parent. A UNC operand authenticates as the elevated account, so
explicit `net use /user:` credentials do not cross (fact k). sudo for Windows
refuses this case by SID; windd accepts the extra surface so the
managed-machine standard user is not left on the old path. The compare is
three-state (`same`, `other`, `unknown`) and never fails the attach; under
Administrator protection, as the feature is described, every elevation is a
system-managed shadow administrator with a different SID, so the note is
neutral (fact p, unmeasured until its probe row runs).

**Mark of the web.** A downloaded windd.exe carries a Zone.Identifier
stream. Whether `runas` of such an unsigned exe adds a security-warning or
SmartScreen dialog beyond the UAC consent is fact j; if it does, the launch
passes SEE_MASK_NOZONECHECKS (the image is already running, so the check
protects nothing). The operator run of the definition of done uses a
MOTW-tagged copy.

**Antivirus.** A hidden self-`runas` followed by raw disk writes from an
unsigned exe is an antivirus false-positive profile. It is a risk and a
release checklist item (a scan of the release exe and a recorded verdict
from the engines Windows ships with), in docs/release-checklist.md (created in
s5c); signing is a later RFC.

**B's surface, for the record.** The pipe and the broker's validation,
specified in section B after sudo's (pid, image path, user SID, single use,
c6) and gsudo's (a protected prefix, c7) designs; the broker re-runs the
guard, mints Confirmed, lends one handle with exactly its mask, never a
handle to itself (Forshaw's caution on brokered handles), and refuses
over-the-shoulder by the SID check as sudo does.

**Compared with sudo for Windows and gsudo.** sudo: `runas` of itself,
hidden, with the parent pid and a nonce; RPC over ncalrpc with a DACL to the
client's SID and an explicit medium mandatory label; the elevated side
attaches to the parent's console and validates the client by pid, image
path and SID; one request. gsudo: `runas` of itself as a service; named
pipes under `ProtectedPrefix\Administrators`; attached, piped, VT or
token-switch hosts; a parent-chain pid check its author calls trivially
fakeable. windd's C is sudo's console mechanism with no RPC at all, because
windd has nothing to pass but what fits on a command line; its hidden mode
runs only windd.

## E. Ergonomics

| | fail fast (baseline) | A | B | C | D |
|---|---|---|---|---|---|
| Prompts per run | sudo's one (or the user re-runs elevated) | one consent | one consent | one consent | one consent |
| Install | none | admin once: HKLM, pinned path; uninstall | none | none | admin once |
| Portable zip | yes | no (re-register on every move) | yes | yes | no |
| winget portable (user dir) | yes | unsafe (user-writable server path) | yes | yes | unsafe |
| Console | the user's | the parent's, via callbacks, a pipe or attach | the parent's, native | the parent's, by attach | the parent's, via the pipe |
| Redirected stderr | native | relayed | native | pulled from the parent by value | relayed |
| Second process visible | sudo.exe | windd.exe under DcomLaunch | windd.exe hidden | windd.exe hidden | windd.exe under DcomLaunch |
| Dialog title | sudo's | LocalizedString, `Unknown publisher`, no operands | `windd.exe`, `Unknown publisher`, command line in details | same | LocalizedString |
| No desktop (ssh, service) | the words | fails | fails to the words | fails to the words | fails |
| New code | one predicate, one registry read, texts | COM server, registration, interface, lifetime, a console channel | wire, pipe, validation, lease split, adoptDevice, spike | wire module, attach half, a waiter, spike | A plus B or C |

sudo for Windows's default mode opens a new window that closes with the
command, taking the confirmation and the summary with it; input-closed mode
cannot type the token; the fail-fast advice says `sudo config --enable
normal` once,
from an elevated prompt, or `--yes`. Inline mode is what the brief asked
for and what the hint names, and Microsoft's own caveat about it (c8) is
the one section D states for every inline design.

## F. Sources

The `[[claim]]` rows c6 to c15 rest on pages outside the tree, read on
2026-11-09 (`basis = "told"`: the ledger resolves file references only, so
the pages are listed here, by claim). c1 to c5 are file references the
ledger checks.

**c6.**
- <https://github.com/microsoft/sudo/blob/main/sudo/src/run_handler.rs>
- <https://github.com/microsoft/sudo/blob/main/sudo/src/elevate_handler.rs>
- <https://github.com/microsoft/sudo/blob/main/sudo/src/rpc_bindings_server.rs>
- <https://github.com/microsoft/sudo/blob/main/sudo/src/helpers.rs>
- <https://github.com/microsoft/sudo/blob/main/sudo/src/main.rs>

**c7.**
- <https://github.com/gerardog/gsudo/blob/master/src/gsudo/ProcessHosts/AttachedConsoleHost.cs>
- <https://gerardog.github.io/gsudo/docs/how-it-works>
- <https://gerardog.github.io/gsudo/docs/security>
- <https://github.com/gerardog/gsudo/blob/master/src/gsudo/Tokens/TokenSwitcher.cs>
- <https://www.tiraniddo.dev/2017/11/named-pipe-secure-prefixes.html>
- <https://learn.microsoft.com/en-us/windows/console/attachconsole>

**c8.**
- <https://learn.microsoft.com/en-us/windows/sudo/>
- <https://learn.microsoft.com/en-us/windows/client-management/mdm/policy-csp-sudo>
- <https://blogs.windows.com/windows-insider/2024/02/08/announcing-windows-11-insider-preview-build-26052-canary-and-dev-channels/>
- <https://github.com/microsoft/sudo/blob/main/sudo/src/helpers.rs>

**c9.**
- <https://learn.microsoft.com/en-us/windows/win32/api/shellapi/ns-shellapi-shellexecuteinfow>
- <https://learn.microsoft.com/en-us/windows/win32/api/shellapi/nf-shellapi-shellexecuteexw>
- <https://learn.microsoft.com/en-us/archive/blogs/vistacompatteam/elevation-and-process-creation-apis>
- <https://devblogs.microsoft.com/oldnewthing/20131118-00/?p=2643>

**c10.**
- <https://devblogs.microsoft.com/oldnewthing/20200320-00/?p=103579>
- <https://learn.microsoft.com/en-us/archive/msdn-magazine/2000/march/security-briefs-exploring-handle-security-in-windows>
- <https://learn.microsoft.com/en-us/windows/win32/api/handleapi/nf-handleapi-duplicatehandle>
- <https://learn.microsoft.com/en-us/windows-hardware/drivers/kernel/defining-i-o-control-codes>
- <https://mskb.pkisolutions.com/kb/942448>
- <https://github.com/microsoft/Windows-driver-samples/blob/main/filesys/fastfat/fsctrl.c>
- <https://github.com/microsoft/Windows-driver-samples/blob/main/filesys/fastfat/write.c>

**c11.**
- <https://learn.microsoft.com/en-us/previous-versions/dotnet/articles/bb625962(v=msdn.10)>
- <https://learn.microsoft.com/en-us/previous-versions/dotnet/articles/bb625963(v=msdn.10)>
- <https://learn.microsoft.com/en-us/windows/win32/api/handleapi/nf-handleapi-duplicatehandle>
- <https://learn.microsoft.com/en-us/windows/win32/ipc/named-pipe-security-and-access-rights>

**c12.**
- <https://learn.microsoft.com/en-us/Windows/Win32/com/the-com-elevation-moniker>
- <https://learn.microsoft.com/en-us/windows/win32/com/localserver32>
- <https://learn.microsoft.com/windows/win32/api/combaseapi/nf-combaseapi-coregisterclassobject>
- <https://learn.microsoft.com/en-us/windows/win32/com/out-of-process-server-implementation-helpers>

**c13.**
- <https://learn.microsoft.com/en-us/windows/win32/midl/system-handle>
- <https://learn.microsoft.com/en-us/windows/win32/midl/sh-file>
- <https://learn.microsoft.com/en-us/windows/win32/com/interface-marshaling>
- <https://github.com/microsoft/sudo/blob/main/cpp/rpc/sudo_rpc.idl>

**c14.**
- <https://www.microsoft.com/en-us/msrc/windows-security-servicing-criteria>
- <https://learn.microsoft.com/windows/security/identity-protection/user-account-control/how-user-account-control-works>
- <https://github.com/microsoft/winget-cli/blob/master/doc/specs/%23182%20-%20Support%20for%20installation%20of%20portable%20standalone%20apps.md>

**c15.**
- <https://github.com/microsoft/terminal/issues/1032>
- <https://learn.microsoft.com/en-us/windows/sudo/>

## Facts to probe

| Fact | Claim | Fallback | Probed in |
|---|---|---|---|
| a | A windd started hidden by `runas` can FreeConsole and AttachConsole to the medium-IL parent's console under conhost, Windows Terminal and ConPTY, and then ReadConsoleW, WriteConsoleW and GetConsoleScreenBufferInfo work on it (c6 and c7 ship this; no Microsoft page states the IL rule) | elevation-path.B; its spike is the next slice | s2 (held) |
| b | A Ctrl+C in that console reaches the attached child's handler thread (interrupt.nim) and the parent, whose handler returns TRUE, survives to read the exit code | the parent forwards a press by GenerateConsoleCtrlEvent to the child's process group, or B | s2 (held) |
| c | ShellExecuteExW `runas` with SW_HIDE and SEE_MASK_NOCLOSEPROCESS starts windd.exe hidden with a process handle the parent can wait on, and a declined dialog returns FALSE with GetLastError 1223 (c9) | documented; the spike confirms the hidden console does not flash | s2 (held) |
| d | The child can OpenProcess(PROCESS_DUP_HANDLE) the medium-IL parent and DuplicateHandle a redirected std handle by value into itself (c11's direction) | the parent writes its redirected std handles' values and the child reopens the files by path from GetFinalPathNameByHandle, or stderr redirection is documented as unsupported through the relaunch | s2 (held) |
| e | What the `runas` child inherits: whether WINDD_TRACE and the cwd come through; the child takes them by value regardless | none needed | s2 (held: WINDD_TRACE is not inherited) |
| f | On the windows-2025 runner (elevated, UAC off), `runas` from an elevated process starts the child without a dialog and the child attaches, so the seam exe's relaunch, through the product ShellExecuteExW launcher, runs in CI | s5b's rows become operator rows of s5c, which mirrors them | s1-probe-runner (a host.yml dispatch that builds attachspike and runs under ptyrun), used by s5b only; the container keeps its stand-in through the `.ctlaunch.` marker, so the seam exe on the runner uses the product launcher. Measured 2026-11-30 (Actions run 46439732973, windows-2025 image win25-vs2026/20261123.321, head 6b31124): the parent, elevated (admin=True) under ptyrun, ran `runas` and the child started with no dialog (launchms=73; on a UAC-off runner that shows no dialog wait, and nothing more is claimed from it); the child FreeConsole and AttachConsole both returned 1 (err=0), OpenProcess on the parent succeeded, the std handles reopened on the console (console open=true, type=2), the ctrl handler installed, ReadConsoleW read the typed line `hello`, the Ctrl was received, GetConsoleScreenBufferInfo gave width 200, the cwd and the WINDD_TRACE value came through to the child. The run's own marker read RUNNER-INNER: FAIL and RELAUNCH-RUNNER: FAIL because bench/relaunch_spike.ps1 tested the child's line `attach=1 err=0` for equality with `attach=1`; fixed in the commit that records this row, with the observed `attach=1 err=0` line as the evidence, not a re-run. The same run's Container gates step failed (t_overlapped.nim, t_port.nim: inline-completion checks), so Host gates were skipped; that is investigated separately and does not bear on f or s |
| g | The sudo state is the minimum of `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Sudo\Enabled` and `HKLM\SOFTWARE\Policies\Microsoft\Windows\Sudo\Enabled`, each clamped to 3; an absent setting is disabled, an absent policy is 3, a policy of 0 is disabled by policy, another read failure of the policy is disabled by policy | none needed | settled from sudo's source (helpers.rs `get_allowed_mode`, c8); the dev host holds both keys with no `Enabled` value; vectors in s1a-ii |
| i | `runas` from an OpenSSH session and from a non-interactive scheduled task: what ShellExecuteExW returns and whether any dialog or desktop exists | none needed: the interactive pre-check (B2) makes the product independent of it; s4b's no-desktop vector is a scheduled task for the demotion account (the task half is measured: a task runs in session 0 with no visible window station and a console present, which is the environment sessionOf classifies as seNoDesktop), not an operator row; the ssh half stays unmeasured Measured 2026-11-30 (build 26200.8457, Windows Terminal host; results bin\bench\relaunch-env-i-9236.txt), `pwsh -NoProfile -File bench\relaunch_spike.ps1 -Probe env -Fact i`. ssh half: no sshd service on this host, so it is not measurable here (nothing installed or started). Scheduled-task half: Register-ScheduledTask from the unelevated shell failed (Access is denied); one elevated launch (approved, 2467 ms) registered a task for SLS2\corey with LogonType S4U and RunLevel Limited from an elevated shell, and the task ran (state Ready, last result 0, 8 s). Inside it: elevated=True (observed for an Administrators-group account; not explained here), session=0, window station not visible (winstaVisible=False), desktop=Default, a console window present, stdin, stdout and stderr all type 2 (console), userInteractive=False. ShellExecuteExW `runas` from that task returned ok=True err=0 in 154 ms with no dialog; the task was already elevated, so this does not show what a demoted account would get. The task was removed afterwards. Incidental, for v: an earlier unanswered `runas` prompt (Start-Process -Verb RunAs, 23:48:20) was still pending when its requester was killed 10 minutes later, and the consent.exe it spawned survived the requester's death. | s1-probe-env |
| j | `runas` of a Zone.Identifier-tagged unsigned exe adds a security-warning or SmartScreen dialog beyond the UAC consent | pass SEE_MASK_NOZONECHECKS | s1-probe-wire; the operator run. Measured in s1-probe-wire: the launch of a ZoneId=3 copy returned ok (see the s1-probe-wire outcome); whether a dialog beyond UAC appeared is unmeasured, and the operator run (s5c, the MOTW row) records its text. |
| k | A mapped network or subst drive letter made in the unelevated shell is invisible to the elevated token of a split-token administrator (per logon session, no EnableLinkedConnections); the predicate `the letter is not globally defined` (`\\?\GLOBALROOT\GLOBAL??\X:`, `\\?\Global\X:`) says which letters; QueryDosDeviceW gives the target the cwd and trace path are rewritten with. Separately, an explicit-credential share (`net use /user:`) named by its UNC spelling authenticates as the elevated user | the parent denies every operand on a mapped or subst letter (ldSessionDrive) and every relative operand under such a cwd, with no rewrite | s1-probe-wire (the letters); s1-probe-o (the explicit-credential share); the operator run. Measured: the subst-letter half (s1-probe-wire outcome). Unmeasured: the mapped-network and EnableLinkedConnections halves (s1-probe-wire outcome) and the explicit-credential share, awaiting s1-probe-o (the explicit-credential share: run `pwsh -NoProfile -File bench\relaunch_spike.ps1 -Probe o` from the standard-user account, answering the share and credentials prompts) and the s5c operator run. Explicit-credential share, s1-probe-o 2026-12-02 (bin\bench\relaunch-o-32008.txt): the standard user connected `net use \\<nas>\<share> /user:corey` (exit 0, status OK in its session); in the elevated child (corey) that connection is absent from `net use` (only corey's own persistent H: mapping to the same share, status Unavailable, is listed), and the child's open of the UNC spelling succeeded, so the parent's explicit-credential connection does not cross and the child reaches the share in its own logon session. Which account the redirector used is not distinguished: the explicit credentials named the same account that approved the dialog, and the probe's account lookup named a function mpr.dll does not export (WNetGetUserNameW; the export is WNetGetUserW, fixed after the run). No product consequence beyond the row's: a UNC operand is opened by the child under the elevated account. |
| l | The `runas` child's parent pid (ProcessBasicInformation) is the caller's, and whether the child is in the caller's process group or job | the parent check compares the creation time and image only; the stop channel assumes nothing about the group; if the group is shared, s5b's event path is not isolated on the host and its proof is the container's event-only row | s1-probe-wire. Host observation (s5b, Actions run 46461794430, 2026-11-30, windows-2025, seam exe through the product launcher): `--break-after` reached both the parent and the child, the trace said `stop via=console`, so under ptyrun on the runner the child shares the break's delivery and the event path is not isolated there; its proof stays s4a's container row |
| m | ShellExecuteExW's lpParameters limit counted over the whole line with the quoted exe path: the length at which it fails, and with which code | deny at 32767 UTF-16 units with words | s1-probe-wire |
| n | With hwnd = GetConsoleWindow(), the consent prompt comes to the foreground under Windows Terminal and conhost | the notice of B2 keeps its flashing-button clause Pending operator run: `pwsh -NoProfile -File bench\relaunch_spike.ps1 -Probe env -Fact n` (once under Windows Terminal and once under conhost, e.g. `conhost.exe pwsh -NoProfile -File bench\relaunch_spike.ps1 -Probe env -Fact n`). | s1-probe-env (operator). Measured 2026-11-30 (build 26200.8457, PromptOnSecureDesktop=1, ConsentPromptBehaviorAdmin=5; bin\bench\relaunch-env-n-43524.txt and -39940.txt): two operator runs, one from a Windows Terminal tab and one under `conhost.exe`; in both the prompt came to the foreground without a click, for the hwnd = NULL control and for hwnd = GetConsoleWindow() alike (launch 1.9 to 2.8 s, exit 0). The first run (17:55, -43524) was the Windows Terminal tab and the second (17:56, -39940) was `conhost.exe`, by the operator's account: both files say `terminal=Windows Terminal` because the probe read WT_SESSION, which `conhost.exe` started from a tab inherits; the probe now reads the console window's class instead. With the secure desktop on, the foreground is the secure desktop's and the hwnd made no observed difference; PromptOnSecureDesktop=0 is not measured, so the flashing-button clause stays. |
| o | Over the shoulder: the elevated child of a standard user, approved with an administrator's credentials, opens the parent for PROCESS_DUP_HANDLE and SYNCHRONIZE once SeDebugPrivilege is enabled, and AttachConsole succeeds across the two users; whether OpenProcessToken on the parent is denied across accounts even with SeDebug (the product does not call it: the parent's SID crosses on the wire) | if the attach itself fails, the case is denied with words naming the step (the AttachFailure path) and D-over-the-shoulder is reopened | s1-probe-o (a local standard-user account). Measured 2026-12-02 (build 26200.8457, ConsentPromptBehaviorUser=3; bin\bench\relaunch-o-32008.txt), `pwsh -NoProfile -File C:\windd-probe\bench\relaunch_spike.ps1 -Probe o` started by `runas /user:winddstd` (a temporary local account in Users only) and approved with the administrator corey's credentials: the child ran as corey (elevation type full, elevated) and its parent as winddstd (elevation type default, not elevated), so the SID compare said `other`. Before SeDebugPrivilege, OpenProcess(DUP_HANDLE, QUERY_LIMITED, SYNCHRONIZE) on the parent was denied (error 5); the adjust succeeded and the same open then succeeded. OpenProcessToken on the parent was not denied. AttachConsole succeeded across the two users, and a DuplicateHandle of a parent file handle succeeded and its write was read back by the parent. D-over-the-shoulder holds as designed. |
| p | Administrator protection (build 26200): availability, TokenUser and TokenElevationType of the elevated child against the parent's, attach, the std-handle DuplicateHandle, the SeDebug open, the sudo state and the note text. Unmeasured: everything this RFC says about the feature is from its description | the note is neutral and the compare is `other` or `unknown`; if attach fails under it, that is recorded and the feature is named in the words | s1-probe-o; the operator run (not available on every host). Unmeasured: awaiting the s1-probe-o and s5c operator runs; the s1-probe-o part is to run `pwsh -NoProfile -File bench\relaunch_spike.ps1 -Probe o` from the standard-user account (recorded as not measured / not available on a host without the feature). s1-probe-o, 2026-12-02 (bin\bench\relaunch-o-32008.txt): not measured / not available: Administrator protection is off on the dev host (TypeOfAdminApprovalMode=1, and the operator's answer agrees). sudo.exe is present with its setting and policy absent, and windd's sudoStateOf read ssDisabled in the elevated child. The feature's rows stay unmeasured. |
| q | lpParameters arrive byte-exact through ShellExecuteExW, including `%1`, `%*`, `%TEMP%`, trailing backslashes, quoted arguments and non-ASCII text | tailAfterProgram or the header escapes what the probe shows is altered | s1-probe-wire |
| r | Close delivery order across the two processes under conhost, a Windows Terminal tab close and ClosePseudoConsole: whether the attached child gets CTRL_CLOSE, whether the unlock lands, whether any process outlives the other | the watcher and the close handler are both idempotent (B4); the vector records what is observed Pending operator run: `pwsh -NoProfile -File bench\relaunch_spike.ps1 -Probe env -Fact r` (pty and conhost, scripted; `-Vector wt` for the tab close). A non-elevated smoke control (`-Control`, not the r fact) showed the harness works: after fact w the child registers after the attach and then gets CTRL_CLOSE, its unlock lands within 0 ms, its close handler finishes 300 ms later, and parent and child are gone within about 0.4 s, for both ClosePseudoConsole and a WM_CLOSE to a conhost window. | s1-probe-env; t_console_close's relaunch vector. Measured for the elevated pair on 2026-11-30 (build 26200.8457, driver under Windows Terminal, the child elevated by runas, results bin\bench\relaunch-env-r-29116.txt): pty (ClosePseudoConsole): the child got CTRL_CLOSE at the fire tick, its unlock landed at once, its close handler finished 312 ms later, parent and child gone at +344 ms; conhost (WM_CLOSE): CTRL_CLOSE at the fire tick, unlock at once, handler done 313 ms later, child gone at +313 ms and parent at +375 ms. No process outlived the other by more than 62 ms. Windows Terminal tab close (`-Vector wt`, operator, 2026-11-30, bin\bench\relaunch-env-r-33928.txt): the child got CTRL_CLOSE 3437 ms into the wait (the tab close), its unlock landed at once, its close handler finished 313 ms later, child gone at +3750 ms and parent at +3812 ms. All three vectors agree: the attached elevated child gets CTRL_CLOSE, the unlock lands, and neither process outlives the other by more than 62 ms. |
| s | The inputs of `sessionOf` in the container and on the runner: GetConsoleMode on stdin and stderr, session id, WSF_VISIBLE, GetConsoleWindow | none needed for the container: the seam's `.limited.` marker fakes the token and the desktop legs as interactive and leaves the console legs real, and `.nodesk.` negates the desktop legs, so no container row depends on the answer; on the runner the same markers apply. Container half, measured 2026-11-29 (image ghcr.io/coreyleavitt/nim:2.2.10-windows) by `bench/relaunch_spike.ps1 -Container` (attachspike `--session-line` under tests/e2e/conpty.nim): GetConsoleMode true on stdin and on stderr, session id 1, WSF_VISIBLE false (the window station is not visible), GetConsoleWindow not NULL, so sessionOf gives seNoDesktop. A record only: no row depends on it. Runner half, measured 2026-11-30 (windows-2025, image win25-vs2026/20261123.321, Actions run 46439732973, head 6b31124) by `bench/relaunch_spike.ps1 -Runner`: in the host-gate shape (pwsh with redirected handles) stdin and stderr are not consoles, session id 2, WSF_VISIBLE true, GetConsoleWindow NULL, so sessionOf gives seNoConsole; under ptyrun stdin and stderr are consoles, session id 2, WSF_VISIBLE true, GetConsoleWindow not NULL, so seInteractive. A record only: s5b's rows do not depend on it | s1-probe-ct (container); s1-probe-runner (runner) |
| t | The elevated child of a split-token administrator reads a TokenUser SID string equal to its parent's | the compare says `other` and prints the note; the note is neutral | s1-probe-wire |
| u | With ConsentPromptBehaviorUser=0, ShellExecuteExW `runas` from a standard user fails, and with which code | the code takes the `other` words of launchFailureWords. Superseded by the measurement: the code is 1223, the declined code, so on 1223 the parent reads ConsentPromptBehaviorUser and its own TokenElevationType, and a standard user (elevation type default) under the value 0 gets words saying the elevation was refused by policy without a prompt, with 1223 beside them, and trace `outcome=policy-refused` (s1-probe-o follow-up) | s1-probe-o; the operator run. Unmeasured: awaiting the s1-probe-o and s5c operator runs; the s1-probe-o part is to run `pwsh -NoProfile -File bench\relaunch_spike.ps1 -Probe o` from the standard-user account (the script prints the `reg` commands that set and restore ConsentPromptBehaviorUser). Measured 2026-12-02 (build 26200.8457; bin\bench\relaunch-o-32008.txt), from the standard-user account winddstd: with the value set to 0 (it was 3, and was restored to 3), ShellExecuteExW `runas` failed with 1223 (ERROR_CANCELLED) after 6286 ms and no consent prompt appeared; the probe does not pass SEE_MASK_FLAG_NO_UI, so the shell showed its own error box, which the operator recalls as saying the system administrator denied the request. 1223 is one of launchFailureWords' four codes, so before the follow-up the product would have said the prompt was declined when none was shown. The s5c `uzero` row checks the new words end to end. |
| v | Whether a pending consent dialog times out by itself, after how long, and what ShellExecuteExW then returns | none needed: the parent's exit on Ctrl+C does not wait for the dialog (B4); the fact bounds how long an abandoned dialog stays up Measured 2026-11-30 (build 26200.8457, Windows Terminal, ConsentPromptBehaviorAdmin=5, PromptOnSecureDesktop=1): it does not time out within 20 minutes. `pwsh -NoProfile -File bench\relaunch_spike.ps1 -Probe env -Fact v` left a `runas` prompt unanswered from 23:59:44 to 00:19:44; ShellExecuteExW had not returned after 1200 s, and consent.exe was still running at the end (an earlier fact-i prompt likewise stayed up at least 10 minutes). So an abandoned dialog has no bound of its own: it stays up until answered, and only the B4 worker-thread launch (s4a) lets the parent end on Ctrl+C while it is up. | s1-probe-env |
| w | A CTRL_BREAK handler registered before FreeConsole and AttachConsole is still called after the console switch | the child registers it after AttachConsole and accepts the window Measured 2026-11-30 (build 26200, Windows Terminal host), `bench/relaunch_spike.ps1 -Probe env -Fact w`: the child and a holder process A each own a console (CREATE_NEW_CONSOLE); the child registers, FreeConsole, AttachConsole(A), then CTRL_BREAK or CTRL_C is generated (group 0) from the child itself and, separately, from the holder, on the new console. A handler registered BEFORE FreeConsole is NOT called after the switch: CTRL_BREAK and CTRL_C each ended the child with 0xC000013A (default handling), only the holder handler ran, in all 4 plain/ignore-with-handler Break runs and in plain Ctrl+C. `SetConsoleCtrlHandler(nil, TRUE)` set before the switch DOES survive: a CTRL_C after the switch left the child alive (exit 0, handler not called), self and holder delivery. A handler registered AFTER AttachConsole is called (CTRL_BREAK reached it, both deliveries). So: the first step of attachToParent keeps the ignore-Ctrl+C call before the switch and must register the CTRL_BREAK handler immediately AFTER AttachConsole succeeds (the pre-switch registration is dead weight and is dropped); a Break arriving between AttachConsole and the registration kills the child with 0xC000013A, which the parent already maps to ceKilled (B4). Moves s3c-child (step order) and s4a. | s1-probe-env |

Fact h (an unelevated GENERIC_READ open of a CD-ROM or DVD device succeeds)
is removed. It existed to carve a CD-ROM exception out of a predicate over
device kind; the source is now measured by one open-and-close (B1), so the
exception, the device-type table it needed and the fact are gone, and a
source that opens needs nothing whatever it is.

### s2 outcome (2026-11-28, Windows 11 26200, operator at the dialog)

The spike is a standalone exe, bench/attachspike.nim (built by
bench/build_attachspike.nim), not a `-d:winddSpike` build of windd: it makes
the same calls in the same order, and keeping it out of src/windd keeps the
product's rules rows unchanged. bench/relaunch_spike.ps1 is the medium-IL
parent (pwsh with a C# body), run from an unelevated shell, so no demotion
was needed. Each run's facts are logged by the child beside the exe.

| Fact | ConPTY (ptyrun) | conhost | Windows Terminal |
|---|---|---|---|
| a: attach, write, ReadConsoleW, width | pass (200) | pass (120) | pass (180) |
| b: Ctrl+C reaches the child (exit 4), parent survives and reads it | pass (ptyrun's GenerateConsoleCtrlEvent) | pass (a real keypress; the parent's handler also saw it and returned TRUE) | pass (keypress, as conhost) |
| c: hidden launch, waitable handle; a declined dialog | pass, no console flash | declined: FALSE, GetLastError 1223 | pass |
| d: a redirected stderr pulled by DuplicateHandle | pass: the child's stderr landed in the parent's file, its stdout on the console | not run (ConPTY covers the handle path) | not run |
| e: cwd and env | lpDirectory honoured; WINDD_TRACE not inherited | same | same |
| after AttachConsole, the child's std handles | stale: the spike reopened CONIN$ and CONOUT$ and SetStdHandle'd the console values; required of s3c-child | same | same |

Every fact holds under every host, so the evidence supports elevation-path.C.
Fact e settles that the child must take WINDD_TRACE (and the progress
interval) by value, as B5 specifies; the cwd arrives through lpDirectory, and
the child takes it by value regardless. The std handles the child holds right
after AttachConsole are stale; reopening CONIN$ and CONOUT$ and SetStdHandle
for each console stream is required, and B5 and s3c-child say so. A UAC prompt
raised by a process that is not the foreground window can come up only as a
flashing taskbar button (two runs waited unanswered that way); B2's stderr
line and fact n answer it.

### s1-probe-wire outcome (2026-11-29, Windows 11 build 26200.8457, Windows Terminal, operator at the dialog)

Host: EnableLUA=1, ConsentPromptBehaviorAdmin=5, ConsentPromptBehaviorUser=3,
PromptOnSecureDesktop=1, EnableLinkedConnections absent (not changed). Split-token
administrator. Run: `pwsh -NoProfile -File bench/relaunch_spike.ps1 -Probe wire`
(the child's `--probe-wire` mode in bench/attachspike.nim); each launch is a
`runas` with SW_HIDE.

| Fact | Measured |
|---|---|
| m | The whole line, quoted exe path included, launches at 32766 UTF-16 units and fails at 32767 and 32768: ShellExecuteExW returns FALSE with GetLastError 1223 (ERROR_CANCELLED) after 4.0 s and 4.8 s, not a distinct length code. The first 32768 try returned the same 1223 after 24.5 s, with a retry after 0.8 s; whether a consent dialog showed for the slow ones is not observable from the return (operator to confirm). s3a's ldTooLong threshold is a whole line over 32766 units, and the product must not read 1223 as a declined dialog when the line is at or over the limit: the parent checks the length first. |
| q | Byte-exact: the child's GetCommandLineW equals `"<exe>" <lpParameters>` unit for unit (32766 units), with `%1`, `%*`, `%TEMP%`, `"C:\a b\"`, a quoted argument with spaces and non-ASCII (U+00FC, CJK, a surrogate pair) arriving verbatim. tailAfterProgram needs no escaping. |
| l | The child's parent pid (NtQueryInformationProcess) equals the caller's. The child is in a job (IsProcessInJob true) and so is the caller; the caller's pid is in the child's job process list (220 processes: the terminal session's job, not one made for the pair). The group is shared with the whole terminal job, so s5b's host proof cannot assume isolation and s4a's stop channel must not rely on process-group delivery. |
| t | Child TokenUser SID equals the parent's (elevationtype=2 full, elevated=1): `same`, no note. |
| j | Launch B (a ZoneId=3 tagged copy, `--version`) returned ok, exit 0, 8.9 s including the consent approval. Whether a security-warning or SmartScreen dialog appeared beyond UAC: operator to confirm; the return does not prove it. |
| k (letters) | A subst drive in the unelevated shell (Z: -> a temp dir): QueryDosDeviceW gives `\??\C:\Users\...\attachspike-subst`; `\?\GLOBALROOT\GLOBAL??\Z:\` and `\?\Global\Z:\` both fail with 3 from the parent (C: opens, with target `\Device\HarddiskVolume3`), so the predicate says session-local. The elevated child sees no Z: (GetDriveType 1, open 3, QueryDosDevice error 2). The prefix substitution of s3a takes the `\??\` target. Mapped network half: not measured: no SMB disk share reachable without admin rights on this host (net view \localhost lists none) and the probe does not create shares. EnableLinkedConnections-on half: not measured (the value is absent and the probe does not change it). |

## Testing

- **Container.** t_elevation_hint (s1a-i: the two truth tables, needs,
  sessionOf, answerable), t_sudo_advice (s1a-ii: the sudoStateOf vectors, the
  advice, the denial and launch-failure words, the carriers), t_errors_render
  (the hint rule and the opOpen denial rendering), t_low2_win32 (s1b-i-a,
  s3c-decl: the token state, the standing, the new layouts), t_cli_install
  (s1b-0: the probe port; s1b-i-b: per-side admits and the deferred tracer;
  s1b-i-c: fake ElevationPorts through runCli; s3c-parent: a
  fail-if-called launcher over each pre-launch denial; s3c-child: the hidden
  entry through a fake attacher; s3e: other and unknown), t_operands (s1c-i,
  s3c-child), t_pty_std (s5a-i), t_relaunch_wire (s3a,
  pure, in pureTests: round trip, tailAfterProgram, childEnd, attachExit,
  parentEnd, launchable, crossedPath, the range asserts; s3e: userMatch),
  t_relaunch_cmdline (s3a: the header and path vectors through
  CommandLineToArgvW, over a new wide.nim line splitter), t_relaunch_wait
  (s3c-parent: the test launcher and the mirror, 1223, failed, crash and
  attach-code rows; s4a: the stop rows), tests/e2e/t_relaunch_self (s3c-seam,
  s4a and s3e: the seam exe relaunches itself under conpty.nim, with the
  std-source, notice, attach-failure, parent-check, 32767, WINDD_PROGRESS and
  `user=` rows, and the stop rows worded as a file copy can show them),
  t_console_close's relaunch vector (s4a), t_golden and t_golden_trace
  (elevated runs unchanged; the help golden: s1c-i, s6), t_golden's new
  Denied and notice goldens (s1b-i-c, s3c-parent), trace_parse vectors for
  `teElevate` and `teStop`. No vector passes non-ASCII text through ptyStart,
  which widens byte-wise (conpty.nim:125-126). rules.list rows for uac,
  sudoadvice, ambient and relaunchwire (pure set), ports, relaunch and attach
  (raises), and the init mutations for `Attached` and `Yielded`; there is no
  row for the watcher thread and none for getEnv (both are review). The rows
  this RFC adds, about 26, run against dev.ps1:60's fixed worker-seconds; the
  constant is re-measured in the slice that adds the most (s1b-i-c) and again
  if a later slice's sweep nears it. The seam markers live in faults.nim
  under -d:winddNobufSeam; `cancelRounds` is under -d:winddUnitHooks and is a
  unit-only hook, so the seam-build equivalence lint (0007 s2b) reads the
  seam markers and `cancelRounds` from two different defines.
- **Host, on the runner.** unelevated_errors.ps1 (s1b-ii's rewritten
  vectors and the policy-off row; from s1c-ii every demoted device copy
  passes `--no-elevate`; s4b's no-desktop vector, the one exception),
  device_relaunch_e2e.ps1 (s5b, a new script registered in host.yml, with
  the seam exe and the product launcher: fact f), device_guard_e2e.ps1 (s5b:
  the relaunched denial), fixture_selftest.ps1 (s5a-ii).
  bench/relaunch_spike.ps1 is under bench/, so it is not in host.yml's exact
  set; one dispatch step builds attachspike and runs its `-Runner` mode under
  ptyrun (s1-probe-runner, fact f). CI is dispatch-only: the host gate is
  red between s1b-i-c and s1b-ii, which land back to back.
- **Host, operator only.** The real UAC dialog from an unelevated shell
  (DoD 4) with the release exe, under conhost and Windows Terminal, with a
  MOTW-tagged copy: no CI runner can click it; bench/relaunch_operator.ps1
  (s5c) prints the table and appends the record under
  docs/rfc/0009-operator/. The over-the-shoulder arm with two real accounts
  has only this proof.
- **Bench.** None: DoD 5 is dropped (an attach costs nothing a copy of the
  same code in the same kind of process could show).

## Order

1. s2 (the spike; its outcome is above)
2. The probes, operator- or dispatch-gated and parallel to the product
   slices: s1-probe-wire, s1-probe-env, s1-probe-o, s1-probe-ct,
   s1-probe-runner (fact g is folded into s1a-ii)
3. s1a-i (the pure verdict; the first /tdd slice), s1a-ii (the pure texts),
   s1b-0 (the ports move, green), s1b-i-a (standing, green), s1b-i-b (admits
   and the deferred tracer, green), s1b-i-c (the first property producer),
   s1b-ii (host), s1c-i and s1c-ii (`--no-elevate`)
4. s5a-i (ptyStart's std handles), s3a (the wire; needs s1-probe-wire),
   s3b-i and s3b-sink (Ambient by value), s3c-decl, s3c-parent, s3c-child,
   s3c-seam (the end-to-end relaunch, the second producer)
5. s4a (the stop channel), s4b (the host no-desktop vector), s3e (over the
   shoulder)
6. s5a-ii (ptyrun), s5b (the host plumbing; needs s1-probe-runner)
7. s6 (words), then s5c (the operator run and the release checklist) last,
   so the record is for the final exe

Nothing is consumed before it is produced: each slice's Needs name only
slices earlier in this list.

Hot files: cli.nim (s1b-0, s1b-i-b, s1b-i-c, s3b-i, s3b-sink, s3c-parent,
s3c-child, s4a), elevation.nim (s1b-i-a, s1b-i-c), admit.nim (s1b-i-b),
ports.nim (s1b-0, s1b-i-c, s3c-parent), win32.nim and win32types.nim
(s1b-i-a, s3c-decl, s3e), trace.nim (s1b-i-c, s3c-parent, s3c-child, s4a),
tracewriter.nim (s3b-i), faults.nim and seam.nim (s3b-sink, s3c-seam),
operands.nim (s1c-i, s3c-parent), help.nim (s1c-i, s6), wide.nim (s3a),
relaunchwire.nim (s3a, s3e), relaunch.nim (s3c-parent, s4a, s3e), attach.nim
(s3c-child, s4a, s3e), interrupt.nim (s4a), holders.nim (s3e), windd.nim
(s3b-i), conpty.nim (s5a-i), tools/ptyrun.nim (s5a-ii), tools/container.ps1
(s3c-seam), rules.list (s1a-i, s1a-ii, s1b-0, s3a, s3c-parent, s3c-child,
s4a), unelevated_errors.ps1 (s1b-ii, s1c-ii, s4b), host.yml
(s1-probe-runner, s5b).

**Open note for RFC-0008 (edit 0008 later; this RFC changes only itself).**
0008 s3's `isPrivileged()` as the process-row contract is wrong after this
RFC. The contract delta is: `standing` (token, session and whether stdin is
a console), `sudoState`, `sourceOpens` (a device open, under files/device),
`launch`, and the attach half (attach.nim); `Elevated = proc(): bool` stays
for `list` and the inventory. 0008 s3 splits `elevationHintFor` in
elevation.nim, which 0009 s1b-i-a and s1b-i-c edit, so **0009 s1b-i-a to
s1b-i-c (elevation.nim) land before 0008 s3; s4a edits interrupt.nim
wherever it then lives**. The sudo texts sit behind 0008's `words`
capability; uac.nim, sudoadvice.nim, relaunchwire.nim and ambient.nim are
core; relaunch.nim, attach.nim and ports.nim move with the adapter. A note
for RFC-0006: through the relaunch a `-` source reads the parent's stdin
handle (s3c-seam has one t_relaunch_self row with stdin from a file, and
nothing more is claimed); guard.nim's `answerable` refuses a device target
with neither `--yes` nor a console stdin before the launch, with the words an
elevated run gives, which RFC-0006 may relax when it decides piped
confirmation.

## Out of scope

Signing windd.exe; an installer or a Program Files layout; a COM server of
any kind unless the fork is reopened for A or D; a pipe or handle broker
unless it is reopened for B or D; running the holder walk unelevated; a
`--elevate` operand with values, or any operand or environment switch that
forces a relaunch; changing what an elevated run prints; Windows 10's and
Server's lack of sudo for Windows (the words are the fallback there; the
relaunch is expected to work on both and is not claimed, no host of either
having been measured); elevation for `list` (it stays unelevated and says
`unread`); a gsudo hint (Microsoft's own docs point to it, and a later text
slice may add `winget install gerardog.gsudo` to the Windows 10 words).
