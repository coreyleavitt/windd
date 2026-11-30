## The golden vectors: every user-visible text the base renders today, as
## (file name, text) pairs. t_golden compares them to tests/golden/*.txt;
## golden_regen writes those files from them. The files are the pin, so a
## slice that changes a text on purpose regenerates the file and says so in
## its commit.
##
## Each text is what the exe prints, framing included ("windd: ", the newline,
## the synopsis after a usage error). The four frames below
## (`usageLine`, `parseText`, `complained`, `reported`) are the exe's own, which cli.nim
## keeps inside procs that write to the stream; the exe-side e2e tests cover
## that framing end to end. Five texts are produced by code that only writes:
## they are captured from a child process running the real procs (see
## `childMain`). Five are produced by a real file open, in a scratch
## directory, because their wording sits inline in the opener.

import std/[options, os, osproc, strutils, times]
import vendor/results
import windd/[admit, endpoint, errors, help, identity, inventory, operands, printable, setback,
              outcome, plan, probe, probetypes, progress, refusal, relaunchwire, spelling, stop, summary, sudoadvice, uac, wide, win32, win32error]
import windd/cli {.all.}
from windd/copyphase import Note, line, nkSkipPast
import windd/engine {.all.}
import windd/nullendpoint
import windd/faults
import windd/win32file {.all.}
import completions, window, rawoff, scratch, teststop

type Vector* = tuple[name, text: string]

const childVar = "WINDD_GOLDEN_CHILD"

proc goldenDir*(): string = currentSourcePath().parentDir.parentDir / "golden"

# ---- the exe's frames -----------------------------------------------------

proc usageLine(msg: string): string = "windd: " & msg & "\n"
  ## cli.usageFail

proc parseText(e: UsageError): string =
  ## runCli, on a parse failure.
  result = if e.msg.len > 0: "windd: " & e.msg & "\n" else: ""
  if e.showUsage: result.add usageSynopsis & "\n"

proc complained(e: WinddError; spelling: string; note = ""): string =
  ## cli.complain
  var v = e
  if v.endpoint.len == 0: v.endpoint = spelling
  "windd: " & $v & note & "\n"

proc reported(s: Setback; spelling: string): string =
  ## cli.report
  case s.kind
  of sbStopped, sbRefused: "windd: " & render(s, spelled("in.bin", spelling)) & "\n"
  of sbFailed: complained(s.err, spelling)

# ---- children: the texts only a writer produces ---------------------------

proc childMain*() =
  ## Run first by every program that uses the vectors. In the child it runs
  ## one real proc, which writes its text to stderr, and exits.
  let mode = getEnv(childVar)
  if mode.len == 0: return
  case mode
  of "stopped-plain": discard stoppedBeforeCopy("out.bin", false)
  of "stopped-created": discard stoppedBeforeCopy("out.bin", true)
  of "install-failure":
    proc failing(): Result[void, Cause] = err(systemCause(errAccessDenied))
    var phase = phNoCopy
    var run = realRun()
    run.ports.installStop = failing
    discard runCli(@["if=in.bin", "of=out.bin"], phase, run)
  else: quit "unknown golden child mode: " & mode, 99
  quit 0

proc fromChild(mode: string): string =
  putEnv(childVar, mode)
  defer: delEnv(childVar)
  let (text, code) = execCmdEx(quoteShell(getAppFilename()), {poStdErrToStdOut})
  doAssert code == 0, "golden child " & mode & " exited " & $code & ": " & text
  text

# ---- spelling, admit, plan, operands --------------------------------------

proc spellingVectors(): seq[Vector] =
  for (name, s) in [("stdio", "-"), ("bad-disk", "disk:x"), ("bad-volume", "vol:??"),
                    ("drive-relative", "C:"),
                    # GetFullPathNameW refuses a path over 32767 characters.
                    ("invalid-path", repeat('x', 33000))]:
    let r = resolveOperand(s, rDst)
    doAssert r.isErr, name
    result.add ("refusal-spelling-" & name, usageLine(render(r.error, spelled("", s))))

