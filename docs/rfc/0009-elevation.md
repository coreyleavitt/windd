+++
type       = "rfc"
id         = "0009"
title      = "RFC-0009 — Elevation: fail fast with the command that works, then obtain the token once and keep the user's console"
state      = "draft"
profile    = "rfc-flow@6"
wiring     = "unproven"
review     = "unreviewed"
size       = "m"
value      = "high"
blocked_by = ["0002"]

[[slice]]
id    = "s2"
title = "Spike, host: a hidden `runas` relaunch of windd attaches to the parent's console, reads the token, prints progress, takes Ctrl+C, and pulls the parent's redirected handles"
state = "pending"
gate  = "bench/relaunch_spike.ps1"
body  = "Settled facts a to e before relaunch.nim was written. The spike is a standalone exe, bench/attachspike.nim, built by bench/build_attachspike.nim (its container gate compiles it, answers --version and refuses a bad command line); it is not a `-d:winddSpike` build of windd, so the product's rules rows are unchanged. It does what s3b's child does: FreeConsole, AttachConsole(pid), for each handle value that is not 0 OpenProcess(PROCESS_DUP_HANDLE) on the parent and DuplicateHandle the value into itself and SetStdHandle; for a 0 value (a console handle, which cannot cross processes) it reopens CONIN$ or CONOUT$ and SetStdHandle's that, because after AttachConsole the std handles were stale; then it prints a line to stdout and stderr, reads one line with ReadConsoleW, prints GetConsoleScreenBufferInfo's width, ticks in 200 ms steps, installs a console control handler that exits 4, and logs its cwd and the value of WINDD_TRACE beside the exe. The parent is bench/relaunch_spike.ps1 (pwsh with a C# body), run from an unelevated shell, so it needs no Demote.psm1: it starts the child with ShellExecuteExW `runas`, SW_HIDE, SEE_MASK_NOCLOSEPROCESS|SEE_MASK_NOASYNC, its own pid and its std handle values (0 for a console handle), lpDirectory set to a chosen cwd, holds a handler that returns TRUE for Ctrl+C, waits on hProcess and prints the child's code and logged facts. It is an operator script, because the dialog is. Vectors, under conhost, Windows Terminal and ptyrun's ConPTY: the child's lines appear in the parent's console; a typed line reaches the child; the width is the console's; Ctrl+C reaches the child (exit 4) and the parent survives its wait and reads the code; with stderr redirected to a file the child's stderr lands in that file and its stdout reaches the console; a declined dialog gives FALSE with 1223; the child's cwd is lpDirectory and WINDD_TRACE is or is not inherited. The outcome is in \"s2 outcome\" below, including that the std handles were stale after AttachConsole and that reopening CONIN$ and CONOUT$ and SetStdHandle'ing them is required of s3b's child. Needs: none. Gate: bench/relaunch_spike.ps1."

[[slice]]
id    = "s1-probe"
title = "Probe, dev host and operator: the facts the relaunch leans on that no spike has measured: `runas` without a desktop, a Zone.Identifier-tagged exe, the child's parent and job, the parameter limit, consent focus, lpParameters byte-exactness, close delivery across the two processes, the same-user compare"
state = "pending"
gate  = "bench/relaunch_spike.ps1"
body  = "Small, no product code. bench/relaunch_spike.ps1 (s2's parent) gains a `-Probe` mode; bench/attachspike.nim gains the log lines the probes need. Facts, each naming what it moves: i (`runas` from an OpenSSH session and from a non-interactive scheduled task: what ShellExecuteExW returns and whether any dialog or desktop exists; by ssh into the dev host and `schtasks`; the product's pre-check makes it independent of the answer, so this records it and tells s4b whether a schtasks wrapper can drive the no-desktop vector); j (MOTW: a copy of attachspike.exe tagged with a Zone.Identifier stream, ZoneId=3, started by `runas`: whether a security-warning or SmartScreen dialog is added; if so s3b-ii passes SEE_MASK_NOZONECHECKS); l (the child logs its own parent pid from NtQueryInformationProcess ProcessBasicInformation, which must be the caller's, so appinfo parents the `runas` child to the caller, and whether it is in the caller's process group or job via IsProcessInJob; moves the parent check in attachToParent and s4a's stop channel); m (lpParameters at the 32767 UTF-16 unit limit, counted over the whole line with the quoted exe path: the length at which ShellExecuteExW fails and with which code; fixes the denial threshold in s3a); n (hwnd = GetConsoleWindow() in SHELLEXECUTEINFOW: whether the consent prompt comes to the foreground under Windows Terminal and conhost or stays a flashing button; operator); q (lpParameters arrive byte-exact through ShellExecuteExW: a probe line holding `%1`, `%*`, `%TEMP%`, a trailing backslash before a closing quote, a quoted argument with spaces and non-ASCII text; the child logs GetCommandLineW and the parent compares; it fixes whether tailAfterProgram needs any escaping before s3a's vectors are written); r (close delivery order across the two processes: closing the console window under conhost, closing a Windows Terminal tab, and ClosePseudoConsole, with the attached elevated child mid-copy: whether the attached child gets CTRL_CLOSE_EVENT, whether the unlock lands, whether any process outlives the other; fixes s4a's t_console_close relaunch vector); t (same user: the elevated child of a split-token administrator reads a TokenUser equal to its parent's, so the compare says `same` and prints no note). Every operator table records EnableLUA, ConsentPromptBehaviorAdmin, ConsentPromptBehaviorUser and PromptOnSecureDesktop beside the OS build and the terminal. Results go in the facts table. Needs: s2. Runs: dev host and operator. For s3b-ii and s4a. Gate: bench/relaunch_spike.ps1 -Probe."

[[slice]]
id    = "s1-probe-o"
title = "Probe, standard-user account: over the shoulder, and Administrator protection"
state = "pending"
gate  = "bench/relaunch_spike.ps1"
body  = "Operator, from a local standard-user account, with the dev host's administrator credentials for the dialog. o: the child enables SeDebugPrivilege, opens its parent for PROCESS_DUP_HANDLE and SYNCHRONIZE, attaches, and reads the parent's SID by OpenProcessToken; OpenProcessToken on another user's process may be denied even with SeDebugPrivilege enabled, so the probe records whether it is, which step fails, and what the child can still read (the compare is then `unknown`, never a failed attach). p: Administrator protection on build 26200 (whether the feature is available and how it is enabled, as the dev host offers it): the elevated child's TokenUser and TokenElevationType against the parent's (the feature runs every elevation as a system-managed shadow administrator with a different SID, so the compare says `other` for a user approving their own prompt), whether attach, the std-handle DuplicateHandle and the SeDebug open work, what sudoStateOf sees (the HKLM value and the exe), and the exact note text that results. Where the host does not offer the feature, fact p is recorded as not measured and the DoD 4 row as not available. Results go in the facts table. Needs: s2. Runs: a standard-user account and operator. For s3e. Gate: bench/relaunch_spike.ps1 -Probe."

[[slice]]
id    = "s1-probe-ci"
title = "Probe, runner and container: `runas` on the UAC-off runner, and the session and window-station facts of the container and the runner"
state = "pending"
gate  = "bench/relaunch_spike.ps1"
body  = "f: `runas` on the windows-2025 runner, elevated with UAC off: a host.yml workflow_dispatch step runs bench/relaunch_spike.ps1's `-Runner` mode, which accepts an elevated shell, uses its own marker, and asserts the child starts with no dialog and attaches; one dispatch, CI being dispatch-only; the script is under bench/, so host.yml gains a step and no exact-set entry. s (session facts): for a process in the Windows container under ConPTY, and for the runner's host-gate scripts (pwsh with redirected handles), the inputs of `sessionOf`: whether there is a console, GetConsoleMode on stdin and stderr, ProcessIdToSessionId, whether GetProcessWindowStation has WSF_VISIBLE, whether GetConsoleWindow is NULL; and which `Session` each lands in, because s3b-ii's container gate and s5b depend on the seam's `Standing` being what the real one would be. The container half is one run of attachspike.exe's session log line through dev.ps1. Results go in the facts table. Needs: s2. Runs: the runner (one dispatch) and the container. For s3b-ii and s5b. Gate: bench/relaunch_spike.ps1 -Runner."

[[slice]]
id    = "s1a"
title = "Pure verdict and texts: elevate.nim (Standing, Session, DeviceNeed, ElevatePolicy, Origin, Denied, ElevationVerdict, elevation()), SudoState, sudoStateOf, sudoAdvice, the denial and launch-failure words, and the deny and decline carriers"
state = "pending"
gate  = "tests/unit/t_elevation_hint.nim"
body  = "Container only; no I/O; no other slice needed. Fact g (the sudo registry state) is folded in here and has no probe slice: sudo's own source (microsoft/sudo helpers.rs `get_allowed_mode`, read for c8) settles it, because the Policies value `HKLM\\SOFTWARE\\Policies\\Microsoft\\Windows\\Sudo\\Enabled` is a cap, not an override (the mode is the minimum of the setting and the policy, each clamped to 3; a policy of 0 is disabled by policy; an absent setting is disabled; an absent policy is 3; any other read failure of the policy is disabled by policy), and the dev host holds both keys with no `Enabled` value under either, so a registry probe would add nothing; the vectors are the source's own cases. New module src/windd/elevate.nim (pure, classified here): `TokenState = enum tkElevated, tkLimited, tkUnknown`; `Session = enum seInteractive, seNoConsole, seNoDesktop` with `func sessionOf(hasConsole, stdinCon, stderrCon: bool; sessionId: uint32; winstaVisible: bool): Session` (no console, or neither stdin nor stderr a console: seNoConsole; else session 0 or a window station that is not visible: seNoDesktop; else seInteractive); `Standing = object token: TokenState; session: Session`; `DeviceNeed = enum dnNone, dnNeeds`; `ElevatePolicy = enum epAsk, epRefuse`; `Origin = enum orUser, orRelaunched`; `Denied = enum dnySwitch, dnyNoConsole, dnyNoDesktop, dnyNoAnswer, dnyRelaunched`; `ElevationVerdict` an object variant `evProceed | evRelaunch | evDenied(about: Role, why: Denied)`; `func elevation(src, dst: DeviceNeed; at: Standing; policy: ElevatePolicy; origin: Origin; canAnswer: bool): ElevationVerdict` per section B1's truth table. dnDeniedAtProbe is dropped: no output depends on the difference between a need and a denied probe, which the admit result carries (s1b-i). Texts: `SudoState = enum ssAbsent, ssDisabled, ssPolicyOff, ssNewWindow, ssInputClosed, ssInline`; `RegRead = rrAbsent | rrValue(v: uint32) | rrFailed`; `sudoStateOf(exePresent: bool; policy, setting: RegRead): SudoState`; `sudoAdvice(s: SudoState; invocation: string): seq[string]` (the lines of section B7; `remedy` is renamed because errors.nim's allocFailure has a parameter of that name); `denialWords(why: Denied): string`; `launchFailureWords(code: uint32): string` (1223, 1260, 225, 8235 and other, section B6); the carriers `func deniedError(about: Role; why: Denied; s: SudoState; invocation: string): WinddError` and `func declinedError(about: Role; code: uint32; s: SudoState; invocation: string): WinddError`, both op opOpen with an oOwn cause or Win32 1223, so errors.exitCode gives 2 with no new arm; elevate.nim returns the error and cli wraps it into a Setback, because setback.nim imports stop, which imports win32, and a pure module may not import it. errors.nim gains only the rendering rule for a multi-line `WinddError.hint` (its doc comment, held by t_errors_render); `elevationHint` stays for `list` and the goldens that hold it (section B7). Tests: tests/unit/t_elevation_hint.nim gains the truth table over every combination of src need, dst need, token, session, policy, origin and canAnswer; sessionOf over each branch, including the `2>NUL` and `<NUL` shapes (a console, stdin and stderr both not consoles: seNoConsole) and session 0; the sudoStateOf vectors named above; sudoAdvice over every SudoState with a pasteable invocation, one holding `&`, `|`, `^` or a double quote, and one invoked as `.\\windd.exe`; denialWords for every Denied; launchFailureWords; both carriers' exit class (2) and words; tests/unit/t_errors_render.nim the hint rule and one vector for the opOpen rendering of a denial (`opening target disk:2: needs administrator rights; ...`). rules.list: elevate.nim in the pure set (poison, tags, effect, strict) and a raises row; t_elevation_hint stays in `pureTests`. Needs: none. Runs: container. Gate: tests/unit/t_elevation_hint.nim."

