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
title = "Probe, host: the facts the verdict and the relaunch lean on that no spike has measured: the sudo registry and its Policies key, a no-desktop runas, a Zone.Identifier-tagged exe, runas on the UAC-off runner, the child's parent and job, the parameter limit, consent focus, an over-the-shoulder attach"
state = "pending"
gate  = "bench/relaunch_spike.ps1"
body  = "Small, no product code. bench/relaunch_spike.ps1 (s2's parent) gains a `-Probe` mode and a `-Runner` mode; bench/attachspike.nim gains the lines the probes need in its log. Facts, each naming what it moves: g (the Sudo `Enabled` value and the Policies key: whether Policies overrides it or caps it; read only, on the dev host; fixes s1a's sudoStateOf vectors); o (over the shoulder: from a local standard-user account, approved with the dev host's administrator credentials, the child enables SeDebugPrivilege, opens its parent for PROCESS_DUP_HANDLE and SYNCHRONIZE, attaches, and reads the parent's SID by OpenProcessToken; operator; fixes s3b's adoption order); i (`runas` from an OpenSSH session and from a non-interactive scheduled task: what ShellExecuteExW returns and whether any dialog or desktop exists; operator, by ssh into the dev host and `schtasks`; the interactive pre-check makes the product independent of the answer, so this only records it); j (MOTW: a copy of attachspike.exe tagged with a Zone.Identifier stream, ZoneId=3, started by `runas`: whether a security-warning or SmartScreen dialog is added; if so s3b passes SEE_MASK_NOZONECHECKS, the image already running); l (the child logs its own parent pid from NtQueryInformationProcess ProcessBasicInformation, which must be the caller's, so appinfo parents the `runas` child to the caller, and whether it is in the caller's process group or job via IsProcessInJob; moves the parent check in adoptParent and the waiter's stop channel); m (lpParameters at the 32767 UTF-16 unit limit: the length at which ShellExecuteExW fails and with which code; fixes the refusal threshold in s3a); n (hwnd = GetConsoleWindow() in SHELLEXECUTEINFOW: whether the consent prompt comes to the foreground under Windows Terminal and conhost or stays a flashing button; operator); f (`runas` on the windows-2025 runner, elevated with UAC off: a host.yml workflow_dispatch step runs the script's `-Runner` mode, which accepts an elevated shell, uses its own marker, and asserts the child starts with no dialog and attaches; one dispatch, CI being dispatch-only; the script is under bench/, so host.yml gains a step and no exact-set entry). Results are recorded in the facts table. Needs: s2. Gate: bench/relaunch_spike.ps1."

[[slice]]
id    = "s1a"
title = "Pure verdict and texts: elevate.nim (TokenState, ElevatePolicy, DeviceNeed, Elevation, elevation()), SudoState, sudoStateOf, remedy, and the refusal and decline carriers"
state = "pending"
gate  = "tests/unit/t_elevation_hint.nim"
body  = "Container only; no I/O. New module src/windd/elevate.nim (pure, classified here): `TokenState = enum tkElevated, tkLimited, tkUnknown`; `ElevatePolicy = enum epAsk, epRefuse, epNever`; `DeviceNeed = enum dnNone, dnNeeds, dnDeniedAtProbe`; `Elevation` an object variant `evProceed | evRefuse(about: Role)` (evRelaunch arrives in s3b); `func elevation(src, dst: DeviceNeed; token: TokenState; policy: ElevatePolicy; interactive: bool): Elevation` per section B1's truth table. Until s3b every row with a need and `tkLimited` is evRefuse; `policy` and `interactive` are in the signature from the start so that s3b changes rows and not callers. The two carriers are `func refusalSetback(about: Role; commandLine: string; sudo: SudoState): Setback` and `func declinedSetback(about: Role; commandLine: string; sudo: SudoState): Setback`, both sbFailed with op opOpen (section B6), so errors.exitCode gives 2 with no new arm. errors.nim gains `SudoState = enum ssAbsent, ssDisabled, ssNewWindow, ssInputClosed, ssInline`, the pure `sudoStateOf(exePresent: bool; policy, setting: Option[uint32]): SudoState` (vectors fixed by fact g, the Policies key included), and `remedy(s: SudoState; commandLine: string): string`, the single text of section B7; the rendering rule for a multi-line `WinddError.hint` is stated in errors.nim's doc comment and held by t_errors_render (first line after `; `, each further line its own stderr line indented two spaces, no trailing newline; a one-line hint renders as today). Tests: tests/unit/t_elevation_hint.nim gains the truth table over every combination of src need, dst need, token, policy and interactive; the sudoStateOf vectors; remedy over every SudoState with a command line that has no metacharacters, one that has `&`, `|` or `^`, and one invoked as `.\\windd.exe`; both carriers' exit class (2) and words; tests/unit/t_errors_render.nim the hint rule. rules.list: elevate.nim in the pure set (poison, tags, effect, strict) and a raises row; the existing t_elevation_hint stays in `pureTests`. Needs: s1-probe (fact g). Gate: tests/unit/t_elevation_hint.nim."

[[slice]]
id    = "s1b"
title = "Fail fast, wired: the token query returns TokenState, the source access check, the verdict in cli.runCopy after both admits, the refusal with the command that works"
state = "pending"
gate  = "tests/host/unelevated_errors.ps1"
body  = "The first producer of the load-bearing property: an unelevated device run ends before any open, listing or prompt with the command that works. src/windd/elevation.nim: the token query becomes `processTokenState(): TokenState` (a failed query is tkUnknown, which proceeds as today: a row of the truth table, not a comment), `sudoState(): SudoState` (one registry read of `HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Sudo\\Enabled` and the Policies key as fact g records, plus GetFileAttributesW on %SystemRoot%\\System32\\sudo.exe, into sudoStateOf), and `sourceNeed(spelling)`: when the token is tkLimited and the source spells a device, one GENERIC_READ open-and-close is the access check and error 5 is dnNeeds (any other result is dnNone, the real open reports it); a source is measured, not predicted, so the CD-ROM exception and fact h are gone. src/windd/cli.nim: `RunPorts.elevation: ElevationPorts` with `token: proc(): TokenState` and `sudo: proc(): SudoState` (generalising the Elevated seam; s3b adds `launch`); admitOperands returns the two probe events as values and emits nothing; runCopy computes the verdict after both admits succeed (so conv=excl on a device, an absent source and a nul source are refused first and never reach it), a device target being dnNeeds always and a probe that failed with access denied on a device spelling (elevationHintApplies, cli.nim:45-53, the s20 volume vectors) being dnDeniedAtProbe, so `vol:X` and `disk:N` on one VHD behave alike; then opens the tracer and emits the probe events and reports the refusal setback. errors.nim: the late backstop's bare `elevationHint` (errors.nim:202) becomes remedy's text. t_cli_install gains rows driving runCopy with fake ElevationPorts (tkLimited refuses with the remedy words and exit 2; tkUnknown and tkElevated proceed). Host: tests/host/Demote.psm1 gains an env parameter so WINDD_TRACE reaches a demoted run; tests/host/unelevated_errors.ps1 gains a demoted `if=<file> of=disk:N` vector (exit 2, no disk block, two `probe` lines and no `open` in the trace, stderr naming the host's sudo state through the same registry value as its oracle) and rewrites the vectors at lines 86-89, which assert `opening source` and error 5 today and now assert the verdict's words and exit; the s20 volume vectors keep their words. help.nim's exit-2 line is untouched in this slice. Needs: s1a. Gate: tests/host/unelevated_errors.ps1."

