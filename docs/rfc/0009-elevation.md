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
id    = "s1"
title = "Fail fast: an unelevated run that names a disk or volume ends after the zero-access probes, before the source open, the inventory and the prompt, with the command that would succeed"
state = "pending"
gate  = "tests/host/unelevated_errors.ps1"
body  = "Produces the load-bearing property in its baseline form and ships whatever the fork decides. Today an unelevated `windd if=image of=disk:2` resolves, probes, opens the source, enumerates (every disk reads `unread`), prints the disk block, asks for the token, and only then fails at the write-open with error 5 and `run from an elevated prompt` (cli.nim admitOperands, confirmDevice, writeDevice; elevation.deviceOpenFailure). New pure predicate `needsElevation(src, dst: Probed): bool` in admit.nim: true when either probe is `obStorageDevice` (probetypes.nim), except a CD or DVD device type on the source side if fact h holds. cli.admitOperands asks it after the two probes and before `openSourceStep`, once, with `processIsElevated()` (elevation.nim: an unknown token reads as elevated, so the check fails open to today's path, as the hint does). The refusal is exit 2 (`ecOpen`, the class the late failure has today, so no exit code moves), about rDst (rSrc when only the source is a device), and its hint is chosen by `sudoState()` in elevation.nim, one registry read of `HKLM\\\\SOFTWARE\\\\Microsoft\\\\Windows\\\\CurrentVersion\\\\Sudo\\\\Enabled` (0 or absent: disabled, 1: new window, 2: input closed, 3: inline; the Policies key overrides) plus GetFileAttributesW on `%SystemRoot%\\\\System32\\\\sudo.exe`: inline gives `run from an elevated prompt, or: sudo <the command line as typed>`; new-window or input-closed gives the same plus one line, `sudo is in new-window or input-closed mode: the confirmation needs this window (once, from an elevated prompt: sudo config --enable normal), or pass --yes`; sudo.exe present but disabled gives the same plus `enable sudo in Settings > System > For developers`; no sudo.exe (Windows 10, Server) gives today's words. The pure `sudoCommand(args: seq[string]): string` quotes an argument with a space or a quote the way CommandLineToArgvW reads it back, with vectors in t_elevation_hint. `list` is untouched (help.nim: `no elevation needed`). The probe trace lines stay (written before the check), so a trace of a refused run shows both probes and no `open`. The late hint stays as the backstop for what this check cannot see (a volume whose image file's DACL refuses the probe itself: unelevated_errors.ps1's s20 vectors). Gates: t_elevation_hint (the predicate's truth table over kind, device type and role; the quoting vectors; the four hint texts over a SudoState value), and unelevated_errors.ps1's demoted vectors, which gain: the refused run's trace has no `open role=src` line, its stderr names the host's sudo state (the script reads the same registry value as its oracle), and the exit is 2; the s20 volume vectors keep their words. Probe first: fact h. Modules: admit.nim, elevation.nim, errors.nim (the texts), cli.nim, help.nim if the exit-2 line moves (t_golden then regenerates and says so). Needs: none. Gate: tests/host/unelevated_errors.ps1."

[[slice]]
id    = "s2"
title = "Spike, host: a hidden `runas` relaunch of windd attaches to the parent's console, reads the token, prints progress, takes Ctrl+C, and pulls the parent's redirected handles"
state = "pending"
gate  = "tests/host/relaunch_spike.ps1"
body  = "Settles facts a to e before relaunch.nim is written; half a day. A new host script (elevated; Demote.psm1 for the medium-IL parent) drives a throwaway `-d:winddSpike` build with a `--spike-attach <parent pid> <h0> <h1> <h2>` mode that does what s3's child will do: FreeConsole, AttachConsole(pid), for each handle value that is not 0 OpenProcess(PROCESS_DUP_HANDLE) on the parent and DuplicateHandle the value into itself and SetStdHandle, then prints a line to stdout and stderr, reads one line with ReadConsoleW, prints GetConsoleScreenBufferInfo's width, sleeps in 200 ms steps for 5 s printing a tick, installs a console control handler that prints `ctrl` and exits 4, and prints its cwd and the value of WINDD_TRACE. The demoted parent (pwsh with a C# body) starts it with ShellExecuteExW `runas`, SW_HIDE, SEE_MASK_NOCLOSEPROCESS|SEE_MASK_NOASYNC, its own pid and its std handle values (0 for a console handle, which cannot cross processes), lpDirectory set to a chosen cwd, with a handler of its own that returns TRUE for Ctrl+C, and waits on hProcess. Vectors, each under conhost, Windows Terminal and ptyrun's ConPTY (fixture_selftest's driver): the child's lines appear in the parent's console; a typed line reaches the child; the width is the console's; Ctrl+C in the console reaches the child (exit 4) and the parent survives its wait and reads the code; with stderr redirected to a file the child's stderr lands in that file and its stdout still reaches the console; a declined dialog (the operator clicks No once, recorded) gives FALSE with 1223; the child's cwd is lpDirectory and WINDD_TRACE is or is not inherited (fact e). On the runner UAC is off, so the dialog vectors are the operator's; the rest run there (fact f). The outcome is recorded in this RFC's facts table and in s3's brief. If attach fails under any of the three hosts, or Ctrl+C does not reach the child, the recommendation moves to elevation-path.B and s3 to s5 are rebriefed as the handle broker (section B says what that is). Needs: none (ordered after s1 so the baseline ships first). Gate: tests/host/relaunch_spike.ps1."