proc admitVectors(): seq[Vector] =
  template src(name, spelling: string; kind: ObjectKind) =
    result.add ("refusal-admit-source-" & name, usageLine(render(admitSource(kind).error, spelled(spelling, ""))))
  template dst(name, spelling: string; found: ObjectKind; spec = esPath) =
    result.add ("refusal-admit-target-" & name, usageLine(render(admitTarget(Probed(kind: found), spec, tdAlways).error, spelled("", spelling))))
  src("null", "nul", obNull)
  src("directory", "C:\\data", obDirectory)
  src("pipe", "\\\\.\\pipe\\p", obPipe)
  src("char-device", "\\\\.\\COM1", obCharDevice)
  dst("directory", "C:\\data", obDirectory)
  dst("pipe", "\\\\.\\pipe\\p", obPipe)
  dst("char-device", "\\\\.\\COM1", obCharDevice)
  # RFC-0002 s9c, s13a: a disk and a volume target are admitted; their refusals are the guard's.

proc fileId(n: uint8; source = idFileId): Identity =
  var f = FileIdentity(volume: 7, source: source)
  f.fileId[0] = n
  known(f)

proc side(role: Role; length = knownExtent(4096); caps = {cRead, cWrite};
          identity = fileId(1); maxTransfer = unlimited): EndpointInfo =
  EndpointInfo(geo: Geometry(length: length, unit: Unit(512), maxTransfer: maxTransfer),
               caps: caps, identity: identity)