[[slice]]
id    = "s1c"
title = "`--no-elevate`: the switch, its help line and the golden, inert until the relaunch lands"
state = "pending"
gate  = "tests/unit/t_golden.nim"
body  = "A small slice before the relaunch so that the relaunch slice moves no help text and no operand table. src/windd/operands.nim: `--no-elevate` is a Switch (never takes a value), and CopyOperands carries `elevate: ElevatePolicy` (epAsk by default, epRefuse with the switch; not a third bool). cli.runCopy passes it to elevation(); with every unelevated device need already a refusal it changes nothing yet. src/windd/help.nim: one line under the device section, `--no-elevate  never ask for elevation: an unelevated device run refuses`; tests/golden's help golden regenerates and this slice says so (t_golden is the gate). tests/unit/t_operands.nim gains the switch rows (accepted, no value, last wins; completions via t_completions). The rules.list rows for operands.nim and help.nim are unchanged. Needs: s1a. Gate: tests/unit/t_golden.nim."

[[slice]]
id    = "s3a"
title = "The wire, pure: relaunchargs.nim (Relaunch, StdSource, header, decode, tailAfterProgram, entryOf, childEnd) with path-quoting vectors read back through CommandLineToArgvW"
state = "pending"
gate  = "tests/unit/t_relaunch_args.nim"
body  = "New module src/windd/relaunchargs.nim (pure, classified here: the pure rules.list set plus a raises row): `Relaunch` (parent pid; parent creation time; per stream a `StdSource` variant `sdConsole | sdAbsent | sdParent(value: ParentHandle)` with `ParentHandle` a distinct uint; the stop-event handle value; cwd; trace path; progress interval as Option), `func header(r: Relaunch): string` giving the one `--elevated=<fields>` argument and the two quoted path arguments, `func decode(args: seq[string]): Result[(Relaunch, seq[string]), UsageError]` (a malformed hidden line is a usage error, never a Defect; the user's arguments are positional after the header, so `--` or `--elevated` as a user argument is no special case), `func tailAfterProgram(commandLine: string): string` (the raw GetCommandLineW text after the program token, byte for byte), `func entryOf(args: seq[string]): Entry` (`enUser | enElevated`, deciding before operands.parse), `func childEnd(raw: uint32): ChildEnd` (section B5: ceExited(class) derived from the ExitClass enum so later exit codes pass, ceNotAdopted(step), ceNoResult for any code outside the table), the reserved exit-code range for adoption failures with the `AdoptStep` enum, and `Ambient` (trace path and progress interval, read once at entry). The one quoting rule left is for the two paths (the trailing-backslash hazard), and the join refuses with words when the line exceeds the limit fact m records (32767 UTF-16 units). Tests: tests/unit/t_relaunch_args.nim (pure: round trip of every field including an absent trace path and progress interval; user arguments that are `--`, `--elevated`, empty, spaced, quoted; childEnd over 0..6, the reserved range, 0xC000013A, 259 and 0xC0000005; the over-length refusal) and one non-pure container test, tests/unit/t_relaunch_cmdline.nim, that feeds every header and path vector through wide.nim's argsFromArgv (CommandLineToArgvW) and compares, which is the proof that the quoting is the reader's. rules.list rows and the pureTests entry for relaunchargs. Needs: s1-probe (fact m), s1a. Gate: tests/unit/t_relaunch_args.nim."

[[slice]]
id    = "s3b"
title = "The relaunch, thin and end to end: relaunch.nim both halves, the waiter mode of the handler, the hidden entry, the evRelaunch arm, proved in the container by the seam exe relaunching itself"
state = "pending"
gate  = "tests/e2e/t_relaunch_self.nim"
body  = "The elevated property producer, through the real binary. New src/windd/relaunch.nim (a raises row; Windows I/O): the parent half (capture the std handles, the parent's creation time by GetProcessTimes, the cwd, the trace path and progress interval; build the Relaunch; mint `yieldStop()`; print the one stderr line of section B2 when stderr is a console; ShellExecuteExW `runas` through a `Launcher` seam with hwnd = GetConsoleWindow(), SW_HIDE, SEE_MASK_NOCLOSEPROCESS|SEE_MASK_NOASYNC|SEE_MASK_FLAG_NO_UI and SEE_MASK_NOZONECHECKS if fact j says so, CoInitializeEx first; a NULL hProcess on TRUE is a setup failure; wait; `childEnd`) and the child half `adoptParent(r): Result[Adopted, AdoptFailure]` (section B5: the parent opened with PROCESS_DUP_HANDLE, QUERY_LIMITED_INFORMATION and SYNCHRONIZE and held in an Owned; the parent pid is the child's own parent pid and the creation time matches; images compared by file identity, identity.nim; a redirected stderr pulled before FreeConsole; AttachConsole; CONIN$/CONOUT$ reopened and SetStdHandle'd for each sdConsole stream, the std handles being stale after attach (s2 outcome); DuplicateHandle for each sdParent value; SetCurrentDirectoryW; the stop event duplicated and the parent handle registered as stop sources; a parent already dead at adoption ends the child before it touches anything). src/windd/interrupt.nim: the waiter mode (section B4): an atomic set before ShellExecuteExW, minted as `Yielded {.requiresInit.}` by `yieldStop()`, the stop event, the non-console stop entry for parent death, and the event as a stop source that sets the flag only. src/windd/win32.nim and win32types.nim: importc for FreeConsole, AttachConsole, SetStdHandle, SetCurrentDirectoryW, ShellExecuteExW with a SHELLEXECUTEINFOW layout assert, GetProcessTimes, ProcessIdToSessionId, GetUserObjectInformationW (UOI_FLAGS, WSF_VISIBLE) and their constants. src/windd/cli.nim: `runMain(args, adopt: Adopter)` replaces the isMainModule dispatch so the container can drive it with a fake adopter; `ElevationPorts` gains `launch: Launcher`; `Ambient` is read once at entry and passed into runCli/runCopy, newTracer (tracewriter.nim:83-87), initProgress and the seam build (faults.nim:67; cli.nim:173), so no environment write exists in the child; runCopy's evRelaunch arm opens no tracer and no queue (newQueue and the waker move below the verdict) and returns the parent's code; elevate.nim gains evRelaunch and flips the epAsk-and-interactive rows. src/windd.nim: `case entryOf(args)`: enUser runs runCli(args, ambientFromEnv); enElevated runs adoptParent, then runCli(userArgs, ambient, policy = epNever); the hidden entry is not a Switch and is in neither help nor the synopsis. The seam exe (bin\\seam\\windd.exe, -d:winddNobufSeam, tools/container.ps1) answers tkLimited from a test marker through the elevation port and launches with a CreateProcessW Launcher, so it relaunches itself at the same integrity level. Container gate: tests/e2e/t_relaunch_self.nim, under conpty.nim, runs a file copy through the relaunch and asserts the copy lands byte-exact, a typed line reaches the child, redirected stderr lands in its file, the cwd and trace path arrive and the first trace line is `elevate via=relaunch parent=<pid>`, and the exit code mirrors. t_cli_install gains the hidden-entry rows through a fake adopter (a hidden entry with other operands or without its fields is usage; the hidden entry never calls the launcher, even with a tkLimited port). rules.list: relaunch.nim raises row; the `Adopted` and `Yielded` requiresInit mutations as for Clearance; interrupt.nim's waiter row; windd.nim's and cli.nim's exemption is unchanged. If relaunch.nim's two halves and the wiring outgrow one slice (more than about three modules of new code), split the parent half and the container e2e from the cli/windd.nim wiring and keep the e2e in the first. Needs: s1b, s1c, s3a, s2. Gate: tests/e2e/t_relaunch_self.nim."