[[slice]]
id    = "s3"
title = "The relaunch: `--elevated` hidden mode, the child attaches and adopts the parent's handles and facts, and runs the same cli"
state = "pending"
gate  = "tests/unit/t_relaunch_args.nim"
body  = "Pure half, relaunchargs.nim (the pure rules.list set): `relaunchArgs(parentPid: uint32; std: array[3, uint]; cwd: string; env: seq[(string, string)]; args: seq[string]): seq[string]` builds the child's argument list `--elevated <pid> <h0> <h1> <h2> <cwd> <k=v>... -- <the user's args>` and `parseRelaunch(args): Result[Relaunch, Refusal]` reads it back; the quoting for one Windows command line is s1's `sudoCommand` rule, moved here and shared. Every field round-trips, including an argument that is `--` or starts with `--elevated`; a malformed hidden line is a usage refusal, never a Defect. The env facts are the two variables windd reads, WINDD_TRACE and the progress interval (tracewriter.nim, cli.startRunning), passed by value so the child never depends on what `runas` inherits (fact e). I/O half, relaunch.nim (a raises row): the child side `adoptParent(r: Relaunch): Result[void, Cause]` does FreeConsole, AttachConsole(pid) (a parent with no console gives ERROR_INVALID_HANDLE and is fine: every std handle is then a duplicated pipe or file), OpenProcess(PROCESS_DUP_HANDLE|PROCESS_QUERY_LIMITED_INFORMATION) on the parent, checks the parent's image path is its own (QueryFullProcessImageNameW: a hidden mode started by anything but windd exits 1 having attached nothing), DuplicateHandle for each non-zero std value and SetStdHandle, SetCurrentDirectoryW(cwd), SetEnvironmentVariableW for each fact; then windd.nim calls runCli with the user's args exactly as an elevated prompt would have, so the device run, the guard, the prompt, the progress, the trace, the holder walk and Ctrl+C are the code that exists, elevated, in the user's console. Container gate: t_relaunch_args (pure) and t_cli_install gains a row that `--elevated` with other operands or without its fields is usage. Needs: s2. Gate: tests/unit/t_relaunch_args.nim."

