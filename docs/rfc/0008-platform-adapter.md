+++
type       = "rfc"
id         = "0008"
title      = "RFC-0008 — Platform adapter: the Windows layer behind one boundary the compiler holds, so another OS drops in"
state      = "seed"
profile    = "rfc-flow@6"
wiring     = "unproven"
review     = "unreviewed"
size       = "l"
value      = "medium"
blocked_by = ["0007", "0002"]

[[slice]]
id    = "s0"
title = "The rules harness learns directories: path-qualified module rows, a name=value define, and the `adapter` rule kind"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "No src change. rules.list's module column becomes a path relative to src/windd (`platform/windows/win32.nim`; a bare name is the same file as today), the completeness lint and the copy-the-tree harness walk src/windd recursively, and the `defines` column accepts `name=value` (it already passes each entry as `-d:<entry>` unchanged, t_compile_rules.nim checkJob, so this is a grammar statement and a test, not a change). New rule kind `adapter`: `adapter | <core module> | winddPlatform=fake | core | import | <message>`: the lint checks the module under `nim check -d:winddPlatform=fake` (as `poison` rows check under -d:winddPure), the mutation appends `import windd/platform/windows/win32` and expects the Windows adapter's refusal text. Two new root blocks beside the shipped-build canary (w2): `fakeRoot`, `nim check -d:winddPlatform=fake` rooted at src/windd.nim, and `posixRoot`, `nim check --os:linux -d:winddPlatform=posix` rooted there, each with a rule-removed control; both are empty until s1 and s13 give them a tree to check, and the blocks say so. The pureTests list gains a sibling, coreTests: every unit test whose imports are core modules only is listed and compiled under the fake define (unlistedCoreTests, the same shape as unlistedPureTests). Probe first: facts a and g. Modules: tests/unit/t_compile_rules.nim, src/windd/rules.list (grammar comment only). Needs: none. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s1"
title = "The boundary exists: the winddPlatform strdefine, the first facade (memory), the Windows adapter directory with its refusal, and the fake"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Produces the load-bearing property first, on the smallest capability. `src/windd/platform/select.nim` (pure): `const winddPlatform {.strdefine.} = \"\"` and `const platform* = (if winddPlatform.len > 0: winddPlatform elif defined(windows): \"windows\" else: \"posix\")`. `src/windd/platform/windows/adapter.inc`: `when platform != \"windows\": {.error: \"a Windows adapter module reached outside the windows adapter\".}`, included by every module under platform/windows from this slice on (win32.nim's and wide.nim's winddPure blocks stay: that is the other rule). First facade, `platform/memory.nim`: `when platform == \"windows\": import windows/memory; export windows/memory` and the fake and posix arms (posix is `{.error: \"no posix adapter yet\".}` until s13). The contract: `allocAligned(size: int): Result[pointer, Cause]`, `freeAligned(p: pointer)`, `pageSize(): int` (devquery.pageSize today). `platform/windows/memory.nim` is the VirtualAlloc, VirtualFree and GetSystemInfo calls, moved from alignedbuf.nim and devquery.nim; `platform/fake/memory.nim` is `alloc0`/`dealloc` and a page size of 4096. alignedbuf.nim keeps AlignedBuf, BufAlloc and `=destroy`, and imports platform/memory instead of win32: it becomes a core module and gets the first `adapter` row. rules.list: rows for select.nim (pure set), memory.nim facades and windows/memory.nim (raises; windows/memory.nim's row carries `winddPlatform=windows`), fake/memory.nim (raises; the poison row too, since it reaches no Win32). fakeRoot stays red until s12 and is marked expected-red in the block, as s0 states. Probe first: fact b. Modules: platform/select.nim, platform/memory.nim, platform/windows/memory.nim, platform/fake/memory.nim, alignedbuf.nim, devquery.nim (pageSize moves out), rules.list. Behaviour unchanged. Needs: s0. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s2"
title = "Waiting is a capability: Waitable and waitAny move behind platform/wait, and stop's SRW lock becomes std/locks"
state = "pending"
gate  = "tests/unit/t_stop_wait.nim"
body  = "`Waitable` (win32types.nim:47) and `waitAny` (stopwait.nim:78, WaitForMultipleObjects) move behind `platform/wait.nim`: the contract is `type Waitable = distinct pointer` (nil is 'settled inside start', as today), `waitAny(wakes: openArray[Waitable]; ms: int): WaitResult` where `WaitResult = wrSignalled(index) | wrTimeout | wrFailed(cause)`, so WAIT_FAILED and WAIT_TIMEOUT stop being bare DWORDs in a core module. endpoint.nim and stop.nim import platform/wait instead of win32types and win32 (endpoint.nim:25, stop.nim:22, F85's last residue). stop.nim's `Region.lock: SrwLock` (stop.nim:30) becomes std/locks `Lock`, after fact d is probed; if d fails, the lock is a second contract (`platform/wait.Lock` with init, acquire, release) and the slice says so. stopwait.nim keeps the four-op adapter protocol (pending, wake, cancel, settle) and becomes core; the Win32 Io adapter (win32io.nim:118-130) and the file-object adapter (win32handle.settled) stay in the Windows adapter. `platform/fake/wait.nim`: a Waitable is a pointer to a bool, waitAny scans. tests/support/teststop.nim imports stop and platform/wait (it imports win32 today, teststop.nim:8). Output unchanged. Modules: stop.nim, stopwait.nim, endpoint.nim, platform/wait.nim (+windows, fake), win32types.nim (Waitable removed), tests/support/teststop.nim, t_stop_wait.nim, t_manual_wait.nim. Needs: s1. Gate: tests/unit/t_stop_wait.nim."

[[slice]]
id    = "s3"
title = "The process is a capability: command-line arguments, the interrupt installer and the privilege fact move behind platform/process"
state = "pending"
gate  = "tests/unit/t_interrupt_handler.nim"
body  = "`platform/process.nim`: `commandLineArgs(): Result[seq[string], ArgsFailure]` (wide.nim:94, with ArgsFailure retyped on Cause so afNoCommandLine carries no Win32Code field), `installInterrupt(): Result[void, Cause]`, `stopSignal(): StopSignal`, `interruptDone()` (interrupt.nim) and `isPrivileged(): bool` (elevation.processIsElevated). interrupt.nim and elevation.nim move to platform/windows whole: the console control handler, the handler thread and the token query are Windows. `elevationHintFor` (elevation.nim:39) splits: the predicate `elevationHintApplies` is already pure in errors.nim; the one effect it needs is `isPrivileged`, which cli passes, so the helper moves to a core module (errors.nim or a new hints.nim) and takes the fact. windd.nim imports platform/process instead of interrupt and wide (windd.nim:4); cli.nim drops interrupt, elevation and wide. `platform/fake/process.nim`: args from a seq the test sets, a stop signal over a flag the test flips, privileged = false. The handler-thread rule (0007 A, review-only) moves with interrupt.nim and is restated in the adapter. Output unchanged. Modules: wide.nim, interrupt.nim, elevation.nim, windd.nim, cli.nim, platform/process.nim (+windows, fake), errors.nim (one helper). Needs: s2. Gate: tests/unit/t_interrupt_handler.nim."

[[slice]]
id    = "s4"
title = "The console is a capability: output.nim becomes platform/console"
state = "pending"
gate  = "tests/e2e/t_status.nim"
body  = "`platform/console.nim`: `Stream` (sOut, sErr), `emit`, `say`, `consoleWidth`, `consoleWidthOr`, and from RFC-0002 s5, if landed, `readLine(): Option[string]` and `stdinIsConsole(): bool`. output.nim is the Windows arm (WriteConsoleW for a console, WriteFile otherwise, GetConsoleScreenBufferInfo for the width; output.nim:10 imports wide and win32) and moves to platform/windows/console.nim; `chunkLen` and `resumeAt` (wide.nim:25, :31, pure surrogate arithmetic) move with it. The fake records every emit in a seq the test reads and reports a fixed width. cli.nim and windd.nim import the facade. UTF-16 now exists only under platform/windows. Output byte-identical (t_golden, t_status, t_summary). Modules: output.nim, wide.nim, cli.nim, windd.nim, platform/console.nim (+windows, fake). Needs: s3. Gate: tests/e2e/t_status.nim."

[[slice]]
id    = "s5a"
title = "A neutral Cause: the OS code is opaque, and the core branches on a CauseClass the adapter assigns"
state = "pending"
gate  = "tests/unit/t_cause_class.nim"
body  = "errors.nim's `Cause` (errors.nim:25-32) keeps `text` and `oOwn`, and its two OS arms become one: `oOs` with `code: OsCode`, where `OsCode = object; family: CodeFamily; value: uint32` and `CodeFamily = enum cfWin32 = \"error\", cfNtStatus = \"NTSTATUS\", cfErrno = \"errno\"` is the closed list of code families any adapter may produce; `$Cause` renders `(error N)` for cfWin32, nothing for cfNtStatus (the text states it, as today) and `(errno N)` for cfErrno, an exhaustive case, so the help and refusal goldens do not move. The core never compares a code: it asks the class. New pure core module `causeclass.nim`: `CauseClass = enum ccAccessDenied, ccNotFound, ccAlreadyExists, ccDirectRefused, ccAborted, ccEndOfMedium, ccWriteProtected, ccOther` and the contract `classify(c: Cause): CauseClass`, implemented by each adapter (`platform/causes.nim` facade; the Windows arm maps 5 and STATUS_ACCESS_DENIED to ccAccessDenied, 2 and 3 to ccNotFound, 80 and 183 to ccAlreadyExists, 87 and 50 at open or probe to ccDirectRefused, 995 and STATUS_CANCELLED to ccAborted, 38 to ccEndOfMedium, 19 to ccWriteProtected). The core sites that read a code today move onto the class: nobuf.fallsBack (nobuf.nim:21, errInvalidParameter and errNotSupported), errors.elevationHintApplies (errors.nim:182-192), stop.aborted (995 and STATUS_CANCELLED), win32io.readsToEnd stays in the adapter. nullendpoint.nim:24 builds `win32Cause(errInvalidParameter, what)` for a core refusal: it becomes `ownCause`, and the text it prints is pinned by the goldens before the change (an `(error 87)` suffix on the nul endpoint's message would move; the slice regenerates that golden and states it, or keeps the suffix through an oOs with cfWin32, decided when the golden is read). t_cause_class.nim is pure and in pureTests: every class has a vector per family. Modules: errors.nim, causeclass.nim (new), platform/causes.nim (+windows arm over wincodes, fake arm), nobuf.nim, nullendpoint.nim, stop.nim. Needs: s3. Gate: tests/unit/t_cause_class.nim."

[[slice]]
id    = "s5b"
title = "The Windows producers follow: wincodes and win32error move into the adapter, and every Win32-layer Result still carries a Cause"
state = "pending"
gate  = "tests/unit/t_errors_render.nim"
body  = "A declared mechanical sweep over the sites that build or match a Cause with a Win32Code or NtStatus: win32error.nim (lastCause, inContext), wide.systemCause, win32handle (ntCause), probe, devquery, win32file, win32device, win32inventory, win32system, win32io, faults, and the tests and support modules that spell a code (tests/support/hookcodes.nim imports wincodes; t_wincodes, t_errors_render, t_target_pin, t_stop_class, t_devquery_fallbacks; re-grep at the start). wincodes.nim moves to platform/windows/wincodes.nim and keeps its pure rows (path-qualified); `win32Cause` and `ntCause` move there too and build `oOs` with cfWin32 or cfNtStatus. After this slice no module outside platform/windows names a Win32Code or an NtStatus, and that is what the `adapter` rows on errors.nim, stop.nim, nobuf.nim and nullendpoint.nim now prove (a `wincodes` import under the fake define is refused). Output byte-identical: the error goldens (0007 s11a1's `error-*` vectors) hold. Modules: wincodes.nim, win32error.nim, wide.nim, win32handle.nim, probe.nim, devquery.nim, win32file.nim, win32device.nim, win32inventory.nim, win32system.nim, win32io.nim, faults.nim, tests/support/hookcodes.nim and the tests named. Needs: s5a. Gate: tests/unit/t_errors_render.nim."

[[slice]]
id    = "s6a"
title = "Volume identity is opaque to the core: VolumeNode and VolumeId replace the NT device name and the GUID path in VolumeInfo, Place, VolumeSet and SystemFacts"
state = "pending"
gate  = "tests/unit/t_volumeset.nim"
body  = "Two distinct strings in a new pure core module `devkeys.nim`: `VolumeNode = distinct string`, the kernel's name for a volume, what a handle's place and a mount table are joined on (Windows: the NT device `\\\\Device\\\\HarddiskVolumeN`; Linux: the dev_t `8:17`; FreeBSD: the GEOM provider), compared case-insensitively on Windows through an adapter-supplied `sameNode` (one proc in the contract, since the core compares with cmpIgnoreCase today at inventory.sourceOnTarget and guard.hostsDevice); `VolumeId = distinct string`, the stable name the adapter lists and locks by (Windows: the `\\\\?\\\\Volume{GUID}\\\\` path; Linux: by-uuid or the node; FreeBSD: the provider), with `$` for the trace. Retyped: VolumeInfo.device and .guidPath, VolumeMember.device and .guidPath, Place.spFile(device) (openinfo.nim:74), SystemFacts' five values (sysfacts.nim:28-32), and `ntVolumeDevice` (openinfo.nim:177) moves to the Windows adapter, which is the only producer of a VolumeNode. `unmappedUnread`'s `\\\\Device\\\\CdRom` and `\\\\Device\\\\Floppy` test (inventory.nim, notDisk) becomes a VolumeInfo flag the adapter sets, `notDiskBacked: bool`. The GUARD column, the list render and every golden are byte-identical: the text of a node or an id is the same string. Modules: devkeys.nim (new), inventory.nim, openinfo.nim, sysfacts.nim, guard.nim, win32inventory.nim, win32system.nim, win32file.nim (placeOfHandle). Needs: s5b. Gate: tests/unit/t_volumeset.nim."

[[slice]]
id    = "s6b"
title = "System roles named for what they are: SystemFacts stays core with neutral members, and its Windows decoders move into the adapter"
state = "pending"
gate  = "tests/unit/t_system_facts.nim"
body  = "sysfacts.nim splits. The type half stays core: `SystemRole` members become `srSystem`, `srBoot`, `srSwap` (was srPagefile), `srCrashDump` (was srDump), `srHost`; the enum strings and `guardWord` keep today's words (`pagefile`, `dump`), because the words are the Windows adapter's and the goldens hold them: a `roleWords: array[SystemRole, string]` const in the contract (`platform/words.nim`, the one place an adapter supplies prose) replaces the enum's string values, and refusal.nim's guardWord reads it for the five role kinds. The decoders (decodeUtf16, parseRegSz, parseMultiSz, winPath, pagingPath, onSystemVolume, parsePageFileInfo, parseHostVolumes; sysfacts.nim:36-164) move to platform/windows/sysdecode.nim, pure, with their rows; t_system_facts keeps its byte-image vectors against the new path and stays out of pureTests (it imports win32system, as today). sysfacts.nim then imports nothing from win32types (sysfacts.nim:18) and layout.nim stays a core utility. GuardKind's `gkPagefile` and `gkDump` are renamed with the roles (the static assert in guard.nim holding GuardKind's first five to SystemRole's order is the check). Output byte-identical. Modules: sysfacts.nim, platform/windows/sysdecode.nim (new), platform/words.nim (+windows, fake), refusal.nim, guard.nim, win32system.nim. Needs: s6a. Gate: tests/unit/t_system_facts.nim."

[[slice]]
id    = "s6c"
title = "The bus is a word, not a STORAGE_BUS_TYPE ordinal: Bus replaces BusType, and the adapter maps"
state = "pending"
gate  = "tests/unit/t_inventory_render.nim"
body  = "inventory.nim's `BusType` is declared in STORAGE_BUS_TYPE's numeric order so the producer casts (inventory.nim, `BusType(value)`). It becomes `Bus`, the words the column prints (unknown, scsi, atapi, ata, 1394, ssa, fibre, usb, raid, iscsi, sas, sata, sd, mmc, virtual, file-virtual, spaces, nvme, scm, ufs) in an order of windd's choosing, and the Windows adapter maps the ordinal through an exhaustive `array[0 .. 19, Bus]` in devdesc (devdesc.nim, parseDeviceDescriptor) with a static assert on its length. guard.nim's `t.bus in {btUsb, btSd}` reads `{busUsb, busSd}`. The column text is unchanged, so the list goldens hold. Modules: inventory.nim, devdesc.nim, guard.nim. Needs: s6a. Gate: tests/unit/t_inventory_render.nim."

[[slice]]
id    = "s7"
title = "The inventory model is core and its Windows reading is adapter: devdesc and the object-namespace link names move under platform/windows"
state = "pending"
gate  = "tests/unit/t_devdesc.nim"
body  = "devdesc.nim is pure and wholly Windows (it reads STORAGE_DEVICE_DESCRIPTOR, DISK_GEOMETRY_EX, DRIVE_LAYOUT_INFORMATION_EX and the partition type GUIDs; devdesc.nim:15 imports win32types): it moves to platform/windows/devdesc.nim with its rows and t_devdesc follows (still in pureTests, by path). inventory.nim keeps the model (DiskInfo, VolumeInfo, Inventory, DiskPin, DiskAttrs, PoolKind, VolumeSet) and the render, and gives up `partitionLinkName`, `volumeLinkName`, `volumeGuid` and the PartitionTable join's Windows naming (`\\\\Device\\\\HarddiskN\\\\PartitionM`), which move to win32inventory; `extentsByPartition` stays, keyed on VolumeNode. layout.nim (the byte-field reader) stays core: it names no Windows structure. After this slice the 24 pure modules split into the core pure set (18) and the Windows pure set (win32types, wincodes, devdesc, sysdecode, openplan after s9b, and win32's constants), each keeping its poison, tags, effect and strict rows. Output byte-identical. Modules: devdesc.nim, inventory.nim, win32inventory.nim, t_devdesc.nim. Needs: s6c. Gate: tests/unit/t_devdesc.nim."

[[slice]]
id    = "s8"
title = "Spelling is core, the path it opens is adapter: qualify and isDeviceEndpoint move behind platform/files"
state = "pending"
gate  = "tests/unit/t_spelling.nim"
body  = "spelling.classify (disk:N, vol:X, vol:{GUID}, a path) is product grammar and stays core. `qualify` (spelling.nim:126-138: `\\\\\\\\.\\\\PhysicalDriveN`, `\\\\\\\\?\\\\Volume{GUID}`, the extended-length and UNC forms) and `isDeviceEndpoint` (spelling.nim:63, which reads `\\\\\\\\.\\\\` and `\\\\??\\\\`) are Windows naming and move to platform/windows/paths.nim, reached as the contract procs `openPath(spec: EndpointSpec): Result[OpenSpec, Why]` (today wide.resolve, wide.nim:134, which also calls GetFullPathNameW) and `namesDevice(spec: OpenSpec): bool`. OpenSpec stays core (spelling, path, spec); the path string is opaque to the core. `VolumeRef`'s vfLetter arm is Windows-only and stays: a POSIX adapter refuses it with wBadVolume. The fake adapter's openPath maps disk:N to `fake:disk:N`. t_spelling keeps its classify vectors; the qualify vectors move to a Windows-adapter test (t_fullpath.nim exists for the GetFullPathNameW half, 0007 s3b1). Output byte-identical. Modules: spelling.nim, wide.nim, platform/files.nim (first procs; +windows paths.nim, fake), cli.nim, t_spelling.nim. Needs: s5b. Gate: tests/unit/t_spelling.nim."

[[slice]]
id    = "s9a"
title = "The probe and the places are adapter: probe, placeOfPath, currentDirectoryPlace and imagePlace behind platform/files"
state = "pending"
gate  = "tests/unit/t_probe_stop.nim"
body  = "platform/files.nim gains `probe(path: string; role: Role; stop: StopSignal): Result[Probed, Setback]` (probe.nim:87), `placeOfPath(path): Place`, `currentDirectoryPlace(): Place`, `imagePlace(): Place` (win32file.nim:50-71). probe.nim moves to platform/windows (it imports win32, wide, win32handle, devdesc; probe.nim:9); probetypes.nim stays core, and `Probed.deviceType: uint32` (probetypes.nim:29, a FILE_DEVICE_* word) is renamed `osType` and documented as the adapter's own word, written and read only by the adapter and printed by the `probe` trace line as `devtype=` (byte-identical). The fake adapter's probe answers from an in-memory tree: a file, a directory, an absent leaf, a device, nul. t_probe_stop and t_target_pin keep importing the Windows probe by its path. Output byte-identical. Modules: probe.nim, probetypes.nim, win32file.nim (the four place procs move to platform/windows/places.nim), platform/files.nim (+windows, fake), cli.nim. Needs: s8. Gate: tests/unit/t_probe_stop.nim."

[[slice]]
id    = "s9b"
title = "File opens are adapter: openSourceFile and openTargetFile behind platform/files, and openplan's decision table moves into the Windows adapter with the hooks seam"
state = "pending"
gate  = "tests/unit/t_open_plan.nim"
body  = "The contract: `openSourceFile(path, spelling: string; stop: StopSignal; direct: bool): Result[Endpoint, Setback]` and `openTargetFile(path, spelling: string; pin: TargetPin; stop: StopSignal; disposition: TargetDisposition; writeThrough, direct: bool): Result[Endpoint, Setback]`, which is what cli passes today (cli.nim openSource, openTarget) less the `hooks` argument: OpenHooks is the Windows adapter's test seam, so seam.nim and faults.nim move under platform/windows and the Windows arm of the facade chooses real or fault hooks itself under -d:winddNobufSeam; `decorate` and `allocatorFor` (seam.nim:16-21) become facade exports too, identity in the fake. openplan.nim (Access, ShareMode, Disposition, OpenFlags from win32types, openplan.nim:12 and :34-37; the Need and Verdict table over CreateFileW's failure codes, streams and reparse points) is Windows-shaped and moves to platform/windows/openplan.nim with its rows; Expect, TargetDisposition and TargetPin stay core (probetypes). win32file.nim, win32handle.nim, win32io.nim, win32device.nim, devquery.nim, win32own.nim, win32.nim, wide.nim (what is left of it) and win32types.nim move under platform/windows in this commit, as one `git mv` with the import paths rewritten; rules.list rows are re-pathed. t_open_plan follows openplan by path and stays in pureTests. Output byte-identical. Modules: win32file.nim, openplan.nim, seam.nim, faults.nim, cli.nim, platform/files.nim (+windows, fake file endpoints over tests/support/memendpoint's shape), the moved Windows modules (paths only), rules.list. Needs: s9a. Gate: tests/unit/t_open_plan.nim."

[[slice]]
id    = "s10a"
title = "Device opens are adapter: openDevice behind platform/devices, with the device kind and the evidence decided inside"
state = "pending"
gate  = "tests/unit/t_devicecap.nim"
body  = "`platform/devices.nim`: `openDevice(path, spelling: string; stop: StopSignal; spec: SpecKind; probed: Probed): Result[Endpoint, Setback]` (win32device.nim:152, which reads probed.deviceType today) and, from RFC-0002 s3b, `devicePlace`. win32device.nim and devquery.nim are the Windows arm (already moved by path in s9b; this slice cuts cli's direct import). `deviceKind` (win32device.nim:33, pure: spec x isCdrom x extentsAnswered x layout) stays in the adapter: its inputs are what the Windows ioctls answer. EndpointKind and Evidence (openinfo.nim:50-62) stay core: the trace prints them, and a POSIX adapter has its own evidence (`evSysfs`) added with its producer. The fake adapter opens a device from its tree: a fixed geometry, {cRead}, kind ekDisk. Output byte-identical. Modules: win32device.nim, devquery.nim, platform/devices.nim (+windows, fake), cli.nim. Needs: s9b. Gate: tests/unit/t_devicecap.nim."

[[slice]]
id    = "s10b"
title = "Disks are adapter: enumerate, readSystemFacts and RFC-0002's lock set behind platform/disks"
state = "pending"
gate  = "tests/e2e/t_list.nim"
body  = "`platform/disks.nim`: `enumerate(): Result[Inventory, ListFailure]` (win32inventory.nim:387), `readSystemFacts(): SystemFacts` (win32system.nim:226), and the RFC-0002 lock contract as it has landed by then: `lockSet(s: VolumeSet; stop: StopSignal): Result[Held, Setback]`, `release(h: var Held)`, `rereadLayout(disk: DiskKey): Result[void, Cause]` (IOCTL_DISK_UPDATE_PROPERTIES) and `holders(v: VolumeId): Result[seq[Holder], Cause]` (s14), each a contract proc whose Windows arm is win32lock or the holder walk, and whose fake arm records the call order (what 0002 s8b's Locker injection does by hand today, so devicewrite's injected procs become the facade's). `Held` is opaque: an object the adapter defines, moved not copied. `DiskKey = distinct string` joins `devkeys.nim` (s6a): the adapter's key that joins a probed handle to an inventory row (Windows: the device number as text; Linux: the whole disk's dev_t), carried as `DiskInfo.key` and `Probed.disk: Option[DiskKey]` in place of 0002 s9b's deviceNumber field if that has landed as a Windows type. win32inventory.nim and win32system.nim are the Windows arm. The fake adapter lists two disks and a volume set from a fixture value, and its system facts name the first disk's volume as the system volume, so `windd list` under the fake renders a GUARD column with `system` and `fixed`. cli.nim's aList and the device branch import platform/disks. Output byte-identical (the six list goldens). Modules: win32inventory.nim, win32system.nim, win32lock.nim if present, platform/disks.nim (+windows, fake), cli.nim, devkeys.nim, inventory.nim (key field). Needs: s10a. Gate: tests/e2e/t_list.nim."

[[slice]]
id    = "s11"
title = "The trace sink is core: tracewriter writes through std/syncio and asks the adapter only for the file's place"
state = "pending"
gate  = "tests/unit/t_tracewriter.nim"
body  = "tracewriter.nim imports win32, win32file, wide and probe today (tracewriter.nim:11) for two things: the trace file's own handle (opened with CreateFileW so placeOfHandle can read its NT volume) and `traceTargetRefused`'s use of `isDeviceEndpoint`. It becomes core: the file is a std/syncio `File` (cross-platform; IOError is swallowed as today, 0007 s3c), and its place is `platform/files.placeOfPath(path)` asked once at the first write (RFC-0002 s3b's `place(t)` keeps its answer: spNone for a silent tracer, else the path's place); `isDeviceEndpoint` is the facade's `namesDevice` (s8). The environment read (getEnv) stays, as today. After this slice cli.nim and windd.nim import core modules and `windd/platform/*` facades only: the `adapter` rows on both hold it, and the completeness lint lists cli.nim under the adapter rule (it stays exempt from the raises rule). Trace goldens byte-identical (t_golden_trace, with `place=` masked as today). Modules: tracewriter.nim, cli.nim, windd.nim. Needs: s10b. Gate: tests/unit/t_tracewriter.nim."

[[slice]]
id    = "s12"
title = "The fake adapter is whole, and windd runs on it: t_platform_fake drives runCli through list and a copy with no OS underneath"
state = "pending"
gate  = "tests/unit/t_platform_fake.nim"
body  = "Every facade has a fake arm by now; this slice makes them one coherent in-memory machine under src/windd/platform/fake (a tree of files with bytes, two disks with volumes, a console that records, a stop flag, a privilege flag) and a test that builds with -d:winddPlatform=fake and calls `runCli` for `list`, `--help`, a file-to-file copy with bs= and skip=, a copy to nul, a refused device target and a stop flipped mid-copy, asserting the exit code, the console record and the resulting bytes. It is the first time the whole of cli.nim runs with no Win32 call beneath it, and it is where a contract proc the core calls but no fake provides turns up as a compile error. The fakeRoot block of t_compile_rules (s0) goes green here, and its rule-removed control (a Windows import added to a copy of engine.nim) stays red. t_platform_fake is listed in coreTests; tools/container.ps1 builds it with the fake define (one test file carries its own flags, stated beside WINDD_BUILD_FLAGS and read by the build-flag equivalence lint). The fake never links into the release exe: the exe build passes no winddPlatform define, so `platform` is `windows`, and the shipped block of t_compile_rules asserts that the fake directory is not in the release exe's dependency list (nim's `--genDeps`, or `nim check --os:windows` with the fake module carrying `when platform == \"windows\": {.error.}`, whichever fact e settles). Modules: src/windd/platform/fake/*.nim, tests/unit/t_platform_fake.nim (new), tools/container.ps1, t_compile_rules.nim. Needs: s11. Gate: tests/unit/t_platform_fake.nim."

[[slice]]
id    = "s13"
title = "A second consumer, compile-checked: a POSIX adapter skeleton that nim check --os:linux accepts, shaped by Linux and FreeBSD calls and never run"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Only under proof-shape.B or .C. src/windd/platform/posix/*.nim, one arm per facade, written against std/posix: `open` with O_DIRECT, O_SYNC, O_EXCL and O_CLOEXEC; `pread`/`pwrite` issued synchronously inside `start` (Started's settled-inside-start arm, Waitable nil); geometry from BLKGETSIZE64, BLKSSZGET and BLKPBSZGET (ioctl numbers declared, not imported from a header); identity from `st_dev` and `st_ino`; the probe from `st_mode` (S_ISREG, S_ISDIR, S_ISBLK, S_ISCHR, S_ISFIFO); places from `st_dev` as a VolumeNode `major:minor`; the inventory from /sys/class/block (a `readFile` sketch of `size`, `queue/logical_block_size`, `removable`, `ro`, `device/vendor`, `device/model` and the subsystem path for the bus), mounts from /proc/self/mountinfo, swap from /proc/swaps, the root's st_dev for srSystem, the ESP mount for srBoot, srCrashDump unread, srHost from /sys/block/loopN/loop/backing_file; the lock set as O_EXCL on the whole disk after `umount2` of each member (fails closed on EBUSY, no MNT_DETACH), BLKRRPART as rereadLayout, holders from readlink over /proc/*/fd; args as the raw argv bytes; the console as isatty and TIOCGWINSZ; the interrupt as sigaction(SIGINT) setting an atomic and writing an eventfd that is the Waitable; privilege as geteuid() == 0. Every proc has a real body against those calls, so the types in the contract are exercised, and none is run: the slice is `nim check --os:linux -d:winddPlatform=posix` rooted at windd.nim (the posixRoot block, s0), which needs no Linux toolchain (fact a). Where a FreeBSD call differs in shape (DIOCGMEDIASIZE and DIOCGSECTORSIZE for geometry, GEOM's confxml for holders and the exclusive-open rule under kern.geom.debugflags) the proc carries a one-line comment naming it, so the next port reads what the boundary already allows. A contract proc whose Windows shape the skeleton cannot fill is a finding against the contract and is fixed in the contract here, not papered over in the skeleton; the body lists each such change. Modules: src/windd/platform/posix/*.nim (new), t_compile_rules.nim (the block goes live), rules.list (raises rows for the skeleton with `winddPlatform=posix` in the defines column, checked with --os:linux). Needs: s12. Gate: tests/unit/t_compile_rules.nim."

[[slice]]
id    = "s14"
title = "The convention written down: CLAUDE.md, rules.list's header, the handoff, and the contract listed in one place"
state = "pending"
gate  = "tests/unit/t_compile_rules.nim"
body  = "Docs only, last. CLAUDE.md's Conventions gain the boundary rule (a core module imports `windd/platform/<capability>`, never `windd/platform/windows/*`; UTF-16 and every importc live under platform/windows; a new capability is a facade with a Windows, a fake and a posix arm in the slice that adds it; a new adapter-produced word is a core enum member added with its producer). rules.list's header states the path-qualified module column and the `adapter` rule. `docs/rfc/0008-platform-adapter.handoff.md` records the facts later ports need. The contract is listed once, in this RFC's section B, re-derived from the facades' exported procs at close-out, with each proc's three arms named. Modules: CLAUDE.md, src/windd/rules.list (comment), the handoff. Needs: s13. Gate: tests/unit/t_compile_rules.nim."

[[item]]
id       = "proof-shape"
title    = "What proves the core is portable: a fake adapter alone, or a fake plus a POSIX skeleton nim check accepts for Linux, or those plus an Ubuntu job?"
question = "The build and the gate run only in a Windows container (MSVC) and host.yml runs only on windows-2025, so nothing here can build or run Linux code. The fake adapter proves the boundary is complete (every call the core makes has a non-Windows implementation) but not that it is portable (a fake can implement a Windows-shaped contract). Which second consumer is the proof?"
state    = "open"
owner    = "corey"
kind     = "design"
recommendation = "proof-shape.B"
lean     = "`nim check --os:linux` needs no Linux toolchain, so a POSIX skeleton written against std/posix and never run is cheap and is the only thing that catches a Windows-shaped contract (a volume as a GUID path, a handle in a signature, a lock that assumes per-volume FSCTLs). An Ubuntu job that builds and runs the core's pure tests would also be cheap, but it is a second CI platform for a Windows-only product and belongs to the RFC that ships a Linux build; its value here is the one line 'the pure tests pass on Linux', which the skeleton's check already approximates at the type level."

[[option]]
id    = "proof-shape.A"
of    = "proof-shape"
title = "The fake adapter only: every facade has an in-memory arm, t_platform_fake runs windd on it, and the fakeRoot check holds the boundary"
cost  = "Proves completeness, not portability: a contract that passes WinFileHandle-shaped values or assumes a dismount per volume still compiles against a fake. The first real port finds the shape problems."

[[option]]
id    = "proof-shape.B"
of    = "proof-shape"
title = "The fake, plus a POSIX adapter skeleton with real bodies against std/posix and the Linux block ioctls, held by `nim check --os:linux -d:winddPlatform=posix` in the container (s13)"
cost  = "One more arm per facade to write and keep compiling (about twenty procs, each a sketch, never run); a Nim fact to probe first (fact a); the skeleton is dead code until a Linux RFC runs it, and may mislead a reader into thinking Linux works."

[[option]]
id    = "proof-shape.C"
of    = "proof-shape"
title = "B, plus an ubuntu-latest GitHub Actions job that builds the core's pure unit tests with a Linux Nim and runs them"
cost  = "A second CI toolchain to pin (a Linux Nim 2.2.10 image or the choosenim install), a second workflow or job to budget, and a passing Linux unit run that proves what the posixRoot check already proves for the pure set, since those tests import no platform module."

[[claim]]
id    = "proof-shape.c1"
of    = "proof-shape"
text  = "The only build environment is a Windows container with MSVC, and the only CI job runs on windows-2025 by manual dispatch; no Linux toolchain exists in the repository or its CI."
basis = "read"
ev    = ["Dockerfile#L6", ".github/workflows/host.yml#L7", ".github/workflows/host.yml#L17"]

[[claim]]
id    = "proof-shape.c2"
of    = "proof-shape.B"
text  = "`nim check` performs semantic analysis without invoking a C compiler, so `nim check --os:linux` of a module that imports std/posix and declares Linux ioctl numbers as constants can run in the Windows container; whether the Windows-only Nim installation's stdlib checks cleanly under --os:linux is fact a, probed in s0 before s13 is briefed."
basis = "inferred"

[[claim]]
id    = "proof-shape.c3"
of    = "proof-shape.A"
text  = "Today's purity proof already has this shape: the pure unit tests are compiled under a define (-d:winddPure) by t_compile_rules and the carriers refuse that define, so a fake-adapter define compiled the same way is an extension of a mechanism that exists, not a new one."
basis = "read"
ev    = ['tests/unit/t_compile_rules.nim#/poisonDefine = "winddPure"/', "src/windd/win32.nim#L11", "src/windd/wide.nim#L12"]

[[claim]]
id    = "proof-shape.c4"
of    = "proof-shape.B"
text  = "Several exported Windows-layer signatures carry Win32 types today (WinFileHandle in devquery.call and win32inventory.openZero's Owned[WinFileHandle]; Access, ShareMode, Disposition and OpenFlags in OpenPlan), and a fake can implement each; only a second real OS's calls show which of them the contract must not expose."
basis = "read"
ev    = ["src/windd/devquery.nim#L94", "src/windd/win32inventory.nim#L52", "src/windd/openplan.nim#L34"]

[[item]]
id       = "start-gate"
title    = "When does 0008 start: after 0002 lands whole, or do its leaf slices run beside 0002 now?"
question = "RFC-0002 has 23 slices left and they add the largest new Win32 surface since RFC-0001 (win32lock, devicewrite, the holder walk, the console reader, the probe's device number) while editing the files 0008 moves (cli, win32file, win32device, inventory, refusal). Moving modules under src/windd/platform while 0002 edits them serialises both RFCs on every hot file. Does 0008 wait for 0002, start its leaf slices (s0 to s5a, which touch files 0002 does not) in a worktree now, or pause 0002?"
state    = "open"
owner    = "corey"
kind     = "design"
recommendation = "start-gate.A"
lean     = "The grind loop runs one slice at a time in the live checkout and certifies from a worktree; a second RFC editing the tree beside it breaks that method, and s0 to s5a are only a third of 0008 and buy nothing until s9b moves the adapter. Waiting costs one thing: 0002's new modules land in the flat layout and are moved later, a `git mv` with import paths rewritten. Section E tells 0002 what to do now so that move is the whole cost."

[[option]]
id    = "start-gate.A"
of    = "start-gate"
title = "blocked_by 0002 whole; section E's guidance to 0002 now, so its remaining slices land neutral-shaped and the later move is mechanical"
cost  = "0008 starts after 23 more 0002 slices; every new 0002 I/O module is written flat and moved once; the guidance is advisory, since this RFC edits no 0002 document."

[[option]]
id    = "start-gate.B"
of    = "start-gate"
title = "Start s0 to s5a now in their own worktree (harness, memory, wait, process, console, causes: none of those files is in 0002's slice bodies), and queue s5b onward behind 0002"
cost  = "Two RFCs in flight on one tree; s5a retypes Cause, which every 0002 slice that builds an error reads, so even the 'leaf' set reaches 0002's files through errors.nim; the certify gate serialises anyway (one container build at a time)."

[[option]]
id    = "start-gate.C"
of    = "start-gate"
title = "Pause 0002 after its current slice and run 0008 first, as 0007 ran before 0002"
cost  = "Device writes, the product's purpose, wait for about twenty slices of refactoring; 0002's handoff state and briefs go stale; the design consult that produced the guard would be re-read against moved files."

[[claim]]
id    = "start-gate.c1"
of    = "start-gate"
text  = "RFC-0002 has 23 slices remaining, and its pending slices create win32lock.nim (s7b), devicewrite.nim (s8b) and the handle-table walk module (s14), each a Win32 I/O module in the flat src/windd layout."
basis = "read"
ev    = ["docs/rfc/0002-device-writes.handoff.md#/Remaining: 23/", "docs/rfc/0002-device-writes.md#L116", "docs/rfc/0002-device-writes.md#L130", "docs/rfc/0002-device-writes.md#L207"]

[[claim]]
id    = "start-gate.c2"
of    = "start-gate.A"
text  = "cli.nim imports eleven I/O modules directly (elevation, wide, interrupt, output, probe, seam, tracewriter, win32device, win32file, win32inventory, win32system), and 0002's s2b, s5, s9c and s10 bodies each add to it; it is the hottest file of both RFCs."
basis = "read"
ev    = ["src/windd/cli.nim#/^import elevation, errors, setback, [w]ide/", "src/windd/cli.nim#/win32device, win32file, win32inventory, [w]in32system/"]

[[claim]]
id    = "start-gate.c3"
of    = "start-gate.B"
text  = "s8b already injects its adapter calls (`open: DeviceOpener = realOpen, locks: Locker = realLocks`), so devicewrite is core-shaped before 0008 touches it; the guidance in section E costs 0002 nothing it is not already doing there."
basis = "read"
ev    = ["docs/rfc/0002-device-writes.md#L130"]
+++

# RFC-0008 — Platform adapter: the Windows layer behind one boundary the compiler holds, so another OS drops in

**Depends on:** RFC-0007 (complete: the rule table, the poison define, the
mutation harness this RFC extends) and RFC-0002 (in flight; see Gating and the
`start-gate` fork). **Blocks:** the first non-Windows RFC, which does not exist
yet; nothing in the corpus names 0008 in a `blocked_by`.

## Summary

windd is a Windows program and says so in its name. Its base, after RFC-0007,
is also well cut: 24 modules are pure and hold `raises: [], tags: [],
noSideEffect` under the compiler, a poison define proves none of them reaches
Win32, and the engine talks to endpoints through methods. But "pure" is not
"portable". Of the 24 pure modules, 17 carry Windows vocabulary (NT device
names, GUID paths, STORAGE_BUS_TYPE ordinals, FILE_DEVICE words, Win32 and
NTSTATUS codes, CreateFileW's five words), 21 of 53 modules import `win32` or
`wide` directly, and cli.nim reaches eleven I/O modules by name. A Linux or
BSD port today would start by editing every one of them.

This RFC moves the Windows layer under `src/windd/platform/windows/`, puts
one facade per capability in front of it (memory, wait, process, console,
causes, files, devices, disks, words), gives the core neutral names for what
the facades return (an opaque volume node and id, a disk key, a bus word, a
cause class, a system role named for what it is), and extends RFC-0007's
poison mechanism so the compiler refuses a core module that reaches the
Windows adapter. The proof is a second consumer: a fake in-memory adapter
the whole program runs on in the container gate, and (fork `proof-shape`) a
POSIX skeleton that `nim check --os:linux` accepts. It adds no feature and
changes no output byte.

It does not rename the product, ship a Linux build, or write a POSIX adapter
that runs. It makes those a matter of filling in arms, not of finding every
`\Device\` string in the tree.

## Gating

This RFC starts when RFC-0002 is complete (`blocked_by` carries `0002`),
unless `start-gate` is decided otherwise; the fork's options say what moves.
RFC-0007 is complete at 6120360 and is the base: the rule table
(`src/windd/rules.list`), `t_compile_rules`'s copy-and-mutate harness, the
`-d:winddPure` poison carried by win32.nim:11 and wide.nim:12, the pure
test list (`pureTests`), the goldens (0007 s0a, s0c) and the shipped-build
canary (0007 w2). Every slice here asserts byte-identity against those
goldens, and no slice states a deliberate output change.

What 0002 leaves in the tree that this RFC moves or retypes, by the 0002
slice that makes it: win32system.nim (s1b), VolumeInfo.device and the
VolumeSet (s3a), Place and SourcePlace (s3b), guard.nim and the GUARD column
(s2a, s2b), lockplan.nim (s6), win32lock.nim (s7b), devicewrite.nim (s8b),
Probed.deviceNumber (s9b), the console reader (s5), the holder walk (s14).
Section E says how each should be shaped now so the move is a `git mv`.

## Blocking

Nothing waits on 0008 today. A future Linux, FreeBSD or macOS RFC would carry
`0008` in its `blocked_by` and would consist of filling the posix arm of each
facade (or a new arm) and adding a host gate for that OS. Its first slice is
the one s13 leaves ready: make the skeleton run.

## Load-bearing property

**A module outside `src/windd/platform/windows/` compiles and passes its
tests with no Windows import, and the whole program runs on an adapter that
is not Windows.** Which build enforces which rule is stated here; the last
column names what turns red when the rule is removed.

| Rule | Slice | Enforced by | Red when removed |
|---|---|---|---|
| A core module does not reach a Windows adapter module, directly or through a chain | s1, s0 | Every build with the platform not `windows`: each module under platform/windows includes `adapter.inc`, whose `{.error.}` fires when `platform != "windows"` (the same mechanism as the winddPure poison, win32.nim:11). In the gate: `nim check -d:winddPlatform=fake` per core module from `t_compile_rules`, driven by the `adapter` rows | rules.list (`adapter` rows: a Windows import appended to a copy of the module is refused) |
| The contract is complete: every call the core makes has a non-Windows arm | s12 | `nim check -d:winddPlatform=fake` rooted at `src/windd.nim` (the `fakeRoot` block), plus `t_platform_fake`, which builds the program on the fake and runs `list` and a copy | `t_compile_rules` block `fakeRoot` (with a control that adds a Windows import to a core copy), `t_platform_fake` |
| The contract is not Windows-shaped: a POSIX adapter with real bodies fills it | s13 (proof-shape.B or .C) | `nim check --os:linux -d:winddPlatform=posix` rooted at `src/windd.nim` (the `posixRoot` block) | `t_compile_rules` block `posixRoot` |
| The core branches on no OS code: a `Cause` carries an opaque `OsCode`, and the core reads a `CauseClass` | s5a, s5b | Every build (types): `Win32Code` and `NtStatus` exist only under platform/windows, so a core comparison against one is an undeclared identifier; `classify` is exhaustive over `CauseClass` where the core switches | rules.list (`adapter` rows on errors, stop, nobuf, nullendpoint), `t_cause_class` |
| A pure module stays pure, wherever it lives | all | Unchanged from 0007: the poison, tags, effect and strict rows follow the modules to their paths; the fake adapter's modules carry poison rows too (they reach no Win32) | rules.list |
| UTF-16 exists only under platform/windows | s4 | Every build under the fake or posix platform: `seq[uint16]`-typed procs are Windows-arm exports and no facade signature names `uint16`. That no core module declares its own UTF-16 code is **review** | review |
| A core module holds no `when defined(windows)` | all | **Not machine-enforced (review).** The fake build runs in the Windows container, where `defined(windows)` is still true, so a `when` in a core module is not seen by it; `nim check --os:linux` sees only the posix branch. The only `when` on the platform is in `platform/select.nim` and the facades | review |
| Output is byte-identical | all | `t_golden`, `t_golden_trace`, the list goldens and `t_status` on every slice | the goldens |
| The fake never links into the release exe | s12 | The exe build passes no `winddPlatform`, so `platform` is `windows`; the shipped block asserts the fake directory is absent from the release dependency list (fact e decides the form) | `t_compile_rules` block `shipped` |

Test/CI only: the `adapter` rows, the three root blocks and `t_platform_fake`.
The two review rows have no machine check. Everything else is the compiler on
the build that ships (the `{.error.}` in `adapter.inc` is in the source).

The slice that produces the property first is **s1**: one facade (memory),
the define, the Windows directory with its refusal and the first fake arm,
with alignedbuf.nim the first core module to carry an `adapter` row.
Everything later widens the set of capabilities behind facades and the set
of core modules the rows hold.

## Definition of done

From a worktree at the certified sha (gates never run in the live checkout):

1. `t_compile_rules`'s full sweep passes: every `adapter` row's mutation is
   refused and its unmutated copy checks; the `fakeRoot` block is green with
   its control red; under proof-shape.B or .C the `posixRoot` block is green
   with its control red; the completeness lint holds over the recursive walk.
2. `t_platform_fake` builds windd with `-d:winddPlatform=fake` in the
   container and runs `list`, `--help`, a file copy, a copy to nul, a refused
   device target and a stop, asserting exit codes, console output and bytes.
3. cli.nim and windd.nim import only core modules and `windd/platform/<cap>`
   facades (the `adapter` rows on both hold it), and `grep -rn "win32\|wide"
   src/windd/*.nim src/windd/platform/*.nim` finds only the facades' own
   `import windows/...` arms.
4. Every golden from 0007 s0a and s0c, and the six list goldens, are
   byte-identical; this RFC states no deliberate change. (s5a names one
   place, the nul endpoint's `(error 87)` suffix, where the golden decides.)
5. The full container gate is green, and `host.yml` is dispatched green at
   the certified sha after the interim dispatches named in Testing. The
   device scripts do not change: the Windows adapter is the same code at a
   new path.
6. `bench/checks.ps1 -Against <worktree at the pre-0008 sha> -OtherTree`, at
   least 5 rounds, within the 0007 bound (median of medians at most 5% above):
   a facade is `import` and `export`, so the calls resolve statically and no
   indirection is added; this item checks that claim.
7. CLAUDE.md carries the convention (s14), and the handoff carries the facts.
8. `/wiring-audit` then flips `wiring`.

## Motivation

- **A port is a directory, not a search.** Today a Linux port begins by
  finding every Windows word in the pure set (17 of 24 modules; section
  Evidence) and every direct Win32 import (21 of 53 modules). After this RFC
  it begins at `src/windd/platform/posix/`, with a compile-checked skeleton
  already there (s13) and a fake adapter showing what each proc must do.
- **The core is tested without an OS.** `t_platform_fake` runs the whole
  cli, the planner, the engine and the renderers against an in-memory
  machine. Today the container runs the real Windows adapter for every e2e,
  and a refusal path through cli that needs a device cannot be reached in
  the container at all (0002: "the guard is never reached through the exe
  there"). Under the fake it is.
- **RFC-0002's new surface lands once.** 0002 adds lock, dismount, holder
  and system-fact calls. If their signatures carry Win32 types out to cli
  (as `openZero` and `devquery.call` do today), the port rewrites them; if
  they are shaped as section E says, the port fills an arm.
- **The vocabulary stops leaking.** `BusType`'s order is STORAGE_BUS_TYPE's
  so a cast works; `SystemRole` says `pagefile`; `Place` holds an NT device
  string; `Cause` has a `oWin32` arm. Each is a fact about Windows stated in
  a module the compiler calls pure. Section C names the neutral type for
  each and the adapter that produces it.
- **It costs no runtime.** Static dispatch through `import`/`export`
  facades; `method` stays where 0007 kept it (endpoints). DoD item 6 holds
  the bench.

## Global verdicts

Decided here, with reasons, so a reviewer does not reopen them.

- **A facade is a module that selects an arm with `when` on one
  `strdefine` and re-exports it.** Not a Nim `concept` (it checks a type,
  not a module, and would need every contract proc to take a platform
  value), not an object of proc fields (a runtime table for a compile-time
  choice, and it cannot hold generics such as `getInfoEx[T]`), not `method`
  (0007 kept methods for what tests substitute at run time; the platform
  is chosen at build time). 0007's "no custom macros" stands.
- **One facade per capability, not one for the platform.** A port arrives
  capability by capability (console and args first, disks last), and a
  slice here moves one capability. The facades: `memory`, `wait`,
  `process`, `console`, `causes`, `words`, `files`, `devices`, `disks`.
- **The Windows-specific pure decoders move into the adapter.** devdesc,
  wincodes, win32types, openplan and sysfacts' decoders are pure and stay
  pure (their rows follow them), but they read Windows structures, so the
  core may not import them. `layout.nim` stays core: it names no structure.
- **Neutral means opaque where the OS owns the value, and an enum where the
  core branches.** A volume node, a volume id, a disk key and an OS code are
  `distinct string` or a tagged `uint32` the core never parses. A bus, a
  cause class, a system role and an evidence word are core enums whose
  members are added with their producer (0007's rule for operand rows).
- **Prose stays where it is, in the core, in English, and sometimes names a
  Windows tool.** `roleWords` (section C) is the one prose table an adapter
  supplies, because `pagefile` is the Windows word for `srSwap` and the
  goldens hold it. A remedy that says "Resource Monitor" or "--allow-fixed"
  is accepted text debt; the first real port's RFC owns per-OS remedies.
- **The fake adapter is deterministic and in-memory, lives in src, and
  never ships.** It is under `src/windd/platform/fake/` because the facades
  import it by relative path and a test cannot be imported from src; the
  release build never selects it (property table, last row).
- **The `disk:N` and `vol:X` spellings stay.** What they name is the
  adapter's (`openPath`). A POSIX adapter may map `disk:N` to the Nth listed
  disk or refuse it; that decision and the rename are the port's.

**Do not.**

- No runtime platform detection, no `dynlib` loading, no `when
  defined(windows)` inside a proc body in a core module (review-held).
- No `{.importc.}` outside `platform/windows/` and `platform/posix/` except
  summary.nim's `snprintf` (C stdlib, every platform; 0007 s8).
- No change to any printed byte. A slice that cannot hold that splits.
- No second `Endpoint` hierarchy for the fake: the fake's endpoints are the
  shape of `tests/support/memendpoint.nim`, moved or shared, not a new
  design.
- No POSIX code that runs in this RFC (fork `proof-shape`).

## A. The boundary

**A1 — layout.**

```
src/windd/                     the core: cli, engine, plan, admit, guard, inventory (model, render), ...
src/windd/platform/select.nim  const platform: "windows" | "fake" | "posix", from -d:winddPlatform or the OS
src/windd/platform/<cap>.nim   one facade per capability: `when platform == "windows": import windows/<cap>; export windows/<cap>` ...
src/windd/platform/windows/    the adapter: win32.nim, wide.nim, win32file.nim, ..., plus its pure decoders and adapter.inc
src/windd/platform/fake/       the in-memory adapter (s12)
src/windd/platform/posix/      the compile-checked skeleton (s13)
```

`adapter.inc`, included by every module under platform/windows:

```nim
import ../select
when platform != "windows":
  {.error: "a Windows adapter module reached outside the windows adapter".}
```

This is RFC-0007 s4's poison with the define turned around: win32.nim and
wide.nim refuse `winddPure` (any I/O in a pure module); every Windows module
refuses `winddPlatform != windows` (any Windows in a core module). Both stay.

**A2 — the rule rows (s0).** `rules.list`'s module column becomes a path
under src/windd; the harness walks recursively; `defines` accepts
`name=value` (it already passes `-d:` and the entry, t_compile_rules.nim
`checkJob`). The new kind:

```
adapter | engine.nim | winddPlatform=fake | core | import | a Windows adapter module reached outside the windows adapter
```

The lint column `core` means the module checks under that define; the
mutation appends `import windd/platform/windows/win32`. Every module outside
platform/ gets a row, cli.nim and windd.nim included (they stay exempt from
the raises rule only). Three root blocks: `fakeRoot`, `posixRoot`, and the
existing `shipped` (0007 w2) extended to assert the fake is not linked.

**A3 — what moves, what stays.** From the 53 modules today:

| Goes under platform/windows | Stays core | Splits |
|---|---|---|
| win32, win32types, wincodes, wide, win32error, win32io, win32handle, win32file, win32device, win32inventory, win32system, win32own, devquery, elevation, interrupt, output, probe, devdesc, openplan, seam, faults (21), and 0002's win32lock and holder walk | plan, admit, operands, errors, identity, outcome, summary, progress, help, layout, units, role, probetypes, openinfo, trace, refusal, guard, inventory, engine, endpoint, nullendpoint, nobuf, setback, version, cli, windd.nim, and 0002's lockplan and devicewrite | alignedbuf (type core, VirtualAlloc adapter), stop (Region core on std/locks, Waitable from the wait facade), stopwait (protocol core, waitAny adapter), spelling (classify core, qualify adapter), sysfacts (type core, decoders adapter), tracewriter (sink core, place via the files facade) |

New core modules: `platform/select.nim`, the nine facades, `causeclass.nim`,
`devkeys.nim`. The pure set after the move: 18 core pure modules plus the
Windows pure set (win32types, wincodes, devdesc, sysdecode, openplan) plus
select.nim, each with its rows at its path.

## B. The contract

Each facade exports procs with core types only. Listed per capability with
the slice that cuts it; s14 re-derives the list from the facades at
close-out. A type named here and not in the core today is defined in
section C.

| Facade | Procs | Windows arm (today) | Slice |
|---|---|---|---|
| memory | `allocAligned(size): Result[pointer, Cause]`, `freeAligned(p)`, `pageSize(): int` | VirtualAlloc/VirtualFree (alignedbuf.nim:34), GetSystemInfo (devquery.pageSize) | s1 |
| wait | `Waitable`, `waitAny(wakes, ms): WaitResult` | win32types.nim:47, stopwait.nim:78 | s2 |
| process | `commandLineArgs(): Result[seq[string], ArgsFailure]`, `installInterrupt(): Result[void, Cause]`, `stopSignal(): StopSignal`, `interruptDone()`, `isPrivileged(): bool` | wide.nim:94, interrupt.nim, elevation.nim:21 | s3 |
| console | `Stream`, `emit`, `say`, `consoleWidth`, `consoleWidthOr`; 0002 s5's `stdinIsConsole`, `readLine` | output.nim | s4 |
| causes | `classify(c: Cause): CauseClass` | wincodes + win32error, by code | s5a |
| words | `roleWords: array[SystemRole, string]` | `pagefile`, `dump`, ... | s6b |
| files | `openPath(spec): Result[OpenSpec, Why]`, `namesDevice(spec): bool`, `probe(path, role, stop): Result[Probed, Setback]`, `placeOfPath`, `currentDirectoryPlace`, `imagePlace`, `openSourceFile(...)`, `openTargetFile(...)`, `decorate`, `allocatorFor` | wide.resolve, spelling.qualify, probe.nim:87, win32file.nim:50-71, :538-543, seam.nim | s8, s9a, s9b |
| devices | `openDevice(path, spelling, stop, spec, probed): Result[Endpoint, Setback]`, `devicePlace` | win32device.nim:152 | s10a |
| disks | `enumerate(): Result[Inventory, ListFailure]`, `readSystemFacts(): SystemFacts`, `lockSet(s, stop): Result[Held, Setback]`, `release(h: var Held)`, `rereadLayout(k: DiskKey): Result[void, Cause]`, `holders(v: VolumeId): Result[seq[Holder], Cause]` | win32inventory.nim:387, win32system.nim:226, 0002 s7b, s8b, s14 | s10b |

Rules for a contract proc: it takes and returns core types (no handle, no
`Access`, no `Ioctl`, no `Win32Code`, no `uint16` text); failure is a
`Cause` or a `Setback`, never a code; an `Endpoint` it returns is the core's
`ref object` with its methods, as today; a value the OS owns (a path to
open, a node, a key) is a `distinct string` the core does not parse.

What the contract does not include, on purpose: the overlapped I/O machinery
(`Io`, `start`, `poll`, `finish`, `cancel`; endpoint.nim:143-175) is already
behind `method`, and the Windows adapter's endpoints implement it; a POSIX
adapter may settle inside `start` (`Started`'s settled arm, a nil Waitable:
win32types.nim:49 documents that case today). The question layer
(`Answer[T]`, `Asked[T]`, 0007 s29b) stays inside the Windows adapter: the
core sees a `Setback`.

## C. Neutral domain types

Each row names the Windows identity the core carries today, where, the
neutral type that replaces it, and who produces it.

| Today | Where | Neutral | Produced by | Slice |
|---|---|---|---|---|
| NT device name `\Device\HarddiskVolumeN` as `string` | VolumeInfo.device, VolumeMember.device, Place.spFile.device (openinfo.nim:74), SystemFacts' five values (sysfacts.nim:6, :28-32), guard.hostsDevice, inventory.sourceOnTarget | `VolumeNode = distinct string` (devkeys.nim), compared by the adapter's `sameNode` | the adapter only: GetFinalPathNameByHandleW, QueryDosDeviceW; Linux `major:minor`; FreeBSD provider | s6a |
| GUID path `\\?\Volume{GUID}\` as `string` | VolumeInfo.guidPath, VolumeMember.guidPath, `volumeGuid`, `volumeLinkName` | `VolumeId = distinct string` with `$` | FindFirstVolumeW; Linux by-uuid or the node; FreeBSD provider | s6a, s7 |
| Disk number as `int`, `DiskNumber` range, 0002 s9b's `DeviceNumber` | DiskInfo.number, Probed (s9b), `partitionLinkName` | `DiskInfo.number` stays the printed ordinal; `DiskKey = distinct string` joins a probed handle to a row (Windows: the device number as text; Linux: the whole disk's dev_t) | IOCTL_STORAGE_GET_DEVICE_NUMBER; Linux stat on the node | s10b |
| `BusType` in STORAGE_BUS_TYPE order, cast from the descriptor | inventory.nim (BusType), devdesc.parseDeviceDescriptor, guard.nim (`{btUsb, btSd}`) | `Bus` enum in windd's order, with the column words; the adapter maps through an exhaustive table | devdesc (Windows); sysfs subsystem (Linux); CAM transport (FreeBSD) | s6c |
| `SystemRole`: srPagefile, srDump | sysfacts.nim:23, GuardKind gkPagefile/gkDump, guardWord | `srSwap`, `srCrashDump`; the words from `roleWords` | the adapter's words | s6b |
| `Cause.origin`: oWin32(Win32Code), oNt(NtStatus) (errors.nim:20-32); `errInvalidParameter` compared in core (nobuf.nim:21, nullendpoint.nim:24) | errors, nobuf, nullendpoint, stop.aborted, elevationHintApplies | `oOs(code: OsCode)` with `OsCode = (family: CodeFamily, value: uint32)`, rendered by family; `CauseClass` via `classify` | wincodes and win32error (Windows); errno (POSIX) | s5a, s5b |
| `Probed.deviceType: uint32` (FILE_DEVICE_*; probetypes.nim:29), printed as `devtype=` | probetypes, probe, win32device, trace | `osType: uint32`, the adapter's word, read only by the adapter | FileFsDeviceInformation (Windows); st_mode (POSIX) | s9a |
| `OpenInfo.mode`, `.attrs: uint32` printed as `mode=`, `attrs=` (trace.nim:74) | openinfo, trace, win32file | unchanged in type; documented as adapter words (st_mode and flags on POSIX); the trace keys stay | the adapter | s9b (doc) |
| `FileIdentity{volume: uint64, fileId: array[16], stream, source: idFileId | idIndex}` (identity.nim:13-24) | identity, probe, win32handle | unchanged: st_dev fits `volume`, st_ino zero-extended fits `fileId`, `stream` empty; `IdSource` gains `idStat = "stat"` with its producer | the adapter | none now |
| `Access`, `ShareMode`, `Disposition`, `OpenFlags` in `OpenPlan` (openplan.nim:34-37) | openplan, win32file | none in the core: openplan moves into the adapter; the core passes `TargetDisposition`, `TargetPin`, `writeThrough`, `direct` | — | s9b |
| `Waitable` in win32types (win32types.nim:47), `SrwLock` in stop (stop.nim:30) | endpoint, stop, stopwait | `Waitable` from the wait facade; `std/locks.Lock` (fact d) | the adapter; the stdlib | s2 |
| `seq[uint16]` text | wide, output, sysfacts.decodeUtf16, cli's `commandLineArgs` | none in core: UTF-8 everywhere; UTF-16 under platform/windows only | — | s3, s4, s6b |
| `\\.\PhysicalDriveN`, `\\?\Volume{GUID}`, `\\?\UNC\` built in spelling.qualify (spelling.nim:126-138) | spelling, wide.resolve | `openPath(spec)` in the files facade; `OpenSpec.path` opaque | the adapter | s8 |
| `\Device\CdRom`, `\Device\Floppy` prefix test in `unmappedUnread` | inventory | `VolumeInfo.notDiskBacked: bool` set by the adapter | the adapter | s6a |

## D. The boundary against a second consumer

The contract is checked, before any arm is written, against what Linux,
FreeBSD and macOS offer for each capability. Where the second consumer's
shape differs from Windows', the contract is written for both; where it is
the same, that is noted. This is the "proof-spike a second consumer"
principle, and s13 is where the spike is compiled.

| Capability | Windows (today) | Linux | FreeBSD | macOS (named only) | What the contract must allow |
|---|---|---|---|---|---|
| Unbuffered open | FILE_FLAG_NO_BUFFERING; refusal 87/50 at open or probe falls back (nobuf) | O_DIRECT; EINVAL at open on tmpfs/overlay, alignment to BLKSSZGET | O_DIRECT on devices; sector alignment | F_NOCACHE after open; `/dev/rdiskN` needs alignment | `direct: bool` in the open, and `ccDirectRefused` as a class (s5a), not a code |
| Geometry | IOCTL_DISK_GET_DRIVE_GEOMETRY_EX, STORAGE_QUERY_PROPERTY alignment and adapter | BLKGETSIZE64, BLKSSZGET, BLKPBSZGET; `queue/max_sectors_kb` | DIOCGMEDIASIZE, DIOCGSECTORSIZE, DIOCGSTRIPESIZE | DKIOCGETBLOCKSIZE, DKIOCGETBLOCKCOUNT | `Geometry` (length, unit, maxTransfer) is already the neutral answer; `Option[Unit]` for "did not say" stays |
| Identity | FILE_ID_INFO or the 64-bit index | st_dev, st_ino | st_dev, st_ino | st_dev, st_ino | `FileIdentity` as is; `IdSource` gains a member |
| Probe | FileFsDeviceInformation device type | st_mode: S_ISREG/DIR/BLK/CHR/FIFO | same | same | `ObjectKind` as is; `osType` opaque |
| Place of a handle | GetFinalPathNameByHandleW VOLUME_NAME_NT | fstat st_dev, joined to /proc/self/mountinfo by major:minor | fstatfs f_mntfromname | fstatfs | `VolumeNode` as an opaque string both sides produce the same way |
| Inventory | SetupDi device interfaces, FindFirstVolume, extents ioctl, partition links | /sys/class/block (size, removable, ro, device/vendor, model, subsystem for the bus), partitions as children, mountinfo | GEOM confxml (sysctl), `geom disk list`, getmntinfo | IOKit registry, diskutil | `Inventory` as is; `Bus` a word; `VolumeId`/`VolumeNode` opaque; `extents` stay (a partition is an extent on one disk) |
| System facts | registry, NtQuerySystemInformation, virtdisk | root's st_dev (srSystem), the ESP mount or type GUID (srBoot), /proc/swaps (srSwap), kdump config (srCrashDump: unread is allowed), loop backing_file (srHost) | root st_dev, `swapinfo`, dumpdev | root, `sysctl vm.swapusage` | `SystemFacts` with neutral roles; `Option` for unread stays |
| Lock and dismount | FSCTL_LOCK_VOLUME, FSCTL_DISMOUNT_VOLUME per volume, held for the copy | O_EXCL on the whole disk (EBUSY when any partition is mounted or held) after umount2 of each member; BLKRRPART after | exclusive open of the provider is refused while a consumer is open unless kern.geom.debugflags has 16; unmount first | DiskArbitration claim and unmount | `lockSet(VolumeSet)` returns an opaque `Held`: the adapter decides whether the lock is per volume or per disk; `rereadLayout(DiskKey)` is a separate call |
| Holders | SystemExtendedHandleInformation, NtQueryObject (0002 d2) | readlink over /proc/*/fd, /sys/class/block/X/holders | GEOM consumers in confxml, fstat(1) | lsof | `holders(VolumeId): seq[Holder{pid, name}]`, best effort, `Cause` when unread |
| Write-through, flush | FILE_FLAG_WRITE_THROUGH, FlushFileBuffers | O_SYNC/O_DSYNC, fsync, BLKFLSBUF | O_SYNC, fsync | F_FULLFSYNC | `writeThrough: bool`; `flush` is already a method |
| Async I/O | OVERLAPPED, wait on an event, CancelIoEx | pread/pwrite synchronously, or io_uring later | same | same | `Started` settles inside `start`; `Waitable` nil; `cancel` a no-op; already allowed |
| Arguments | CommandLineToArgvW, UTF-16 validated | argv bytes, no conversion | same | same | `Result[seq[string], ArgsFailure]`; afBadArgument may never fire |
| Console | WriteConsoleW, GetConsoleScreenBufferInfo, GetConsoleMode | isatty, TIOCGWINSZ, write | same | same | `emit`, `consoleWidth`, `stdinIsConsole` as named |
| Interrupt | SetConsoleCtrlHandler on a handler thread; the second press ends the process | sigaction(SIGINT) sets an atomic and writes an eventfd (the Waitable); a second SIGINT restores default | same (kqueue EVFILT_SIGNAL possible) | same | `installInterrupt`, `stopSignal` over a flag and a Waitable: the region and shield (0007 s30a) are core |
| Privilege | token elevation | geteuid() == 0 | same | same | `isPrivileged(): bool`; the hint words stay core |
| Memory | VirtualAlloc page-aligned | posix_memalign or mmap | same | same | `allocAligned` |

The one place the Windows shape is visibly narrower than Linux's is the
lock: Windows locks volumes, Linux locks the disk. `lockSet` takes the set
and returns `Held` so either fits; the trace lines 0002 s7a adds (`lock
vol=`, `dismount vol=`) are the Windows adapter's events as data (0002 s7b
returns them, the session traces them), so a disk-level lock traces one
line. Nothing else in the table needs a new core type beyond section C.

## E. What RFC-0002 does now

Advisory: this RFC edits no 0002 document (0002 is in progress and its
grind loop owns its handoff). Corey adds one line to the 0002 handoff
pointing here if `start-gate` resolves to A or B. Each point is what makes
the later move a `git mv`:

1. **No Win32 type in a signature cli or a core module calls.** win32lock
   (s7b), the holder walk (s14), the console reader (s5) and the probe's
   device number (s9b) export procs that take and return core types:
   `VolumeSet`, an opaque `Held`, `Cause`, `Setback`, `Option[string]`. A
   `WinFileHandle`, `Access`, `Ioctl`, `Win32Code` or `NtStatus` in an
   exported signature that cli reaches is what s5b and s9b would have to
   re-sign.
2. **devicewrite (s8b) is core.** It already injects its opener and locker
   as procs (`open: DeviceOpener = realOpen, locks: Locker = realLocks`);
   keep those proc types in a pure module and keep devicewrite free of
   `import win32`, `wide` or any `win32*` module, so it is a core module on
   the day it lands and the facade's procs are what it is called with.
3. **lockplan (s6) is pure and shaped like openplan**: fine, and it stays
   core, because its Needs are "lock i", "dismount i", "wait ms", not
   CreateFileW's words. If a Need carries a Windows constant, it is the
   adapter's.
4. **s9b's `deviceNumber`**: name the field for what it joins (`disk`), type
   it `distinct` over the number or a string, and compare it only with
   `==`; s10b retypes it to `DiskKey` either way.
5. **s7a's trace arms** print `vol=<guid path>`: that is `$VolumeId` after
   s6a, unchanged text.
6. **Words**: a new refusal remedy that names a Windows tool is accepted
   (Global verdicts), but a new `SystemRole`, `GuardKind` or `Evidence`
   member is a core enum member and is named for what it is, not for the
   Windows API that reads it.
7. **New modules land flat** (`src/windd/win32lock.nim`), classified in
   rules.list as today; s9b moves them with the rest.

## Unverified Nim facts

Probed first, in the slice named; the outcome is recorded here.

| Fact | Claim | Fallback | Probed in |
|---|---|---|---|
| a | `nim check --os:linux` on the container's Windows Nim 2.2.10 semantic-checks a module importing std/posix with no C compiler and no Linux stdlib differences that fail | proof-shape.B becomes A, and the skeleton is dropped or checked with `--os:windows` against a posix-shaped stub | s0 |
| b | A `const platform {.strdefine.}`-derived constant read in a top-level `when` selects an `import` and an `export` of the chosen module's symbols, and call sites resolve statically | a per-facade `when defined(winddPlatformFake)` boolean define per arm | s1 |
| c | An `{.error.}` under `when platform != "windows"` in an included `adapter.inc` fires only for a module that is compiled, so a bypass import is what triggers it and an unimported Windows module is silent | known to hold for win32.nim's winddPure block today; restated for the include form | s1 |
| d | `std/locks.Lock` acquires on Windows without allocation and may be taken from the console control handler thread (the handler rule, 0007 A) | the lock stays a contract type in the wait facade with a Windows arm over SRW | s2 |
| e | The release build's dependency list (`nim genDepend`, or `--genScript`) can be read by t_compile_rules to assert the fake directory is absent; else a `when platform == "windows": {.error.}` in the fake's modules is the form | the `{.error.}` form | s12 |
| f | A unit test that imports a facade compiles under `-d:winddPlatform=fake` with the test's existing `unitFlags` and no other change, so coreTests needs only the define | a second build pass with a different cache key | s0 |
| g | `defines` entries pass as `-d:<entry>`, so `winddPlatform=fake` needs no harness change | read: t_compile_rules.nim `checkJob`, `for d in defines: result.args.add "-d:" & d` | s0 (a test, not a probe) |

## Evidence

Counted on the tree at 0be973a with the 0002 s2a/s2b edits present
(2026-11-07); file:line where one line carries the fact.

- **Modules.** 52 under src/windd plus src/windd.nim: 53. rules.list
  classifies 51: 24 with poison rows (the pure set) and 27 with a raises row
  only; cli.nim and windd.nim are exempt (t_compile_rules `exempt`).
- **Direct Win32 reach.** 21 of 53 import `win32` or `wide`: alignedbuf,
  cli, devquery, elevation, faults, interrupt, output, probe, stop,
  stopwait, tracewriter, wide, win32device, win32error, win32file,
  win32handle, win32inventory, win32io, win32own, win32system, windd.nim.
  Five import the pure win32types: devdesc (devdesc.nim:15), endpoint
  (endpoint.nim:25), openplan (openplan.nim:12), sysfacts (sysfacts.nim:18),
  win32. win32.nim holds 69 `importc` declarations; the only other `importc`
  in src is summary.nim's `snprintf` (C stdlib).
- **Windows vocabulary in the pure set** (a grep for NT names, GUID paths,
  BusType, FSCTL/IOCTL, Win32/NTSTATUS, UTF-16, `\??\`, pagefile, CdRom,
  `ERROR_`/`STATUS_`/`FILE_`/`GENERIC_`): win32types 79, wincodes 43,
  inventory 40, devdesc 28, sysfacts 21, openplan 19, errors 17, guard 6,
  refusal 5, openinfo 5, spelling 5, identity 3, help 3, probetypes 1,
  layout 1, trace 1, units 1; zero in plan, admit, operands, outcome,
  summary, progress, role. 17 of 24 pure modules carry at least one.
- **cli.nim** imports 11 I/O modules by name (cli.nim:9-11: elevation,
  wide, interrupt, output, probe, seam, tracewriter, win32device, win32file,
  win32inventory, win32system); windd.nim imports 3 (windd.nim:4:
  interrupt, output, wide).
- **Exported Win32 types in signatures a core module could call:**
  `devquery.call(h: WinFileHandle, ...)` (devquery.nim:94),
  `win32inventory.openZero(): Result[Owned[WinFileHandle], Cause]`
  (win32inventory.nim:52), `OpenPlan`'s four words (openplan.nim:34-37),
  `Waitable` (win32types.nim:47) through endpoint and stop.
- **Where the poison lives:** win32.nim:11-12 and wide.nim:12-13, with 24
  poison rows in rules.list and `poisonDefine = "winddPure"` in
  t_compile_rules; pureTests lists 21 unit tests.
- **Tests.** 60 unit, 14 e2e (each spawns the exe), 11 host scripts (10 in
  host.yml's exact set plus New-FixedVhd), 14 support modules (6 import a
  win32-family module: bigfile, golden_vectors, hookcodes, manualendpoint,
  scratch, teststop). 32 unit tests import an I/O module; 28 do not. 89
  golden files plus 10 trace goldens.
- **Toolchain.** One container image, Windows, MSVC (Dockerfile:6); one
  workflow, windows-2025, dispatch only (host.yml:7, :17). No Linux
  toolchain anywhere.
- **0002.** 23 slices remaining (handoff, 2026-11-07); pending I/O modules
  win32lock (s7b), devicewrite (s8b), the holder walk (s14); pure lockplan
  (s6).

## Testing

- **Compile-failure tests.** `t_compile_rules` grows three things (s0):
  path-qualified rows and a recursive walk; the `adapter` rule, checked and
  mutated exactly as `poison` is (nim check under the define on a copy; an
  appended Windows import must be refused); and the root blocks `fakeRoot`
  and `posixRoot`, each `nim check` rooted at src/windd.nim under its define
  (and `--os:linux` for posix), each with a rule-removed control. `coreTests`
  sits beside `pureTests`: every unit test whose imports are core-only is
  compiled under the fake define (fact f). The Definition-of-done run is the
  full sweep (`dev.ps1 rules`); the bound in dev.ps1 is re-measured if the
  rows outgrow it (about 50 adapter rows and three root checks added).
- **The fake run.** `t_platform_fake` (s12) is the one unit test built with
  `-d:winddPlatform=fake`; it runs `runCli` end to end. tools/container.ps1
  states the flag beside `$unitFlags` and the build-flag equivalence lint
  (0007 s2b) reads it, so the release and seam exes still differ only by
  `-d:winddNobufSeam`.
- **Goldens.** Every slice asserts `t_golden`, `t_golden_trace` (masked as
  0007 s0c states) and the list goldens unchanged. No slice regenerates a
  golden except where s5a's nul-endpoint suffix decides, and that is stated
  there.
- **Container gate per slice; host gates at named points.** `dev.ps1 test
  tests` from a worktree at the sha (tools/certify.ps1) for every slice.
  `host.yml` is dispatched after s4 (console), after s9b (the adapter moved
  by path), after s10b (disks) and at the certified sha. The host scripts
  do not change: the Windows adapter is the same code.
- **Bench.** DoD item 6, once, at close-out, against the pre-0008 sha.

## Order

A topological order; slices on one line may be reordered unless a Needs line
forbids it.

1. s0
2. s1, s2, s3, s4 (the leaves: memory, wait, process, console)
3. s5a, s5b (causes)
4. s6a, s6b, s6c (identities, roles, bus); s7 (inventory and devdesc); s8
   (spelling)
5. s9a, s9b (files); s10a, s10b (devices, disks); s11 (trace sink)
6. s12 (the fake, whole); s13 (the POSIX skeleton, under proof-shape.B/.C)
7. s14 (docs) last

Every slice body ends with a `Needs:` line; the profile has no slice-level
dependency field, so the Needs lines are the record.

Hot files serialise their slices:

| File | Slices touching it |
|---|---|
| `cli.nim` | s3, s4, s8, s9a, s9b, s10a, s10b, s11, s12 |
| `errors.nim` | s3, s5a |
| `inventory.nim` | s6a, s6c, s7, s10b |
| `win32file.nim` | s5b, s6a, s9a, s9b |
| `wide.nim` | s3, s4, s5b, s8 |
| `stop.nim` | s2, s5a |
| `rules.list` | s0, s1, s5b, s7, s9b, s13, s14 |
| `t_compile_rules.nim` | s0, s12, s13 |

## Out of scope

The product's name and the `disk:N` spelling's meaning elsewhere (a later
RFC). Shipping a Linux, FreeBSD or macOS build; a POSIX adapter that runs
(s13 compiles, never runs); io_uring or any POSIX async design; a Linux
test harness (dev.ps1 and tools/container.ps1 stay Windows; an Ubuntu job is
proof-shape.C's, and the Linux RFC's otherwise). macOS beyond the table in
section D. Any change to output, operands, exit codes or help. Moving
tests/host (Windows by nature; it becomes `tests/host/windows/` when a
second host exists). The method-dispatch endpoints, the stop machinery's
region and shield, and the question layer, which stay as RFC-0007 left them.