[[slice]]
id    = "s4"
title = "The failure paths and the stop channel: one vector per refusal path, the stop and parent-death rows, the adoption-failure translation, and the demoted host vectors"
state = "pending"
gate  = "tests/unit/t_relaunch_wait.nim"
body  = "tests/unit/t_relaunch_wait.nim, with a test Launcher (the product's is ShellExecuteExW; the test's starts the test exe in a `--elevated`-shaped child that exits with a chosen code, never starts, or is killed): the mirrored code; a code outside the table, a crash status and 0xC000013A (exit 2, `the elevated run ended without a result (code N)`); a reserved adoption code (exit 2, `the elevated run could not attach (step, error N)`); a launcher that reports 1223 (declinedSetback, exit 2, appending `elevate outcome=declined code=1223` to the trace) and one that fails (`outcome=failed`); a launcher that must not be called over every refusal knowable in the parent (conv=excl on a device, an absent source, a nul source: no UAC click is spent); a hidden-mode child that is not elevated takes s1's refusal with its own words; a press latched before the launch returns sets the event before the child adopts; the waiter's handler returns TRUE for CTRL_C and CTRL_BREAK and FALSE for CTRL_CLOSE; the event counts as a stop but never as a second press (a native press plus the event does not trip the hard-kill override, interrupt.nim:116-117); the parent handle signalling raises the ordinary stop (exit 4); a parent already dead at adoption ends the child before it touches anything; a joined line over the limit is refused with words. Host: from this slice on every existing demoted vector in tests/host/unelevated_errors.ps1 passes `--no-elevate` (a demoted run would otherwise reach the dialog), and the script says which vectors expect a relaunch: none runs unattended, because a demoted run on the runner has no dialog to click; the no-desktop refusal is a vector (a demoted run with no visible window station, started non-interactively by the script, takes s1's words); declined and launch-failed are the container's, through the fake launcher. Probe first: fact l for the stop channel and the parent check. Needs: s3b. Gate: tests/unit/t_relaunch_wait.nim and tests/host/unelevated_errors.ps1."

[[slice]]
id    = "s5a"
title = "Driver: ptyrun `--ctrl-c-on TEXT`"
state = "pending"
gate  = "tests/host/fixture_selftest.ps1"
body  = "ptyrun (the ConPTY driver 0002 s10a built) gains `--ctrl-c-on TEXT`, which sends Ctrl+C when TEXT appears in the child's output, so a press can land at the prompt and at a mid-copy marker without a timer; its source's unit test and tests/host/fixture_selftest.ps1 gain a row each (the press arrives after the text and not before). Needs: s3b. Gate: tests/host/fixture_selftest.ps1."

[[slice]]
id    = "s5b"
title = "The plumbing on the host: a windd write through the relaunch with the seam exe, byte-exact, with the token typed and Ctrl+C taken in the pty console"
state = "pending"
gate  = "tests/host/device_write_e2e.ps1"
body  = "tests/host/device_write_e2e.ps1 gains `-ViaRelaunch`, run on the elevated runner with the seam exe (a tkLimited marker, so the seam exe relaunches itself; the runner has UAC off, so `runas` starts the child with no dialog: fact f; if f fails the vectors become the operator run of DoD 5 and the slice says so): the image written to the fixture VHD through ptyrun, the same byte-exact readback as s11, the same trace order (`xfer` < every `lock` < `dismount` < `flush` < `update` < every `unlock`) in the file the child wrote, the token typed into ptyrun's console and read by the child, Ctrl+C at the prompt (`--ctrl-c-on`) exits 4 with no `lock` line and the parent's code 4, Ctrl+C mid-copy (`--break-after`) exits 4 with a clean trace tail, `--yes` with stderr redirected to a file leaving the `locked and dismounted` line and the summary in it, and the elevated vectors of the script unchanged (no relaunch, byte-identical). device_guard_e2e.ps1 gains one row: a system-disk spelling through the relaunch is refused by the child's guard with exit 1 and no `open role=dst`, mirrored by the parent. The script is registered in .github/workflows/host.yml with its budget. CI covers the plumbing; it does not cover the integrity crossing or the consent dialog, which the operator run covers. Needs: s4, s5a, s1-probe (fact f). Gate: tests/host/device_write_e2e.ps1."

[[slice]]
id    = "s6"
title = "Words and docs: the exit-table lines, the help Notes for the no-console and no-desktop refusals, and this RFC's facts recorded"
state = "pending"
gate  = "tests/unit/t_golden.nim"
body  = "help.nim: the exit-2 doc line gains `an elevation the user declined, or one that could not start`, and the Notes gain the two refusals (`no console` and `no desktop`: the run is not interactive, so it refuses with the command that works rather than raise a dialog nobody sees); the help golden regenerates a second time and the slice says so. The hidden mode stays out of help; it is spelled in this RFC and in relaunchargs.nim's doc comment. docs: this RFC's facts table records s1-probe's outcomes; the handoff carries the UAC dialog text for the unsigned exe (and for the MOTW-tagged copy), the sudo-state oracle unelevated_errors.ps1 uses, and the operator run's table. Needs: s5b. Gate: tests/unit/t_golden.nim."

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
body     = "Corey chose A from the start (2026-11-28, opening round 2). The standard user on a managed machine is the common corporate case, and refusing it would leave that user on today's path. What makes A safe is already in the design: the parent passes every path by value and absolutised, mapped and subst drives as UNC (B5), the trace path and progress interval cross by value (Ambient), so nothing depends on the administrator's profile, environment or drive map. The new surface is SeDebugPrivilege enabled in the elevated child before the parent open (the holder walk enables it in the same process anyway), one stderr note and one trace field, and an operator case in DoD 4."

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
reason = "Corey chose A from the start: the managed-machine standard user is the common case; paths and ambient facts already cross by value, so the new surface is SeDebug in the child, one note and one trace field (D-over-the-shoulder)"