[[slice]]
id    = "s4"
title = "The parent launches once and waits: ShellExecuteEx `runas`, a declined dialog is exit 2 with the command that works, Ctrl+C belongs to the child, and the exit code is the child's"
state = "pending"
gate  = "tests/unit/t_relaunch_wait.nim"
body  = "relaunch.nim's parent side: `relaunchElevated(args, stop): Result[int, Setback]` builds the child line (relaunchargs) with its own pid, its three std handle values (0 for one GetConsoleMode accepts: console handles cannot cross), GetCurrentDirectoryW and the env facts; CoInitializeEx(APARTMENTTHREADED|DISABLE_OLE1DDE) as ShellExecuteEx asks; ShellExecuteExW with `runas`, SW_HIDE, SEE_MASK_NOCLOSEPROCESS|SEE_MASK_NOASYNC|SEE_MASK_FLAG_NO_UI (security prompts are exempt from NO_UI), lpFile = GetModuleFileNameW, lpDirectory = the cwd; FALSE with 1223 is `wElevationDeclined` (a new Why arm, sided rDst, exit 2) whose remedy is s1's words; any other failure (no interactive desktop, a policy) is a setup failure with its code, the same words. Then the parent is a waiter: it replaces windd's stop handler with one that returns TRUE for CTRL_C and CTRL_BREAK (the child, attached to the same console, handles them and exits 4; the system ends both on CTRL_CLOSE), prints nothing, and WaitForSingleObject on hProcess without bound (the child's own regions and shield are the stop machinery now); GetExitCodeProcess is the parent's exit code; a child that ended with no code, or 259, is exit 2 `the elevated run ended without a result`. cli.runCopy: when `needsElevation` holds and the token is not elevated and `--no-elevate` is absent, after the two probes (so the trace, if any, has them from the parent? No: the child writes the trace, with its own probes; the parent writes no trace line and does not open the trace file: tracerFromEnv moves after the branch) the run returns relaunchElevated's code. An elevated run never relaunches. Container gate: t_relaunch_wait with a test launcher (`Launcher` proc field: the product's is ShellExecuteEx, the test's is CreateProcessW of the test exe in a `--elevated`-shaped child that exits with a chosen code, or never starts, or is killed), covering the mirrored code, 259, the missing code, a launcher that reports 1223 (the Setback and its words) and that the waiter's handler returns TRUE. Host: unelevated_errors.ps1 gains a demoted vector with `--no-elevate` that still fails fast. Probe first: facts c and f. Needs: s3. Gate: tests/unit/t_relaunch_wait.nim."

[[slice]]
id    = "s5"
title = "The property end to end on the host: a demoted windd writes a VHD through the relaunch, byte-exact, with the token typed and Ctrl+C taken in the user's console"
state = "pending"
gate  = "tests/host/device_write_e2e.ps1"
body  = "device_write_e2e.ps1 gains `-ViaRelaunch` vectors, run on the elevated runner with `--elevate=force` (a switch that exists only under -d:winddUnitHooks, like `cancelRounds`, and makes an elevated parent take the relaunch path; the runner has UAC off, so `runas` starts the child with no dialog, fact f): the same image written to the fixture VHD through ptyrun (the driver 0002 s10a built, so the parent is a console process the child can attach to), the same byte-exact readback as s11, the same trace order (`xfer` < every `lock` < `dismount` < `flush` < `update` < every `unlock`) in the trace file the child wrote at the path the parent passed, the token typed into ptyrun's console and read by the child, Ctrl+C at the prompt exits 4 with no `lock` line and the parent's code is 4, `--yes` with stderr redirected to a file leaves the `locked and dismounted` line and the summary in that file, and the elevated vectors of the script unchanged (no relaunch, byte-identical). device_guard_e2e.ps1 gains one row: a system-disk spelling through the relaunch is refused by the child's guard with exit 1 and no `open role=dst`, mirrored by the parent. A demoted parent through the real UAC dialog is the operator's local run (DoD 5), recorded in the handoff with the dialog's title, publisher line and details text. Needs: s4. Gate: tests/host/device_write_e2e.ps1."

[[slice]]
id    = "s6"
title = "Decline, absence and words: `--no-elevate`, help, the exit table, and this RFC's facts recorded"
state = "pending"
gate  = "tests/unit/t_golden.nim"
body  = "operands: `--no-elevate` (a flag) makes an unelevated device run take s1's refusal instead of relaunching: for scripts that would rather fail than prompt. help.nim: one line under the device section (`an unelevated run asks once, through the UAC dialog, and continues in this window; --no-elevate refuses instead`), the exit-2 doc line gains `an elevation the user declined`; the help golden regenerates and the slice says so. The hidden mode is not in help: it is spelled in this RFC and in relaunchargs.nim's doc comment. docs: this RFC's facts table records s2's and s4's outcomes; the handoff carries the UAC dialog text for the unsigned exe and the sudo-state oracle unelevated_errors.ps1 uses. Needs: s5. Gate: tests/unit/t_golden.nim."

