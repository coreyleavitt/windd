## F80, F96: how a file endpoint is opened is a pure decision, so the whole
## matrix (role x conv= disposition x what the probe saw) is a table, and so is
## the open itself: what it asks, in what order, and what the answers mean. Pure.

import std/[options, unittest]
import vendor/results
import windd/[endpoint, errors, guard, identity, nullendpoint, openplan, probetypes, refusal,
              shape, win32types]
import ../support/[confirmed, memendpoint]

const target = "out.bin"   # the spelling a refusal names

proc someId(stream = ""): FileIdentity =
  FileIdentity(volume: 1, source: idFileId, stream: stream)

func raw(x: Access | ShareMode | OpenFlags): DWORD = DWORD(x)
  ## The words are compared as the DWORDs CreateFileW is given.

const reparse = FILE_FLAG_OPEN_REPARSE_POINT

type Row = object
  disposition: TargetDisposition
  seen: PinKind
  refused: bool           ## no plan: a file that cannot be identified cannot be adopted (F94)
  create: bool            ## CREATE_NEW (else OPEN_EXISTING)
  expect: ExpectKind

proc pinOf(k: PinKind): TargetPin =
  case k
  of pkAbsent: TargetPin(seen: pkAbsent)
  of pkIdentified: TargetPin(seen: pkIdentified, id: someId())
  of pkUnidentified: TargetPin(seen: pkUnidentified)

const matrix = [
  # default / conv=notrunc: created where absent, opened as it is where a file
  Row(disposition: tdAlways, seen: pkAbsent, create: true, expect: exNoLeaf),
  Row(disposition: tdAlways, seen: pkIdentified, create: false, expect: exPinned),
  Row(disposition: tdAlways, seen: pkUnidentified, refused: true),
  # conv=excl: always CREATE_NEW; a file there is the user's answer, not a race,
  # and it needs no identity because it never adopts the file (F94)
  Row(disposition: tdCreateNew, seen: pkAbsent, create: true, expect: exNoLeaf),
  Row(disposition: tdCreateNew, seen: pkIdentified, create: true, expect: exNothing),
  Row(disposition: tdCreateNew, seen: pkUnidentified, create: true, expect: exNothing),
  # conv=nocreat: always OPEN_EXISTING; an absent leaf that opens has appeared
  Row(disposition: tdExisting, seen: pkAbsent, create: false, expect: exLeafAppeared),
  Row(disposition: tdExisting, seen: pkIdentified, create: false, expect: exPinned),
  Row(disposition: tdExisting, seen: pkUnidentified, refused: true),
]