[[option]]
id    = "over-the-shoulder.A"
of    = "over-the-shoulder"
title = "Support it: the child enables SeDebugPrivilege before OpenProcess, compares its user SID with the parent's and prints one note naming the user it runs as; mapped-drive paths are already passed as UNC (item 5)"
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
text  = "Mapped drives are per logon session: a drive mapped by a standard user is not present in the administrator's logon session, so a path on it must cross as its UNC or final path."
basis = "inferred"

+++

# RFC-0009 — Elevation: fail fast with the command that works, then obtain the token once and keep the user's console

**Depends on:** RFC-0002 (complete: the guard, the confirmation, the write
session, the lock adapter and the holder walk are what the elevated process
runs; `blocked_by` carries `0002` for the record). **Blocks:** nothing named.
RFC-0008 moves elevation.nim and interrupt.nim under `platform/windows` (0008
s3); **0009 s1 lands before 0008 s3**, and this RFC's new modules land flat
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
anything is opened, listed or asked, through one pure verdict,
`elevation(src, dst, token, policy, interactive)`, and a refusal ends with the
command that works: `sudo windd ...` when the host has sudo for Windows in
inline mode, the one-line change when it has sudo in another mode or
disabled, the elevated-prompt words on Windows 10 and Server. **Then the
relaunch (elevation-path = C, D-elevation-path, after the s2 spike).** When
the verdict is relaunch (an unelevated token, a device that needs the token,
an interactive session, no `--no-elevate`), the parent starts windd.exe again
through ShellExecuteEx `runas`, hidden; the elevated child attaches to the
parent's console, pulls the parent's redirected std handles, and runs the
whole device session itself; the parent waits and mirrors the exit code. It
is the mechanism sudo for Windows ships (c6) and gsudo ships (c7), it leaves
RFC-0002's chain whole in one process, and the s2 spike measured it under
conhost, Windows Terminal and ConPTY. A, B and D stay in the fork as the
options weighed and rejected (c10 to c14 hold their evidence). RFC-0002 is
complete, so nothing here waits on it.

It does not sign the exe, ship an installer, or change what an elevated run
does: an elevated run never relaunches and its output is byte-identical. A
standard user typing an administrator's credentials is supported: the child
runs as that administrator and says so (D-over-the-shoulder).

## Gating

RFC-0002 is complete (`blocked_by` carries it for the record). The first
slices are leaves: s1-probe is a host probe, s1a is one new pure module and
errors.nim, s1b edits elevation.nim, cli.nim, errors.nim and two host files,
s1c edits operands.nim and help.nim. The relaunch (s3a, s3b) edits cli.nim,
windd.nim, interrupt.nim and win32.nim, which no other RFC is editing.
RFC-0008 moves elevation.nim and interrupt.nim under `platform/windows` (0008
s3): **0009 s1 lands before 0008 s3**, so the move is a `git mv` of files
this RFC has already changed; the new modules land flat and are classified as
0008 section E says (elevate.nim and relaunchargs.nim pure and core,
relaunch.nim a Windows module). The changes 0008 needs to absorb are listed
under Order.

## Load-bearing property

**A run that will need an elevated token finds out after both operands are
admitted and before it opens, lists or asks anything, and the user's next
keystroke is never wasted: where the session cannot ask (no console, no
visible desktop, `--no-elevate`) the run ends there with the command that
would succeed; where it can, the run obtains the token there, once, and
continues in the user's own console with the confirmation, the progress, the
trace and Ctrl+C unchanged.** An elevated run is unchanged, byte for byte.

| Rule | Slice | Enforced by | Red when removed |
|---|---|---|---|
| An unelevated device run makes no call past the probes and the source access check before it refuses or relaunches: no `open role=src`, no inventory, no prompt in the parent | s1b, s3b | `elevation()` evaluated in cli.runCopy after both admits succeed; admitOperands returns the probe events as values; the tracer, the queue and the waker open below the verdict | unelevated_errors.ps1 (demoted vectors: stderr, exit 2, two `probe` lines, no `open`); t_elevation_hint (the truth table) |
| One verdict decides: proceed, relaunch or refuse, from one pure function of need, token, policy and interactivity; an unknown token proceeds as today | s1a | `elevation()` and its `Elevation` variant in elevate.nim (the pure rules.list set); `tkUnknown` is a row of the truth table | t_elevation_hint (every combination); t_compile_rules (elevate.nim's rows) |
| A refusal knowable in the parent never spends a UAC click: conv=excl on a device, an absent source, a nul source end before the verdict | s1b, s4 | the verdict runs after both admits succeed | t_relaunch_wait (a launcher that fails the test if called, over each refusal) |
| The refusal names a command that works for the host's sudo state, and every elevation failure speaks with the same text | s1a, s1b | `sudoStateOf` over the registry value and the exe; `remedy` in errors.nim is the one text | unelevated_errors.ps1 (the stderr vector against the same registry oracle); t_elevation_hint (texts) |
| At most one relaunch per run: recursion is unrepresentable | s3b | the hidden entry runs with `epNever`, which `elevation()` maps to refuse; a hidden-mode child that is not elevated takes s1's refusal with its own words | t_elevation_hint (the epNever rows); t_cli_install (a hidden entry with a tkLimited port never calls the launcher) |
| A relaunch happens only in an interactive session; otherwise the refusal | s3b | `interactive` = a console, stdin or stderr a console handle, and a visible window station in a non-zero session; scripts, ssh, services and scheduled tasks keep failing fast | t_elevation_hint (the interactive rows); unelevated_errors.ps1 (the no-desktop vector) |
| An elevated run never relaunches and prints the same bytes | s3b | `tkElevated` is evProceed first in the verdict; the goldens | t_golden, t_golden_trace, device_write_e2e.ps1's elevated vectors |
| The child is the same windd on the same command: the user's arguments are the bytes the parent received, the ambient facts cross by value, the guard, the prompt, the session and the trace are the existing code | s3a, s3b | `header`/`decode`/`tailAfterProgram` round-trip; `Ambient` read once at entry; windd.nim runs runCli with the user's arguments after `adoptParent` | t_relaunch_args and t_relaunch_cmdline (round trip, `--` and `--elevated` as user arguments, paths through CommandLineToArgvW); t_relaunch_self (byte-exact copy, cwd, trace path) |
| The console is the user's: the child attaches to the parent's console, reopens CONIN$ and CONOUT$, pulls the parent's redirected std handles, and the parent prints nothing after the launch except the translation of a result-less end | s3b | FreeConsole, AttachConsole(pid), CONIN$/CONOUT$ and SetStdHandle, DuplicateHandle by value; the parent's post-launch path is a wait, `childEnd` and an exit | bench/relaunch_spike.ps1 (fact a); t_relaunch_self; device_write_e2e.ps1 `-ViaRelaunch` (the token typed, stderr to a file) |
| Ctrl+C is the child's through one handler in one mode: the parent's handler returns TRUE for CTRL_C and CTRL_BREAK and sets the stop event, the event is a stop source for the child and never a second press, and a dead parent stops the child in order | s3b, s4 | `Yielded {.requiresInit.}` minted by `yieldStop()`; interrupt.nim's waiter mode; adoptParent's SYNCHRONIZE handle on the parent | t_relaunch_wait; t_compile_rules (the requiresInit mutation); device_write_e2e.ps1 (Ctrl+C at the prompt and mid-copy exit 4 in both) |
| One dialog per run; a declined dialog, a failed launch and a result-less end are exit 2 with words, not a new exit-code arm | s1a, s3b, s4 | `declinedSetback` and `refusalSetback` are sbFailed with op opOpen; `childEnd` translates; errors.exitCode is unchanged | t_relaunch_wait (a launcher that reports 1223, one that fails, a crash status) |
| The hidden entry runs only what its header says and attaches only to its own parent: the parent pid is the child's own parent pid, the creation time matches, the image is the same file | s3a, s3b | `decode` refuses any other shape; `adoptParent` checks the pid, the creation time and file identity (identity.nim) | t_relaunch_args; t_cli_install (usage rows through a fake adopter) |
| A relaunch approved with another user's credentials runs and says so once: one stderr note naming the user, `user=other` in the first trace line; a same-user relaunch prints no note | s3b, s4 | `adoptParent` enables SeDebugPrivilege before the parent open and compares TokenUser SIDs into `Adopted` | t_relaunch_self (same user: no note, `user=same`); the operator run (DoD 4, over the shoulder) |

Test/CI only: the `Launcher` seam and the elevation port's fakes (the seam
exe answers `tkLimited` from a test marker); there is no switch that forces a
relaunch, force being a port and not an operand. Everything else is code on
the path that ships.