[[decision]]
id       = "D-elevation-path"
title    = "An unelevated device run relaunches windd elevated through runas, hidden, and the child attaches to the user's console (elevation-path.C)"
resolves = ["elevation-path"]
state    = "accepted"
body     = "Corey, 2026-11-28, after the s2 spike (8b1f367). Facts a to e held under ConPTY, conhost and Windows Terminal: the hidden runas child FreeConsoles, AttachConsoles to the medium-IL parent, reads a line, writes, reports the width, takes a real Ctrl+C (exit 4) while the parent's TRUE-returning handler survives to read the code, pulls a redirected stderr by DuplicateHandle, and a declined dialog returns 1223. WINDD_TRACE is not inherited through runas, so s3 passes the env facts by value as specified. B (the handle broker) is not needed; s3 to s5 proceed as written."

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
cost  = "AttachConsole from high to medium IL is undocumented either way and relied on by two shipped tools (s2 measures it under conhost, Windows Terminal and ConPTY); the copy runs elevated, as from an elevated prompt; a redirected std handle is pulled from the parent by value (console handles cannot cross, attach replaces them); cwd and the two env facts are passed explicitly because what `runas` inherits is unsettled; a hidden second windd.exe during a device run; the parent is a waiter whose Ctrl+C handler returns TRUE, an exception to the per-call region rule that the RFC states; the WINDD_TRACE file is written by the child with the parent's path. Over-the-shoulder works by accident (the child attaches by pid, not by SID) and is not promised."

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
+++

# RFC-0009 — Elevation: fail fast with the command that works, then obtain the token once and keep the user's console

**Depends on:** RFC-0002 (in flight: the guard, the confirmation, the write
session, the lock adapter and the holder walk are what the elevated process
runs; `blocked_by` carries `0002`, and s1 alone could land beside 0002's
last slices because it touches only cli.admitOperands, admit, elevation and
errors). **Blocks:** nothing named. RFC-0008 moves elevation.nim and
interrupt.nim under `platform/windows` (0008 s3); this RFC's new modules land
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