[[slice]]
id    = "s1b-0"
title = "Refactor under green: the run's ports and parameters move to ports.nim and one `Run` value"
state = "pending"
gate  = "tests/unit/t_cli_install.nim"
body  = "No behaviour change. `RunPorts` and `realPorts` (devicewrite.nim ~163 and ~238) move into a new src/windd/ports.nim, so the device session never imports relaunch types; `DevicePorts` stays in devicewrite.nim. runCli's loose parameters (`installStop`, `budget`, `ports`; cli.nim:427-429) fold into one `Run` value in cli.nim (`installStop` becomes a `RunPorts` port), which later gains `origin` (s1b-i) and `ambient` (s3b-i). tests/unit/t_cli_install.nim and tests/support/runcopy.nim, the callers, pass a `Run`. rules.list: ports.nim is classified here (a raises row; Windows I/O). Every golden is byte-identical: t_golden and t_golden_trace run in this slice and name that. Needs: none. Runs: container. Gate: tests/unit/t_cli_install.nim, with t_golden and t_golden_trace unchanged."

[[slice]]
id    = "s1b-i"
title = "Fail fast, wired in the container: Standing and sudo state from the host, the per-side admit result, the held tracer, the verdict in cli.runCopy, the denial with the command that works"
state = "pending"
gate  = "tests/unit/t_cli_install.nim"
body  = "The first producer of the load-bearing property: an unelevated device run ends before any open, listing or prompt with the command that works. src/windd/elevation.nim: the token query becomes `processTokenState(): TokenState` (a failed query is tkUnknown, which proceeds as today), a `standing()` over it and the session predicates (GetConsoleMode on stdin and stderr, as output.nim:56, :69 and :106 do, never GetFileType: NUL is a character device; ProcessIdToSessionId; GetUserObjectInformationW on GetProcessWindowStation with UOI_FLAGS and WSF_VISIBLE), `sudoState()` (RegGetValueW reads of the setting and the policy value in win32system's pattern, plus GetFileAttributesW on %SystemRoot%\\System32\\sudo.exe, into sudoStateOf), and `need`: a device target is dnNeeds when the token is tkLimited; a device source, when tkLimited, is measured by one GENERIC_READ open-and-close through the device open plan (openplan.devicePlan, openplan.nim:158) and error 5 is dnNeeds, any other result dnNone. The `Elevated = proc(): bool` seam and `DevicePorts.elevated` (devicewrite.nim:161, used at :414) retire in favour of the `standing` port, with one bool adapter, `elevatedOf(s: Standing): bool` (tkUnknown is true, as today), where the list and inventory consumers need a bool: win32inventory.nim's describeDisk (:111), diskNumbersFromSetup (:176), mapRefused (:325), enumerateVolumes (:343), volumesOn (:399) and enumerate (:422), elevation.nim's elevationHintFor, hintedOnDevice and withWriteHint, and their callers cli.nim:321, listdisks.nim:20 and devicewrite.nim:222 and :414; the tests that pass an `Elevated` proc (t_inventory_fallback, t_elevation_hint and any the slice's grep finds) pass a `Standing` port instead. src/windd/ports.nim: `ElevationPorts = object standing: proc(): Standing; need: proc(role: Role; spec: OpenSpec; probed: Probed): DeviceNeed; sudo: proc(): SudoState; launch: Launcher` (launch is nil until s3b-ii; a nil launcher makes cli pass epRefuse, whose denial words, `elevation is turned off for this run`, are true both for the switch and for a build with no relaunch yet). src/windd/tracewriter.nim: `newTracer(path, held = true)` buffers events as values and writes nothing; `release()` writes them and opens the file (the writer is already lazy, tracewriter.nim:95-104), `drop()` discards. src/windd/cli.nim: admitOperands returns, per side, an admit result: admitted(probed) or denied-on-a-device-spelling (a probe that failed with access denied where elevationHintApplies holds, errors.nim:208; today an admit failure returned at cli.nim:132 and :136, with tracedProbe, cli.nim:72, emitting only on success); a denied source does not end admission: the target is still probed and admitted, and conv=excl on a device is decided from isDeviceEndpoint(spec) when the target probe was denied; both outcomes are values, nothing is reported or emitted. runCopy computes the verdict after both admits: a side needs when it is a device and the `need` port says so, or its probe was denied on a device spelling; `canAnswer` is `--yes` or stdin a console; the reasons are Denied; origin is orUser until s3b-ii derives it. The tracer is created held at the top and released on evProceed and evDenied (a denial's trace is the probe lines of the sides that were admitted, none for a denied probe) and dropped on evRelaunch. A denial is wrapped into a Setback at the report layer, and `withAdvice(e, at, sudo, invocation)` substitutes sudoAdvice for errors.nim's bare `elevationHint` in the late backstop's hint; the sudo port is asked only on that path. `Ambient.invocation` (s3b-i) is, until then, the raw GetCommandLineW text. Goldens: no existing error golden moves (error-nt-access-denied-device.txt, list-unclipped.txt and list-wide.txt render values built with the constant, golden_vectors.nim:193 and :331, and do not pass the cli report layer); new goldens are added, one per Denied (error-denied-switch.txt and the others). Tests: t_cli_install gains rows through runCli with fake ElevationPorts: tkLimited with a need is denied with exit 2 and the Denied words; tkUnknown and tkElevated proceed; a denied source still probes the target; conv=excl on a device, an absent source and a nul source are refused first and never reach the verdict; the sudo port is not called on proceed; the held tracer is released on a denial and holds the probe lines of the admitted sides only. Modules of real change: elevation.nim, ports.nim, tracewriter.nim, cli.nim (plus the consumers' signatures). Needs: s1a, s1b-0. Runs: container. Gate: tests/unit/t_cli_install.nim, with t_golden and t_golden_trace."

[[slice]]
id    = "s1b-ii"
title = "Fail fast, on the host: the demoted vectors take the verdict"
state = "pending"
gate  = "tests/host/unelevated_errors.ps1"
body  = "tests/host/Demote.psm1 gains an env parameter so WINDD_TRACE reaches a demoted run. tests/host/unelevated_errors.ps1: the `$hint` constant (line 44) is replaced by the oracle's strings (`administrator rights` and the sudo advice computed from the same registry values as the host's oracle, the minimum of the setting and the Policies value); the vectors that assert `opening source` or `opening target`, `(error 5)` and the old hint are rewritten to the verdict (exit 2, the deny words and the remedy, no `(error 5)`): lines 86-90 (the `disk:N` and `\\\\.\\PhysicalDriveN` source block), lines 138-141 (the volume source block: vol:X, `\\\\.\\X:`, `\\\\?\\Volume{GUID}`) and lines 178-181 (the volume target block); the `$hint` negatives at lines 98 and 149 (the elevated runs) and 209 (the S-denied file, which stays an `opening source` error 5 with no advice, because a file is not a device) re-point to the new advice words; the S-denied file block's other vectors (205-208) are unchanged; the header's mutation record (lines 14-27) is rewritten. New vectors: a demoted `if=<file> of=disk:N` (exit 2, no disk block, one `probe` line for the file source, no `open`, stderr naming the host's sudo advice), and a volume source whose probe is denied (exit 2 with the same words as the disk spelling, no `probe` line for the denied side), so `vol:X` and `disk:N` on one VHD behave alike. Until s1c, a demoted run is denied with `elevation is turned off for this run`, which the vectors do not assert (they assert `administrator rights` and the advice). Needs: s1b-i. Runs: elevated host (and the runner). Gate: tests/host/unelevated_errors.ps1."

[[slice]]
id    = "s1c"
title = "`--no-elevate`: the switch, the synopsis, the goldens, and the switch on every existing demoted copy"
state = "pending"
gate  = "tests/unit/t_golden.nim"
body  = "A small slice before the relaunch so that the relaunch slices move no help text and no operand table. src/windd/operands.nim: `--no-elevate` is a Switch (never takes a value) whose switchRows entry has a usage token (`[--no-elevate]`, like `--yes`), and CopyOperands carries `elevate: ElevatePolicy` (epAsk by default, epRefuse with the switch). src/windd/help.nim: one line under the device section, `--no-elevate  never ask for elevation: an unelevated device run is denied with the command that works`. The synopsis is built from switchRows (operands.nim:341, :352), so the goldens that print it move: help.txt and the 20 refusal-operands goldens that begin `usage: windd` (21 files, listed by `grep -l '^usage: windd' tests/golden`; had the usage token been empty, operands.nim:344 would skip it and only help.txt would move). The slice regenerates them and says so. The demoted-copy vectors: tests/host/unelevated_errors.ps1's Invoke-Demoted copies at lines 82, 133, 173, 199 and 210 pass `--no-elevate` now, so no later slice raises a dialog from the host gate (ci_probe.ps1:71 and list_e2e.ps1:171 and :176 demote `whoami` and `list`, which never reach the verdict). tests/unit/t_operands.nim gains the switch rows (accepted, no value, last wins; completions via t_completions); t_cli_install a row that the switch gives epRefuse and the `dnySwitch` words. The rules.list rows for operands.nim and help.nim are unchanged. Needs: s1b-ii. Runs: container; unelevated_errors.ps1 on the host. Gate: tests/unit/t_golden.nim."

[[slice]]
id    = "s3a"
title = "The wire, pure: relaunchwire.nim, ambient.nim, and a line splitter in wide.nim, with path and quoting vectors read back through CommandLineToArgvW"
state = "pending"
gate  = "tests/unit/t_relaunch_wire.nim"
body  = "New module src/windd/relaunchwire.nim (pure, classified here: the pure rules.list set plus a raises row; renamed from relaunchwire.nim): `Relaunch` (parent: pid and creation time; std: per stream a `StdSource` variant `sdConsole | sdAbsent | sdParent(value: ParentHandle)` with `ParentHandle` a distinct uint; the stop handle value; the ambient), `func header(r: Relaunch): string` (the one `--elevated=<fields>` argument and the two quoted path arguments, cwd and trace path), `func entry(args: seq[string]): Result[Entry, UsageError]` with `Entry = enUser(args) | enElevated(relaunch, userArgs)` (the one parse: a malformed hidden line is a usage error, never a Defect; the user's arguments are positional after the header, so `--` or `--elevated` as a user argument is no special case), `func tailAfterProgram(commandLine: string): string` (the raw GetCommandLineW text after the program token, byte for byte), `func childEnd(raw: uint32): ChildEnd` (ceExited(class) derived from the ExitClass enum, ceKilled for 0xC000013A, ceNotAttached(step), ceNoResult for any other code), `AttachStep`, and `func attachExit(f: AttachFailure): uint32`, the inverse of childEnd for attach failures: `0xE000_0000 or (step shl 16) or (err and 0xFFFF)`, a customer-bit code that avoids 0xE06D7363 and 0xE0434352 (the C++ and CLR exception codes), with a compile-time assert that no ExitClass code (RFC-0004's 5 included) and no 0xC000013A falls in the range. New module src/windd/ambient.nim (a leaf, no Win32 import): `Ambient = object cwd, tracePath, invocation: string; progressInterval: Option[uint32]`, its pure constructor, and the one proc that reads the two environment variables; a rules.list poison row (getenv) holds every other src module off getEnv, so the three reads that exist today (tracewriter.nim:87, cli.nim:173, faults.nim:67) all go through it from s3b-i. The wire carries cwd, trace path and progress interval; `invocation` is derived, never crossed. Paths: the user's operands are never rewritten (the tail stays byte-exact); only the cwd and the trace path are absolutised. A path-bearing operand is held in one table in operands.nim (`if=` and `of=` today; RFC-0005 and RFC-0006 will add more) that s3b-ii reads. The one quoting rule left is for the two paths (the trailing-backslash hazard). The budget: the joined line, the quoted exe path, a space, the header and the tail, must fit 32767 UTF-16 units (fact m); over it, a WinddError (exit 2) with words. src/windd/wide.nim gains `argsFromLine(line: string): Result[seq[string], ArgsFailure]`, which splits a given line with CommandLineToArgvW (argsFromArgv, wide.nim:75, takes an ArgvPtr, and commandLineArgs, :94, reads only the process's own line, so a test has no way in today). Tests: tests/unit/t_relaunch_wire.nim (renamed from t_relaunch_args; pure, in pureTests: round trip of every field including an absent trace path and progress interval; user arguments that are `--`, `--elevated`, empty, spaced, quoted; tailAfterProgram over a plain line, a quoted program with trailing text (`\"a b\"c`), an unterminated quote, leading whitespace, tabs and an empty line; childEnd over 0..6, the attach range, 0xC000013A, 259 and 0xC0000005; attachExit round-tripped through childEnd for every step; the over-length denial; the compile-time range assert) and one non-pure container test, tests/unit/t_relaunch_cmdline.nim, that feeds every header and path vector through argsFromLine and compares, which is the proof that the quoting is the reader's. rules.list rows and the pureTests entry for relaunchwire and ambient. Needs: s1-probe (fact m, and fact q for the tail). Runs: container. Gates: tests/unit/t_relaunch_wire.nim and tests/unit/t_relaunch_cmdline.nim."