The slice that produces the property first is **s1b**, in its fail-fast form.
**s3b** produces it in the relaunched form, through the real binary, in the
container. s2 was the spike that decided between C and B.

## Definition of done

From a worktree at the certified sha:

1. unelevated_errors.ps1's demoted vectors show: a device run refused after
   the probes with exit 2, a trace with two `probe` lines and no `open`, and
   stderr matching the host's sudo state (the same registry value as the
   oracle); `if=<file> of=disk:N` refused likewise with no disk block; the
   s20 volume vectors keep their words, and `vol:X` and `disk:N` on one VHD
   behave alike.
2. t_elevation_hint, t_relaunch_args, t_relaunch_cmdline, t_relaunch_wait and
   t_cli_install green in the container; t_relaunch_self green under conpty
   (the seam exe relaunches itself: byte-exact copy, typed line, redirected
   stderr, cwd, trace path, mirrored exit code); `dev.ps1 rules` green with
   rows for elevate.nim, relaunchargs.nim and relaunch.nim.
3. device_write_e2e.ps1's `-ViaRelaunch` vectors green on the elevated
   runner with the seam exe: byte-exact readback, the 0002 trace order, the
   token typed in the pty console and read by the child, Ctrl+C at the
   prompt and mid-copy exit 4 in the child and the parent, stderr redirected
   to a file carries the child's lines; device_guard_e2e.ps1's relaunched
   system-disk refusal. These cover the plumbing; they do not cover the
   integrity crossing or the consent dialog.