suite "the target open plan":
  test "every disposition x probe cell":
    var cells = 0
    for d in TargetDisposition:
      for k in PinKind:
        inc cells
        var rows = 0
        for row in matrix:
          if row.disposition == d and row.seen == k: inc rows
        check ($d & " " & $k, rows) == ($d & " " & $k, 1)   # the table is exhaustive
    check cells == matrix.len
    for row in matrix:
      let cell = $row.disposition & " seen=" & $row.seen
      let r = targetPlan(row.disposition, pinOf(row.seen), writeThrough = false)
      check (cell, r.isErr) == (cell, row.refused)
      if row.refused:
        check render(aboutSide(r.error, rDst), spelled("", target)) == "opening target out.bin: the probe could not read " &
          "the file's identity, so it cannot be checked to be the file the probe saw"
        continue
      let p = r.get
      check p.role == rDst
      check (cell, p.createDisposition) ==
            (cell, if row.create: CREATE_NEW else: OPEN_EXISTING)
      check raw(p.access) == raw(GENERIC_READ or GENERIC_WRITE)
      check raw(p.share) == raw(FILE_SHARE_READ)
      check (cell, (raw(p.flags) and raw(reparse)) != 0) == (cell, row.create)
      check (raw(p.flags) and raw(FILE_FLAG_OVERLAPPED)) != 0
      # conv=excl adopts nothing, so it has no identity to verify (F87, F101)
      check (cell, p.expect.kind) == (cell, row.expect)

  test "the identity to verify is the pinned one":
    let p = targetPlan(tdAlways, pinOf(pkIdentified), writeThrough = false).get
    check p.expect.id.volume == 1

  test "a source is read-only, shares everything, follows links, and decides nothing":
    let p = sourcePlan()
    check p.role == rSrc
    check raw(p.access) == raw(GENERIC_READ)
    check raw(p.share) == raw(FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE)
    check p.createDisposition == OPEN_EXISTING
    check (raw(p.flags) and raw(reparse)) == 0
    check p.expect.kind == exNothing
    check not p.writeThrough

  test "a device is read through an overlapped, unbuffered handle that shares read and write":
    # The words win32device passed to CreateFileW before the plan held them.
    let p = devicePlan().plan
    check p.role == rSrc
    check raw(p.access) == 0x80000000'u32
    check raw(p.share) == 0x3'u32
    check p.createDisposition == OPEN_EXISTING
    check raw(openFlags(p, buffered = false)) == (0x80'u32 or 0x40000000'u32 or 0x20000000'u32)
    check p.expect.kind == exNothing
    check not p.writeThrough

  test "a device is written through a plan from a Confirmed: read and write, shared for read only":
    let d = deviceWritePlan(confirmedDisk(3))
    let p = d.plan
    check d.target.diskNumber == 3
    check d.target.kind == tkDisk
    check p.role == rDst
    check raw(p.access) == 0xC0000000'u32
    check raw(p.share) == 0x1'u32
    check p.createDisposition == OPEN_EXISTING
    check p.expect.kind == exNothing
    check (raw(p.flags) and raw(reparse)) == 0
    # unbuffered and overlapped, and no write-through unless the user asked
    check raw(openFlags(p, buffered = false)) == (0x80'u32 or 0x40000000'u32 or 0x20000000'u32)
    check not p.writeThrough

  test "oflag=sync reaches a device write plan, and nothing else forces it":
    let p = deviceWritePlan(confirmedDisk(3), writeThrough = true).plan
    check p.writeThrough
    check raw(openFlags(p, buffered = false)) ==
      (0x80'u32 or 0x40000000'u32 or 0x20000000'u32 or 0x80000000'u32)
    check not devicePlan().plan.writeThrough
    check deviceWritePlan(confirmedDisk(3), writeThrough = true).device.plan.writeThrough

  test "the volume arm (RFC-0002 s13a, s14): a confirmed volume is written by its GUID path, on its disk, shared for read and write":
    # A volume with files open on it refuses an open that excludes writers with
    # a sharing violation (s14's host run 1), before the lock is ever tried. The
    # exclusion is FSCTL_LOCK_VOLUME on this handle, not the share mode, so the
    # volume arm shares read and write as the lock port's own volume opens do.
    let d = deviceWritePlan(confirmedVolumeTarget(3), writeThrough = true)
    let t = d.target
    check t.kind == tkVolume
    if t.kind == tkVolume: check t.member.guidPath == confirmedVolume
    check t.diskNumber == 3
    let p = d.plan
    check p.role == rDst
    check raw(p.access) == 0xC0000000'u32
    check raw(p.share) == raw(FILE_SHARE_READ or FILE_SHARE_WRITE)
    check raw(p.share) == 0x3'u32
    # the disk arm is unchanged: shared for read only
    check raw(deviceWritePlan(confirmedDisk(3)).plan.share) == 0x1'u32
    check p.createDisposition == OPEN_EXISTING
    check p.expect.kind == exNothing
    check p.writeThrough
    check raw(openFlags(p, buffered = false)) ==
      (0x80'u32 or 0x40000000'u32 or 0x20000000'u32 or 0x80000000'u32)

  test "the probe asks for no access, shares everything, and opens a directory too":
    for role in [rSrc, rDst]:
      let p = probePlan(role)
      check p.role == role
      check raw(p.access) == 0'u32
      check raw(p.share) == 0x7'u32
      check p.createDisposition == OPEN_EXISTING
      check raw(openFlags(p, buffered = true)) == 0x02000000'u32
      check p.expect.kind == exNothing

  test "the open's flags add buffering and write-through to the plan's":
    for wt in [false, true]:
      let p = targetPlan(tdAlways, pinOf(pkAbsent), writeThrough = wt).get
      let w = if wt: FILE_FLAG_WRITE_THROUGH else: NO_FLAGS
      check raw(openFlags(p, buffered = false)) == raw(p.flags or FILE_FLAG_NO_BUFFERING or w)
      check raw(openFlags(p, buffered = true)) == raw(p.flags or w)

  test "the reopen after a refused probe opens what this run opened, write-through kept":
    for wt in [false, true]:
      for seen in [pkAbsent, pkIdentified]:
        let first = targetPlan(tdAlways, pinOf(seen), writeThrough = wt).get
        let again = reopenPinned(first, someId("s"))
        let same = targetPlan(tdExisting, TargetPin(seen: pkIdentified, id: someId("s")),
                              writeThrough = wt).get
        check again.createDisposition == OPEN_EXISTING
        check again.expect.kind == exPinned
        check again.expect.id.stream == "s"
        check again.writeThrough == wt
        check (again.role, raw(again.access), raw(again.share), raw(again.flags)) ==
              (same.role, raw(same.access), raw(same.share), raw(same.flags))

suite "the pin of a probed target":
  test "a file pins its identity":
    let pin = targetPin(some(someId()))
    check pin.seen == pkIdentified
    check pin.id.volume == 1

  test "a file the probe could not identify says so":
    check targetPin(none(FileIdentity)).seen == pkUnidentified

  test "the refusal of an unidentified file names the reason, and is not a changed target (F94)":
    let r = targetPlan(tdAlways, pinOf(pkUnidentified), writeThrough = false)
    check r.isErr
    check render(aboutSide(r.error, rDst), spelled("", target)) == "opening target out.bin: the probe could not read " &
      "the file's identity, so it cannot be checked to be the file the probe saw"

# ---- the open's steps ------------------------------------------------------

const
  noAttrs = 0xFFFFFFFF'u32       ## GetFileAttributesW: nothing answers at that name
  plainAttrs = 0x20'u32          ## FILE_ATTRIBUTE_ARCHIVE
  readOnlyAttrs = plainAttrs or FILE_ATTRIBUTE_READONLY
  linkAttrs = plainAttrs or FILE_ATTRIBUTE_REPARSE_POINT
  readOnlyLinkAttrs = readOnlyAttrs or FILE_ATTRIBUTE_REPARSE_POINT
  leaves = [noAttrs, plainAttrs, readOnlyAttrs, linkAttrs, readOnlyLinkAttrs]
  codes = [errFileExists, errAlreadyExists,                  # a leaf is there
           errFileNotFound, errPathNotFound,                 # no leaf is there
           errAccessDenied,                                  # the read-only question
           Win32Code(87), Win32Code(32)]                     # says nothing of the leaf

type
  Script = object
    ## What the filesystem answers each ask with.
    stream: bool                 ## the path names a stream of a file
    base: uint32
    outcome: OpenOutcome
    code: Win32Code              ## the code `outcome` failed with, for the oracle
    leaf: uint32
    reprobed: ObjectKind

  Trace = object
    asked: seq[NeedKind]
    verdict: string              ## `$Verdict`: a case object has no ==

proc run(plan: OpenPlan; s: Script): Trace =
  ## The loop win32file runs, against a script. Each answer is asked for once
  ## at most, or the open would not end.
  var step = start(plan, if s.stream: "dir\f:s" else: "dir\f")
  while true:
    case step.kind
    of sVerdict:
      result.verdict = $step.verdict
      return
    of sNeed:
      let ask = step.need
      doAssert ask.kind notin result.asked, "asked again: " & $ask.kind
      result.asked.add ask.kind
      case ask.kind
      of nBaseAttrs:
        doAssert ask.file == "dir\f"
        step = afterBase(s.base)
      of nOpen: step = afterOpen(plan, s.outcome)
      of nLeafAttrs: step = afterLeaf(plan, ask.leaf, s.leaf)
      of nReprobe:
        result.verdict = $afterReprobe(s.reprobed)
        return

proc failedScript(code: Win32Code; attempted: bool; leaf = noAttrs;
                  reprobed = obFile): Script =
  Script(leaf: leaf, reprobed: reprobed, code: code,
         outcome: failed(win32Cause(code, "words of " & $code), attempted))

proc accept(): string = $Verdict(kind: vAccept)
proc changed(): string = $Verdict(kind: vChanged)
proc dangling(): string = $Verdict(kind: vDangling)
proc onLink(): string = $Verdict(kind: vStreamOnLink)
proc readOnly(): string = $Verdict(kind: vReadOnly)
proc plain(code: Win32Code): string =
  $Verdict(kind: vFailed, cause: win32Cause(code, "words of " & $code))

proc planOf(k: ExpectKind): OpenPlan =
  ## A target plan expecting `k`.
  let (d, pin) = case k
    of exNothing: (tdCreateNew, pinOf(pkIdentified))
    of exPinned: (tdAlways, pinOf(pkIdentified))
    of exNoLeaf: (tdAlways, pinOf(pkAbsent))
    of exLeafAppeared: (tdExisting, pinOf(pkAbsent))
  result = targetPlan(d, pin, writeThrough = false).get
  doAssert result.expect.kind == k

proc formerBranches(plan: OpenPlan; s: Script): Trace =
  ## The branches of the open as they stood before it became a table, kept here
  ## as the oracle for the sweep below. `asked` is what those branches asked,
  ## with one difference: the leaf is asked about once and the answer kept (they
  ## asked again when a create was denied and the first answer found no leaf).
  let code = s.code
  result.asked = @[nOpen]
  var askedLeaf = false
  proc leaf(asked: var seq[NeedKind]): uint32 =
    if not askedLeaf:
      askedLeaf = true
      asked.add nLeafAttrs
    s.leaf
  if plan.role == rDst and s.outcome.attempted:
    if plan.expect.kind == exNoLeaf:
      let attrs = leaf(result.asked)
      if code in [errFileExists, errAlreadyExists] or attrs != noAttrs:
        if attrs != noAttrs and (attrs and FILE_ATTRIBUTE_REPARSE_POINT) != 0:
          result.asked.add nReprobe
          if s.reprobed == obAbsent:
            result.verdict = dangling()
            return
        result.verdict = changed()
        return
    if plan.expect.kind == exPinned and code in [errFileNotFound, errPathNotFound]:
      result.verdict = changed()
      return
  if plan.role == rDst and code == errAccessDenied:
    let attrs = leaf(result.asked)
    if attrs != noAttrs and (attrs and FILE_ATTRIBUTE_READONLY) != 0:
      result.verdict = readOnly()
      return
  result.verdict = plain(code)

suite "the steps of an open (F96)":
  test "every plan x code class x attempted x leaf x reprobe":
    var plans = @[sourcePlan()]
    for k in ExpectKind: plans.add planOf(k)
    var cells = 0
    for plan in plans:
      for code in codes:
        for attempted in [true, false]:
          for leaf in leaves:
            for reprobed in [obAbsent, obFile]:
              inc cells
              let s = failedScript(code, attempted, leaf, reprobed)
              let cell = $plan.role & " " & $plan.expect.kind & " code=" & $code &
                         " attempted=" & $attempted & " leaf=" & $leaf & " " & $reprobed
              let got = run(plan, s)
              let want = formerBranches(plan, s)
              check (cell, got.asked) == (cell, want.asked)
              check (cell, got.verdict) == (cell, want.verdict)
    check cells == plans.len * codes.len * 2 * leaves.len * 2

  test "a handle is accepted at once, whatever is expected: its checks come after":
    for plan in [sourcePlan(), planOf(exNothing), planOf(exPinned), planOf(exNoLeaf),
                 planOf(exLeafAppeared)]:
      let t = run(plan, Script(outcome: opened()))
      check t.asked == @[nOpen]
      check t.verdict == accept()

  test "a source open never asks about the leaf":
    for code in codes:
      for attempted in [true, false]:
        let t = run(sourcePlan(), failedScript(code, attempted, readOnlyLinkAttrs))
        check t.asked == @[nOpen]
        check t.verdict == plain(code)

  test "no leaf expected, the create failed: the leaf being there is the answer, whatever the code":
    let plan = planOf(exNoLeaf)
    for code in [errAccessDenied, Win32Code(87)]:
      let t = run(plan, failedScript(code, true, plainAttrs))
      check t.asked == @[nOpen, nLeafAttrs]
      check t.verdict == changed()
    # "exists" with no leaf left to see: it was there
    let gone = run(plan, failedScript(errFileExists, true, noAttrs))
    check gone.asked == @[nOpen, nLeafAttrs]
    check gone.verdict == changed()
    # a read-only leaf that appeared is a change, not a read-only target
    check run(plan, failedScript(errAccessDenied, true, readOnlyAttrs)).verdict == changed()

  test "no leaf expected, no leaf there: the create's own failure":
    let t = run(planOf(exNoLeaf), failedScript(errPathNotFound, true, noAttrs))
    check t.asked == @[nOpen, nLeafAttrs]
    check t.verdict == plain(errPathNotFound)

  test "the leaf is asked about once":
    let t = run(planOf(exNoLeaf), failedScript(errAccessDenied, true, noAttrs))
    check t.asked == @[nOpen, nLeafAttrs]
    check t.verdict == plain(errAccessDenied)

  test "a link at the leaf: the reprobe tells a dangling one from one that appeared":
    let plan = planOf(exNoLeaf)
    let dead = run(plan, failedScript(errFileExists, true, linkAttrs, obAbsent))
    check dead.asked == @[nOpen, nLeafAttrs, nReprobe]
    check dead.verdict == dangling()
    let live = run(plan, failedScript(errFileExists, true, linkAttrs, obFile))
    check live.asked == @[nOpen, nLeafAttrs, nReprobe]
    check live.verdict == changed()

  test "a pinned file: not found is a change, nothing else is, and the leaf is not asked about":
    let plan = planOf(exPinned)
    for code in [errFileNotFound, errPathNotFound]:
      let t = run(plan, failedScript(code, true))
      check t.asked == @[nOpen]
      check t.verdict == changed()
    let t = run(plan, failedScript(Win32Code(32), true))
    check t.asked == @[nOpen]
    check t.verdict == plain(Win32Code(32))

  test "access denied asks whether the target is read-only":
    for k in [exNothing, exPinned, exLeafAppeared]:   # exNoLeaf: only a refused open gets this far
      let t = run(planOf(k), failedScript(errAccessDenied, true, readOnlyAttrs))
      check t.asked == @[nOpen, nLeafAttrs]
      check t.verdict == readOnly()
      let w = run(planOf(k), failedScript(errAccessDenied, true, plainAttrs))
      check w.verdict == plain(errAccessDenied)

suite "an open a hook refused was not attempted":
  ## Its code says nothing of the leaf, so the seam's `.swap.` and `.nobuf.` path
  ## keeps which open reports a change.
  test "no leaf expected: the leaf is not asked about, and the refusal stands":
    let t = run(planOf(exNoLeaf), failedScript(Win32Code(87), false, plainAttrs))
    check t.asked == @[nOpen]
    check t.verdict == plain(Win32Code(87))
    let e = run(planOf(exNoLeaf), failedScript(errFileExists, false, linkAttrs, obAbsent))
    check e.asked == @[nOpen]
    check e.verdict == plain(errFileExists)

  test "a pinned file: a refusal that says not found is not a removed file":
    for code in [errFileNotFound, errPathNotFound]:
      let t = run(planOf(exPinned), failedScript(code, false))
      check t.asked == @[nOpen]
      check t.verdict == plain(code)

  test "access denied still asks, in every target plan, and a read-only leaf is the answer":
    for k in ExpectKind:
      let t = run(planOf(k), failedScript(errAccessDenied, false, readOnlyLinkAttrs))
      check t.asked == @[nOpen, nLeafAttrs]
      check t.verdict == readOnly()

suite "a new stream on a link (F87)":
  test "the file that holds it is asked about first, and a link refuses before the open":
    for attrs in [linkAttrs, readOnlyLinkAttrs]:
      let t = run(planOf(exNoLeaf), Script(stream: true, base: attrs, outcome: opened()))
      check t.asked == @[nBaseAttrs]
      check t.verdict == onLink()

  test "a file that is no link, or no file at all, goes on to the open":
    for attrs in [noAttrs, plainAttrs, readOnlyAttrs]:
      let t = run(planOf(exNoLeaf), Script(stream: true, base: attrs, outcome: opened()))
      check t.asked == @[nBaseAttrs, nOpen]
      check t.verdict == accept()

  test "no stream, or a plan that expects a leaf: the question does not arise":
    let bare = run(planOf(exNoLeaf), Script(base: linkAttrs, outcome: opened()))
    check bare.asked == @[nOpen]
    for plan in [sourcePlan(), planOf(exNothing), planOf(exPinned), planOf(exLeafAppeared)]:
      let t = run(plan, Script(stream: true, base: linkAttrs, outcome: opened()))
      check t.asked == @[nOpen]
      check t.verdict == accept()

suite "the checks on a handle, after its information is read":
  let known1 = known(someId())

  test "nothing expected, or no leaf expected: nothing to check":
    for plan in [sourcePlan(), planOf(exNothing), planOf(exNoLeaf)]:
      check $afterInfo(plan, known1) == accept()
      check $afterInfo(plan, unverifiable()) == accept()

  test "a handle where no leaf should be is a leaf that appeared":
    check $afterInfo(planOf(exLeafAppeared), known1) == changed()
    check $afterInfo(planOf(exLeafAppeared), unverifiable()) == changed()

  test "a pinned file must turn out to be that file":
    check $afterInfo(planOf(exPinned), known1) == accept()
    check $afterInfo(planOf(exPinned), known(FileIdentity(volume: 2, source: idFileId))) == changed()
    check $afterInfo(planOf(exPinned), known(someId("other"))) == changed()   # the stream counts
    check $afterInfo(planOf(exPinned), unverifiable()) == changed()

suite "the file that holds a named stream (F87)":
  test "a stream leaf gives its file; an ordinary path gives none":
    check streamBase("\\\\?\\C:\\d\\ln:s") == some("\\\\?\\C:\\d\\ln")
    check streamBase("\\\\?\\C:\\d\\f:s:$DATA") == some("\\\\?\\C:\\d\\f")
    check streamBase("\\\\?\\C:\\d\\f.bin").isNone
    check streamBase("\\\\?\\C:\\a:b\\f").isNone      # not in the last component

suite "the depth an opened endpoint allows (RFC-0003 s15)":
  func opened(kind = ekFile; buffered = false; attrs = 0x20'u32): OpenInfo =
    OpenInfo(role: rSrc, kind: kind, buffered: buffered, attrs: attrs)

  test "a plain unbuffered file, a device and nul have no bound":
    check opened().maxDepth.isNone
    check opened(ekDisk, attrs = 0).maxDepth.isNone
    check opened(ekVolume, attrs = 0).maxDepth.isNone
    check opened(ekCdrom, attrs = 0).maxDepth.isNone
    check opened(ekNull, attrs = 0).maxDepth.isNone

  test "the buffered fallback is one deep":
    check opened(buffered = true).maxDepth == some(Depth(1))

  test "a compressed or encrypted file is one deep, with other attributes beside":
    check opened(attrs = FILE_ATTRIBUTE_COMPRESSED).maxDepth == some(Depth(1))
    check opened(attrs = FILE_ATTRIBUTE_ENCRYPTED).maxDepth == some(Depth(1))
    check opened(attrs = 0x20'u32 or FILE_ATTRIBUTE_COMPRESSED or 0x1'u32).maxDepth == some(Depth(1))

  test "an endpoint exposes it: nul and mem have no bound":
    check newNullEndpoint().maxDepth.isNone
    check newMemEndpoint(@[byte 0], 512, role = rSrc).maxDepth.isNone