[[slice]]
id    = "s3b-i"
title = "Ambient by value: through runCli, the tracer, the progress meter, the seam and the dispatch, with no behaviour change"
state = "pending"
gate  = "tests/unit/t_golden.nim"
body  = "`Run` gains `ambient`. src/windd/cli.nim: `runMain(args)` replaces the isMainModule dispatch's call into runCli, so there is one place that reads the environment (ambient.nim) and one `case entry(args)` (windd.nim keeps its try/except shell and exit-code mapping and calls runMain); in this slice entry is always enUser. The tracer is `newTracer(ambient.tracePath)`, the progress meter takes `ambient.progressInterval` (cli.nim:173), and faults.nim's WINDD_TRACE read (faults.nim:59-70, `appendToTrace`) goes: seam.nim's four procs (fileHooks, decorate, allocatorFor, newQueue) gain a `TraceSink` parameter that cli builds once from the Ambient (a sink that opens, appends and closes per line through tracewriter.openTrace, as appendToTrace does), and faults.nim passes it to `faultTrace`. `Ambient.invocation` is the raw GetCommandLineW text here. rules.list: the getenv poison row from s3a is enforced. Every golden is byte-identical: t_golden and t_golden_trace run in this slice and name that. Needs: s3a, s1b-0. Runs: container. Gate: tests/unit/t_golden.nim, with t_golden_trace byte-identical."

[[slice]]
id    = "s3b-ii"
title = "The relaunch, thin and end to end: relaunch.nim (parent half), attach.nim (child half), the hidden entry, the evRelaunch arm, the `elevate` trace event, proved in the container by the seam exe relaunching itself"
state = "pending"
gate  = "tests/e2e/t_relaunch_self.nim"
body  = "The elevated property producer, through the real binary, using the existing handler (both processes get Ctrl+C natively; the parent waits; s4a adds the stop channel). src/windd/relaunch.nim, the parent half (a raises row; Windows I/O): `proc relaunch(r: Relaunch; y: sink Yielded; launch: Launcher): ChildEnd`. It captures the std handles and their sources (sdConsole is GetConsoleMode succeeding, as output.nim does, never GetFileType: NUL is a character device), the parent's creation time by GetProcessTimes, the cwd (a UNC cwd carries the relative operands; a cwd on a mapped or subst drive crosses as its UNC or final path) and the absolutised trace path; prints the pre-launch notice (neutral: `windd: needs administrator rights; approve the elevation prompt`, to stderr when stderr is a console, else to CONOUT$ when stdin is a console, else not at all); calls ShellExecuteExW `runas` through the `Launcher` seam with hwnd = GetConsoleWindow(), SW_HIDE, SEE_MASK_NOCLOSEPROCESS|SEE_MASK_NOASYNC|SEE_MASK_FLAG_NO_UI (and SEE_MASK_NOZONECHECKS if fact j says so), CoInitializeEx first (ole32, resolved on this path only); treats a NULL hProcess on TRUE as a setup failure; waits; childEnd. The parent half writes `elevate outcome=declined|failed code=N` on the declined and failed paths and `elevate verdict=denied why=...` on evDenied, through the held tracer. The launcher must not be called, and no click is spent, for: conv=excl on a device, an absent source, a nul source, a joined line over the limit, a drive-relative operand (`D:img`) and an operand on a per-session drive (mapped network, subst), the last two denied in the parent with words naming the UNC spelling, before the launch (a UNC operand authenticates as the elevated user, so the credentials of an explicit `net use /user:` do not cross: fact k). src/windd/attach.nim, the child half: `attachToParent(r): Result[Attached, AttachFailure]` (`Attached {.requiresInit.}`; section B5): ignore Ctrl+C with SetConsoleCtrlHandler(nil, TRUE) before AttachConsole; open the parent with PROCESS_DUP_HANDLE, QUERY_LIMITED_INFORMATION and SYNCHRONIZE into an Owned; the parent pid is the child's own parent pid and the creation time matches; the image is compared by file identity (QueryFullProcessImageNameW on the parent, win32.nim:209, then win32handle.queryIdentity, win32handle.nim:160); a redirected stderr is pulled before FreeConsole; AttachConsole; CONIN$ and CONOUT$ are reopened and SetStdHandle'd for each sdConsole stream; DuplicateHandle for each sdParent value; SetCurrentDirectoryW. It reuses holders.nim's enableDebugPrivilege (:157), which this slice exports. win32.nim and win32types.nim gain importc for what does not exist yet: FreeConsole, AttachConsole, SetStdHandle, SetCurrentDirectoryW, ShellExecuteExW (shell32, which win32.nim:336 already loads; SHELLEXECUTEINFOW layout assert), GetProcessTimes, GetExitCodeProcess, GetConsoleWindow, GetProcessWindowStation (s1b-i uses it first), GetUserObjectInformationW, ProcessIdToSessionId, NtQueryInformationProcess (ntdll), CoInitializeEx (ole32), GetDriveTypeW and QueryDosDeviceW (the per-session-drive check), and, for s3e, the TokenUser class constant, EqualSid, LookupAccountSidW and ConvertSidToStringSidW. Already declared: OpenProcess, DuplicateHandle, OpenProcessToken, GetTokenInformation (TokenElevationClass only), GetConsoleMode, GetFileAttributesW, RegGetValueW, QueryFullProcessImageNameW, GetCurrentDirectoryW, GetCommandLineW, WaitForSingleObject, SetConsoleCtrlHandler. CreateProcessW for the seam is declared in the seam's own module, not win32.nim. The priority class does not cross `runas` and is not carried. src/windd/cli.nim: the evRelaunch arm opens no tracer and no queue (the held tracer is dropped; newQueue and the waker move below the verdict) and returns the parent's code; `Origin` is derived from `Option[Attached]` (present iff relaunched), so the hidden entry is always orRelaunched and the verdict denies recursion with dnyRelaunched; runMain's `case entry(args)` sends enElevated through an `Attacher` seam, then runs the user's arguments with `Ambient.invocation` set to the image name and the user's tail, never the hidden header. src/windd/trace.nim (TraceEventKind, trace.nim:38) gains `teElevate`, rendered `elevate via=relaunch parent=<pid> user=same|other|unknown` (the child's first line; `user=` is `same` or `unknown` until s3e), `elevate outcome=declined|failed code=N` and `elevate verdict=denied why=<name>`; tests/support/trace_parse.nim and trace_vectors.nim gain the vectors. The seam: the marker lives in faults.nim under -d:winddNobufSeam (not winddUnitHooks; cancelRounds is the unit-only hook). A marker riding a FILE operand's name (`.limited.` for the standing, `.needs.` for a side's need, `.nodesk.` and `.nocons.` for the sessions) answers the `standing` and `need` ports, and only when the entry is enUser: the hidden entry is always built with the real ports, so the marker cannot reach the child, and a file copy relaunches in the container. The container launcher is CreateProcessW with hidden-console handling, bInheritHandles=FALSE, a scrubbed environment block and a different lpCurrentDirectory, so the cwd and the trace path arrive only through the wire, never by inheritance. The seam exe (bin\\seam\\windd.exe) is built by tools/container.ps1:98 after the `build` command exits at :90, so `dev.ps1 build` does not produce it today: this slice makes it produce it, and tests/host/WinddBuild.psm1 (:58-65, which checks ptyrun beside the exe) checks bin\\seam\\windd.exe too. Container gate: tests/e2e/t_relaunch_self.nim, under tests/e2e/conpty.nim, runs a file copy through the relaunch and asserts: the copy lands byte-exact; a typed line reaches the child; redirected stderr lands in its file; an sdParent stdin (from a file) and stdout (to a file) and an sdAbsent stream cross (the RFC-0006 `-` source note in Order: nothing more is claimed); `2>NUL` and `<NUL` land in seNoConsole and so in the denial, not a relaunch; the cwd and trace path arrive and the first trace line is `elevate via=relaunch parent=<pid> user=same`, with no stderr note; the pre-launch notice appears once on a console and is absent from a redirected stderr file; a forced attach failure gives exit 2 with the parent's words; one 32767-unit row; the exit code mirrors. t_cli_install gains the hidden-entry rows through a fake attacher (a hidden entry with other operands or without its fields is usage; the hidden entry never calls the launcher, even with a tkLimited port). rules.list: relaunch.nim and attach.nim raises rows; the `Attached` and `Yielded` requiresInit mutations as for Clearance. If the parent half and the child half outgrow one slice, split attach.nim and its e2e arm from relaunch.nim, keeping the e2e in the first. Needs: s3a, s3b-i, s1b-i, s1-probe-ci. Runs: container. Gate: tests/e2e/t_relaunch_self.nim."

[[slice]]
id    = "s4a"
title = "The stop channel and the failure paths: raiseStop, driveStop, watchStops, yieldStop, the event, parent death, ceKilled, the attach-failure translation"
state = "pending"
gate  = "tests/unit/t_relaunch_wait.nim"
body  = "src/windd/interrupt.nim is factored (section B4): `raiseStop(kind)` (idempotent: the kind, the flag and the event) and `driveStop(bound)` (the cancel and wake rounds until `finished`, interrupt.nim:136-153); `handleCtrl` (interrupt.nim:102) keeps the `handling` second-press override (:116) and calls both; a child-only `watchStops(sources)` runs one dedicated watcher thread, created with the stop sources and held by the 0007 handler-thread rule (a rules.list row), that on any signal calls raiseStop(skInterrupt) and driveStop(none) without touching `handling`, which makes `never a second press` structural. The sources are the duplicated parent stop event and the parent process handle (SYNCHRONIZE). Registration is after installStop and initInterrupt (cli.nim:458; initInterrupt resets the state, interrupt.nim:184-193), with a synchronous zero-timeout check first so a latched press is honoured. The parent's stop event is interrupt.nim's existing manual-reset stopEvent (:48), given an accessor; a press before the yield sets it. `yieldStop(): Result[Yielded, Stopped]` flips the mode and re-checks the flag; a stop means no launch, exit 4. The waiter branch is tested before `handling`. A stop beats a decline or a failed launch (exit 4). installInterruptFor's order (interrupt.nim:207-208 clears the ignore, then registers) becomes register, then clear, so no window exists in which Ctrl+C takes the default; the child ignores Ctrl+C (attach.nim, s3b-ii) before AttachConsole and relies on this order. childEnd's `ceKilled` arm: when the parent's stop is set and the code is 0xC000013A (the child's second press, ended by the default handler), the parent exits with the same status, as a direct run does, without the `without a result` words. The attach-failure code (attachExit) translates to exit 2 with `the elevated run could not attach (step, error N)`. Tests: tests/unit/t_relaunch_wait.nim with a test Launcher (it starts the test exe in a `--elevated`-shaped child that exits with a chosen code, never starts, or is killed): the mirrored code; a code outside the table and a crash status (exit 2, `the elevated run ended without a result (code N)`); ceKilled with and without the stop set; an attach code; a launcher that reports 1223 and one that fails (declinedError, exit 2, the trace's `elevate outcome=` line); launchFailureWords wired for 1260, 225 and 8235; a stop beating a decline; the waiter handler returns TRUE for CTRL_C and CTRL_BREAK and FALSE for CTRL_CLOSE; the event never trips the hard-kill override; the parent handle signalling raises the ordinary stop. Under conpty, in tests/e2e and not tests/unit: an event-only stop vector (the child at the prompt, only the event, exits 4); a kill-the-parent-mid-copy vector asserting flush then unlock; a latched-press-during-delayed-launch vector (the test launcher delays; a press during the wait; exit 4 and no lock); and tests/e2e/t_console_close.nim gains a relaunch vector (parent death racing the child's own close is safe because the watcher leaves `handling` alone), with fact r as its oracle. `--elevated` is excluded from completions and any did-you-mean (t_completions). Needs: s3b-ii, s1-probe (facts l and r). Runs: container. Gate: tests/unit/t_relaunch_wait.nim."