proc planVectors(): seq[Vector] =
  proc refused(name: string; r: PlanRequest; src, dst: EndpointInfo;
               created = false): Vector =
    let p = plan(r, src, dst)
    doAssert p.isErr, name
    ("refusal-plan-" & name, usageLine(render(p.error, spelled("in.bin", "out.bin"), created)))
  let base = PlanRequest(count: some(1024'i64), transferSize: anyTransfer)
  result.add refused("source-unverifiable", base, side(rSrc, identity = unverifiable()),
                     side(rDst, identity = fileId(2)))
  result.add refused("target-unverifiable", base, side(rSrc, identity = fileId(1)),
                     side(rDst, identity = unverifiable()))
  result.add refused("source-cannot-read", base, side(rSrc, caps = {}), side(rDst))
  result.add refused("target-cannot-write", base, side(rSrc), side(rDst, caps = {cRead}))
  result.add refused("transfer-too-small", base, side(rSrc, maxTransfer = boundedBytes(256)), side(rDst))
  result.add refused("no-length", PlanRequest(transferSize: anyTransfer), side(rSrc, length = unboundedExtent),
                     side(rDst, identity = fileId(2)))
  result.add refused("same-file", base, side(rSrc), side(rDst))
  result.add refused("target-too-small", base, side(rSrc),
                     side(rDst, length = knownExtent(512), caps = {cRead, cWrite}, identity = fileId(2)))
  result.add refused("overlap", PlanRequest(eof: eofKeep, dstOff: Pos[rDst](512), count: some(2048'i64), transferSize: anyTransfer),
                     side(rSrc), side(rDst))
  result.add refused("target-cannot-read", PlanRequest(dstOff: Pos[rDst](100), eof: eofKeep,
                     count: some(1024'i64), transferSize: anyTransfer), side(rSrc), side(rDst, caps = {cWrite},
                     identity = fileId(2)))
  # A refusal after the open created the target says so (F109).
  result.add refused("same-file-created", base, side(rSrc), side(rDst), created = true)
  result.add ("warning-skip-past-end",
              line(Note(kind: nkSkipPast, skipOperand: "skip=10", skipSource: "in.bin",
                        skipOffset: Pos[rSrc](5120), skipLength: knownExtent(4096))) & "\n")

proc operandsVectors(): seq[Vector] =
  proc text(args: openArray[string]): string =
    let p = parse(args)
    doAssert p.isErr, "no refusal for " & args.join(" ")
    parseText(p.error)
  const copy = ["if=in.bin", "of=out.bin"]
  for (name, args) in [
      ("no-arguments", newSeq[string]()),
      ("list-with-arguments", @["list", "x"]),
      ("number-invalid", @["bs=abc"]),
      ("number-too-large", @["bs=99999999999999999999"]),
      ("number-below-minimum", @["bs=0"]),
      ("transfer-size-too-large", @["--transfer-size=2T"]),
      ("unrecognized-option", @["--bogus"]),
      ("unrecognized-operand-bare", @["foo"]),
      ("unrecognized-operand-named", @["foo=bar"]),
      ("source-empty", @["if="]),
      ("target-empty", @["of="]),
      ("input-flag-invalid", @["iflag=bogus"]),
      ("output-flag-out-of-scope", @["oflag=append"]),
      ("output-flag-invalid", @["oflag=bogus"]),
      ("conv-planned-rescue", @["conv=noerror"]),
      ("conv-planned-streams", @["conv=sparse"]),
      ("conv-out-of-scope", @["conv=ascii"]),
      ("conv-invalid", @["conv=bogus"]),
      ("status-invalid", @["status=bogus"]),
      ("missing-source", @["of=out.bin"]),
      ("missing-target", @["if=in.bin"]),
      ("excl-and-nocreat", @copy & "conv=excl,nocreat"),
      ("direct-and-nocache-input", @copy & "iflag=direct,nocache"),
      ("direct-and-nocache-output", @copy & "oflag=direct,nocache"),
      ("skip-overflow", @copy & "skip=9999999999999999"),
      ("seek-overflow", @copy & "seek=9999999999999999")]:
    result.add ("refusal-operands-" & name, text(args))

# ---- errors outside those modules -----------------------------------------

proc errorVectors(): seq[Vector] =
  result.add ("error-interrupted-while-opening", "windd: " & render(Setback(kind: sbStopped), spelled("", "")) & "\n")
  result.add ("error-interrupted-created",
              "windd: " & render(Setback(kind: sbStopped, created: true), spelled("", "")) &
              emptyTargetNote("out.bin") & "\n")
  result.add ("error-bad-argument", usageLine(badArgumentMsg(3)))
  result.add ("error-nt-status",
              complained(WinddError(op: opOpen, role: rSrc,
                                    cause: ntCause("NtQueryVolumeInformationFile",
                                                   NtStatus(0xC00000BB'u32))), "\\\\.\\X:"))
  result.add ("error-nt-access-denied-device",
              complained(WinddError(op: opOpen, role: rSrc, hint: elevationHint,
                                    cause: ntCause("NtQueryVolumeInformationFile",
                                                   STATUS_ACCESS_DENIED)), "\\\\.\\X:"))
  # RFC-0009 B6: one denial per Denied, over the inline-sudo advice of one command.
  const denied = [(dnySwitch, "switch"), (dnyNoConsole, "no-console"),
                  (dnyNoDesktop, "no-desktop"), (dnyRelaunched, "relaunched")]
  for (why, name) in denied:
    result.add ("error-denied-" & name,
                complained(deniedError(rDst, why, sudoAdvice(ssInline, "windd.exe if=in.bin of=disk:2")),
                           "disk:2"))
  # RFC-0009 B2: the pre-launch notice, one text, whichever stream carries it.
  result.add ("notice-elevation", elevationNotice & "\n")
  result.add ("error-stopped-before-copy", fromChild("stopped-plain"))
  result.add ("error-stopped-before-copy-created", fromChild("stopped-created"))
  result.add ("error-ctrlc-install-failure", fromChild("install-failure"))

proc openVectors(): seq[Vector] =
  ## The five wordings that sit inline in win32file's opener, from real opens.
  let dir = scratchDir("windd-golden", "open")
  proc openAs(path: string; pin: TargetPin; disposition = tdAlways): Result[Win32File, Setback] =
    openTargetFile(path, "out.bin", pin, noStop(), disposition = disposition)
  # A file the probe could not identify.
  let unread = dir / "unread.bin"
  writeFile(unread, "x")
  let u = openAs(resolveOperand(unread, rDst).get.path, TargetPin(seen: pkUnidentified))
  doAssert u.isErr
  result.add ("error-identity-unreadable", reported(u.error, "out.bin"))
  # A file where the probe saw nothing, under conv=nocreat.
  let appeared = dir / "appeared.bin"
  writeFile(appeared, "x")
  let ap = openAs(resolveOperand(appeared, rDst).get.path, TargetPin(seen: pkAbsent), tdExisting)
  doAssert ap.isErr
  result.add ("error-target-changed", reported(ap.error, "out.bin"))
  # A symbolic link to nothing.
  let dangling = dir / "dangling.bin"
  let (o, c) = execCmdEx("cmd /c mklink \"" & dangling & "\" \"" & dir / "gone.bin" & "\"")
  doAssert c == 0, "mklink failed (privilege?): " & o
  let a = openAs(resolveOperand(dangling, rDst).get.path, TargetPin(seen: pkAbsent))
  doAssert a.isErr
  result.add ("error-open-dangling-link", reported(a.error, "out.bin"))
  # A new stream named through a junction.
  createDir(dir / "victim")
  let (o2, c2) = execCmdEx("cmd /c mklink /J \"" & dir / "junction" & "\" \"" &
                           dir / "victim" & "\"")
  doAssert c2 == 0, "mklink /J failed: " & o2
  let s = openAs(resolveOperand(dir / "junction:s", rDst).get.path, TargetPin(seen: pkAbsent))
  doAssert s.isErr
  result.add ("error-open-stream-on-link", reported(s.error, "out.bin"))
  # A read-only file.
  let ro = dir / "readonly.bin"
  writeFile(ro, "x")
  setFilePermissions(ro, {fpUserRead})
  let spec = resolveOperand(ro, rDst).get
  let pin = (let route = admitTarget(probe(spec.path, rDst, noStop()).get, esPath, tdAlways).get; doAssert route.kind == dsStream; let st = route.stream; doAssert st.kind == skFile; st.pin)
  let r = openAs(spec.path, pin)
  setFilePermissions(ro, {fpUserRead, fpUserWrite})
  doAssert r.isErr
  result.add ("error-open-read-only", reported(r.error, "out.bin"))

proc codedVectors(): seq[Vector] =
  ## The texts that carry a Win32 code beside windd's own words, with no system
  ## text: from the real producers, whose wording sits inline in them.
  var hooks = realHooks()
  hooks.storage = proc (spelling: string; h: WinFileHandle; storage: var FileStorageInfo): Result[void, Cause] =
    storage.logicalBytesPerSector = 0
    Result[void, Cause].ok()
  let unit = fileUnit(WinFileHandle(nil), rDst, "out.bin", hooks)
  doAssert unit.isErr
  result.add ("error-open-unusable-sector-size", complained(unit.error, "out.bin"))
  result.add ("error-alloc-failure", complained(allocFailure(1048576, systemCause(errNotEnoughMemory)), ""))
  let noPort = faultQueue("out.portfail.bin", quietStop())
  doAssert noPort.isErr
  result.add ("error-port-failure", complained(noPort.error, "out.portfail.bin"))
  var bytes: array[1024, byte]
  let aligned = cast[ptr UncheckedArray[byte]](addr bytes[0])
  let unaligned = cast[ptr UncheckedArray[byte]](
    if cast[int](addr bytes[0]) mod 512 == 0: addr bytes[1] else: addr bytes[0])
  proc refused(off: int64; len: int; buf: ptr UncheckedArray[byte]): string =
    let e = newNullEndpoint()
    let io = e.newIo(newInlineCompletions()).get
    discard e.rawStart(io, ioWrite, off, len, buf)
    complained(e.finish(io).error, "nul")
  result.add ("error-null-offset", refused(1, 512, aligned))
  result.add ("error-null-length", refused(0, 511, aligned))
  result.add ("error-null-buffer", refused(0, 512, unaligned))

# ---- help, summary, progress, list ----------------------------------------

proc summaryVectors(): seq[Vector] =
  func secs(s: float): Duration = initDuration(milliseconds = int(s * 1000))
  for (name, bytes, ibs, obs, elapsed, status) in [
      ("default", 3 * 512 + 17'i64, 512, 512, secs(2), none(Status)),
      ("unequal-blocks", 9000'i64, 512, 4096, secs(1), none(Status)),
      ("noxfer", 4096'i64, 512, 512, secs(1), some(stNoxfer)),
      ("none", 4096'i64, 512, 512, secs(1), some(stNone)),
      ("zero-bytes-no-time", 0'i64, 512, 512, DurationZero, none(Status)),
      ("one-byte", 1'i64, 512, 512, secs(1), none(Status)),
      ("below-a-kilobyte", 999'i64, 512, 512, secs(1), none(Status)),
      ("kilobyte-only-si", 1000'i64, 512, 512, secs(1), none(Status)),
      ("fractional-seconds", 1048576'i64, 4096, 4096, secs(1.5), none(Status)),
      ("gibibytes", 5368709137'i64, 1048576, 1048576, secs(90), none(Status))]:
    result.add ("summary-" & name,
                render(Outcome(bytesIn: bytes, bytesOut: bytes), ibs, obs, elapsed, status))

proc progressVectors(): seq[Vector] =
  func ms(n: int): Duration = initDuration(milliseconds = n)
  # A redirected stream: whole lines, one per interval, none between.
  var p = initProgress(ms(1000))
  var t = ""
  for (at, bytes) in [(500, 10'i64), (1000, 1048576), (1400, 2000000), (2600, 5000000)]:
    t.add p.tick(bytes, ms(at), 0)
  t.add p.finish()
  result.add ("progress-redirected", t)
  # A console: redrawn in place, clipped to one short of the width, ended by
  # finish with a newline.
  var c = initProgress(ms(1000))
  var u = ""
  for (at, bytes) in [(1000, 1048576'i64), (2000, 123456789), (3000, 5)]:
    u.add c.tick(bytes, ms(at), 40)
  u.add c.finish()
  result.add ("progress-console-clipped", u)

proc listVectors(): seq[Vector] =
  func vol(guid: string; mounts: seq[string]; extents: seq[tuple[disk: int, off, len: int64]];
           problem = ""): VolumeInfo =
    VolumeInfo(guidPath: "\\\\?\\Volume{" & guid & "}\\", mountPoints: printables(mounts),
               extents: extents, problem: printable(problem))
  const mib = 1024'i64 * 1024
  let disks = @[
    DiskInfo(number: 0, vendor: lit("ACME"), product: lit("FastDisk"), serial: lit("SN0001"),
             size: 512'i64 * 1024 * mib, bus: btNvme, removable: false,
             logicalSector: some(Unit(512)), physicalSector: some(Unit(4096)),
             maxTransfer: some(boundedBytes(2 * int(mib))),
             volumes: @[vol("11111111-2222-3333-4444-555555555555", @["C:\\"],
                            @[(0, mib, 100 * mib)]),
                        vol("aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee", @[],
                            @[(0, 101 * mib, 10 * mib), (1, 0, 5 * mib)])]),
    DiskInfo(number: 1, vendor: lit(""), product: lit(""), serial: lit(""), size: 32'i64 * 1024 * mib,
             bus: btUsb, removable: true,
             logicalSector: some(Unit(512)), physicalSector: some(Unit(512)),
             maxTransfer: some(boundedBytes(int(mib))),
             problem: lit("reading device properties: Access is denied (error 5)"))]
  let unmapped = @[
    vol("01234567-89ab-cdef-0123-456789abcdef", @["D:\\"], @[]),
    vol("fedcba98-7654-3210-fedc-ba9876543210", @[], @[],
        refusedProblem(ListFailure(step: "opening volume",
                                   cause: win32Cause(Win32Code(5), "Access is denied")),
                       [], elevationHint))]
  let unreadable = @[Unreadable(name: lit("\\\\?\\usbstor#disk&ven_x#1#{guid}"),
                                problem: lit("opening: Access is denied (error 5)"))]
  # Disk 0 is a fixed NVMe disk; disk 1 is a USB disk whose properties were not read.
  let goldGuards = [guardWord[gkFixed], guardWord[gkUnread]]
  result.add ("list-wide", render(disks, 120, goldGuards, unmapped, unreadable))
  result.add ("list-clipped", render(disks, 60, goldGuards, unmapped, unreadable))
  result.add ("list-unclipped", render(disks, 0, goldGuards, unmapped, unreadable))
  result.add ("list-unmapped-not-ready",
              render(@[], 120, [], @[vol("01234567-89ab-cdef-0123-456789abcdef", @["D:\\"], @[],
                                     refusedProblem(ListFailure(step: "opening volume",
                                       cause: win32Cause(Win32Code(21), "The device is not ready")),
                                       [], ""))]))
  result.add ("list-empty", render(@[], 120, []))
  result.add ("list-failure",
              usageLine($ListFailure(step: "enumerating volumes (FindFirstVolumeW)",
                                     cause: win32Cause(Win32Code(5), "Access is denied"))))

proc vectors*(): seq[Vector] =
  result.add ("help", helpText)
  result.add spellingVectors()
  result.add admitVectors()
  result.add planVectors()
  result.add operandsVectors()
  result.add errorVectors()
  result.add openVectors()
  result.add codedVectors()
  result.add summaryVectors()
  result.add progressVectors()
  result.add listVectors()