4. **The operator run.** The RELEASE exe, from an unelevated shell, against
   a fixture VHD, under conhost and under Windows Terminal, with a copy of
   the exe tagged with Zone.Identifier (fact j): one dialog (its title,
   publisher line and details text recorded); the token typed in the same
   console; byte-exact readback; Ctrl+C at the prompt and mid-copy (exit 4,
   a clean trace tail); a declined dialog (exit 2 with s1's words); stderr
   redirected to a file; a path on a mapped drive (fact k); and over the
   shoulder, a standard user's shell approved with an administrator's
   credentials (fact o): the copy lands byte-exact, the stderr note names the
   administrator, the trace line says `user=other`. A bench script
   prints the table; bench/relaunch_spike.ps1 is the template. The operator
   run covers what CI cannot, the IL crossing and consent; CI (the seam exe,
   fact f) covers the plumbing; neither stands in for the other.
5. `bench/checks.ps1` on a device target through the relaunch within the
   0007 bound of the elevated in-process run: an operator run, once, at
   close-out (the copy is the same code in the same kind of process; this
   checks that the attach costs nothing measurable).
6. t_golden and t_golden_trace byte-identical for every elevated run; the
   help golden moved in s1c and in s6, and each slice says so.
7. The release checklist carries the antivirus item of section D.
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

- **The fail-fast refusal ships first and stays.** The verdict's refusal,
  with the command that works, is the path for `--no-elevate`, a session
  that is not interactive, a declined dialog, a hidden-mode child that is
  not elevated, and the late backstop at the open.
- **One pure verdict.** `elevation()` in elevate.nim is the only place that
  decides proceed, relaunch or refuse; cli.runCopy asks it once, after both
  admits succeed.
- **The elevation check sits after both admits, not at resolve.** The probe
  is zero-access and works unelevated; it gives the trace its `probe` lines;
  a source that spells a device costs one more open and close, which is the
  access check. Refusals the parent can know (conv=excl on a device, an
  absent source, a nul source) come first and never spend a UAC click.
- **A device source is measured, not predicted.** One GENERIC_READ open and
  close is the check when unelevated; error 5 is a need. A CD-ROM that opens
  needs nothing; no device-type table exists to go stale.
- **The elevated process runs the guard and mints `Confirmed`.** In no
  option does the unelevated side decide what may be written.
- **The child is told its facts, by value.** The cwd, the trace path and the
  progress interval cross in the `Relaunch` header, and the child holds them
  as an `Ambient` read once at entry; no environment is written, and nothing
  `runas` inherits is relied on (fact e).
- **The parent is a waiter.** After the launch it reads nothing, and its one
  blocking call, the wait for the child, is not a cancellable region: the
  stop is the child's to finish. It prints one line after the launch only
  when the child ended with no result or could not attach (section B5),
  because then the parent is the only process with a console.
- **Ctrl+C has one handler and one mode.** The waiter mode of interrupt.nim
  sets a stop event the child treats as a stop source; it is never a second
  press.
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
- No relaunch from a session that cannot show the dialog.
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
- `ElevatePolicy = enum epAsk, epRefuse, epNever`: `epRefuse` is
  `--no-elevate`; `epNever` is the hidden entry's, which can never relaunch.
- `DeviceNeed = enum dnNone, dnNeeds, dnDeniedAtProbe`, one per side. A
  device **target** always needs elevation: the guard needs the inventory,
  which an unelevated token cannot read. A device **source** is measured,
  not predicted: when the token is `tkLimited`, one GENERIC_READ
  open-and-close is the access check and error 5 is `dnNeeds`; a source that
  opens unelevated (a CD-ROM, a readable volume) is `dnNone`. This deletes
  fact h and its CD-ROM exception: no device-type table decides. A probe that
  failed with access denied on a device spelling (elevationHintApplies,
  cli.nim:45-53; the s20 volume vectors, where a Mount-DiskImage volume
  refuses the probe itself) is `dnDeniedAtProbe` and takes the same verdict,
  so `vol:X` and `disk:N` on one VHD behave alike.
- `Elevation` is an object variant `evProceed | evRelaunch | evRefuse(about:
  Role)`; `func elevation(src, dst: DeviceNeed; token: TokenState; policy:
  ElevatePolicy; interactive: bool): Elevation`. s1a ships evProceed and
  evRefuse; s3b adds evRelaunch.

The truth table (a side "needs" when it is `dnNeeds` or `dnDeniedAtProbe`;
`about` is rDst when the target needs, else rSrc):

| token | a side needs | policy | interactive | verdict |
|---|---|---|---|---|
| tkElevated | any | any | any | evProceed |
| tkUnknown | any | any | any | evProceed |
| tkLimited | no | any | any | evProceed |
| tkLimited | yes | epRefuse | any | evRefuse(about) |
| tkLimited | yes | epNever | any | evRefuse(about) |
| tkLimited | yes | epAsk | no | evRefuse(about) |
| tkLimited | yes | epAsk | yes | evRelaunch (s3b; evRefuse before) |

The check runs after both admits succeed, so a refusal the parent can know
(conv=excl on a device, an absent source, a nul source) never spends a UAC
click. The child re-probes and decides again; it is authoritative, and the
parent's `Probed` never crosses.

**B2 — When a relaunch is allowed.** Only when `interactive`: the parent has
a console, **and** stdin or stderr is a console handle, **and** the process
sits in a visible window station in a non-zero session (ProcessIdToSessionId
is not 0; GetUserObjectInformationW on GetProcessWindowStation() with
UOI_FLAGS has WSF_VISIBLE). Otherwise the refusal of section B6: no dialog
nobody sees, and scripts, ssh, services and scheduled tasks keep failing fast
(fact i records what `runas` does in an OpenSSH session and a non-interactive
task; the pre-check makes the product independent of it).
ConsentPromptBehaviorUser=0 (auto-deny) is a named failure: ShellExecuteExW
fails and the parent takes the declined words of section B6. Before the
launch the parent prints one line to stderr when stderr is a console:
`windd: needs an administrator token; approve the UAC prompt (it may be a
flashing taskbar button)`; s2 saw two prompts wait unanswered as a flashing
button. SHELLEXECUTEINFOW.hwnd is GetConsoleWindow() so that the consent can
come to the foreground (fact n probes it under Windows Terminal).

**B3 — Recursion is unrepresentable.** The hidden entry runs runCli with
`epNever`, so `elevation()` can never return evRelaunch there. A hidden-mode
child that is not elevated (the dialog was answered by a token that is not
an administrator's, or the exe was started by hand) takes the refusal of
section B6 with its own words: `the elevated relaunch did not receive an
administrator token`. The rule is: at most one relaunch per run.

**B4 — The stop channel and parent death.** One handler, one mode.
interrupt.nim gets a waiter mode: an atomic set before ShellExecuteExW,
minted as a `Yielded {.requiresInit.}` token by `yieldStop()` (rules.list
holds the requiresInit mutation as for Clearance). In that mode CTRL_C and
CTRL_BREAK set a manual-reset stop event the parent created, and the handler
returns TRUE; CTRL_CLOSE returns FALSE, so the default ends the parent while
the child's own 4.5 s close-hold (interrupt.nim), which RFC-0003 certified,
is what protects the device. The event's handle value is in `Relaunch`; the
child duplicates it and treats it as a stop source that **sets the flag
only**: it is never counted as a second press, so a native press plus the
event cannot trip the hard-kill override (interrupt.nim:116-117). A press
latched during the consent wait is honoured: if the stop was set before the
launch returns, the event is set before the child adopts, so the child stops
at once. Parent death: adoptParent opens the parent with SYNCHRONIZE as well,
and the parent handle signalling raises the ordinary stop, an orderly flush
and unlock and exit 4; this needs a non-console stop entry in interrupt.nim.
A parent already dead at adoption ends the child before it touches anything.
Fact l probes whether the `runas` child is in the parent's process group or
job (which would change what a console event reaches).

**B5 — The wire and the child's result.**

- **The `Relaunch` object** replaces five loose parameters and a `k=v`
  environment run: the parent pid; the parent's creation time
  (GetProcessTimes, checked in the child against pid reuse); per stream a
  `StdSource` variant `sdConsole | sdAbsent | sdParent(value: ParentHandle)`
  with `ParentHandle` a distinct uint; the stop-event handle value; the cwd;
  the trace path; the progress interval as an Option. `func header(r):
  string` gives one `--elevated=<fields>` argument and the two path
  arguments. lpParameters is `header & " " & tailAfterProgram(
  GetCommandLineW())`, so the user's arguments are the exact bytes the
  parent received, parsed by the same CommandLineToArgvW in the child.
  `func decode(args): Result[(Relaunch, seq[string]), UsageError]` reads it
  back; the user's arguments are positional after the header, so `--` or
  `--elevated` as a user argument is no special case. The only quoting left
  is the two paths (the trailing-backslash hazard; vectors in s3a). The parent
  refuses with words when the joined line exceeds 32767 UTF-16 units,
  ShellExecuteEx's lpParameters limit (fact m measures it).
- **No environment write in the child.** The trace path and the progress
  interval travel by value as an `Ambient`, read once at entry (in the
  parent from the environment, in the child from `Relaunch`) and passed into
  runCli/runCopy, newTracer (tracewriter.nim:83-87), initProgress and the
  seam build (cli.nim:173, faults.nim:67). Nim's getEnv may not observe
  SetEnvironmentVariableW; by-value makes the question moot.
- **Paths.** The parent absolutises file operands, the cwd and the trace
  path. A path on a mapped network or subst drive (per logon session, so
  invisible to the elevated token without EnableLinkedConnections) is passed
  as its UNC or final path, or refused up front with words naming that
  (fact k is the operator vector).
- **The hidden entry** is dispatched in windd.nim before operands.parse, not
  a Switch and never in help or the synopsis: `case entryOf(args)` (pure) of
  `enUser` runs `runCli(args, ambientFromEnv)`, of `enElevated` runs
  `adoptParent`, then `runCli(userArgs, ambient, policy = epNever)`. The
  dispatch moves out of isMainModule into `cli.runMain(args, adopt:
  Adopter)` so the container drives it with a fake adopter.
- **`adoptParent(r): Result[Adopted, AdoptFailure]`**, with `Adopted
  {.requiresInit.}` the evidence runCli needs and `AdoptFailure` naming the
  step and the Win32 error. A redirected stderr is pulled before FreeConsole,
  so a failure can still be written. Before opening the parent the child
  enables SeDebugPrivilege on its own token (best effort; the holder walk
  enables it in the same process anyway), because over the shoulder the
  parent belongs to another user and PROCESS_DUP_HANDLE needs it
  (D-over-the-shoulder). The parent check: the parent pid is the
  child's own parent pid (ProcessBasicInformation; fact l probes that appinfo
  parents the `runas` child to the caller) and the creation time matches
  `Relaunch`'s; images are compared by file identity (identity.nim), not path
  strings. The parent handle is held in an Owned (win32own.nim). The std
  handles are stale after AttachConsole (s2 outcome), so each sdConsole
  stream is reopened as CONIN$ or CONOUT$ and SetStdHandle'd.
- **Over the shoulder** (D-over-the-shoulder). `Adopted` carries whether the
  child's TokenUser SID equals the parent's (OpenProcessToken on the parent
  handle). When it differs, the child writes one stderr line before anything
  else, `windd: running as <DOMAIN\user> (approved over the shoulder); files
  it creates belong to that user`, and its first trace line carries
  `user=other`. Nothing else changes: every path already crossed by value and
  absolutised, mapped and subst drives as UNC, and Ambient carries the trace
  path and interval, so the administrator's profile, environment and drive
  map are never consulted. A same-user relaunch prints no note and its trace
  line carries `user=same`.
- **The child's result.** The child reports an adoption failure by a reserved
  exit code encoding the step. The parent, the only process with a console at
  that point, translates it with `func childEnd(raw: uint32): ChildEnd`
  (pure): `ceExited(class: ExitClass)` derived from the enum so later exit
  codes pass; `ceNotAdopted(step)`; `ceNoResult` for any code outside the
  table, including a crash status and 0xC000013A. The last two are exit 2
  with `the elevated run ended without a result (code N)` or `the elevated
  run could not attach (step, error N)`. This is the stated exception to
  "the parent prints nothing after the launch". A NULL hProcess on TRUE is a
  setup failure. The old 259 (STILL_ACTIVE) arm is dead after an unbounded
  wait and is dropped.

**B6 — The failures are exit 2, not new arms.** A Refusal is `sbRefused`,
which is exit 1 (setback.nim:36-42). The early refusal and the declined
dialog are failures: `sbFailed` with op opOpen, the role from the verdict,
an oOwn cause (`needs an administrator token`) or Win32 1223 for a decline,
and the sudo remedy as the hint, so errors.exitCode gives 2 with no new arm.
`wElevationDeclined` is not a Why arm.

**B7 — The remedy text.** `SudoState = enum ssAbsent, ssDisabled,
ssNewWindow, ssInputClosed, ssInline`; the pure `sudoStateOf(exePresent:
bool; policy, setting: Option[uint32]): SudoState` has unit vectors,
including the Policies key (fact g: whether it overrides or caps the
setting). `remedy(s, commandLine): string` in errors.nim is the single text
for the early refusal, the decline, the no-desktop refusal and the late open
backstop (errors.nim:202's bare hint becomes remedy's). `commandLine` is the
raw GetCommandLineW text, which keeps `.\windd.exe` as invoked, so no shell
quoting function is needed and sudoCommand is dropped; the hint promises a
shell-pasteable line only when the line has no cmd or PowerShell
metacharacters, otherwise it prints the plain words. The Settings remedy is
`sudo config --enable normal` (no English UI path). `WinddError.hint`'s
rendering rule: the first line follows `; ` on the message line; each further
line is its own stderr line, indented two spaces, with no trailing newline.

**B8 — The trace.** admitOperands returns the two probe events as values and
emits nothing. runCopy computes the verdict, then opens the tracer and emits
them (evProceed, evRefuse), or opens nothing (evRelaunch); newQueue and the
waker move below the verdict, so the waiting parent holds no port. The
child's first trace line is `elevate via=relaunch parent=<pid>`. A declined
or failed launch appends `elevate outcome=declined|failed code=N` from the
parent (the child never ran, so the file still has one writer). An
elevated-prompt run's trace is unchanged.

**The phases, with the process that runs each step:**

| Step | Parent (medium IL, the console's owner) | Child (high IL, attached to that console) |
|---|---|---|
| 1 resolve, 2 probe both operands, the source access check | yes (the verdict's inputs) | yes, again: the child is the same cli on the same arguments, and authoritative |
| the verdict | evRelaunch: one stderr line, `runas`, then waits; evRefuse: the refusal | `epNever`: evProceed when elevated, else the refusal |
| adoption | — | parent check; stderr pull; FreeConsole; AttachConsole; CONIN$/CONOUT$; DuplicateHandle; cwd; stop sources |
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
  chain (c2) is unbroken and gains no constructor; `Adopted` and `Yielded`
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
- **stdio and RFC-0006.** The contract: redirected stdio crosses by value
  (`sdParent`), so `-` endpoints work through the relaunch (a `-` source
  reads the parent's stdin handle, a `-` target writes the parent's stdout).
  A console handle crosses as `sdConsole`: the child reopens CONIN$ and
  CONOUT$. The confirmation source for a piped stdin is RFC-0006's decision,
  not this RFC's; RFC-0006 s1 gains a through-the-relaunch pipe vector (a
  note to carry into 0006, not an edit made here).
- **The holder walk** runs in the child with SeDebugPrivilege enabled there
  (c3), as it does from an elevated prompt.
- **0002's properties that hold unchanged:** property 1 (lock and dismount
  before the first write, held to the last flush) and property 2 (no write
  to a system-role disk; the pin re-check on the write handle) run in the
  child as the same code; the phase order's four points; the exit table,
  mirrored by the parent; `interrupted before the copy started` for a stop
  before the copy, printed by the child in the shared console.
- **0007's rules.** elevate.nim and relaunchargs.nim are pure (poison, tags,
  effect, strict rows); relaunch carries a raises row; the handler-thread
  rule (0007 A) holds: the waiter handler touches nothing but an atomic, an
  event handle and a return value.