[[slice]]
id    = "s4b"
title = "The failure paths on the host: the no-desktop vector and the demoted rows"
state = "pending"
gate  = "tests/host/unelevated_errors.ps1"
body  = "tests/host/unelevated_errors.ps1: the no-desktop denial is a vector, a demoted run started non-interactively through a `schtasks` wrapper (fact i), taking the dnyNoDesktop words and exit 2; if fact i says a scheduled task cannot be driven that way, the vector is an operator row in s5c and this slice says so. No demoted vector runs a relaunch unattended, because a demoted run on the runner has no dialog to click; the script states that none expects one. The launch-failure words (1260, 225, 8235) are not host vectors: they cannot be provoked on the runner, so they are the container's, through launchFailureWords and the fake launcher (s4a). Needs: s4a, s1-probe (fact i). Runs: elevated host (and the runner). Gate: tests/host/unelevated_errors.ps1."

[[slice]]
id    = "s3e"
title = "Over the shoulder: SeDebug, the three-state SID compare, the note, the bounded name lookup, the `user=` field"
state = "pending"
gate  = "tests/e2e/t_relaunch_self.nim"
body  = "src/windd/attach.nim: SeDebugPrivilege is enabled (holders.enableDebugPrivilege) before the parent open; the SID compare is three-state (`same`, `other`, `unknown`) and never fails the attach: OpenProcessToken on another user's process may be denied even with SeDebug (fact o), and that is `unknown`. `Attached` carries the compare. A pure `otherUserNote(name: string): string` (`windd: running as <name>; files it creates belong to that account`, neutral, because Administrator protection runs every elevation as a system-managed shadow administrator with a different SID, fact p) is printed once when the compare says `other` and not when it says `same` or `unknown`; the first trace line carries `user=same|other|unknown`. LookupAccountSidW can block on a domain controller: it runs in a region with a bounded wait (a worker thread, the stop checked, a fixed bound) and falls back to the SID string (ConvertSidToStringSidW). The AttachFailure words name the SeDebug step when it is the step that failed. When the compare says `other` the trace path must be absolute (it always is, s3a) and is shown in the dialog's details (section D). Tests: otherUserNote's unit row (a name, and the SID-string fallback); t_relaunch_self's same-user arm asserts `user=same` and no note. The `other` arm has no automated proof: it is the operator row of s5c, and this slice says so plainly. Needs: s3b-ii, s1-probe-o. Runs: container; operator for the `other` arm. Gate: tests/e2e/t_relaunch_self.nim (same-user arm)."

[[slice]]
id    = "s5a"
title = "Driver: ptyrun `--ctrl-c-on TEXT`, and ptyStart's std handles"
state = "pending"
gate  = "tests/host/fixture_selftest.ps1"
body  = "tools/ptyrun.nim gains `--ctrl-c-on TEXT`, which sends Ctrl+C when TEXT appears in the child's output, so a press can land at the prompt and at a mid-copy marker without a timer. tests/e2e/conpty.nim's ptyStart hard-codes the child's std handles to INVALID_HANDLE_VALUE with STARTF_USESTDHANDLES (conpty.nim:120-124), so a redirected-stderr row cannot be built; ptyStart is extended to take optional std handles for the child (the alternative, a `cmd /c ... 2>file` wrapper, is not chosen: it puts cmd.exe between the test and the process whose handles are the subject). No ptyrun unit test exists, so the gate is tests/host/fixture_selftest.ps1, which gains a row each: the press arrives after the text and not before; a child started with a redirected stderr writes to the file and not the console. Needs: none (nothing from s3b-ii). Runs: elevated host (and the runner). Gate: tests/host/fixture_selftest.ps1."

[[slice]]
id    = "s5b"
title = "The plumbing on the host: a windd write through the relaunch with the seam exe, byte-exact, the token typed, Ctrl+C taken in the pty console"
state = "pending"
gate  = "tests/host/device_relaunch_e2e.ps1"
body  = "A new script, tests/host/device_relaunch_e2e.ps1, registered in .github/workflows/host.yml (the script list at :76-95, with a marker `DEVICE-RELAUNCH-E2E: PASS`): host.yml runs every script with no arguments (:123-125), so a `-ViaRelaunch` mode on device_write_e2e.ps1 would never run. The step arithmetic is 19 scripts x 300 s = 95 minutes inside a 100 minute step limit (host.yml:57-74); one more script is 20 x 300 s = 100 minutes, so the step limit is raised (to 105) and the job's (165 now) with it, and the comment is rewritten. On the elevated runner the seam exe uses the PRODUCT ShellExecuteExW launcher (only the token and the need are faked, by the marker), so the SHELLEXECUTEINFOW fill, the masks, the hwnd and the success arm run in CI when fact f holds; the declined (1223) mapping and the NULL-hProcess arm remain the fake launcher's (s4a) and the operator's. The script needs bin\\seam\\windd.exe: Assert-WinddBuild (tests/host/WinddBuild.psm1) and `dev.ps1 build` produce and check it (s3b-ii). Rows: the image written to the fixture VHD through ptyrun, the same byte-exact readback as s11; the same trace order (`xfer` < every `lock` < `dismount` < `flush` < `update` < every `unlock`) in the file the child wrote; the token typed into ptyrun's console and read by the child; a device source, `if=disk:N of=file`, through the relaunch; Ctrl+C at the prompt (`--ctrl-c-on`; the native path: both processes get the press and the child's handler runs) exits 4 with no `lock` line and the parent's code 4; Ctrl+C mid-copy by `--ctrl-c-after` (native path) and by `--break-after` (ptyrun sends CTRL_BREAK to the child's process group only, conpty.nim:243-262, which reaches the parent alone and so exercises the event path), each labelled, each exit 4 with a clean trace tail; `--yes` with stderr redirected to a file (ptyStart's std handles, s5a) leaving the `locked and dismounted` line and the summary in it; and the elevated vectors of the existing scripts unchanged. tests/host/device_guard_e2e.ps1 gains one row: a system-disk spelling through the relaunch is denied by the child's guard with exit 1 and no `open role=dst`, mirrored by the parent. CI covers the plumbing; it does not cover the integrity crossing or the consent dialog, which the operator run covers. If fact f fails, these vectors become operator rows and the slice says so. Needs: s4a, s5a, s1-probe-ci. Runs: elevated runner. Gate: tests/host/device_relaunch_e2e.ps1."

[[slice]]
id    = "s5c"
title = "The operator run, as a script, and the release checklist"
state = "pending"
gate  = "bench/relaunch_operator.ps1"
body  = "bench/relaunch_operator.ps1 (runner: corey) refuses an exe that is not the release build at the given sha (the version string and Assert-WinddBuild) and refuses an elevated shell, walks the DoD 4 rows prompting the operator, and writes bench/results/relaunch-operator-<sha>-<host>.md keyed by sha, exe SHA-256, OS build, terminal and the UAC values (EnableLUA, ConsentPromptBehaviorAdmin and User, PromptOnSecureDesktop). Rows: conhost; Windows Terminal; a MOTW-tagged copy (fact j); consent foreground (fact n); the extra dialog, if any (fact j); the token typed in the same console; byte-exact readback; Ctrl+C at the prompt and mid-copy; declined; stderr redirected; the mapped-drive denial (fact k, with an explicit-credential share); over the shoulder with `user=other` and the note (fact o); Administrator protection, where the host offers it (fact p); the no-desktop denial if s4b made it an operator row; closing the window mid-copy (fact r: the flush, the unlock, no orphan); and the sudo advice for each `sudo config` mode run through the release exe with `--no-elevate` (for inline, the printed line is executed and a byte-exact write is required). docs/release-checklist.md is created here: the files whose change invalidates the operator record (relaunch.nim, attach.nim, relaunchwire.nim, interrupt.nim, windd.nim, cli.nim's dispatch, the win32 declarations, output.nim's std handles) and the antivirus item of section D; DoD 7 points at that file. Needs: s5b, s3e. Runs: operator. Gate: bench/relaunch_operator.ps1."

[[slice]]
id    = "s6"
title = "Words and docs: the exit-table line, the help Notes for the denied cases and the second press, and this RFC's facts recorded"
state = "pending"
gate  = "tests/unit/t_golden.nim"
body  = "help.nim: the exit-2 doc line gains `an elevation the user declined or that could not start, or a run denied for want of administrator rights`; the Notes gain the denied cases (`no console`, `no desktop`, `no way to answer the confirmation`: the run cannot be approved, so it is denied with the command that works rather than raise a dialog nobody sees) and say that a second Ctrl+C through a relaunch ends the elevated child at once and the parent exits with the same status, as a direct run does. The help golden regenerates a second time and the slice says so. The hidden mode stays out of help, completions and any did-you-mean; it is spelled in this RFC and in relaunchwire.nim's doc comment. docs: this RFC's facts table records the probes' outcomes; docs/rfc/0009-elevation.handoff.md (the owner creates it) carries the UAC dialog text for the unsigned exe and the MOTW copy, the sudo-state oracle unelevated_errors.ps1 uses, and the operator run's table. Needs: s5c. Runs: container. Gate: tests/unit/t_golden.nim."

[[decision]]
id       = "D-elevation-path"
title    = "An unelevated device run relaunches windd elevated through runas, hidden, and the child attaches to the user's console (elevation-path.C)"
resolves = ["elevation-path"]
state    = "accepted"
body     = "Corey, 2026-11-28, after the s2 spike (8b1f367). Facts a to e held under ConPTY, conhost and Windows Terminal: the hidden runas child FreeConsoles, AttachConsoles to the medium-IL parent, reads a line, writes, reports the width, takes a real Ctrl+C (exit 4) while the parent's TRUE-returning handler survives to read the code, pulls a redirected stderr by DuplicateHandle, and a declined dialog returns 1223. WINDD_TRACE is not inherited through runas, so the env facts cross by value (section B5). B (the handle broker) is not needed; the relaunch slices (s3a to s6) proceed as sliced above."

[[item]]
id       = "elevation-path"
title    = "How does an unelevated windd get an elevated token for a device run: a registered COM elevation-moniker server, a self-relaunch that attaches to the parent's console, a self-relaunched handle broker over a pipe, or the moniker as the broker's transport?"
question = "Windows fixes a token at process creation, so the elevated work happens in a second process. The baseline (s1) tells the user which command to run. Beyond it: A registers windd.exe in HKLM as an out-of-process COM server and binds `Elevation:Administrator!new:{CLSID}`; B relaunches windd.exe elevated through ShellExecuteEx `runas` in a hidden `--broker` mode that opens and locks the device, re-runs the guard, and DuplicateHandles the write handle into the unelevated parent, which keeps the console and does the copy; C relaunches the same way but the elevated child attaches to the parent's console (FreeConsole, AttachConsole), pulls the parent's redirected std handles, and runs the whole device session itself, which is how sudo for Windows's inline mode and gsudo's attached mode work; D is A's launch with B's pipe and handle passing. Which one, and what must be true for it?"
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
title = "COM elevation moniker: windd.exe registers itself in HKLM (`/RegServer`, offered from s1's message) as a LocalServer32 with Elevation\\Enabled=1, LocalizedString and an AppID AccessPermission; the unelevated run binds `Elevation:Administrator!new:{CLSID}` and drives the elevated server over COM"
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
text  = "The host test tree already has what s2 and s5 need: Demote.psm1 produces a non-elevated token and runs a process under it from an elevated shell (linked token, SAFER or a local user), ci_probe selects the strategy, ptyrun drives a ConPTY console, and the windows-2025 runner is an administrator with no split token and UAC off, so a `runas` from an elevated parent there starts the child with no dialog."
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
text  = "sudo for Windows ships in Windows 11 24H2 and later (Pro, Enterprise, Education, IoT Enterprise), is off by default, is enabled in Settings or with `sudo config --enable <mode>` from an elevated prompt, is not available on Windows Server, publishes no standalone binary, and stores its state in `HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Sudo\\Enabled` (0 disabled, 1 new window, 2 input closed, 3 inline; a Policies key overrides). The default and recommended mode is `forceNewWindow`; the docs say inline lets `an unelevated process ... send input to the elevated process within the same console window or get information from the output`, and point users wanting more to gsudo. windd's confirmation needs inline (input closed cannot type the token; a new window closes with the run and takes the summary with it), so s1's hint reads the mode and says what to change."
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
text  = "Mapped drives are per logon session: a drive mapped by a standard user is not present in the administrator's logon session, so an operand on it must be named by its UNC spelling, and the parent denies it with words saying so; the cwd crosses as its UNC or final path."
basis = "inferred"