This RFC does two things. **s1, which ships regardless:** the run learns it
is unelevated right after the zero-access probes, before anything is opened,
listed or asked, and ends with the exact command that works: `sudo windd ...`
when the host has sudo for Windows in inline mode, the one-line change when
it has sudo in another mode or disabled, the elevated-prompt words on
Windows 10 and Server. **Then the fork `elevation-path`:** how windd obtains
the token itself. Four options are weighed with sources: a registered COM
elevation-moniker server (A, the operator's lean), a self-relaunched handle
broker over a pipe (B, the brief's alternative), a self-relaunch whose
elevated child attaches to the parent's console and runs the whole session
(C), and the moniker as B's launcher (D). The evidence recommends **C**: it
is the mechanism sudo for Windows ships (c6) and gsudo ships (c7), it leaves
RFC-0002's chain whole in one process, and it costs about a tenth of B. B is
sound on the sources (c10, c11) and is the fallback if s2 shows AttachConsole
failing under any console host. A loses on an HKLM registration pinned to
the exe's path, an install step, a persistent elevation entry point, and
the fact that it buys no console (c12, c14).

It does not sign the exe, ship an installer, or change what an elevated run
does: an elevated run never relaunches and its output is byte-identical.

## Gating

This RFC starts when RFC-0002 is complete (`blocked_by`), except that s1 is a
leaf (admit.nim, elevation.nim, errors.nim, cli.admitOperands, help.nim) and
may be scheduled beside 0002's documentation slices in its own worktree if
Corey wants the baseline out first; its gate is a host script 0002 does not
edit. s3 and s4 edit cli.runCopy and windd.nim, which 0002's tail does not
touch, but they are ordered after 0002 so the host gate (s5) runs against a
finished device-write path. RFC-0008 waits on 0002 too; whichever of 0008
and 0009 runs first, the other moves or classifies the new modules
(relaunchargs.nim pure and core; relaunch.nim a Windows I/O module) as 0008
section E says.

## Load-bearing property

**A run that will need an elevated token finds out after the zero-access
probes and before it opens, lists or asks anything, and the user's next
keystroke is never wasted: under s1 the run ends there with the command that
would succeed; under the fork's choice the run obtains the token there, once,
and continues in the user's own console with the confirmation, the progress,
the trace and Ctrl+C unchanged.** An elevated run is unchanged, byte for byte.

| Rule | Slice | Enforced by | Red when removed |
|---|---|---|---|
| An unelevated device run makes no call past the probes before it refuses or relaunches: no `open role=src`, no inventory, no prompt in the parent | s1, s4 | `needsElevation` asked in cli.admitOperands between the probes and the source open; the parent opens no trace file and emits nothing after the launch | unelevated_errors.ps1 (demoted vectors: stderr, exit 2, no `open` in the trace); t_elevation_hint (the predicate's truth table) |
| The refusal names a command that works for the host's sudo state | s1 | `sudoState()` reads the registry value and the exe; four texts; `sudoCommand`'s quoting | unelevated_errors.ps1 (the stderr vector against the same registry oracle), t_elevation_hint (texts and quoting) |
| An elevated run never relaunches and prints the same bytes | s4 | cli.runCopy branches on `processIsElevated()` first; the goldens | t_golden, t_golden_trace, device_write_e2e.ps1's elevated vectors |
| The child is the same windd on the same command: args, cwd and env facts by value, the guard, the prompt, the session and the trace are the existing code | s3 | `relaunchArgs`/`parseRelaunch` round-trip; windd.nim calls runCli with the user's args after `adoptParent` | t_relaunch_args (round-trip, including `--` and `--elevated` as user arguments); device_write_e2e.ps1 `-ViaRelaunch` (byte-exact, trace order) |
| The console is the user's: the child attaches to the parent's console, pulls the parent's redirected std handles, and the parent prints nothing after the launch | s3, s4 | FreeConsole, AttachConsole(pid), DuplicateHandle by value, SetStdHandle; the parent's post-launch path is a wait and an exit | relaunch_spike.ps1 (fact a), device_write_e2e.ps1 `-ViaRelaunch` (the token typed, stderr to a file) |
| Ctrl+C is the child's: the parent's handler returns TRUE while it waits, and the parent's exit code is the child's | s4 | the waiter's handler; GetExitCodeProcess | t_relaunch_wait (the mirrored code, 259, the missing code), device_write_e2e.ps1 (Ctrl+C at the prompt exits 4 in both) |
| One dialog per run; a declined dialog or a session with no desktop ends with s1's words | s4 | ShellExecuteEx once; 1223 is `wElevationDeclined` with the hint | t_relaunch_wait (a launcher that reports 1223) |
| The hidden mode runs only what its command line says and attaches only to a windd parent | s3 | `parseRelaunch` refuses any other operand beside `--elevated`; `adoptParent` checks the parent's image path | t_cli_install (usage rows), t_relaunch_args |

Test/CI only: the test launcher seam in t_relaunch_wait and the
`--elevate=force` switch (both under -d:winddUnitHooks). Everything else is
code on the path that ships.

The slice that produces the property first is **s1**. s2 is the spike that
decides between C and B; s3 to s6 build the recommendation.

## Definition of done

From a worktree at the certified sha:

1. unelevated_errors.ps1's demoted vectors show: a device run refused after
   the probes with exit 2, a trace with two `probe` lines and no `open`, and
   stderr matching the host's sudo state (the same registry value as the
   oracle); the s20 volume vectors unchanged.
2. relaunch_spike.ps1's result table is recorded in the Facts table (facts a
   to e) and the fork is decided (`quipu decide elevation-path`), with s3 to
   s5 rebriefed for B if a fails.
3. t_relaunch_args, t_relaunch_wait, t_cli_install and t_elevation_hint
   green in the container; `dev.ps1 rules` green with rows for the two new
   modules.
4. device_write_e2e.ps1's `-ViaRelaunch` vectors green on the elevated
   runner: byte-exact readback, the 0002 trace order, the token typed in the
   user's console and read by the child, Ctrl+C at the prompt exits 4 in the
   child and the parent, stderr redirected to a file carries the child's
   lines; device_guard_e2e.ps1's relaunched system-disk refusal.
5. A local operator run of a demoted `windd if=... of=disk:N` on a fixture
   VHD through the real UAC dialog, recorded in the handoff: the dialog's
   title, publisher line and details text; one prompt; the copy's exit 0;
   the same under Windows Terminal and under conhost.
6. `bench/checks.ps1` on a device target through the relaunch within the
   0007 bound of the elevated in-process run (the copy is the same code in
   the same kind of process; this item checks that the attach costs nothing
   measurable).
7. t_golden and t_golden_trace byte-identical for every elevated run; the
   help golden moved once (s6) and the slice says so.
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

- **s1 ships first and stays.** Whatever the fork chooses, the refusal after
  the probes with the command that works remains the path for `--no-elevate`,
  a declined dialog, a session with no desktop, and the late backstop.
- **The elevation check sits after the probes, not at resolve.** The probe is
  zero-access and works unelevated; it tells disk from CD-ROM (fact h) and
  gives the trace its `probe` lines; the cost is two opens that happen anyway.
- **The elevated process runs the guard and mints `Confirmed`.** Under C it
  runs everything; under B it would run everything but the copy. In no
  option does the unelevated side decide what may be written.
- **The child is told its facts, not left to inherit them.** cwd, the trace
  path and the progress interval cross on the command line by value;
  whatever `runas` inherits is not relied on (fact e).
- **The parent is a waiter.** After the launch it prints nothing, reads
  nothing, ignores Ctrl+C and mirrors the child's exit code. This is the one
  blocking call in windd that is not a cancellable region, and this RFC
  states it as such: the stop is the child's to finish.
- **No registration, no install step, no signature** in this RFC. A later
  RFC may sign the exe; that changes the dialog's colour and nothing here.
- **An elevated run is untouched.** No relaunch, no new line.

**Do not.**

- No `--elevate` operand that takes a value in the shipped build; the only
  user switch is `--no-elevate`. `--elevate=force` exists under
  -d:winddUnitHooks for the runner, like `cancelRounds`.
- No hidden mode that accepts an operand other than its own fields and the
  user's arguments after `--`, or attaches to a parent that is not windd.exe.
- No pipe, no wire protocol, no handle brokering unless the fork resolves
  to B or D.
- No COM in the tree unless the fork resolves to A or D.
- No reliance on `runas` inheriting the environment, the cwd or a std handle.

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

**What s2 measures for C (facts a to e):** AttachConsole from the hidden
`runas` child onto the medium-IL parent's console under conhost, Windows
Terminal and ConPTY; a typed line, the width, and Ctrl+C reaching the child
while the parent survives; redirected std handles pulled by value; what the
child inherits. Two shipped tools rely on the first (c6, c7); no Microsoft
page states it.

## B. The designs, in windd's terms

**C — attached relaunch (recommended).** Phase order (RFC-0002 Design) with
the process that runs each step:

| Step | Parent (medium IL, the console's owner) | Child (high IL, attached to that console) |
|---|---|---|
| 1 resolve, 2 probe both operands | yes (the probes give `needsElevation` its answer) | yes, again: the child is the same cli on the same args |
| needsElevation and not elevated | `runas` with its pid, std handle values, cwd, env facts, the args; then waits | FreeConsole; AttachConsole(parent); DuplicateHandle the redirected std handles; SetCurrentDirectory; the env facts; runCli |
| 3 open the source, places; 4 inventory and facts; 5 guard | — | yes |
| 6 confirmation | — (the console is shared; the parent reads nothing) | promptText, ReadConsoleW: the same blocking call and region as today |
| 7 to 16 the session: open, pin, plan, lock and dismount (holder walk on busy), re-check, copy, flush, update, unlock, close | — | writeSession, unchanged |
| 17 summary | — | yes |
| exit | GetExitCodeProcess, mirrored | its own |

Ctrl+C: the console delivers it to every attached process; the parent's
handler returns TRUE, the child's is interrupt.nim's. The trace: the child
writes WINDD_TRACE at the path the parent passed, so the file is one
process's, in order. The parent emits nothing after the launch: a second
`windd:` line from two processes is what this rule prevents.

**B — the handle broker (fallback).** The same launch; the broker probes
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

- **Who confirms.** Under C, the child: the prompt is printed to the
  attached console, the answer is read by the child's ReadConsoleW, and
  `answer` runs where `Clearance` is. The parent reads nothing. RFC-0002's
  `requiresInit` chain (c2) is unbroken and gains no constructor. Under B
  the parent would ask and the broker check, and the child would mint
  `Confirmed` from the parent's typed answer.
- **The guard runs where the facts are readable.** Unelevated, the
  inventory reads `unread` for most disks, which the guard refuses; so the
  guard cannot run meaningfully in the parent under any option. Under C it
  runs in the child as it does from an elevated prompt.
- **Regions.** The child's are the code that exists (c4). The parent's one
  blocking call after the launch, the wait for the child, is not a region
  on purpose: a press must reach the child, which stops in order and exits
  4, and the parent must still be there to mirror the 4. The parent's
  handler returns TRUE for CTRL_C and CTRL_BREAK; CTRL_CLOSE ends both.
  Before the launch the parent's two probes are regions as today.
- **The trace.** One WINDD_TRACE file, written by the child, at the path
  the parent read from its environment and passed by value. The parent
  opens no trace file (tracerFromEnv moves after the branch in runCopy), so
  the s11 order check runs on the child's file and the `probe` lines in it
  are the child's.
- **The holder walk** runs in the child with SeDebugPrivilege enabled there
  (c3), as it does from an elevated prompt.
- **0002's properties that hold unchanged:** property 1 (lock and dismount
  before the first write, held to the last flush) and property 2 (no write
  to a system-role disk; the pin re-check on the write handle) run in the
  child as the same code; the phase order's four points; the exit table,
  mirrored by the parent; `interrupted before the copy started` for a stop
  before the copy, printed by the child in the shared console.
- **0007's rules.** relaunchargs is pure (poison, tags, effect, strict
  rows); relaunch carries a raises row; the handler-thread rule (0007 A)
  holds: the parent's waiter handler touches nothing but a return value.