- **0008.** Order: 0009 s1 lands before 0008 s3 moves elevation.nim and
  interrupt.nim. elevation.nim moves to `platform/windows` with
  `isPrivileged()` as the contract; elevate.nim and relaunchargs.nim are pure
  and stay core; relaunch.nim is a Windows module and moves with the
  adapter; the sudo texts sit behind 0008's `words` capability; 0008's
  process row gains `token`, `sudoState` and `launch` (the three ports of
  `ElevationPorts`). A POSIX arm of the relaunch would be `sudo` or `doas` of
  the same arguments, which is why the wire module is core.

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
progress interval, and then the user's arguments. `adoptParent` attaches only
to its own parent: the parent pid is the child's own parent pid, the
creation time matches, the image is the same file by identity, and a hidden
line with any other shape is a usage refusal. The dialog's details show the
exe path and the full command line, operands included, which neither A nor
sudo's own dialog shows. The exposure every inline design shares (c15): while
the elevated child reads the confirmation token from the shared console,
another medium-IL process in the session could type into it or read it;
windd reads one line there, and none under `--yes`. The elevated prompt the
user would otherwise have opened is a high-IL console that medium processes
cannot drive, so a user who cares more about that than about one dialog has
`--no-elevate` and the words. A standard user typing an administrator's
credentials makes the child run as another user; that is supported
(D-over-the-shoulder): SeDebugPrivilege is enabled in the child before the
parent open, the child names the user it runs as, and no path depends on the
administrator's logon session. sudo for Windows refuses this case by SID;
windd accepts the extra surface so the managed-machine standard user is not
left on the old path.