+++

# RFC-0009 — Elevation: fail fast with the command that works, then obtain the token once and keep the user's console

**Depends on:** RFC-0002 (complete: the guard, the confirmation, the write
session, the lock adapter and the holder walk are what the elevated process
runs; `blocked_by` carries `0002` for the record). **Blocks:** nothing named.
RFC-0008 moves elevation.nim and interrupt.nim under `platform/windows` (0008
s3); **0009 s1a and s1b land before 0008 s3**, and this RFC's new modules land
flat and are classified as 0008 section E says, so that move stays a `git mv`.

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
anything is opened, listed or asked, through one pure verdict,
`elevation(src, dst, at, policy, origin, canAnswer)`, and a denial ends with
the command that works: `sudo windd ...` when the host has sudo for Windows
in inline mode, the one-line change when it has sudo in another mode or
disabled, the elevated-prompt words on Windows 10 and Server. **Then the
relaunch (elevation-path = C, D-elevation-path, after the s2 spike).** When
the verdict is relaunch (an unelevated token, a device that needs
administrator rights, an interactive session that can answer the
confirmation, no `--no-elevate`), the parent starts windd.exe again through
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

RFC-0002 is complete (`blocked_by` carries it for the record). The first
slices are leaves: three probe slices (s1-probe, s1-probe-o, s1-probe-ci;
fact g is folded into s1a), s1a (one new pure module), s1b-0 (the ports move,
a refactor under green), s1b-i (elevation.nim, ports.nim, tracewriter.nim and
cli.nim), s1b-ii (two host files), s1c (operands.nim and help.nim). The
relaunch (s3a, s3b-i, s3b-ii, s4a) edits cli.nim, windd.nim, interrupt.nim
and win32.nim, which no other RFC is editing. RFC-0008 moves elevation.nim and
interrupt.nim under `platform/windows` (0008 s3): **0009 s1a and s1b land
before 0008 s3**, so the move is a `git mv` of files this RFC has already
changed; the new modules land flat and are classified as 0008 section E says
(elevate.nim, relaunchwire.nim and ambient.nim pure and core; relaunch.nim,
attach.nim and ports.nim Windows modules). The changes 0008 needs to absorb
are listed under Order.

## Load-bearing property

**A run that will need administrator rights finds out after both operands
are admitted and before it opens, lists or asks anything, and the user's next
keystroke is never wasted: where the session cannot approve or answer (no
console, no visible desktop, no way to answer the confirmation,
`--no-elevate`) the run ends there with the command that would succeed;
where it can, the run obtains the rights there, once, and continues in the
user's own console with the confirmation, the progress, the trace and Ctrl+C
unchanged.** An elevated run is unchanged, byte for byte.