- **0008.** elevation.nim moves to `platform/windows` there (0008 s3) with
  `isPrivileged()` as the contract; `needsElevation` and relaunchargs are
  pure and stay core; relaunch.nim is a Windows module and moves with the
  adapter; a POSIX arm of the relaunch would be `sudo` or `doas` of the
  same args, which is why the args module is core.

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
capability to it. What C adds is a hidden mode whose fields are a pid to
attach to, three handle values to duplicate from that pid, a cwd, two env
facts and the user's arguments; `adoptParent` attaches only to a process
whose image path is its own, and a hidden line with any other shape is a
usage refusal. The dialog's details show the exe path and the full command
line, operands included, which neither A nor sudo's own dialog shows. The
exposure every inline design shares (c15): while the elevated child reads
the confirmation token from the shared console, another medium-IL process in
the session could type into it or read it; windd reads one line there, and
none under `--yes`. The elevated prompt the user would otherwise have opened
is a high-IL console that medium processes cannot drive, so a user who
cares more about that than about one dialog has `--no-elevate` and the
words. Over-the-shoulder (a standard user typing an administrator's
credentials) makes the child run as another user; the attach is by pid, so
it works, but the places check and the trace file are then the
administrator's view, and the RFC does not promise it.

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
| a | A windd started hidden by `runas` can FreeConsole and AttachConsole to the medium-IL parent's console under conhost, Windows Terminal and ConPTY, and then ReadConsoleW, WriteConsoleW and GetConsoleScreenBufferInfo work on it (c6 and c7 ship this; no Microsoft page states the IL rule) | elevation-path.B; its spike is the next slice | s2 |
| b | A Ctrl+C in that console reaches the attached child's handler thread (interrupt.nim) and the parent, whose handler returns TRUE, survives to read the exit code | the parent forwards a press by GenerateConsoleCtrlEvent to the child's process group, or B | s2 |
| c | ShellExecuteExW `runas` with SW_HIDE and SEE_MASK_NOCLOSEPROCESS starts windd.exe hidden with a process handle the parent can wait on, and a declined dialog returns FALSE with GetLastError 1223 (c9) | documented; the spike confirms the hidden console does not flash | s2, s4 |
| d | The child can OpenProcess(PROCESS_DUP_HANDLE) the medium-IL parent and DuplicateHandle a redirected std handle by value into itself (c11's direction) | the parent writes its redirected std handles' values and the child reopens the files by path from GetFinalPathNameByHandle, or stderr redirection is documented as unsupported through the relaunch | s2 |
| e | What the `runas` child inherits: whether WINDD_TRACE and the cwd come through; the child takes them by value regardless, so this fact only decides whether the test asserts a difference | none needed | s2 |
| f | On the windows-2025 runner (elevated, UAC off), `runas` from an elevated windd starts the child without a dialog, so `--elevate=force` exercises the whole relaunch in CI | the relaunch vectors are a local operator run only, recorded in the handoff | s5 |
| g | `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Sudo\Enabled` holds 0 to 3 as c8 reads from sudo's source, and the Policies key overrides it; the dev host and the runner report what Settings shows | the hint tests sudo.exe's presence only and names inline mode unconditionally | s1 |
| h | An unelevated GENERIC_READ open of a CD-ROM or DVD device (`\\.\D:` on an optical drive, FILE_DEVICE_CD_ROM or DVD) succeeds, so a CD-ROM source must not be refused by s1 | `needsElevation` is true for every obStorageDevice and the exception is dropped | s1 |

### s2 outcome (2026-11-28, Windows 11 26200, operator at the dialog)

The spike is a standalone exe, bench/attachspike.nim (built by
bench/build_attachspike.nim), not a `-d:winddSpike` build of windd: it makes
the same calls in the same order, and keeping it out of src/windd keeps the
product's rules rows unchanged. tests/host/relaunch_spike.ps1 is the
medium-IL parent (pwsh with a C# body), run from an unelevated shell, so no
demotion was needed. Each run's facts are logged by the child beside the exe.

| Fact | ConPTY (ptyrun) | conhost | Windows Terminal |
|---|---|---|---|
| a: attach, write, ReadConsoleW, width | pass (200) | pass (120) | pass (180) |
| b: Ctrl+C reaches the child (exit 4), parent survives and reads it | pass (ptyrun's GenerateConsoleCtrlEvent) | pass (a real keypress; the parent's handler also saw it and returned TRUE) | pass (keypress, as conhost) |
| c: hidden launch, waitable handle; a declined dialog | pass, no console flash | declined: FALSE, GetLastError 1223 | pass |
| d: a redirected stderr pulled by DuplicateHandle | pass: the child's stderr landed in the parent's file, its stdout on the console | not run (ConPTY covers the handle path) | not run |
| e: cwd and env | lpDirectory honoured; WINDD_TRACE not inherited | same | same |

Every fact holds under every host, so the evidence supports elevation-path.C.
Fact e settles that the child must take WINDD_TRACE (and the progress
interval) by value, as s3 already specifies; the cwd arrives through
lpDirectory, and s3 passes it by value regardless. A UAC prompt raised by a
process that is not the foreground window can come up only as a flashing
taskbar button (two runs waited unanswered that way); s4's refusal text and
the handoff should say to look there.

## Testing

- **Container.** t_elevation_hint (s1: the predicate and the texts),
  t_relaunch_args (s3, pure, in pureTests), t_cli_install (s3: the hidden
  mode's usage rows), t_relaunch_wait (s4: the test launcher), t_golden and
  t_golden_trace (elevated runs unchanged), t_golden (the help golden, s6).
  rules.list rows for relaunchargs (pure set) and relaunch (raises). The
  seam-build equivalence lint (0007 s2b) reads `--elevate=force` beside
  `cancelRounds`: both under -d:winddUnitHooks.
- **Host, on the runner.** unelevated_errors.ps1 (s1's demoted vectors,
  s6's `--no-elevate`), relaunch_spike.ps1 (s2; listed in host.yml's exact
  set so a dropped spike is a red gate, with its table as the marker; the
  dialog vectors skip themselves when UAC is off and say so),
  device_write_e2e.ps1 `-ViaRelaunch` (s5: fact f), device_guard_e2e.ps1
  (s5: the relaunched refusal).
- **Host, operator only.** The real UAC dialog from a demoted parent (DoD 5)
  under conhost and Windows Terminal: no CI runner can click it; the
  handoff records the dialog and the run.
- **Bench.** DoD 6, once, at close-out.

## Order

1. s1 (the baseline; may run beside 0002's tail in its own worktree)
2. s2 (the spike; decides C or B; `quipu decide elevation-path`)
3. s3 (the child), s4 (the parent)
4. s5 (the host gate), s6 (words) last

Hot files: cli.nim (s1, s4, s6), windd.nim (s3), elevation.nim (s1),
operands.nim and help.nim (s6), rules.list (s3).

## Out of scope

Signing windd.exe; an installer or a Program Files layout; a COM server of
any kind unless the fork resolves to A or D; a pipe or handle broker unless
it resolves to B or D; promising over-the-shoulder elevation; running the
holder walk unelevated; a `--elevate` operand with values in the shipped
build; changing what an elevated run prints; Windows 10's and Server's lack
of sudo for Windows (the words are the fallback there, and the relaunch
works on both); elevation for `list` (it stays unelevated and says
`unread`); a gsudo hint (Microsoft's own docs point to it, and a later text
slice may add `winget install gerardog.gsudo` to the Windows 10 words).