**Mark of the web.** A downloaded windd.exe carries a Zone.Identifier
stream. Whether `runas` of such an unsigned exe adds a security-warning or
SmartScreen dialog beyond the UAC consent is fact j; if it does, the launch
passes SEE_MASK_NOZONECHECKS (the image is already running, so the check
protects nothing). The operator run of the definition of done uses a
MOTW-tagged copy.

**Antivirus.** A hidden self-`runas` followed by raw disk writes from an
unsigned exe is an antivirus false-positive profile. It is a risk and a
release checklist item (a scan of the release exe and a recorded verdict
from the engines Windows ships with); signing is a later RFC.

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
| New code | one predicate, one registry read, texts | COM server, registration, interface, lifetime, a console channel | wire, pipe, validation, lease split, adoptDevice, spike | args module, attach-and-adopt, a waiter, spike | A plus B or C |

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
| f | On the windows-2025 runner (elevated, UAC off), `runas` from an elevated process starts the child without a dialog and the child attaches, so the seam exe's relaunch runs in CI | the relaunch vectors are a local operator run only, recorded in the handoff | s1-probe (a host.yml dispatch), used by s5b |
| g | `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Sudo\Enabled` holds 0 to 3 as c8 reads from sudo's source; whether the Policies key overrides it or caps it; the dev host and the runner report what Settings shows | the hint tests sudo.exe's presence only and names inline mode unconditionally | s1-probe |
| i | `runas` from an OpenSSH session and from a non-interactive scheduled task: what ShellExecuteExW returns and whether any dialog or desktop exists | none needed: the interactive pre-check (B2) makes the product independent of it | s1-probe |
| j | `runas` of a Zone.Identifier-tagged unsigned exe adds a security-warning or SmartScreen dialog beyond the UAC consent | pass SEE_MASK_NOZONECHECKS | s1-probe; the operator run |
| k | A path on a mapped network or subst drive is invisible to the elevated token (per logon session, no EnableLinkedConnections) | the parent passes the UNC or final path, or refuses up front with words | the operator run |
| l | The `runas` child's parent pid (ProcessBasicInformation) is the caller's, and whether the child is in the caller's process group or job | the parent check compares the creation time and image only; the stop channel assumes nothing about the group | s1-probe |
| m | ShellExecuteExW's lpParameters limit: the length at which it fails, and with which code | refuse at 32767 UTF-16 units with words | s1-probe |
| n | With hwnd = GetConsoleWindow(), the consent prompt comes to the foreground under Windows Terminal and conhost | the one stderr line of B2 says it may be a flashing button | s1-probe (operator) |
| o | Over the shoulder: the elevated child of a standard user, approved with an administrator's credentials, opens the parent for PROCESS_DUP_HANDLE and SYNCHRONIZE once SeDebugPrivilege is enabled, AttachConsole succeeds across the two users, and OpenProcessToken on the parent reads its SID | the over-the-shoulder case refuses with words naming the step (the AdoptFailure path), and D-over-the-shoulder is reopened | s1-probe (a local standard-user account) |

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

- **Container.** t_elevation_hint (s1a: the truth table, the sudoStateOf
  vectors, the remedy texts), t_errors_render (the hint rule),
  t_relaunch_args (s3a, pure, in pureTests), t_relaunch_cmdline (s3a: the
  header and path vectors through CommandLineToArgvW), t_cli_install (s1b:
  fake ElevationPorts; s3b: the hidden entry through a fake adopter),
  tests/e2e/t_relaunch_self (s3b: the seam exe relaunches itself under
  conpty.nim), t_relaunch_wait (s4: the test launcher and the stop rows),
  t_golden and t_golden_trace (elevated runs unchanged), t_golden (the help
  golden: s1c and s6). rules.list rows for elevate and relaunchargs (pure
  set) and relaunch (raises), and the requiresInit mutations for `Adopted`
  and `Yielded`. The seam-build equivalence lint (0007 s2b) reads the seam
  exe's test marker beside `cancelRounds`: both under -d:winddUnitHooks.
- **Host, on the runner.** unelevated_errors.ps1 (s1b's demoted vectors;
  from s4 every existing demoted vector passes `--no-elevate`, and the
  script says which vectors expect a relaunch), device_write_e2e.ps1
  `-ViaRelaunch` (s5b, with the seam exe: fact f), device_guard_e2e.ps1 (s5b:
  the relaunched refusal), fixture_selftest.ps1 (s5a). bench/relaunch_spike.ps1
  is under bench/, so it is not in host.yml's exact set; one dispatch step
  runs its `-Runner` mode (fact f).
- **Host, operator only.** The real UAC dialog from an unelevated shell
  (DoD 4) with the release exe, under conhost and Windows Terminal, with a
  MOTW-tagged copy: no CI runner can click it; a bench script prints the
  table and the handoff records the dialog and the run.
- **Bench.** DoD 5, an operator run, once, at close-out.

## Order

1. s2 (the spike; its outcome is above)
2. s1-probe (the facts that fix the verdict's texts and the wire)
3. s1a (pure), s1b (wired, the first property producer), s1c (`--no-elevate`)
4. s3a (the wire), s3b (the thin end-to-end relaunch, the second producer)
5. s4 (the failure paths and the stop rows)
6. s5a (the driver), s5b (the host plumbing)
7. s6 (words) last

Hot files: cli.nim (s1b, s3b), elevation.nim (s1b), errors.nim (s1a, s1b),
interrupt.nim (s3b), windd.nim (s3b), operands.nim and help.nim (s1c, s6),
rules.list (s1a, s3a, s3b), unelevated_errors.ps1 (s1b, s4).

**Open note for RFC-0008 (edit 0008 later; this RFC changes only itself).**
0009 s1 lands before 0008 s3 moves elevation.nim and interrupt.nim; the sudo
texts sit behind 0008's `words` capability; 0008's process row gains `token`,
`sudoState` and `launch`; elevate.nim and relaunchargs.nim are core,
relaunch.nim moves with the adapter. A note for RFC-0006: s1 adds a
through-the-relaunch pipe vector.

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