| Rule | Slice | Enforced by | Red when removed |
|---|---|---|---|
| An unelevated device run makes no call past the probes and the source access check before it is denied or relaunches: no `open role=src`, no inventory, no prompt in the parent | s1b-i, s3b-ii | `elevation()` evaluated in cli.runCopy after both admits; admitOperands returns per-side admit results and the held tracer buffers the probe events; the queue and the waker open below the verdict | unelevated_errors.ps1 (demoted vectors: stderr, exit 2, `probe` lines for the admitted sides, no `open`); t_elevation_hint (the truth table); t_cli_install |
| One verdict decides: proceed, relaunch or denied with a reason, from one pure function of need, standing, policy, origin and whether the run can answer; an unknown token proceeds as today | s1a | `elevation()` and its `ElevationVerdict` in elevate.nim (the pure rules.list set); `tkUnknown` is a row of the truth table | t_elevation_hint (every combination); t_compile_rules (elevate.nim's rows) |
| A denial knowable in the parent never spends a UAC click: conv=excl on a device, an absent source, a nul source, an over-length line, a drive-relative operand and an operand on a per-session drive end before the launch | s1b-i, s3b-ii | the verdict runs after both admits; the path checks run before `launch` | t_relaunch_self and t_relaunch_wait (a launcher that fails the test if called, over each denial) |
| The denial names a command that works for the host's sudo state, and every elevation failure speaks with the same text | s1a, s1b-i | `sudoStateOf` over the registry values and the exe; `sudoAdvice` in elevate.nim is the one text, substituted at the cli report layer by `withAdvice` | unelevated_errors.ps1 (the stderr vector against the same registry oracle); t_elevation_hint (texts); t_errors_render |
| At most one relaunch per run: recursion is unrepresentable | s3b-ii | `Origin` is derived from `Option[Attached]`, present iff relaunched, and `elevation()` maps orRelaunched with a need to `dnyRelaunched`; `Attached {.requiresInit.}` | t_elevation_hint (the origin rows); t_cli_install (a hidden entry with a tkLimited port never calls the launcher); t_compile_rules (the init mutation) |
| A relaunch happens only where the dialog can be seen and the confirmation answered | s1a, s3b-ii | `Standing.session` from `sessionOf`: a console (GetConsoleMode on stdin or stderr), and a visible window station in a non-zero session; a device target needs `--yes` or a console stdin (`canAnswer`) | t_elevation_hint (the session and canAnswer rows); unelevated_errors.ps1 (the no-desktop vector, s4b) |
| An elevated run never relaunches and prints the same bytes | s3b-ii | `tkElevated` is evProceed first in the verdict; the goldens | t_golden, t_golden_trace, device_write_e2e.ps1's elevated vectors |
| The child is the same windd on the same command: the user's arguments are the bytes the parent received, the ambient facts cross by value, the guard, the prompt, the session and the trace are the existing code | s3a, s3b-ii | `header`/`entry`/`tailAfterProgram` round-trip; `Ambient` read once at entry and a poison row on getEnv elsewhere; `runMain` runs the user's arguments after `attachToParent` | t_relaunch_wire and t_relaunch_cmdline (round trip, `--` and `--elevated` as user arguments, paths through CommandLineToArgvW); t_relaunch_self (byte-exact copy, cwd, trace path) |
| The console is the user's: the child attaches to the parent's console, reopens CONIN$ and CONOUT$, pulls the parent's redirected std handles, and the parent prints nothing after the launch except the translation of a result-less end | s3b-ii | FreeConsole, AttachConsole(pid), CONIN$/CONOUT$ and SetStdHandle, DuplicateHandle by value; the parent's post-launch path is a wait, `childEnd` and an exit | bench/relaunch_spike.ps1 (fact a); t_relaunch_self; device_relaunch_e2e.ps1 (the token typed, stderr to a file) |
| A stop is the child's to finish and never a second press: the parent's waiter handler returns TRUE for CTRL_C and CTRL_BREAK and sets the stop event; the child's one watcher thread raises the ordinary stop on the event or on the parent's death and never touches the second-press state | s4a | `raiseStop` and `driveStop` factored from `handleCtrl`; `watchStops`; `Yielded {.requiresInit.}` minted by `yieldStop()`; the waiter branch tested before `handling` | t_relaunch_wait; t_relaunch_self and t_console_close (event-only stop, parent death, close); t_compile_rules (the requiresInit mutation and the watcher thread's row); device_relaunch_e2e.ps1 (Ctrl+C at the prompt and mid-copy exit 4 in both) |
| One dialog per run; a declined dialog, a failed launch and a result-less end are exit 2 with words, not a new exit-code arm | s1a, s3b-ii, s4a | `deniedError` and `declinedError` are WinddError with op opOpen, wrapped into a Setback by cli; `childEnd` translates; errors.exitCode is unchanged | t_relaunch_wait (a launcher that reports 1223, one that fails, a crash status) |
| The hidden entry runs only what its header says and attaches only to its own parent: the parent pid is the child's own parent pid, the creation time matches, the image is the same file | s3a, s3b-ii | `entry` fails any other shape; `attachToParent` checks the pid, the creation time and file identity | t_relaunch_wire; t_cli_install (usage rows through a fake attacher) |
| A relaunch approved under another account runs and says so once: one neutral stderr note naming the account, `user=other` in the first trace line; a same-user relaunch prints no note | s3e | `attachToParent` enables SeDebugPrivilege before the parent open and compares TokenUser SIDs three ways into `Attached` | t_relaunch_self (same user: no note, `user=same`); the operator run (DoD 4, over the shoulder: the only proof of `other`) |

Test/CI only: the `Launcher` seam and the elevation ports' fakes. The seam exe
(`-d:winddNobufSeam`) answers `standing` and `need` from a marker in a file
operand's name, and only when the entry is enUser; the hidden entry is always
built with real ports. There is no switch that forces a relaunch, force being a
port and not an operand. Everything else is code on the path that ships.

The slice that produces the property first is **s1b-i**, in its fail-fast
form. **s3b-ii** produces it in the relaunched form, through the real binary,
in the container. s2 was the spike that decided between C and B.

## Definition of done

From a worktree at the certified sha:

1. unelevated_errors.ps1's demoted vectors show: a device run denied after the
   probes with exit 2, a trace with one or two `probe` lines as appropriate (a
   denied volume probe emits none) and no `open`, and stderr matching the
   host's sudo state (the same registry values as the oracle); `if=<file>
   of=disk:N` denied likewise with no disk block; the volume vectors
   rewritten (s1b-ii), so `vol:X` and `disk:N` on one VHD behave alike.
2. t_elevation_hint, t_relaunch_wire, t_relaunch_cmdline, t_relaunch_wait and
   t_cli_install green in the container; t_relaunch_self green under conpty
   (the seam exe relaunches itself: byte-exact copy, typed line, redirected
   stderr, std sources, cwd, trace path, mirrored exit code); t_console_close's
   relaunch vector and the stop vectors green; `dev.ps1 rules` green with rows
   for elevate.nim, ambient.nim, relaunchwire.nim, ports.nim, relaunch.nim and
   attach.nim.
3. device_relaunch_e2e.ps1 green on the elevated runner with the seam exe
   through the product ShellExecuteExW launcher (the SHELLEXECUTEINFOW fill,
   masks, hwnd and the success arm; only the token and the need are faked):
   byte-exact readback, the 0002 trace order, the token typed in the pty
   console and read by the child, a device source, Ctrl+C at the prompt and
   mid-copy by both the native path and the event path, stderr redirected to
   a file carries the child's lines; device_guard_e2e.ps1's relaunched
   system-disk denial. These cover the plumbing; they do not cover the
   integrity crossing or the consent dialog.
4. **The operator run** (s5c, bench/relaunch_operator.ps1, runner corey). The
   RELEASE exe, from an unelevated shell, against a fixture VHD, with the
   record keyed by sha, exe SHA-256, OS build, terminal and UAC values. Rows:
   conhost; Windows Terminal; a MOTW-tagged copy (fact j): one dialog (its
   title, publisher line and details text recorded, and whether the details
   still show the operands after the header); consent foreground (fact n);
   the token typed in the same console; byte-exact readback; Ctrl+C at the
   prompt and mid-copy (exit 4, a clean trace tail); a declined dialog (exit 2
   with the words); stderr redirected to a file; a path on a mapped drive
   (exit 2, the words naming the UNC spelling; fact k, including an
   explicit-credential share); over the shoulder, a standard user's shell
   approved with an administrator's credentials (fact o): the copy lands
   byte-exact, the stderr note names the account, the trace line says
   `user=other`; Administrator protection where the host offers it (fact p);
   closing the window mid-copy (fact r); and the sudo advice for each `sudo
   config` mode run through the release exe with `--no-elevate` (for inline,
   the printed line is executed and a byte-exact write is required). The
   claim is the hosts measured (Windows 11 build 26200, client; conhost and
   Windows Terminal); ConEmu, the VS Code terminal, a legacy conhost and
   Windows 10 and Server are not claimed unless the run adds them. The
   operator run covers what CI cannot, the IL crossing and consent; CI
   covers the plumbing; neither stands in for the other.
5. Dropped: a `bench/checks.ps1` run through the relaunch. checks.ps1 cannot
   target a device and would measure the parent, and the copy is the same
   code in the same kind of process as an elevated run, so there is nothing
   for it to compare.
6. t_golden and t_golden_trace byte-identical for every elevated run; the
   help golden moved in s1c (21 files) and in s6, and each slice says so.
7. docs/release-checklist.md (created in s5c) lists the files whose change
   invalidates the operator record and carries the antivirus item of
   section D.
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
  console or no desktop, a run that cannot answer the confirmation, a
  hidden-mode child that is not elevated, and (as a late backstop in the cli
  report layer) the failed open.
- **One pure verdict, and it returns its reason.** `elevation()` in
  elevate.nim is the only place that decides proceed, relaunch or denied; an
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
  `Relaunch` header and the child holds them as an `Ambient`; the user's
  arguments are the bytes the parent received. Only the cwd and the trace
  path are absolutised or rewritten; an operand the child could not resolve
  the same way (drive-relative, or on a per-logon-session drive) is denied in
  the parent. No environment is written, and nothing `runas` inherits is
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
- No relaunch from a session that cannot show the dialog or answer the
  confirmation.
- No rewrite of a user operand, and no `getEnv` outside ambient.nim.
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
and D alike; s1's `sudo` hint is zero prompts of windd's own and one of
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

**B1 — The verdict.** One pure module, elevate.nim, decides.

- `TokenState = enum tkElevated, tkLimited, tkUnknown`: the token query
  returns this, not a bool. `tkUnknown` (the query failed) proceeds as today;
  that is a row of the truth table.
- `Session = enum seInteractive, seNoConsole, seNoDesktop`, from the pure
  `sessionOf(hasConsole, stdinCon, stderrCon: bool; sessionId: uint32;
  winstaVisible: bool)`; `Standing = object token: TokenState; session:
  Session`. The two together are what the host answers (the `standing` port);
  the verdict never calls the host.
- `ElevatePolicy = enum epAsk, epRefuse`: `epRefuse` is `--no-elevate`, and
  it is an operand's, nothing else's. `Origin = enum orUser, orRelaunched` is
  where the run came from; it is derived in cli from `Option[Attached]`
  (present iff the run is a relaunched child), so it is evidence and not a
  flag a caller passes.
- `DeviceNeed = enum dnNone, dnNeeds`, one per side. A device **target**
  always needs administrator rights: the guard needs the inventory, which an
  unelevated token cannot read. A device **source** is measured, not
  predicted: when the token is `tkLimited`, one GENERIC_READ open-and-close
  through the device open plan is the access check and error 5 is `dnNeeds`;
  a source that opens unelevated (a CD-ROM, a readable volume) is `dnNone`.
  This deletes fact h and its CD-ROM exception: no device-type table decides.
  A probe that failed with access denied on a device spelling
  (elevationHintApplies, errors.nim:208; the s20 volume vectors, where a
  Mount-DiskImage volume denies the probe itself) is not a failure of the run
  but an admit outcome (B8); that side needs, so `vol:X` and `disk:N` on one
  VHD behave alike. `dnDeniedAtProbe` is gone: no output depends on the
  difference.
- `Denied = enum dnySwitch, dnyNoConsole, dnyNoDesktop, dnyNoAnswer,
  dnyRelaunched`; `ElevationVerdict` is an object variant `evProceed |
  evRelaunch | evDenied(about: Role, why: Denied)`; `func elevation(src, dst:
  DeviceNeed; at: Standing; policy: ElevatePolicy; origin: Origin; canAnswer:
  bool): ElevationVerdict`. `canAnswer` is `--yes` or stdin a console: a
  device target without either would be denied by the child after the click
  (output.nim readAnswer returns none for a non-console stdin, output.nim:95
  and :106, and guard.nim:438 turns that into `wNoTerminal`), so the parent
  denies it first (`dnyNoAnswer`). RFC-0006 may relax this when it decides a
  piped confirmation.

The truth table. A side "needs" when it is `dnNeeds`; `about` is rDst when
the target needs, else rSrc. Rows are tried in order:

| # | at.token | a side needs | origin | policy | at.session | dst needs and not canAnswer | verdict |
|---|---|---|---|---|---|---|---|
| 1 | tkElevated or tkUnknown | any | any | any | any | any | evProceed |
| 2 | tkLimited | no | any | any | any | any | evProceed |
| 3 | tkLimited | yes | orRelaunched | any | any | any | evDenied(about, dnyRelaunched) |
| 4 | tkLimited | yes | orUser | epRefuse | any | any | evDenied(about, dnySwitch) |
| 5 | tkLimited | yes | orUser | epAsk | seNoConsole | any | evDenied(about, dnyNoConsole) |
| 6 | tkLimited | yes | orUser | epAsk | seNoDesktop | any | evDenied(about, dnyNoDesktop) |
| 7 | tkLimited | yes | orUser | epAsk | seInteractive | yes | evDenied(rDst, dnyNoAnswer) |
| 8 | tkLimited | yes | orUser | epAsk | seInteractive | no | evRelaunch |

Until s3b-ii there is no launcher: a nil `launch` port makes cli pass
`epRefuse`, so row 8 cannot arise and the denial says `elevation is turned
off for this run`, which is true of the switch and of a build with no
relaunch yet. The check runs after both admits, so a denial the parent can
know (conv=excl on a device, an absent source, a nul source, a line over the
limit, a path the child could not resolve) never spends a UAC click. The
child re-probes and decides again; it is authoritative, and the parent's
`Probed` never crosses.

**B2 — When a relaunch is allowed.** Only when `at.session` is
`seInteractive`: the process has a console, **and** stdin or stderr is a
console, **and** it sits in a visible window station in a non-zero session
(ProcessIdToSessionId is not 0; GetUserObjectInformationW on
GetProcessWindowStation() with UOI_FLAGS has WSF_VISIBLE). A stream is a
console when GetConsoleMode succeeds on it, as output.nim does
(output.nim:56, :69, :106); never GetFileType == FILE_TYPE_CHAR, because
`NUL` is a character device (a `2>NUL` or `<NUL` vector holds this).
Otherwise the denial of section B6: no dialog nobody sees, and scripts, ssh,
services and scheduled tasks keep failing fast (fact i records what `runas`
does in an OpenSSH session and a non-interactive task; the pre-check makes the
product independent of it). ConsentPromptBehaviorUser=0 (auto-deny) is a named
failure: ShellExecuteExW fails and the parent takes the launch-failure words
of B6. A disconnected or locked session passes the predicate (it has a
console and a window station), and the consent dialog then waits unanswered
until the session returns; the parent waits with it, and a Ctrl+C on the
parent's console is honoured by the stop channel of B4. This is documented,
not a leg of the predicate. Before the launch the parent prints one neutral
line, `windd: needs administrator rights; approve the elevation prompt (it may
be a flashing taskbar button)`, to stderr when stderr is a console, else to
CONOUT$ when stdin is a console, else not at all; s2 saw two prompts wait
unanswered as a flashing button. SHELLEXECUTEINFOW.hwnd is GetConsoleWindow()
so that the consent can come to the foreground (fact n probes it under
Windows Terminal). The priority class does not cross `runas` and is not
carried. Every operator table records EnableLUA, ConsentPromptBehaviorAdmin,
ConsentPromptBehaviorUser and PromptOnSecureDesktop, because the dialog the
user sees is a function of them. The claim is the hosts measured (Windows 11
build 26200, client).

**B3 — Recursion is unrepresentable.** The child's `Origin` is orRelaunched,
because it is derived from the presence of an `Attached` that only
`attachToParent` can mint (`Attached {.requiresInit.}`; rules.list holds the
init row as for Clearance), so `elevation()` can never return evRelaunch
there: row 3 gives `dnyRelaunched`. A hidden-mode child that is not elevated
(the dialog was answered by an account that is not an administrator, or the
exe was started by hand) is denied with its own words: `the elevated run did
not receive administrator rights`. The rule is: at most one relaunch per run.

**B4 — The stop channel and parent death.** Today a stop is a flag, a
stop event, a waker post and repeated CancelSynchronousIo until `finished`
(interrupt.nim:102-153: `handleCtrl` sets the flag :120, the event :121, and
loops the cancel and wake rounds). The relaunch factors that, and adds one
source:

- `raiseStop(kind)` is idempotent: the kind, the flag, the event. `driveStop(
  bound)` is the cancel and wake rounds until `finished`. `handleCtrl` keeps
  the `handling` second-press override (interrupt.nim:116, which is the
  operator insisting) and calls both.
- A child-only `watchStops(sources)` runs **one dedicated watcher thread**
  (chosen over RegisterWaitForSingleObject: it is created with the stop
  sources, joined by interruptDone, and is a handler thread under the 0007
  rule, so it has a rules.list row) that on any signal calls
  `raiseStop(skInterrupt)` and `driveStop(none)` without touching `handling`.
  That is what makes `never a second press` structural, not a convention.
- The sources are the duplicated parent stop event and the parent process
  handle (SYNCHRONIZE). The parent's stop event is interrupt.nim's existing
  manual-reset `stopEvent` (interrupt.nim:48), which is private and gets an
  accessor, so a press before the yield already sets it.
- Registration happens after installStop and initInterrupt (cli.nim:458;
  initInterrupt resets the state, interrupt.nim:184-193), with a synchronous
  zero-timeout check of the sources first, so a press latched before the
  child registered is honoured.
- The parent: `yieldStop(): Result[Yielded, Stopped]` flips an atomic into
  waiter mode and re-checks the flag after the flip; a stop means no launch
  and exit 4. In waiter mode the handler tests the waiter branch **before**
  `handling`: CTRL_C and CTRL_BREAK call `raiseStop` only (no `driveStop`: the
  parent has nothing to cancel) and return TRUE; CTRL_CLOSE returns FALSE, so
  the default ends the parent while the child's own close-hold
  (interrupt.nim, RFC-0003) protects the device. A stop beats a decline or a
  failed launch: exit 4.
- The child ignores Ctrl+C (SetConsoleCtrlHandler(nil, TRUE)) before
  AttachConsole and registers its handler before clearing the ignore.
  installInterruptFor today clears the ignore, then registers
  (interrupt.nim:207-208), which leaves a window in which a press takes the
  default; the order becomes register, then clear, for both entries.
- Parent death: the parent handle signalling is the watcher's second source.
  A parent that dies racing the child's own console close is safe, because the
  watcher leaves `handling` alone: the close handler and the watcher both
  reach `raiseStop`, which is idempotent, and `driveStop` is the same loop.
  The tests add a relaunch vector to tests/e2e/t_console_close.nim and fact r
  records the close delivery order across the two processes under conhost, a
  Windows Terminal tab close and ClosePseudoConsole (whether the attached
  child gets CTRL_CLOSE, whether the unlock lands, whether any process
  survives).
- A second Ctrl+C through the relaunch: both processes see the native press;
  the child's `handling` override fires and the default handler ends it with
  0xC000013A. `childEnd` has a `ceKilled` arm: when the parent's stop is set
  and the code is 0xC000013A, the parent exits with the same status, as a
  direct run does, with no `without a result` words. s6's help Notes say so.
- Fact l probes whether the `runas` child is in the parent's process group or
  job (which would change what a console event reaches).

**B5 — The wire and the child's result.**

- **The `Relaunch` object** replaces five loose parameters and a `k=v`
  environment run: the parent (pid and creation time, GetProcessTimes, checked
  in the child against pid reuse); per stream a `StdSource` variant
  `sdConsole | sdAbsent | sdParent(value: ParentHandle)` with `ParentHandle` a
  distinct uint; the stop handle value; and the `Ambient`. `func header(r)`
  gives one `--elevated=<fields>` argument and the two path arguments
  (relaunchwire.nim, renamed from relaunchwire.nim). lpParameters is `header
  & " " & tailAfterProgram(GetCommandLineW())`, so the user's arguments are
  the exact bytes the parent received, parsed by the same CommandLineToArgvW
  in the child. `func entry(args): Result[Entry, UsageError]` is the one parse
  (`enUser(args) | enElevated(relaunch, userArgs)`); the user's arguments are
  positional after the header, so `--` or `--elevated` as a user argument is
  no special case, and a malformed hidden line is a usage error, never a
  Defect. The only quoting left is the two paths (the trailing-backslash
  hazard; vectors in s3a). The line budget covers the whole line: the quoted
  exe path, a space, the header and the tail must fit 32767 UTF-16 units (fact
  m); over it the parent denies with words (a WinddError, exit 2).
  tailAfterProgram has vectors for a plain line, a quoted program with
  trailing text (`"a b"c`), an unterminated quote, leading whitespace, tabs
  and an empty line.
- **Ambient** is a pure leaf, ambient.nim: `Ambient = object cwd, tracePath,
  invocation: string; progressInterval: Option[uint32]`. In the parent it is
  read once from the environment, the cwd and GetCommandLineW (the raw line);
  in the child it comes from `Relaunch`, and `invocation` is the image name
  and the user's tail, never the hidden header. A poison row (getenv) holds
  every src module but ambient.nim off getEnv, so the three reads that exist
  today (tracewriter.nim:87, cli.nim:173, faults.nim:67) are one. The trace
  sink faults.nim writes through is a `TraceSink` that cli builds from the
  Ambient and passes through seam.nim to the fault hooks (s3b-i).
- **Paths.** The user's operands are never rewritten: the tail stays
  byte-exact. Only the cwd and the trace path are absolutised: a UNC cwd
  carries the relative operands through unchanged; a cwd on a mapped or subst
  drive (per logon session, so invisible to the elevated token without
  EnableLinkedConnections) crosses as its UNC or final path. An operand that
  is drive-relative (`D:img`) or absolute on a per-logon-session drive
  (mapped network, subst) cannot be resolved the same way by the child, so
  it is denied in the parent with words naming the UNC spelling, before the
  launch (it is in the set the launcher must not be called for). The
  path-bearing operands (`if=` and `of=` today; RFC-0005 and RFC-0006 will add
  more) are held in one table in operands.nim. A UNC operand authenticates as
  the elevated user, so the credentials of an explicit `net use /user:` do
  not cross (fact k includes an explicit-credential share).
- **The hidden entry** is dispatched in `cli.runMain`, the only place the
  `case entry(args)` lives: `enUser` runs the run with `ambientFromEnv`,
  `enElevated` runs `attachToParent` through an `Attacher` seam, then the
  user's arguments with the child's Ambient. windd.nim keeps its try/except
  shell and calls runMain, so the container drives it with a fake attacher.
  The hidden entry is not a Switch, and is in neither help, the synopsis, the
  completions nor any did-you-mean.
- **`attachToParent(r): Result[Attached, AttachFailure]`** (attach.nim, the
  child half; the parent half is relaunch.nim; the names say `attach`
  because `adopt` already means owning a raw handle in win32own and
  interrupt), with `Attached {.requiresInit.}` the evidence runCli needs and
  `AttachFailure` naming the step and the Win32 error. The child ignores
  Ctrl+C before AttachConsole (B4). A redirected stderr is pulled before
  FreeConsole, so a failure can still be written. The parent check: the
  parent pid is the child's own parent pid (ProcessBasicInformation; fact l)
  and the creation time matches; images are compared by file identity: the
  parent's image path from QueryFullProcessImageNameW (win32.nim:209), opened
  and read by win32handle.queryIdentity (win32handle.nim:160), against the
  child's own. The parent handle is held in an Owned. The std handles are
  stale after AttachConsole (s2 outcome), so each sdConsole stream is
  reopened as CONIN$ or CONOUT$ and SetStdHandle'd, and each sdParent value
  is duplicated.
- **Over the shoulder** (D-over-the-shoulder). Before the parent open the
  child enables SeDebugPrivilege (holders.enableDebugPrivilege, made
  exported). `Attached` carries a three-state compare of the child's
  TokenUser SID with the parent's: `same`, `other`, `unknown`.
  OpenProcessToken on another user's process may be denied even with
  SeDebug (fact o), and that is `unknown`: the compare never fails an attach.
  When it says `other` the child writes one neutral stderr line before
  anything else, `windd: running as <name>; files it creates belong to that
  account`, and its first trace line carries `user=other`. The note does not
  say `approved over the shoulder`, because Administrator protection runs
  every elevation as a system-managed shadow administrator with a different
  SID (fact p), so a user approving their own prompt also sees it. The name
  comes from LookupAccountSidW, which can block on a domain controller: it
  runs in a region with a bounded wait and falls back to the SID string. A
  same-user relaunch prints no note and its trace line carries `user=same`;
  `unknown` prints no note and says `user=unknown`. The AttachFailure words
  name the SeDebug step when it is the failing one.
- **The child's result.** The child reports an attach failure by a reserved
  exit code in the customer-bit range: `0xE000_0000 or (step shl 16) or
  (err and 0xFFFF)`, avoiding 0xE06D7363 and 0xE0434352; `func attachExit(f):
  uint32` is the inverse of `childEnd`, round-tripped in t_relaunch_wire, and
  a compile-time assert holds that no ExitClass code (RFC-0004's 5 included)
  and no 0xC000013A falls in the range. The parent, the only process with a
  console at that point, translates with `func childEnd(raw: uint32):
  ChildEnd` (pure): `ceExited(class: ExitClass)` derived from the enum so
  later exit codes pass; `ceKilled` for 0xC000013A (B4); `ceNotAttached(step)`;
  `ceNoResult` for any other code, including a crash status. The last two are
  exit 2 with `the elevated run ended without a result (code N)` or `the
  elevated run could not attach (step, error N)`. This is the stated
  exception to "the parent prints nothing after the launch". A NULL hProcess
  on TRUE is a setup failure. The old 259 (STILL_ACTIVE) arm is dead after an
  unbounded wait and is dropped.

**B6 — The failures are exit 2, not new arms.** A Refusal is `sbRefused`,
which is exit 1 (setback.nim:36-42). The denial and the declined dialog are
failures: a `WinddError` with op opOpen, the role from the verdict, an oOwn
cause (`needs administrator rights`) or Win32 1223 for a decline, and the
sudo advice as the hint, so errors.exitCode gives 2 with no new arm.
elevate.nim stays pure: its carriers return the `WinddError`, and cli wraps it
into a `Setback` (setback.nim imports stop, which imports win32, a poison
carrier for a pure module). `wElevationDeclined` is not a Why arm.

The hint's first line is the reason, from `denialWords(why)`:

| Denied | reason (first hint line) |
|---|---|
| dnySwitch | `elevation is turned off for this run` (`--no-elevate`, from s1c; until then also the build with no relaunch) |
| dnyNoConsole | `this session has no console to approve the prompt at` |
| dnyNoDesktop | `this session has no visible desktop to show the approval prompt on` |
| dnyNoAnswer | `the confirmation needs --yes or a console on stdin` |
| dnyRelaunched | `the elevated run did not receive administrator rights` |

`launchFailureWords(code)` is a pure function with a vector per code: 1223
(the prompt was declined), 1260 (a software restriction or AppLocker policy
blocked the elevation), 225 (an antivirus program blocked the file), 8235
(the policy that elevates only signed and validated executables blocked it;
windd.exe is unsigned), and other (`the elevation could not start (error N)`).
The causes of 225 and 8235 are the brief's attributions, told and not
measured; s1a's vectors pin the numbers and the slice's operator table
records which the dev host can reproduce.

**B7 — The advice text.** `SudoState = enum ssAbsent, ssDisabled,
ssPolicyOff, ssNewWindow, ssInputClosed, ssInline`; the pure
`sudoStateOf(exePresent: bool; policy, setting: RegRead): SudoState` has unit
vectors from sudo's own source (c8; fact g is settled there: the Policies
value is a cap, the mode is the minimum of the setting and the policy, a
policy of 0 is disabled by policy). SudoState, sudoStateOf, the advice and
the words live in elevate.nim, not errors.nim; errors.nim gains only the
rendering rule for a multi-line `WinddError.hint`: the first line follows `;
` on the message line; each further line is its own stderr line, indented two
spaces, with no trailing newline; a one-line hint renders as today.
`sudoAdvice(s, invocation): seq[string]` is named so because errors.nim's
allocFailure has a parameter called `remedy`. The lines, by state:

- inline: `run: sudo <invocation>`.
- new window or input closed: `sudo for Windows is on, but its mode cannot
  take the confirmation`, then `from an elevated prompt run "sudo config
  --enable normal" once, then "sudo <invocation>", or pass --yes`.
- disabled: `sudo for Windows is installed but off`, then `from an elevated
  prompt run "sudo config --enable normal" once`.
- policy off: `sudo for Windows is disabled by policy; run windd from an
  elevated prompt`.
- absent: `run windd from an elevated prompt`.

The settings remedy is the `sudo config` command, not a UI path, which would
be English-only.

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
the cli report layer `withAdvice(e, at, sudo, invocation)` substitutes
`sudoAdvice` for that constant in a failed open's hint, asking the sudo port
only on that path. No existing error golden moves: they render values built
with the constant (golden_vectors.nim:193 and :331), not through cli; one new
golden is added per Denied, and t_errors_render gains a vector so the opOpen
rendering (`opening target disk:2: needs administrator rights; ...`) is
deliberate.

**B8 — Admission and the trace.** admitOperands returns a per-side admit
result: admitted(probed), or denied-on-a-device-spelling. Today a denied
probe is an admit failure: admitOperands returns at cli.nim:132 and :136, and
tracedProbe (cli.nim:72) emits only on success. After a denied source the
target is still probed and admitted, and conv=excl on a device is decided from
`isDeviceEndpoint` of the target's spelling when its probe was denied. A
denied volume probe emits no `probe` line; the trace of a denial holds the
lines of the sides that were admitted. The probe events are returned as
values through a held tracer: `newTracer(path, held = true)` buffers and
writes nothing (tracewriter is already lazy, tracewriter.nim:95-104),
`release()` writes them on proceed and deny, and `drop()` discards them on a
relaunch; newQueue and the waker move below the verdict, so the waiting
parent holds no port. A new event kind, `teElevate` in trace.nim
(TraceEventKind, trace.nim:38), renders the `elevate` lines (the key order is
a stable contract, trace.nim:1; tests/support/trace_parse.nim and the trace
vectors gain it): the child's first line is `elevate via=relaunch parent=<pid>
user=same|other|unknown`; the parent appends `elevate outcome=declined|failed
code=N` on a declined or failed launch (the child never ran, so the file still
has one writer) and `elevate verdict=denied why=<Denied>` on a denial. An
elevated run's trace is unchanged.

**The phases, with the process that runs each step:**

| Step | Parent (medium IL, the console's owner) | Child (high IL, attached to that console) |
|---|---|---|
| 1 resolve, 2 probe both operands, the source access check | yes (the verdict's inputs) | yes, again: the child is the same cli on the same arguments, and authoritative |
| the verdict | evRelaunch: one stderr line, `runas`, then waits; evDenied: the denial | `orRelaunched`: evProceed when elevated, else the denial |
| attach | — | stderr pull; ignore Ctrl+C; parent check; FreeConsole; AttachConsole; CONIN$/CONOUT$; DuplicateHandle; cwd; the stop sources and watcher |
| 3 open the source, places; 4 inventory and facts; 5 guard | — | yes |
| 6 confirmation | — (the console is shared; the parent reads nothing) | promptText, ReadConsoleW: the same blocking call and region as today |
| 7 to 16 the session: open, pin, plan, lock and dismount (holder walk on busy), re-check, copy, flush, update, unlock, close | — | writeSession, unchanged |
| 17 summary | — | yes |
| exit | GetExitCodeProcess through `childEnd`, mirrored | its own |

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
  s11 order check runs on the child's file and the `probe` lines in it are
  the child's; the parent's only addition is the outcome line on a declined
  or failed launch (B8).
- **stdio and RFC-0006.** Redirected stdio crosses by value (`sdParent`); a
  console handle crosses as `sdConsole`: the child reopens CONIN$ and CONOUT$.
  A `-` endpoint, and the confirmation source for a piped stdin, are
  RFC-0006's decisions, not this RFC's. s3b-ii carries one t_relaunch_self row
  with stdin from a file, and this RFC claims nothing more (a note to carry
  into 0006, not an edit made here); `canAnswer` (B1) denies a device target
  with neither `--yes` nor a console stdin until 0006 decides.
- **The holder walk** runs in the child with SeDebugPrivilege enabled there
  (c3), as it does from an elevated prompt.
- **0002's properties that hold unchanged:** property 1 (lock and dismount
  before the first write, held to the last flush) and property 2 (no write
  to a system-role disk; the pin re-check on the write handle) run in the
  child as the same code; the phase order's four points; the exit table,
  mirrored by the parent; `interrupted before the copy started` for a stop
  before the copy, printed by the child in the shared console.
- **0007's rules.** elevate.nim, relaunchwire.nim and ambient.nim are pure of
  Win32 (poison, tags, effect, strict rows; ambient.nim alone may read the
  environment, and a poison row holds every other module off getEnv);
  relaunch.nim, attach.nim and ports.nim carry raises rows; the handler-thread
  rule (0007 A) holds: the waiter handler touches nothing but an atomic, an
  event handle and a return value, and the watcher thread has its own row.
- **0008.** Order: 0009 s1a and s1b land before 0008 s3 moves elevation.nim
  and interrupt.nim, and 0008 s3 splits `elevationHintFor`, which s1b-i
  rewrites. `isPrivileged()` is not the contract after this RFC; the contract
  delta is `standing` (token and session), `sudoState`, `need` (a device
  open, under files/device), `launch`, and the attach half (attach.nim).
  elevate.nim, relaunchwire.nim and ambient.nim are pure and stay core;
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
duplicate from that pid, a stop-event value, a cwd, a trace path and a
progress interval, and then the user's arguments. `attachToParent` attaches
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
is still the approver's write). When the compare says `other` the trace path
must be absolute (it always is) and is shown in the dialog's details; DoD 4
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
Administrator protection every elevation is a system-managed shadow
administrator with a different SID, so the note is neutral (fact p).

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

| | s1 (baseline) | A | B | C | D |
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
cannot type the token; s1's hint says `sudo config --enable normal` once,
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
| f | On the windows-2025 runner (elevated, UAC off), `runas` from an elevated process starts the child without a dialog and the child attaches, so the seam exe's relaunch, through the product ShellExecuteExW launcher, runs in CI | the relaunch vectors are a local operator run only, recorded in the handoff | s1-probe-ci (a host.yml dispatch), used by s5b |
| g | The sudo state is the minimum of `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Sudo\Enabled` and `HKLM\SOFTWARE\Policies\Microsoft\Windows\Sudo\Enabled`, each clamped to 3; an absent setting is disabled, an absent policy is 3, a policy of 0 is disabled by policy, another read failure of the policy is disabled by policy | none needed | settled from sudo's source (helpers.rs `get_allowed_mode`, c8); the dev host holds both keys with no `Enabled` value; vectors in s1a |
| i | `runas` from an OpenSSH session and from a non-interactive scheduled task: what ShellExecuteExW returns and whether any dialog or desktop exists | none needed: the interactive pre-check (B2) makes the product independent of it; s4b's no-desktop vector becomes an operator row | s1-probe |
| j | `runas` of a Zone.Identifier-tagged unsigned exe adds a security-warning or SmartScreen dialog beyond the UAC consent | pass SEE_MASK_NOZONECHECKS | s1-probe; the operator run |
| k | A path on a mapped network or subst drive is invisible to the elevated token (per logon session, no EnableLinkedConnections), and an explicit-credential share (`net use /user:`) does not cross as the elevated user: the UNC spelling authenticates as the elevated user | the parent denies such an operand with words naming the UNC spelling, before the launch | the operator run |
| l | The `runas` child's parent pid (ProcessBasicInformation) is the caller's, and whether the child is in the caller's process group or job | the parent check compares the creation time and image only; the stop channel assumes nothing about the group | s1-probe |
| m | ShellExecuteExW's lpParameters limit counted over the whole line with the quoted exe path: the length at which it fails, and with which code | deny at 32767 UTF-16 units with words | s1-probe |
| n | With hwnd = GetConsoleWindow(), the consent prompt comes to the foreground under Windows Terminal and conhost | the one stderr line of B2 says it may be a flashing button | s1-probe (operator) |
| o | Over the shoulder: the elevated child of a standard user, approved with an administrator's credentials, opens the parent for PROCESS_DUP_HANDLE and SYNCHRONIZE once SeDebugPrivilege is enabled, AttachConsole succeeds across the two users, and OpenProcessToken on the parent reads its SID; OpenProcessToken on another user's process may be denied even with SeDebug | the compare is `unknown` and never fails the attach; if the attach itself fails, the case is denied with words naming the step (the AttachFailure path) and D-over-the-shoulder is reopened | s1-probe-o (a local standard-user account) |
| p | Administrator protection (build 26200): availability, TokenUser and TokenElevationType of the elevated child against the parent's, attach, the std-handle DuplicateHandle, the SeDebug open, the sudo state and the note text | the note is neutral and the compare is `other` or `unknown`; if attach fails under it, that is recorded and the feature is named in the words | s1-probe-o; the operator run (not available on every host) |
| q | lpParameters arrive byte-exact through ShellExecuteExW, including `%1`, `%*`, `%TEMP%`, trailing backslashes, quoted arguments and non-ASCII text | tailAfterProgram or the header escapes what the probe shows is altered | s1-probe |
| r | Close delivery order across the two processes under conhost, a Windows Terminal tab close and ClosePseudoConsole: whether the attached child gets CTRL_CLOSE, whether the unlock lands, whether any process outlives the other | the watcher and the close handler are both idempotent (B4); the vector records what is observed | s1-probe; t_console_close's relaunch vector |
| s | The inputs of `sessionOf` in the container and on the runner: console, GetConsoleMode on stdin and stderr, session id, WSF_VISIBLE, GetConsoleWindow | the seam's marker overrides the session (`.nodesk.`, `.nocons.`) so the container rows do not depend on it | s1-probe-ci |
| t | The elevated child of a split-token administrator reads a TokenUser equal to its parent's | the compare says `unknown` and prints no note | s1-probe |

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
| after AttachConsole, the child's std handles | stale: the spike reopened CONIN$ and CONOUT$ and SetStdHandle'd the console values; required of s3b's child | same | same |

Every fact holds under every host, so the evidence supports elevation-path.C.
Fact e settles that the child must take WINDD_TRACE (and the progress
interval) by value, as B5 specifies; the cwd arrives through lpDirectory, and
the child takes it by value regardless. The std handles the child holds right
after AttachConsole are stale; reopening CONIN$ and CONOUT$ and SetStdHandle
for each console stream is required, and B5 and s3b say so. A UAC prompt
raised by a process that is not the foreground window can come up only as a
flashing taskbar button (two runs waited unanswered that way); B2's stderr
line and fact n answer it.

## Testing

- **Container.** t_elevation_hint (s1a: the truth table, sessionOf, the
  sudoStateOf vectors, the advice, the denial and launch-failure words),
  t_errors_render (the hint rule and the opOpen denial rendering),
  t_relaunch_wire (s3a, pure, in pureTests: round trip, tailAfterProgram,
  childEnd, attachExit, the range assert), t_relaunch_cmdline (s3a: the header
  and path vectors through CommandLineToArgvW, over a new wide.nim line
  splitter), t_cli_install (s1b-i: fake ElevationPorts through runCli;
  s3b-ii: the hidden entry through a fake attacher), tests/e2e/t_relaunch_self
  (s3b-ii and s3e: the seam exe relaunches itself under conpty.nim, with the
  std-source, notice, adoption-failure, 32767 and `user=same` rows),
  t_relaunch_wait (s4a: the test launcher and the pure stop rows), the stop
  vectors and t_console_close's relaunch vector under conpty in tests/e2e
  (s4a: an event-only stop, the parent killed mid-copy, a press latched
  during a delayed launch), t_golden and t_golden_trace (elevated runs
  unchanged; the help golden: s1c, s6), t_golden's new Denied goldens
  (s1b-i), trace_parse vectors for `teElevate`. rules.list rows for
  elevate, ambient and relaunchwire (pure set), ports, relaunch and attach
  (raises), interrupt's watcher thread, the getenv poison row, and the init
  mutations for `Attached` and `Yielded`. The seam marker lives in faults.nim
  under -d:winddNobufSeam; `cancelRounds` is under -d:winddUnitHooks and is
  a unit-only hook, so the seam-build equivalence lint (0007 s2b) reads the
  seam marker and `cancelRounds` from two different defines.
- **Host, on the runner.** unelevated_errors.ps1 (s1b-ii's rewritten
  vectors; from s1c every demoted copy passes `--no-elevate`; s4b's
  no-desktop vector), device_relaunch_e2e.ps1 (s5b, a new script registered
  in host.yml, with the seam exe and the product launcher: fact f),
  device_guard_e2e.ps1 (s5b: the relaunched denial), fixture_selftest.ps1
  (s5a). bench/relaunch_spike.ps1 is under bench/, so it is not in host.yml's
  exact set; one dispatch step runs its `-Runner` mode (fact f).
- **Host, operator only.** The real UAC dialog from an unelevated shell
  (DoD 4) with the release exe, under conhost and Windows Terminal, with a
  MOTW-tagged copy: no CI runner can click it; bench/relaunch_operator.ps1
  (s5c) prints the table and writes the record. The over-the-shoulder
  `user=other` arm has only this proof.
- **Bench.** None: DoD 5 is dropped (an attach costs nothing a copy of the
  same code in the same kind of process could show).

## Order

1. s2 (the spike; its outcome is above)
2. The probes: s1-probe, s1-probe-o, s1-probe-ci (the facts that fix the
   wire and the texts; fact g is folded into s1a)
3. s1a (pure), s1b-0 (the ports move, green), s1b-i (container, the first
   property producer), s1b-ii (host), s1c (`--no-elevate`)
4. s3a (the wire), s3b-i (Ambient by value), s3b-ii (the thin end-to-end
   relaunch, the second producer)
5. s4a (the stop channel), s4b (host failure paths), s3e (over the shoulder)
6. s5a (the driver), s5b (the host plumbing), s5c (the operator run and the
   release checklist)
7. s6 (words) last

Hot files: cli.nim (s1b-0, s1b-i, s3b-i, s3b-ii), elevation.nim (s1b-i),
interrupt.nim (s4a), attach.nim (s3b-ii, s3e), windd.nim (s3b-i),
operands.nim and help.nim (s1c, s6), rules.list (s1a, s1b-0, s3a, s3b-ii,
s4a), unelevated_errors.ps1 (s1b-ii, s1c, s4b), host.yml (s1-probe-ci, s5b).

**Open note for RFC-0008 (edit 0008 later; this RFC changes only itself).**
0008 s3's `isPrivileged()` as the process-row contract is wrong after this
RFC. The contract delta is: `standing` (token and session), `sudoState`,
`need` (a device open, under files/device), `launch`, and the attach half
(attach.nim). 0008 s3 splits `elevationHintFor`, which 0009 s1b-i rewrites,
so **0009 s1a and s1b land before 0008 s3**. The sudo texts sit behind 0008's
`words` capability; elevate.nim, relaunchwire.nim and ambient.nim are core;
relaunch.nim, attach.nim and ports.nim move with the adapter. A note for
RFC-0006: through the relaunch a `-` source reads the parent's stdin handle
(s3b-ii has one t_relaunch_self row with stdin from a file, and nothing
more is claimed); s1b-i's `canAnswer` denies a device target with neither
`--yes` nor a console stdin, which RFC-0006 may relax when it decides piped
confirmation.

## Out of scope

Signing windd.exe; an installer or a Program Files layout; a COM server of
any kind unless the fork is reopened for A or D; a pipe or handle broker
unless it is reopened for B or D; running the holder walk unelevated; a
`--elevate` operand with values, or any operand or environment switch that
forces a relaunch; changing what an elevated run prints; Windows 10's and
Server's lack of sudo for Windows (the words are the fallback there, and the
relaunch works on both); elevation for `list` (it stays unelevated and says
`unread`); a gsudo hint (Microsoft's own docs point to it, and a later text
slice may add `winget install gerardog.gsudo` to the Windows 10 words).
