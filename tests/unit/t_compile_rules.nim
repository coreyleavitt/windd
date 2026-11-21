## The rule table's proof (RFC-0007 "The harness and the rule table"): the
## compiler, not convention, holds the rules in src/windd/rules.list. Every run
## lints the table against the tree and checks each module's unmutated copy; then
## it mutates copies of the real sources, and each mutant must be rejected for the
## expected reason on the mutant's own lines. A rule's own removal turns its
## mutants green, so a rejection cannot be an accident of something else.
##
## Row grammar: `rule | module | defines | lint | mutation | expected-message`,
## with `-` for an empty column.
##   rule      what the row holds: a pragma name (`raises`, `tags`), `effect` or `global`
##             (both the module's `noSideEffect` push: every routine of the module,
##             whatever its kind, calls no effectful routine, and `global` reads or
##             writes no global), or `poison`: the
##             module reaches no Win32 (its define is winddPure, which win32.nim and
##             wide.nim turn into an error), or `init`: a type is declared
##             `{.requiresInit.}`, so a default-constructed one is refused. `warning`:
##             the module includes warnings.inc, whose `{.warningAsError[X]: on.}` line
##             for the warning X makes it an error in this module and in no other
##             (the exe and a unit test compile the module itself, so they agree).
##             `strict`: the module includes strict.inc, whose `{.experimental: "X".}`
##             line turns on strictDefs, strictCaseObjects or strictFuncs here.
##   module   a file name in src/windd.
##   defines   space-separated names, each passed as -d:<name>.
##   lint      `push`: exactly one `{.push ...}` line carrying the rule's pragma
##             (`raises: []`, `tags: []` or `noSideEffect`), and no `{.pop.}` closing it; with
##             the appended mutant, which the push must refuse, that is the push in force
##             from its line to the module's end. A routine above the push is not held.
##             `pure`: the module also has a `tags` row, so the poison rows and the
##             tags rows are one list (poisonProblems holds the other direction).
##             row never claims a module avoids win32.
##             `init:T=expr`: the type `T` is declared `{.requiresInit.}`; `expr` is
##             the module's own constructor call, the positive control.
##             `warn:X`: the module has the `include "warnings.inc"` line and that file
##             has X's line. `strict:X`: likewise for strict.inc (X = strictDefs,
##             strictCaseObjects or strictFuncs).
##   mutation  `raise`: a raise in a proc appended to the module.
##             `getenv`: an appended
##             proc calling a helper that carries a stdlib effect tag (ReadEnvEffect).
##             `construct`: an appended proc returning a default-constructed `T`, and
##             beside it a proc returning `expr`. The rule's removal strips the
##             pragma, and both are then accepted, so a typo in either cannot pass.
##             `effect`: an appended proc calling a `.sideEffect` helper (a plain proc,
##             never a `func`). The
##             rule's removal strips `noSideEffect` from the push, and the same calls
##             are then accepted. `global` (one row, not one per pure module: the same push
##             holds it on all): an appended global var and a routine
##             reading it, accepted the same way. An importc stays exempt from
##             noSideEffect, so these rows never claim a module avoids win32.
##             `warn`: an appended routine that triggers the lint's warning. The
##             rule's removal drops that warning's line from warnings.inc (and the
##             lines that fire with it, `firesWith`), and the same routine is then
##             accepted.
##             `strict`: an appended routine that only the lint's strict analysis
##             refuses; the rule's removal drops its line from strict.inc.
##             `import`: the module imports win32 directly, and a bridge module that
##             imports wide (which imports win32). The message comes from win32.nim
##             and wide.nim, not from the mutated module. The rule's removal strips
##             the guards, and the same imports are then accepted.
##   expected  text the compiler's message must contain.
##
## WINDD_RULES_FULL=1 runs every row. Otherwise: the rows this change added
## (WINDD_RULES_ADDED, from dev.ps1) and the first row of each rule.

import std/[cpuinfo, monotimes, os, parseutils, sequtils, sets, strutils, tables, times, unittest]
import ../support/[scratch, spawn]

const
  # The modules that are not in the table, each with its reason in the RFC: the
  # shell, the entry point, and code this project does not own.
  exempt = ["windd/cli.nim", "windd.nim", "vendor/results.nim"]
  # The vendored entries of `exempt` are the README's to explain (vendorProblems);
  # the other two are the RFC's: the shell and the entry point.
  vendorDir = "vendor/"
  vendorReadme = "README.md"
  vendorExemptNote = "exempt from the per-module rules"
  # The rule kinds a row may name. A module no slice has classified has no row.
  knownRules = ["raises", "tags", "effect", "global", "poison", "init", "warning", "strict"]
  # CLAUDE.md is the summary a new contributor reads; it names the file that holds the rules.
  rulesFile = "src/windd/rules.list"
  # A hang detector, not a speed bound: it only has to tell a hung compiler from
  # a slow one, so it is the longest single check's reading times a generous
  # factor. Reading: 4262 ms, the longest check of a gate run on 2 workers (the
  # run prints "longest check N ms"). Factor: 30. Workers are at most the cores
  # (workerCount), so no check shares a core with another and the reading is not
  # scaled by the core count; the sweep's total is bounded by dev.ps1 instead.
  longestCheckReadingMs = 4_262
  hangFactor = 30
  checkTimeoutMs = longestCheckReadingMs * hangFactor
  mutantMark = "cfMutant"
  initLint = "init:"
  warnLint = "warn:"
  strictLint = "strict:"
  # RFC-0007 s10: the files a module includes to hold the rule, and the line each
  # rule owns in them.
  warningsInc = "warnings.inc"
  strictInc = "strict.inc"
  includeWarnings = "include \"warnings.inc\""
  includeStrict = "include \"strict.inc\""
  # Modules the mutants import, so an unused import names something of its own. One
  # beside the src/windd modules, one beside vendor/results.nim.
  stubModule = "cfWarnStub"
  vendorStub = "cfWarnVendor"
  # setLen's body calls default(T), so the two warnings fire together: a tree
  # without the one must lose the other to accept the mutant.
  firesWith = {"UnsafeSetLen": "UnsafeDefault"}
  strictPragmas = ["strictDefs", "strictCaseObjects", "strictFuncs"]
  # The poison (RFC-0007 s4): win32.nim and wide.nim refuse to compile under this
  # define, so a unit that reaches either, directly or through any import chain,
  # is rejected. Neither tags: [] nor func sees an importc (fact o).
  poisonDefine = "winddPure"
  poisonText = "impure import in a pure module"
  poisonCarriers = ["win32.nim", "wide.nim"]
  bridgeModule = "cfPoisonBridge"
  # The unit tests compiled under the poison. A test that imports a poisoned
  # module and nothing else impure must be here (unlistedPureTests), so a new pure
  # test cannot be left off; a test importing endpoint (no tags row) may be listed too.
  pureTests = ["t_compose.nim", "t_devdesc.nim", "t_elevation_hint.nim",
               "t_errors_render.nim", "t_identity.nim", "t_inventory_render.nim",
               "t_layout.nim", "t_open_plan.nim", "t_operands.nim", "t_plan_edges.nim", "t_plan_needs.nim", "t_plan_refusal_text.nim",
               "t_progress.nim", "t_refusal_text.nim",
               "t_disk_pin.nim", "t_spelling.nim", "t_summary_render.nim", "t_units.nim", "t_volume_map.nim", "t_volumeset.nim",
               "t_guards.nim", "t_confirm.nim", "t_lockplan.nim", "t_target_join.nim",
               "t_holderwords.nim", "t_printable.nim", "t_writecheck.nim", "t_place_path.nim",
               "t_listdisks.nim", "t_pipeline.nim"]
  # A test that is impure on purpose: it imports wide, which the poison must refuse.
  poisonedTest = "t_wide.nim"

  # RFC-0007 s9, s12a: an owner is not copyable. The module that tries to copy one is
  # written into the tree beside the real sources: line 4 is the copy. The module
  # calls the routine because the compiler generates code only for what is called,
  # and writes to `b` and reads `a` after, because otherwise the copy elides to a move.
  ownerModule = "win32own.nim"
  copierModule = "cfOwnedCopy.nim"
  copierSource = "import win32, win32own\nproc cfOwnedControl*(): Owned[EventHandle] = Owned[EventHandle]()\n" &
                 "proc cfOwnedCopy*(a: Owned[EventHandle]): bool =\n  var b = a\n  b = cfOwnedControl()\n" &
                 "  pointer(borrow(b)) == pointer(borrow(a))\n" &
                 "discard cfOwnedCopy(cfOwnedControl())\n"
  copierLine = 4
  copyHook = "proc `=copy`*[K](dst: var Owned[K]; src: Owned[K]) {.error.}"
  copyText = "'=copy' is not available for type <Owned>; requires a copy"

  # An owner's release runs in `=destroy`, where nothing can catch, and the compiler
  # only warns about a hook that raises. A kind whose release can raise is refused, at
  # the line of win32own.nim that calls it; the same kind with a total release is not.
  releaserModule = "cfOwnedRelease.nim"
  raisingRelease = "{.raises: [IOError].} =\n  raise newException(IOError, \"no\")\n"
  totalRelease = "= discard\n"
  releaserSource = "import vendor/results\nimport win32own\ntype Kind = distinct pointer\n" &
                   "proc release(h: Kind) $1" &
                   "proc failure(_: typedesc[Kind]): Kind = Kind(nil)\n" &
                   "proc cfOwnedRelease*(): bool =\n  let r = adopt(Kind(cast[pointer](1)))\n  r.isOk\n" &
                   "discard cfOwnedRelease()\n"
  releaseCall = "  release(h)"
  releaseText = "can raise an unlisted exception: IOError"

  # RFC-0007 s12b: a handle of one kind is not accepted where another is wanted. The
  # module calls the close with a find handle (line 3), which has its own, and the file
  # read with an event (line 5); s12c adds the process token (line 7) and a standard
  # handle (line 9), which the process owns and windd must never close; s12d adds the
  # symbolic link (line 11) and the process pseudo-handle (line 12). The control closes
  # a file. Kinds are distinct types in win32types, so the refusal is a type mismatch;
  # with them aliased to a plain pointer the same module compiles, which is what keeps
  # the rejection honest.
  kindsModule = "cfKinds.nim"
  kindsSource = "import win32\nlet cfKindsFind = FindHandle(nil)\n" &
                "discard closeHandle(cfKindsFind)\n" &
                "let cfKindsEvent = EventHandle(nil)\n" &
                "discard readFile(cfKindsEvent, nil, 0, nil, nil)\n" &
                "let cfKindsToken = TokenHandle(nil)\n" &
                "discard readFile(cfKindsToken, nil, 0, nil, nil)\n" &
                "let cfKindsStd = StdHandle(nil)\n" &
                "discard closeHandle(cfKindsStd)\n" &
                "let cfKindsLink = LinkHandle(nil)\n" &
                "discard readFile(cfKindsLink, nil, 0, nil, nil)\n" &
                "discard closeHandle(getCurrentProcess())\n" &
                "discard closeHandle(WinFileHandle(nil))\n"
  kindsLines = [3, 5, 7, 9, 11, 12]
  kindsText = "type mismatch"
  kindsTypesModule = "win32types.nim"
  kindDistinctions = ["FindHandle* = distinct pointer", "EventHandle* = distinct pointer",
                      "TokenHandle* = distinct pointer", "StdHandle* = distinct pointer",
                      "WinFileHandle* = distinct pointer", "LinkHandle* = distinct pointer",
                      "ProcessHandle* = distinct pointer"]

  # RFC-0007 s12d, s12b's other half: an event is not a file, owner or view. Aliasing
  # the event to the file in win32types leaves two `release` and two `failure` for one
  # type in win32own, so that tree renames the event's, which this module never needs.
  ownedKindsModule = "cfOwnedKinds.nim"
  ownedKindsSource = "import win32, win32own\n" &
                     "proc cfOwnedKindsFile(o: Owned[WinFileHandle]) = discard\n" &
                     "cfOwnedKindsFile(Owned[EventHandle]())\n" &
                     "let cfOwnedKindsEvent = Owned[EventHandle]()\n" &
                     "discard readFile(borrow(cfOwnedKindsEvent), nil, 0, nil, nil)\n"
  ownedKindsLines = [3, 5]
  eventDistinction = "EventHandle* = distinct pointer"
  eventAlias = "EventHandle* = WinFileHandle"
  eventOwnerHooks = [("proc release*(h: EventHandle) =", "proc releaseEvent*(h: EventHandle) ="),
                     ("proc failure*(_: typedesc[EventHandle])", "proc failureEvent*(_: typedesc[EventHandle])")]

  # RFC-0003 s9: an endpoint's data handle is a DataHandle, and a file-object wait cancels
  # with CancelIoEx(h, nil), which would abort pipeline writes, so `settled` and the Nt
  # queries take the raw file handle only. Lines 4 to 6 give a DataHandle to `settled`, to
  # `ntQueryFile` and to `ntQueryInfo`; lines 7 and 8 are the controls (the raw handle, and
  # a DataHandle through `raw`, the named way back). With DataHandle an alias of the file
  # handle the same module compiles, so the refusal is that distinction.
  dataHandleModule = "cfDataHandle.nim"
  dataHandleSource = "import stop, wincodes, win32, win32handle\n" &
                     "var cfIosb: IoStatusBlock\n" &
                     "let cfData = DataHandle(WinFileHandle(nil))\n" &
                     "discard settled(cfData, cfIosb, STATUS_PENDING, noStop())\n" &
                     "discard ntQueryFile(cfData, cfIosb, nil, 0, FileModeInformationClass, noStop())\n" &
                     "discard ntQueryInfo[FileModeInfo](cfData, noStop())\n" &
                     "discard settled(WinFileHandle(nil), cfIosb, STATUS_PENDING, noStop())\n" &
                     "discard settled(raw(cfData), cfIosb, STATUS_PENDING, noStop())\n"
  dataHandleLines = [4, 5, 6]
  dataHandleDistinction = "DataHandle* = distinct WinFileHandle"

  # RFC-0007 s13a: FILE_FLAG_WRITE_THROUGH is GENERIC_READ bit for bit, so CreateFileW's
  # five DWORDs would take one for the other. Line 3 gives the access where the flags
  # are wanted, line 4 the flag where the access is, line 5 the access where the share
  # is, and lines 6 and 7 combine words of two types. Line 2 is the control, a correct
  # call. With the three types the same DWORD (and their `or`s gone, the system's being
  # enough) the same module compiles, so the refusal is that distinction.
  openWordsModule = "cfOpenWords.nim"
  openWordsSource = "import win32\n" &
                    "discard createFile(nil, GENERIC_READ, NO_SHARE, OPEN_EXISTING, FILE_FLAG_WRITE_THROUGH)\n" &
                    "discard createFile(nil, GENERIC_READ, NO_SHARE, OPEN_EXISTING, GENERIC_READ)\n" &
                    "discard createFile(nil, FILE_FLAG_WRITE_THROUGH, NO_SHARE, OPEN_EXISTING, NO_FLAGS)\n" &
                    "discard createFile(nil, GENERIC_READ, GENERIC_READ, OPEN_EXISTING, NO_FLAGS)\n" &
                    "discard GENERIC_READ or FILE_FLAG_WRITE_THROUGH\n" &
                    "discard FILE_SHARE_READ or GENERIC_READ\n"
  openWordsLines = [3, 4, 5, 6, 7]
  openWordDistinctions = ["Access* = distinct DWORD", "ShareMode* = distinct DWORD",
                          "OpenFlags* = distinct DWORD"]
  openWordOrs = ["func `or`*(a, b: Access): Access {.borrow.}",
                 "func `or`*(a, b: ShareMode): ShareMode {.borrow.}",
                 "func `or`*(a, b: OpenFlags): OpenFlags {.borrow.}"]

  # RFC-0007 s13b: FileStorageInfoClass and FileModeInformationClass are both 16, for
  # different APIs, so each API has an enum of its own. Line 3 gives GetFileInformationByHandleEx
  # an NtQueryInformationFile class, lines 4 and 5 give each Nt query the other's, and
  # line 6 a plain integer. Lines 2, 7 and 8 are the controls, a correct call each.
  infoClassModule = "cfInfoClasses.nim"
  infoClassSource = "import win32\n" &
                    "discard getFileInformationByHandleEx(WinFileHandle(nil), FileIdInfoClass, nil, 0)\n" &
                    "discard getFileInformationByHandleEx(WinFileHandle(nil), FileModeInformationClass, nil, 0)\n" &
                    "discard ntQueryInformationFile(WinFileHandle(nil), nil, nil, 0, FileFsDeviceInformationClass)\n" &
                    "discard ntQueryVolumeInformationFile(WinFileHandle(nil), nil, nil, 0, FileStandardInformationClass)\n" &
                    "discard ntQueryInformationFile(WinFileHandle(nil), nil, nil, 0, 16'i32)\n" &
                    "discard ntQueryInformationFile(WinFileHandle(nil), nil, nil, 0, FileModeInformationClass)\n" &
                    "discard ntQueryVolumeInformationFile(WinFileHandle(nil), nil, nil, 0, FileFsAttributeInformationClass)\n"
  infoClassLines = [3, 4, 5, 6]

  # RFC-0007 s14c: a control code carries its input and reply types, so `call` (a fixed
  # reply) and `callBytes` (a variable one, reply type ReplyBytes) take no other. Lines 8
  # to 11 are the fixed path: an input to a code that takes none, a variable-reply code,
  # another reply type, a bare code. Lines 12 to 17 are the bytes path: a fixed-reply
  # code, a withheld input, another input, an input to a code that takes none, a bare
  # code with and without an input. Lines 18 to 20 are the controls, a correct call each.
  ioctlPairModule = "cfIoctlPair.nim"
  ioctlPairSource = "import vendor/results\n" &
                    "import devquery, errors, stop, win32\n" &
                    "const cfDisk = Ioctl[void, int64](IOCTL_DISK_GET_LENGTH_INFO)\n" &
                    "const cfBytes = Ioctl[void, ReplyBytes](IOCTL_DISK_GET_DRIVE_GEOMETRY_EX)\n" &
                    "const cfQuery = Ioctl[StoragePropertyQuery, ReplyBytes](IOCTL_STORAGE_QUERY_PROPERTY)\n" &
                    "let cfH = WinFileHandle(nil)\n" &
                    "var cfBuf: array[8, byte]\n" &
                    "discard call(cfH, cfDisk, 1'i64, noStop())\n" &
                    "discard call(cfH, cfBytes, noStop())\n" &
                    "let cfWrongReply: Answer[Result[int32, Cause]] = call(cfH, cfDisk, noStop())\n" &
                    "discard call(cfH, IOCTL_DISK_GET_LENGTH_INFO, noStop())\n" &
                    "discard callBytes(cfH, cfDisk, cfBuf, noStop())\n" &
                    "discard callBytes(cfH, cfQuery, cfBuf, noStop())\n" &
                    "discard callBytes(cfH, cfQuery, 5'i32, cfBuf, noStop())\n" &
                    "discard callBytes(cfH, cfBytes, 1'i64, cfBuf, noStop())\n" &
                    "discard callBytes(cfH, IOCTL_DISK_GET_DRIVE_GEOMETRY_EX, cfBuf, noStop())\n" &
                    "discard callBytes(cfH, IOCTL_STORAGE_QUERY_PROPERTY, StoragePropertyQuery(), cfBuf, noStop())\n" &
                    "let cfRightReply: Answer[Result[int64, Cause]] = call(cfH, cfDisk, noStop())\n" &
                    "discard callBytes(cfH, cfBytes, cfBuf, noStop())\n" &
                    "discard callBytes(cfH, cfQuery, StoragePropertyQuery(), cfBuf, noStop())\n"
  ioctlPairLines = [8, 9, 10, 11, 12, 13, 14, 15, 16, 17]

  # RFC-0007 w17: a storage property query returns the reply its property parses to, so
  # a reply bound to another property's type, and a bare property number, are refused.
  # Lines 5 to 8 are the crossed pairs (the stop form, the stop-less form, a bare number,
  # a decoder's own reply type read as another's); lines 9 to 11 are the controls.
  propertyModule = "cfProperty.nim"
  propertySource = "import vendor/results\n" &
                   "import devdesc, devquery, errors, stop, win32\n" &
                   "let cfH = WinFileHandle(nil)\n" &
                   "var cfBuf: array[8, byte]\n" &
                   "let cfCrossed: Called[AdapterLimits] = queryProperty(cfH, spDevice, cfBuf, noStop())\n" &
                   "let cfCrossedQuiet: Result[AccessAlignment, Cause] = queryProperty(cfH, spAdapter, cfBuf)\n" &
                   "discard queryProperty(cfH, 6'u32, cfBuf, noStop())\n" &
                   "let cfCrossedReply: AdapterLimits = parseProperty(spAccessAlignment, cfBuf, 0)\n" &
                   "let cfRight: Called[AdapterLimits] = queryProperty(cfH, spAdapter, cfBuf, noStop())\n" &
                   "let cfRightQuiet: Result[AccessAlignment, Cause] = queryProperty(cfH, spAccessAlignment, cfBuf)\n" &
                   "let cfRightReply: AdapterLimits = parseProperty(spAdapter, cfBuf, 0)\n"
  propertyLines = [5, 6, 7, 8]

  # A structure with no class registered is refused with the message written for it, at
  # the `{.error.}` in each query (win32handle.nim), and the control (line 7, a registered
  # structure) compiles. A `when` inside a generic fires at the instantiation, so the
  # fixture calls both. With the guard's condition made false the same module is still
  # refused, by the compiler's own words, which is what ties the message to the guard.
  noClassModule = "cfNoClass.nim"
  noClassSource = "import stop, win32, win32handle\n" &
                  "type CfNoClass = object\n  field: int\n" &
                  "discard getInfoEx[CfNoClass](WinFileHandle(nil))\n" &
                  "discard ntQueryInfo[CfNoClass](WinFileHandle(nil), noStop())\n" &
                  "discard setInfoEx(WinFileHandle(nil), CfNoClass())\n" &
                  "discard getInfoEx[FileIdInfo](WinFileHandle(nil))\n"
  noClassHandleModule = "win32handle.nim"
  noClassText = "no info class registered for this type"
  noClassGuard = "when not compiles(cls(T)):"

  # RFC-0007 s21: an ExitClass member needs an `exitCode` arm and an `exitDoc` row. A
  # member appended to a copy of errors.nim is refused for the arm missing (the `case`
  # is not exhaustive), for the row missing (the array has no value for that index), and
  # for both, each on its own line; with the arm and the row the copy compiles. The
  # member is named in every message, which ties the refusal to the appended line.
  exitClassMember = "ecCfProbe"
  exitClassEnumLast = "    ecInternal  ## "
  exitClassCase = "  case c"
  exitClassArmAfter = "  of ecInternal: 6"
  exitClassDoc = "const exitDoc*: array[ExitClass, string] = ["
  exitClassRowLast = "  ecInternal: "
  exitClassRowNamed = "array[0..5, string]"
  # The array one short of the class: six values where the enum has seven.
  exitClassRowText = "type mismatch"

  # RFC-0007 s17b: a WhyKind member needs a `render` arm. A member appended last to a copy
  # of refusal.nim (in the enum, and in the payload-less branch of Why, so only
  # `render` is short; each kind's words, operand included, are that one arm) leaves the `case` over the kind not exhaustive, and the
  # compiler says so on the line that opens it, and refuses the value of every arm of a
  # `case` that cannot cover its type. With the arm the copy compiles.
  whyMember = "wCfProbe"
  whyModule = "refusal.nim"
  whyEnumLast = "    wStreamOnLink         ## "
  whyBranchEnds = ["       wOverlap:", "     wOverlap:"]
  whyCase = "  result = case rf.why.kind"
  # RFC-0007 review R3-M2: the unsided kinds are a named set, and the span `UnsidedKind` is
  # held equal to it. A member inserted inside the span (and given its branch and arm, so
  # that nothing else is short) is refused by the static assert; the control inserts the
  # same member (branch and arm too) after wOverlap, outside the span, and compiles.
  whySpanAfter = "    wNoLength             ## "
  whySpanAssert = "when {UnsidedKind.low .. UnsidedKind.high} != unsidedKinds:"
  whyOverlapAfter = "    wOverlap              ## "
  whySpanText = "WhyKind has a member"
  whyArmBefore = "  if targetCreated: result.add emptyTargetNote(spellings[rDst])"

  # RFC-0007 s22c: a position of one space where the other is wanted. Copies of engine.nim
  # pass a target position to the source's issuer and to a direct `start`, and a source
  # position to the target's issuers, and a copy of plan.nim sets a target field from a
  # source position; each is refused on its own line. The controls keep the same swaps
  # and change only the types (the issuers' tags, the conversion that erases one), and
  # compile: the tag alone is what refuses them.
  posEngine = "engine.nim"
  shellMarker = "# ---- The executor shell (RFC-0003 s11) ---------------------------------------"
  posPlan = "plan.nim"
  posEdits = [("discard srcEnd.issueRead(srcIo, t.srcOff,", "discard srcEnd.issueRead(srcIo, t.dstOff,"),
              ("discard dstEnd.issueMergeRead(dstIo, t.dstOff + r.at,",
               "discard dstEnd.issueMergeRead(dstIo, t.srcOff + r.at,"),
              ("discard dstEnd.issueWrite(dstIo, t.dstOff,", "discard dstEnd.issueWrite(dstIo, t.srcOff,")]
  posText = "type mismatch"
  posIssuers = "endpoint.nim"
  posIssuerTags = [("proc issueRead*(src: Ended[rSrc]; io: Io; off: Pos[rSrc];",
                    "proc issueRead*(src: Ended[rSrc]; io: Io; off: Pos[rDst];"),
                   ("proc issueMergeRead*(dst: Ended[rDst]; io: Io; off: Pos[rDst];",
                    "proc issueMergeRead*(dst: Ended[rDst]; io: Io; off: Pos[rSrc];"),
                   ("proc issueWrite*(dst: Ended[rDst]; io: Io; off: Pos[rDst];",
                    "proc issueWrite*(dst: Ended[rDst]; io: Io; off: Pos[rSrc];")]
  # RFC-0007 s23: a transfer is started only through an issuer, which takes a typed
  # position. A copy of engine.nim names an `Xfer` every way it could, with what the
  # compiler says on its line (the name the messages share, the one that must appear,
  # the one that may follow, whether the control keeps the line): a number where
  # `start` wants one, a construction of one, a `var` of one, and the private
  # constructor the issuers use. The control opens the type (exported fields, no
  # requiresInit, the constructor exported) and the lines that name it compile:
  # the closed type alone is what refuses them.
  xferAnchor = "discard srcEnd.issueRead(srcIo, t.srcOff,"
  xferDirects = [
    ("discard src.start(srcIo, int64(t.dstOff))", posText, posText, "has no type", false),
    ("discard src.start(srcIo, 4096)", posText, posText, "has no type", false),
    ("discard src.start(srcIo, Xfer(kind: ioRead, off: int64(t.dstOff), len: t.srcLen, buf: into))",
     "is not accessible", "is not accessible", "undeclared field", true),
    ("block: (var x: Xfer; discard src.start(srcIo, x))", "Xfer", "doesn't have a default value", "is initialized", true),
    ("discard src.start(srcIo, xfer(ioRead, int64(t.dstOff), t.srcLen, into))", "'xfer'",
     "undeclared", "has no type", true)]
  xferFieldsClosed = "    kind: IoKind\n    off: int64\n    len: int\n    buf: ptr UncheckedArray[byte]\n"
  xferFieldsOpen = "    kind*: IoKind\n    off*: int64\n    len*: int\n    buf*: ptr UncheckedArray[byte]\n"
  xferRequiresInit = "Xfer* {.requiresInit.} = object"
  xferCtor = "func xfer(kind: IoKind;"
  # RFC-0007 review R2-M2: an endpoint of one end where the other is wanted. A copy of
  # engine.nim issues each transfer to the other end's endpoint, one line per issue, and
  # each is refused on its own line. The control keeps the same swaps and moves the end
  # in the issuers' own types, and compiles: the `Ended` tag alone is what refuses them.
  endEdits = [("srcEnd.issueRead(", "dstEnd.issueRead("),
              ("dstEnd.issueMergeRead(", "srcEnd.issueMergeRead("),
              ("dstEnd.issueWrite(", "srcEnd.issueWrite(")]
  endEofLets = [("let r = dstEnd.issueEof(", "srcEnd.issueEof("),
                ("let r = dstEnd.issueTruncate(", "srcEnd.issueTruncate(")]
  endSwapLines = 6   # the source read is issued at two places, the end set at two (the let r lines), the others at one
  endIssuerTags = [("proc issueRead*(src: Ended[rSrc];", "proc issueRead*(src: Ended[rDst];"),
                   ("proc issueMergeRead*(dst: Ended[rDst];", "proc issueMergeRead*(dst: Ended[rSrc];"),
                   ("proc issueWrite*(dst: Ended[rDst];", "proc issueWrite*(dst: Ended[rSrc];"),
                   ("proc issueEof*(dst: Ended[rDst];", "proc issueEof*(dst: Ended[rSrc];"),
                   ("proc issueTruncate*(dst: Ended[rDst];", "proc issueTruncate*(dst: Ended[rSrc];"),
                   ("proc setEnd(dst: Ended[rDst];", "proc setEnd(dst: Ended[rSrc];")]
  # RFC-0007 review R3-M1: an `Ended` is made only by `asEnd`. A copy of cli.nim names one
  # every way outside endpoint.nim could (the field constructor, a default one, a
  # conversion of an endpoint), after the lines that open the source file, each refused on
  # its own line. The control opens the type (exported field, no requiresInit); the lines
  # that need only that compile, and the conversion, which no opening admits, is dropped.
  mintModule = "cli.nim"
  mintAnchor = "    ok(decorate(f.get).asEnd(rSrc))"
  mintDirects = [
    ("discard Ended[rSrc](e: Endpoint(f.get))", "is not accessible", "is not accessible", "undeclared field", true),
    ("block: (var x: Ended[rSrc]; discard x.endpoint)", "Ended", "doesn't have a default value", "is initialized", true),
    ("discard Ended[rSrc](Endpoint(f.get))", "but expected 'Ended[rSrc]'", "but expected 'Ended[rSrc]'", "has no type", false)]
  mintRequiresInit = "Ended*[R: static Role] {.requiresInit.} = object"
  mintOpenInit = "Ended*[R: static Role] = object"
  mintField = "    e: Endpoint\n"
  mintFieldOpen = "    e*: Endpoint\n"
  posField = "  var p = CopyPlan(srcOff: r.srcOff, dstOff: r.dstOff, len: len,"
  posFieldSwapped = "  var p = CopyPlan(srcOff: r.srcOff, dstOff: r.srcOff, len: len,"
  posFieldErased = "  var p = CopyPlan(srcOff: r.srcOff, dstOff: Pos[rDst](int64(r.srcOff)), len: len,"

  # RFC-0007 s18a: a member of Conv, IFlag, OFlag, Status, Operand or Switch needs a row
  # in its table, and an Operand or Switch also an arm in the parse loop's `case`. A member appended to a
  # copy of operands.nim (last, because one inserted elsewhere gives "invalid order in
  # array constructor") with no row leaves the array one short of the enum, and the
  # compiler says so on the line that opens the table; with no arm the `case` is not
  # exhaustive. With the row (and the arm) the copy compiles. Each message names the
  # array as it was sized, or the appended member.
  tableModule = "operands.nim"
  tableRowText = "type mismatch"
  tableParse = "func parse*("
  tableArmText = "not all cases are covered"
  # enum, the line its last member is on, the member to append, the line of the last row,
  # what closes that row's array and what replaces the closer, the line that opens the
  # table, the array type the compiler names once it is one row short, and for an enum
  # the parse takes a `case` over: the last line of that case, and the line that opens it.
  # RFC-0007 s18b added Switch (--help, --version, --transfer-size) to the set.
  tableEnums: array[6, tuple[enumName, enumLast, member, rowLast, closer, rowValue, specDecl,
                             named, armAfter, caseHead: string]] = [
    ("IFlag", "    ifFullblock = \"fullblock\", ifNocache = \"nocache\"", "ifCfProbe",
     "    ifNocache: Row(", "])", ", ifCfProbe: Row(support: never)])",
     "  iflagSpec = FlagSpec[IFlag](", "array[0..4, Row]", "", ""),
    ("OFlag", "    ofNocache = \"nocache\", ofAppend = \"append\"", "ofCfProbe",
     "    ofAppend: Row(", "])", ", ofCfProbe: Row(support: never)])",
     "  oflagSpec = FlagSpec[OFlag](", "array[0..5, Row]", "", ""),
    ("Conv", "    cvUnblock = \"unblock\", cvLcase = \"lcase\", cvUcase = \"ucase\", cvSwab = \"swab\"",
     "cvCfProbe", "    cvSwab: Row(", "])", ", cvCfProbe: Row(support: never)])",
     "  convSpec = FlagSpec[Conv](", "array[0..15, Row]", "", ""),
    ("Status", "    stProgress = \"progress\", stNoxfer = \"noxfer\", stNone = \"none\"", "stCfProbe",
     "    stNone: Row(", "])", ", stCfProbe: Row(support: never)])",
     "  statusSpec = FlagSpec[Status](", "array[0..2, Row]", "", ""),
    ("Operand", "    opOflag = \"oflag\", opConv = \"conv\", opStatus = \"status\"",
     "opCfProbe", "  opStatus: OperandRow(", "]", ", opCfProbe: OperandRow()]",
     "const operandRows*: array[Operand, OperandRow] = [", "array[0..11, OperandRow]",
     "      for s in r.get: status = some(s)", "    case op"),
    ("Switch",
     "    swTransferSize = \"--transfer-size\", swAllowFixed = \"--allow-fixed\", swYes = \"--yes\", swHelp = \"--help\", swVersion = \"--version\"",
     "swCfProbe", "  swVersion: SwitchRow(", "]", ", swCfProbe: SwitchRow()]",
     "const switchRows*: array[Switch, SwitchRow] = [", "array[0..4, SwitchRow]",
     "        transferSize = some(n.get)", "      case sw.get")]

type
  Row = object
    rule, module: string
    defines: seq[string]
    lint, mutation, expected: string
    initType, initControl: string   # the type, and its constructor call, an `init:` lint names
    pragma: string                  # the warning or strict analysis a `warn:` or `strict:` lint names

  Mutant = object
    id, expected: string
    named: string             # what the message names instead of the id, when it cannot
    followOn: string          # a second message the compiler gives for the same line, if any
    viaLib: string            # a file outside the tree whose messages naming `named` belong to it too
    file: string              # the file the message is in, when not the mutated module's
    first, last: int          # 1-based lines of that file, inclusive

  Job = object
    label, program: string
    args: seq[string]

  Message = object
    file: string
    line: int
    text: string

# ---- The table ----------------------------------------------------------------

proc parseRows(text: string; rows: var seq[Row]): seq[string] =
  ## The rows of `text`, and what is wrong with it. `#` starts a comment line.
  var seen = initHashSet[string]()
  for n, raw in text.splitLines.toSeq:
    let line = raw.strip
    if line.len == 0 or line.startsWith('#'): continue
    let cols = line.split('|')
    if cols.len != 6:
      result.add "line " & $(n + 1) & ": " & $cols.len & " columns, the grammar has 6: " & line
      continue
    proc col(i: int): string =
      let c = cols[i].strip
      if c == "-": "" else: c
    var row = Row(rule: col(0), module: col(1), defines: col(2).splitWhitespace,
                  lint: col(3), mutation: col(4), expected: col(5))
    let at = "line " & $(n + 1) & ": "
    if row.rule.len == 0 or row.module.len == 0:
      result.add at & "a row names a rule and a module"
    if row.rule.len > 0 and row.rule notin knownRules:
      result.add at & "unknown rule '" & row.rule & "'"
    else:
      if row.lint.startsWith(initLint):
        let spec = row.lint[initLint.len .. ^1].split('=', maxsplit = 1)
        if spec.len != 2 or spec[0].len == 0 or spec[1].len == 0 or row.rule != "init":
          result.add at & "an init lint belongs to an init row and is init:Type=constructor call"
        else:
          row.initType = spec[0]
          row.initControl = spec[1]
      elif row.lint.startsWith(warnLint) or row.lint.startsWith(strictLint):
        let warn = row.lint.startsWith(warnLint)
        row.pragma = row.lint[(if warn: warnLint.len else: strictLint.len) .. ^1]
        if row.pragma.len == 0 or row.rule != (if warn: "warning" else: "strict"):
          result.add at & "a warn lint belongs to a warning row and a strict lint to a strict row, each naming its pragma"
      elif row.lint notin ["push", "pure"]: result.add at & "unknown lint '" & row.lint & "'"
      if (row.rule == "warning") != row.lint.startsWith(warnLint) or
         (row.rule == "strict") != row.lint.startsWith(strictLint):
        result.add at & "the warning and strict rules take their own lint, and only it"
      if (row.rule == "warning") != (row.mutation == "warn") or
         (row.rule == "strict") != (row.mutation == "strict"):
        result.add at & "the warn mutation belongs to the warning rule and strict to the strict rule"
      if (row.rule == "poison") != (row.lint == "pure"):
        result.add at & "the pure lint belongs to the poison rule, and only to it"
      if row.rule == "poison" and row.defines != @[poisonDefine]:
        result.add at & "a poison row's only define is " & poisonDefine
      if (row.rule == "effect") != (row.mutation == "effect"):
        result.add at & "the effect mutation belongs to the effect rule, and only to it"
      if (row.rule == "global") != (row.mutation == "global"):
        result.add at & "the global mutation belongs to the global rule, and only to it"
      if (row.rule == "poison") != (row.mutation == "import"):
        result.add at & "the import mutation belongs to the poison rule, and only to it"
      if (row.rule == "init") != (row.mutation == "construct"):
        result.add at & "the construct mutation belongs to the init rule, and only to it"
      if (row.rule == "init") != (row.initType.len > 0):
        result.add at & "the init rule names its type in an init lint, and only it"
      if row.mutation notin ["raise", "getenv", "effect", "global", "import", "construct", "warn", "strict"]:
        result.add at & "unknown mutation '" & row.mutation & "'"
      if row.expected.len == 0: result.add at & "a real row names its expected message"
    let key = row.rule & " " & row.module & (if row.pragma.len > 0: " " & row.pragma else: "") &
              (if row.initType.len > 0: " " & row.initType else: "")
    if key in seen: result.add at & "duplicate row: " & key
    seen.incl key
    rows.add row

proc completenessProblems(rows: seq[Row]; sources: seq[string]): seq[string] =
  ## `sources`: every .nim under src/, relative to it, with forward slashes.
  var classified, raising = initHashSet[string]()
  for r in rows:
    let path = "windd/" & r.module
    classified.incl path
    if r.rule == "raises": raising.incl path
    if path notin sources: result.add "listed but not in src/: " & r.module
    if path in exempt: result.add "exempt but listed: " & r.module
  for s in sources:
    if s notin classified and s notin exempt:
      result.add s & " is not classified: add its rows to rules.list"
    elif s in classified and s notin raising:
      result.add s & " has no raises row: every classified module holds raises: []"
  for e in exempt:
    if e notin sources: result.add "exempt but gone: " & e

proc vendorProblems(exemptPaths, vendorFiles: seq[string]; readme: string): seq[string] =
  ## The vendored files, the exempt list's `vendor/` entries and the README's
  ## `## <name>.nim` headings are one set, and each heading's section says its file
  ## is exempt. `vendorFiles`: the .nim files under src/vendor, by name. Single
  ## lines only: the README is LF live and CRLF in the gate worktree.
  var exempted, files, headed = initHashSet[string]()
  for e in exemptPaths:
    if e.startsWith(vendorDir): exempted.incl e[vendorDir.len .. ^1]
  for f in vendorFiles: files.incl f
  var section = ""
  var noted = initHashSet[string]()
  for raw in readme.splitLines:
    let line = raw.strip
    if line.startsWith("## "):
      section = line[3 .. ^1].strip
      headed.incl section
    elif section.len > 0 and vendorExemptNote in line:
      noted.incl section
  for f in files - exempted:
    result.add f & " is in src/vendor but not in the exempt list"
  for e in exempted - files:
    result.add e & " is in the exempt list but not in src/vendor"
  for f in files - headed:
    result.add f & " is in src/vendor but has no `## " & f & "` heading in " & vendorReadme
  for h in headed - files:
    result.add h & " has a heading in " & vendorReadme & " but no file in src/vendor"
  for h in headed * files:
    if h notin noted:
      result.add h & "'s section in " & vendorReadme & " does not say it is " & vendorExemptNote

proc claudeMdProblems(text: string): seq[string] =
  ## CLAUDE.md names the file that holds the per-module rules.
  if not text.splitLines.anyIt(rulesFile in it):
    result.add "CLAUDE.md does not name " & rulesFile

proc runsRulesSweep(text: string): bool =
  ## True when a line that is not a comment runs `dev.ps1 ... rules`: the full sweep
  ## has a runner only while a script or workflow in the repository invokes it.
  for line in text.splitLines:
    let l = line.strip
    if l.len > 0 and not l.startsWith("#") and "dev.ps1" in l and
        l.split({' ', '\'', '"', ')', '('}).anyIt(it == "rules"):
      return true

proc workflowSweepRuns(yml: string): bool =
  ## True when a workflow step's `run:` is exactly `pwsh dev.ps1 rules` (as the step's
  ## first key, `- run: ...`, or a later one) and the step has no `if:` or
  ## `continue-on-error:` key: an exact-config check of the step, so a step that is
  ## skipped, or whose failure is ignored, does not run the sweep. A step is the lines
  ## from a `- ` at the steps list's indent to the next line at or left of that
  ## indent; a nested list under `with:` is deeper and starts no step.
  let lines = yml.splitLines
  proc indent(s: string): int = s.len - s.strip(trailing = false).len
  for n, raw in lines:
    var run = raw.strip
    let dashed = run.startsWith("- ")
    if dashed: run = run[2 .. ^1].strip
    if run != "run: pwsh dev.ps1 rules": continue
    # The steps list's indent: the dash's own, or two left of a later key's.
    let dashAt = if dashed: indent(raw) else: indent(raw) - 2
    var first = n
    while first > 0 and not (lines[first].strip.startsWith("- ") and indent(lines[first]) == dashAt):
      dec first
    var last = n
    while last + 1 < lines.len and
        (lines[last + 1].strip.len == 0 or indent(lines[last + 1]) > dashAt):
      inc last
    var gated = false
    for k in first .. last:
      var l = lines[k].strip
      if l.startsWith("- ") and indent(lines[k]) == dashAt: l = l[2 .. ^1].strip
      if l.startsWith("if:") or l.startsWith("continue-on-error:"): gated = true
    if not gated: return true

proc sweepRunnerProblems(hostYml, certify: string): seq[string] =
  ## RFC-0007 w1: WINDD_RULES_FULL=1 is set only by `dev.ps1 rules`, so the CI
  ## workflow and the certifying script must both run it.
  if not workflowSweepRuns(hostYml): result.add ".github/workflows/host.yml has no ungated `dev.ps1 rules` step"
  if not runsRulesSweep(certify): result.add "tools/certify.ps1 does not run `dev.ps1 rules`"

proc poisonProblems(rows: seq[Row]): seq[string] =
  ## The poison rows are the pure modules: every module with a tags or effect row has
  ## a poison row, and every poison row names a module with a tags row and an effect
  ## row. One list, not three, so a module cannot join the pure set and escape the
  ## poison, nor be pure without the noSideEffect push that holds its routines.
  var tagged, effected, poisoned = initHashSet[string]()
  for r in rows:
    case r.rule
    of "tags": tagged.incl r.module
    of "effect": effected.incl r.module
    of "poison": poisoned.incl r.module
    else: discard
  for m in tagged + effected:
    if m notin poisoned: result.add m & " is pure (a tags or effect row) and has no poison row"
  for m in poisoned:
    if m notin tagged: result.add m & " has a poison row and no tags row"
    if m notin effected: result.add m & " has a poison row and no effect row"

proc strictProblems(rows: seq[Row]): seq[string] =
  ## The strict analyses are held on the pure set (RFC-0007 s10), both of them: every
  ## poison row's module has a strict row for each, and no other module has one.
  var poisoned = initHashSet[string]()
  for r in rows:
    if r.rule == "poison": poisoned.incl r.module
  var strict = initHashSet[string]()
  for r in rows:
    if r.rule == "strict": strict.incl r.module & " " & r.pragma
  for m in poisoned:
    for p in strictPragmas:
      if m & " " & p notin strict: result.add m & " is pure and has no strict row for " & p
  for s in strict:
    if s.split(' ')[0] notin poisoned: result.add s & ": a strict row on a module that is not pure"

proc selectRows(rows: seq[Row]; full: bool; added: HashSet[string]): seq[Row] =
  ## The rows whose mutations this run proves, in table order.
  var ruleSeen = initHashSet[string]()
  for r in rows:
    let canary = r.rule notin ruleSeen
    ruleSeen.incl r.rule
    if full or canary or (r.rule & ":" & r.module) in added:
      result.add r

# ---- The push lint ------------------------------------------------------------

proc code(line: string): string =
  ## `line` without its comment. Good enough for the pragma and proc lines read
  ## here: none of them has a # inside a string.
  let at = line.find('#')
  if at >= 0: line[0 ..< at] else: line

proc pushPragma(rule: string): string =
  ## The pragma a row's push line carries for `rule`: the effect and global rules are
  ## both held by the one `noSideEffect`.
  if rule in ["effect", "global"]: "noSideEffect" else: rule

proc pushProblem(source, pragma: string): string =
  ## Why `source` does not hold `pragma` from its push line to the end of the module, or
  ## "". Two exact-token facts place the push, and the mutants' appended routine (which
  ## the push must refuse) shows it is in force at the module's end: exactly one push
  ## line carries the pragma, and no `{.pop.}` closes it (a stack over the push and pop
  ## lines, so the pop of another push is no matter). A routine written above the push is
  ## outside the claim: no Nim feature holds it, and review does.
  let token = if pragma == "noSideEffect": pragma else: pragma & ": []"
  let lines = source.splitLines
  var holders: seq[int]
  var open: seq[int]
  for n, raw in lines:
    let line = raw.code.strip
    if raw.code.startsWith("{.push ") and token in raw.code: holders.add n
    if line.startsWith("{.push "):
      open.add n
    elif line == "{.pop.}" and open.len > 0:
      let closed = open.pop
      if closed in holders:
        return "the {.push " & token & ".} on line " & $(closed + 1) &
               " is closed by the {.pop.} on line " & $(n + 1)
  if holders.len == 0: return "no {.push " & token & ".} in the file"
  if holders.len > 1:
    return "more than one {.push " & token & ".}: lines " & holders.mapIt($(it + 1)).join(", ")
  ""

proc withoutRule(source, pragma: string): string =
  ## `source` with `pragma`'s clause gone from its push line (the line itself when
  ## nothing else is left on it): what a slice removing the rule would leave.
  var kept: seq[string]
  for raw in source.splitLines:
    if raw.startsWith("{.push "):
      var clauses = raw.strip[len("{.push ") .. ^3].split(", ")
      clauses.keepItIf(it != pragma and not it.startsWith(pragma & ":"))
      if clauses.len > 0: kept.add "{.push " & clauses.join(", ") & ".}"
    else:
      kept.add raw
  kept.join("\n")

proc windddImports(source: string): seq[string] =
  ## The src/windd modules a test imports, by name: `import windd/x` and
  ## `import windd/[x, y]`, a list may continue over lines.
  var statement = ""
  var open = false
  for raw in source.splitLines:
    let line = raw.code
    if not open and not line.startsWith("import "): continue
    statement.add " " & line
    open = statement.count('[') > statement.count(']')
    if open: continue
    var rest = statement
    statement = ""
    var at = rest.find("windd/")
    while at >= 0:
      var i = at + len("windd/")
      if i < rest.len and rest[i] == '[':
        let close = rest.find(']', i)
        for part in rest[i + 1 ..< close].split(','): result.add part.strip
        i = close
      else:
        var name: string
        discard parseIdent(rest, name, i)
        result.add name
      at = rest.find("windd/", i)

proc unlistedPureTests(tests: seq[(string, string)]; pureModules: HashSet[string]): seq[string] =
  ## `tests`: (file name, source). The tests whose windd imports are all poisoned
  ## modules and are not in `pureTests`.
  for (name, source) in tests:
    let imports = windddImports(source)
    if imports.len > 0 and imports.allIt(it & ".nim" in pureModules) and name notin pureTests:
      result.add name & " imports only pure modules: add it to pureTests"

proc initDeclaration(line, typ: string): bool =
  ## Whether `line` starts the top-level declaration of `typ`, exported or not.
  line.startsWith("type " & typ) and line.len > len("type ") + typ.len and
    line[len("type ") + typ.len] in {'*', ' ', '{'}

proc initProblem(source, typ: string): string =
  ## Why `typ` is not declared `{.requiresInit.}` in `source`, or "".
  for raw in source.splitLines:
    let line = raw.code
    if line.initDeclaration(typ):
      if "requiresInit" in line: return ""
      return typ & "'s declaration has no requiresInit"
  typ & " is not declared as `type " & typ & "` at the top level"

proc withoutInit(source, typ: string): string =
  ## `source` with `typ`'s requiresInit gone: what a slice dropping the rule would leave.
  var lines = source.splitLines
  for l in lines.mitems:
    if l.code.initDeclaration(typ):
      l = l.replace(" {.requiresInit.}", "")
  lines.join("\n")

proc withoutCopyError(source: string): string =
  ## `source` with the owner's `=copy` allowed: what a slice dropping the guard would leave.
  source.replace(copyHook, copyHook.replace(" {.error.}", " = discard"))

proc withoutPoison(source: string): string =
  ## `source` without its `when defined(winddPure):` block: what a slice dropping
  ## the poison would leave.
  var kept: seq[string]
  var inside = false
  for raw in source.splitLines:
    if raw.startsWith("when defined(" & poisonDefine & "):"):
      inside = true
    elif inside and (raw.len == 0 or raw[0] in {' ', '\t'}):
      discard
    else:
      inside = false
      kept.add raw
  kept.join("\n")

proc poisonLine(source: string): int =
  ## The 1-based line of the poison's `{.error.}`, or 0.
  for n, raw in source.splitLines.toSeq:
    if poisonText in raw: return n + 1

# ---- The include files (RFC-0007 s10) -------------------------------------------

proc pragmaLine(row: Row): string =
  ## The line of its include file that a warning or strict row owns.
  if row.rule == "warning": "{.warningAsError[" & row.pragma & "]: on.}"
  else: "{.experimental: \"" & row.pragma & "\".}"

proc includeLine(row: Row): string =
  if row.rule == "warning": includeWarnings else: includeStrict

proc incLines(text: string): seq[string] =
  text.splitLines.mapIt(it.code.strip).filterIt(it.len > 0)

proc incProblem(source, inc: string; row: Row): string =
  ## Why `row`'s module does not hold its rule through the include file, or "".
  if row.includeLine notin incLines(source):
    return row.module & " does not carry " & row.includeLine
  if row.pragmaLine notin incLines(inc):
    return (if row.rule == "warning": warningsInc else: strictInc) & " has no line " & row.pragmaLine

proc withoutIncLines(inc: string; row: Row): string =
  ## The include file with `row`'s line gone, and the line that fires with it: what
  ## a slice dropping the rule would leave.
  var drop = @[row.pragmaLine]
  if row.rule == "warning":
    for (k, v) in firesWith:
      if k == row.pragma: drop.add Row(rule: "warning", pragma: v).pragmaLine
  inc.splitLines.filterIt(it.code.strip notin drop).join("\n")

proc includeProblems(rows: seq[Row]; modules: seq[(string, string)]; warnings, strict: string):
    seq[string] =
  ## `modules`: (file name, source) of every src/windd module. All include
  ## warnings.inc; exactly the poisoned ones include strict.inc; and each include
  ## file holds the pragma lines of its rows and no other.
  var poisoned = initHashSet[string]()
  var owned = {"warnings": initHashSet[string](), "strict": initHashSet[string]()}.toTable
  for r in rows:
    if r.rule == "poison": poisoned.incl r.module
    if r.rule == "warning": owned["warnings"].incl r.pragmaLine
    if r.rule == "strict": owned["strict"].incl r.pragmaLine
  for (name, source) in modules:
    let lines = incLines(source)
    if includeWarnings notin lines: result.add name & " does not carry " & includeWarnings
    if (includeStrict in lines) != (name in poisoned):
      result.add name & (if name in poisoned: " is pure and does not carry " else: " carries ") &
                 includeStrict & (if name in poisoned: "" else: " and is not pure")
  for (file, text, key, prefix) in [(warningsInc, warnings, "warnings", "{.warningAsError["),
                                    (strictInc, strict, "strict", "{.experimental:")]:
    for l in incLines(text):
      if not l.startsWith(prefix): result.add file & ": a line that is no pragma of the rule: " & l
      elif l notin owned[key]: result.add file & ": " & l & " has no row"
    for l in owned[key]:
      if l notin incLines(text): result.add file & " lacks " & l

# ---- The mutations ------------------------------------------------------------

proc bindPoison(mutants: var seq[Mutant]; carriers: array[2, string]; lines: array[2, int]) =
  ## The poison mutants' messages come from the carriers, not from the mutated
  ## module: the direct import reaches win32.nim, the bridge reaches wide.nim.
  for m in mutants.mitems:
    if not m.id.startsWith(mutantMark & "Poison"): continue
    let at = if m.id.endsWith("Direct"): 0 else: 1
    m.file = carriers[at]
    m.first = lines[at]
    m.last = lines[at]
    m.named = poisonText

proc appendLines(lines: var seq[string]; add: openArray[string]; id: string;
                 mutants: var seq[Mutant]; expected: string) =
  lines.add ""
  let first = lines.len + 1
  for l in add: lines.add l
  mutants.add Mutant(id: id, expected: expected, first: first, last: lines.len)

type Trigger = object
  lines: seq[string]    # an appended routine only the rule refuses
  named: string         # what the compiler's message names (the mutant's own identifier, or its text)
  viaLib: string        # the stdlib file that reports the same fault where it instantiates
  followOn: string      # a second message the compiler gives for the same line, if any

proc trigger(name, id: string): Trigger =
  ## What each warning of warnings.inc, and each strict analysis, refuses, as a
  ## routine to append. Each line is one the compiler accepts without the rule:
  ## the rule's removal turns the same routine green.
  let t = id & "T"
  case name
  of "ProveInit":
    # A not-nil local assigned on one branch only: the use cannot be proven initialized.
    Trigger(lines: @["{.experimental: \"notnil\".}", "type " & t & " = ref object", "  a: int",
                     "proc " & id & "(c: bool): " & t & " not nil =", "  var p: " & t & " not nil",
                     "  if c: p = " & t & "()", "  p"],
            named: "Cannot prove that 'p' is initialized")
  of "UnsafeDefault":
    Trigger(lines: @["type " & t & " {.requiresInit.} = object", "  a: int",
                     "proc " & id & "(): " & t & " =", "  result = default(" & t & ")"], named: t)
  of "UnsafeSetLen":
    Trigger(lines: @["type " & t & " {.requiresInit.} = object", "  a: int",
                     "proc " & id & "() =", "  var s: seq[" & t & "]", "  s.setLen(3)"],
            named: t, viaLib: "seqs_v2.nim")
  of "Uninit":
    Trigger(lines: @["proc " & id & "() =", "  var " & id & "V: int", "  discard " & id & "V + 1"],
            named: id & "V")
  of "ResultShadowed":
    Trigger(lines: @["proc " & id & "(): int =", "  var result = 3", "  result"],
            named: "Special variable 'result' is shadowed")
  of "UnreachableCode":
    Trigger(lines: @["proc " & id & "(): int =", "  return 1", "  discard 2"],
            named: "unreachable code")
  of "CStringConv":
    Trigger(lines: @["proc " & id & "Take(c: cstring) = discard", "proc " & id & "() =",
                     "  var " & id & "S = \"abc\"", "  " & id & "Take(" & id & "S)"],
            named: id & "S")
  of "PtrToCStringConv":
    Trigger(lines: @["proc " & id & "(p: ptr char): cstring =", "  p"],
            named: "unsafe conversion to 'cstring' from 'ptr char'")
  of "Deprecated":
    Trigger(lines: @["proc " & id & "Old() {.deprecated.} = discard", "proc " & id & "() =",
                     "  " & id & "Old()"], named: id & "Old")
  of "UnusedImport":
    Trigger(lines: @["import " & stubModule], named: stubModule)
  of "strictDefs":
    Trigger(lines: @["proc " & id & "() =", "  var " & id & "V: int", "  discard " & id & "V + 1"],
            named: id & "V")
  of "strictCaseObjects":
    Trigger(lines: @["type " & t & " = object", "  case k: bool", "  of true: a: int",
                     "  else: b: string", "proc " & id & "(o: " & t & "): int =", "  o.a"],
            named: "field access outside of valid case branch")
  of "strictFuncs":
    # The module's noSideEffect push alone accepts a write through a ref parameter.
    Trigger(lines: @["type " & t & " = ref object", "  a: int",
                     "proc " & id & "(o: " & t & ") =", "  o.a = 1"],
            named: id, followOn: "cannot mutate location")
  else:
    doAssert false, "no trigger for " & name
    Trigger()

proc mutate(source: string; rows: seq[Row]; mutants: var seq[Mutant]): string =
  ## `source` with every row's mutants in it, each a routine appended at the module's
  ## end (nothing calls it, so only the rule can show it was the reason). The ids make
  ## one nim check able to prove them all: each message names its own mutant.
  var lines = source.splitLines
  for r in rows:
    let stem = mutantMark & capitalizeAscii(r.rule) & r.initType   # one init row per type
    case r.mutation
    of "raise":
      let id = stem & "Appended"
      appendLines(lines, ["proc " & id & "*() =", "  raise newException(IOError, \"" & id & "\")"],
                  id, mutants, r.expected)
    of "getenv":
      let id = stem & "Getenv"
      # echo carries no tag, so it would pass; ReadEnvEffect does not. The tag is on a
      # helper that has no side effect: getEnv itself has one, which noSideEffect would
      # refuse too, and the rule removed is then not the only reason for the refusal.
      appendLines(lines, ["import std/envvars", "proc " & id & "Helper() {.tags: [ReadEnvEffect].} = discard",
                          "proc " & id & "*() =", "  " & id & "Helper()"], id, mutants, r.expected)
    of "construct":
      let id = stem & "Construct"
      appendLines(lines, ["proc " & id & "*() =", "  discard " & r.initType & "()"], id,
                  mutants, r.expected)
      mutants[^1].first += 1
      # The compiler's message names the type, not the mutant.
      mutants[^1].named = "The " & r.initType & " type"
      # The refused constructor is then an expression with no type.
      mutants[^1].followOn = "has no type"
      # The control is no mutant: it must compile, and a message on it binds to nothing.
      lines.add "proc " & stem & "Control*(): " & r.initType & " = " & r.initControl
    of "warn", "strict":
      let id = stem & r.pragma
      let t = trigger(r.pragma, id)
      appendLines(lines, t.lines, id, mutants, r.expected)
      mutants[^1].named = t.named
      mutants[^1].viaLib = t.viaLib
      mutants[^1].followOn = t.followOn
    of "effect":
      let id = stem & "Appended"
      appendLines(lines, ["proc " & id & "Helper() {.sideEffect.} = discard",
                          "proc " & id & "*() =", "  " & id & "Helper()"], id, mutants, r.expected)
    of "global":
      # A read of a global is not an effect the tags or raises see: only noSideEffect
      # refuses it.
      let id = stem & "Appended"
      appendLines(lines, ["var " & id & "V = 0", "proc " & id & "*(): int =", "  " & id & "V"],
                  id, mutants, r.expected)
    of "import":
      # The bare imports bring in no name, so nothing in the module can clash; they are
      # unused, which warnings.inc would refuse, so the warning is off around each. The
      # messages are in the poison carriers: the caller binds each mutant to its line.
      appendLines(lines, ["{.push warning[UnusedImport]: off.}", "from win32 import nil", "{.pop.}"],
                  stem & "Direct", mutants, r.expected)
      appendLines(lines, ["{.push warning[UnusedImport]: off.}",
                          "from " & bridgeModule & " import nil", "{.pop.}"],
                  stem & "Bridge", mutants, r.expected)
    else:
      doAssert false, "unknown mutation " & r.mutation
  lines.join("\n")

# ---- The check policy (RFC-0007 s2b): pure over the text of the files ----------

const
  # --exceptions:goto is held with the checks (fact j): a Defect through `raises: []` frames
  # reaches the shell only under it, and a line inside an @if would leave a build without it.
  checkLines = ["--boundChecks:on", "--overflowChecks:on", "--rangeChecks:on",
                "--objChecks:on", "--fieldChecks:on", "--assertions:on", "--exceptions:goto"]
  # What would take a check out of the shipped exe, in the form it is compared in
  # (`flagForm`): the whole switch, and any one line of the policy turned off.
  forbiddenFlags = ["-d:danger", "--define:danger", "--checks:off", "--x:off", "--panics:on",
                    "--boundchecks:off", "--overflowchecks:off", "--rangechecks:off",
                    "--objchecks:off", "--fieldchecks:off", "--assertions:off",
                    "--exceptions:setjmp", "--exceptions:cpp", "--exceptions:quirky"]
  # The modules allowed a `{.push ...Checks: off.}`: the hot kernels s2b's bench
  # named. None: the checks cost less than the bound (Definition of done, item 4).
  hotKernels: array[0, string] = []

proc cfgProblems(cfg: string): seq[string] =
  ## nim.cfg carries every check line outside any `@if`, and `--stacktrace:off`
  ## only under `@if release`.
  var depth = 0
  var conditions: seq[string]
  var outside: seq[string]
  var stacktrace = 0
  for raw in cfg.splitLines:
    let line = raw.code.strip
    if line.startsWith("@if"):
      inc depth
      conditions.add line
    elif line.startsWith("@end"):
      dec depth
      if conditions.len > 0: conditions.setLen(conditions.len - 1)
    elif line in checkLines:
      if depth == 0: outside.add line
      else: result.add line & " is inside " & conditions[^1]
    elif line == "--stacktrace:off":
      inc stacktrace
      if conditions != @["@if release:"]:
        result.add "--stacktrace:off is not under @if release alone"
  for c in checkLines:
    if c notin outside: result.add c & " is missing from nim.cfg"
  if stacktrace != 1: result.add "--stacktrace:off appears " & $stacktrace & " times"

proc flagForm(line: string): string =
  ## A line as the forbidden flags are spelled: no comment, lower case (Nim's
  ## switches are not case sensitive), and `=` as `:` (Nim takes either).
  line.code.toLowerAscii.replace('=', ':')

proc forbiddenFlagProblems(name, text: string): seq[string] =
  for raw in text.splitLines:
    let line = raw.flagForm
    for f in forbiddenFlags:
      if f in line: result.add name & " sets " & f & ": " & raw.strip

proc seamBuildProblems(container: string): seq[string] =
  ## The release exe and the seam exe are the one Build function, once with no
  ## extra flag and once with -d:winddNobufSeam alone, so nothing else can differ.
  const
    release = "Build"
    seam = "Build $seamExe 'C:\\nc\\windd-seam' @('-d:winddNobufSeam')"
  var calls: seq[string]
  var compiles = 0
  var noExtraByDefault = false
  var releaseFlag = false
  for raw in container.splitLines:
    let line = raw.code.strip
    if line == release or line.startsWith("Build "): calls.add line
    if line.startsWith("function Build(") and "[string[]] $extra = @()" in line:
      noExtraByDefault = true
    if line.startsWith("& nim c @buildFlags @extra"): inc compiles
    if line.startsWith("$buildFlags = ") and "'-d:release'" in line: releaseFlag = true
  if calls != @[release, seam]: result.add "the Build calls are not the release and seam pair: " & $calls
  if compiles != 1: result.add "Build's nim c line appears " & $compiles & " times"
  if not noExtraByDefault: result.add "Build's $extra does not default to nothing"
  if not releaseFlag: result.add "$buildFlags does not hold -d:release"

const checkNames = ["checks", "boundchecks", "overflowchecks", "rangechecks", "objchecks",
                    "fieldchecks", "infchecks", "nanchecks"]

proc normalisedPragmas(source: string): string =
  ## The source as Nim reads a switch name: no comment, lower case, no spaces or
  ## underscores (Nim ignores both), and `=` as `:` (it takes either). One string,
  ## so a pragma split over lines reads as it does to the compiler.
  for raw in source.splitLines:
    for c in raw.code.toLowerAscii:
      if c notin {' ', '\t', '_'}: result.add (if c == '=': ':' else: c)

proc checksOffProblems(module, source: string): seq[string] =
  ## A module turning a check off in place, unless it is a named hot kernel. No
  ## compiler feature holds this: `when compileOption("boundChecks")` sees the
  ## state where it is written, and a `push` further down the file is invisible to
  ## it. So it is an exact list of switch names, each with `:off`.
  if module in hotKernels: return
  let text = normalisedPragmas(source)
  for n in checkNames:
    if n & ":off" in text: result.add module & " turns " & n & " off"


proc checksOffProblemsUnder(srcDir: string): seq[string] =
  ## Every .nim under src/, not src/windd alone: windd.nim and the vendored
  ## results.nim, whose generics every module instantiates, are held to nim.cfg's
  ## "no check turned off outside a named kernel" too.
  for f in walkDirRec(srcDir):
    if f.endsWith(".nim"): result.add checksOffProblems(f.extractFilename, readFile(f))

proc strayConfigProblems(paths: seq[string]): seq[string] =
  ## Nim reads a `.cfg` or `.nims` beside a source file and in every parent, and the
  ## harness copies only src/ and the root nim.cfg (copyTree), so any other one would
  ## bind the real build and no mutant. `paths`: relative to the repo, forward slashes.
  for p in paths:
    if p.splitFile.ext.toLowerAscii in [".cfg", ".nims"] and p != "nim.cfg":
      result.add p & " is a Nim config the harness does not copy: nim.cfg is the only one"

proc unitFlagProblems(container: string): seq[string] =
  ## The unit tests are built with `$unitFlags` (no -d:release), and the harness reads
  ## the same list from WINDD_UNIT_FLAGS for the roots that stand for a unit test.
  var tests = 0
  var other = 0
  var defined = false
  var exported = false
  for raw in container.splitLines:
    let line = raw.code.strip
    if line.startsWith("$unitFlags = "):
      defined = true
      if "release" in line: result.add "$unitFlags holds a release flag"
    if line.startsWith("$env:WINDD_UNIT_FLAGS = $unitFlags"): exported = true
    if line.startsWith("& nim c @unitFlags"): inc tests
    elif line.startsWith("& nim c") and not line.startsWith("& nim c @buildFlags"): inc other
  if not defined: result.add "container.ps1 has no $unitFlags"
  if not exported: result.add "container.ps1 does not export WINDD_UNIT_FLAGS"
  if tests != 1: result.add "the test compile with @unitFlags appears " & $tests & " times"
  if other != 0: result.add "a nim c line takes neither @buildFlags nor @unitFlags"

# ---- Reading the compiler -----------------------------------------------------

proc errorsOf(output: string): seq[Message] =
  ## The `Error:` lines of a nim run, each with the `>` explanation lines the compiler
  ## prints under it (a global read is an error "can have side effects" whose explanation
  ## says "accesses global state"). One with no location keeps line 0, so it binds to no
  ## mutant.
  for line in output.splitLines:
    let at = line.find(" Error: ")
    if at < 0:
      if line.startsWith("Error: "): result.add Message(text: line)
      elif line.startsWith(">") and result.len > 0: result[^1].text.add "\n" & line
      continue
    var m = Message(text: line[at + 1 .. ^1])
    let open = line.rfind('(', last = at)
    let comma = line.find(',', open + 1)
    if open > 0 and comma > 0:
      m.file = line[0 ..< open]
      try: m.line = parseInt(line[open + 1 ..< comma])
      except ValueError: discard
    result.add m

proc rejectionProblems(run: ChildRun; file: string; mutants: seq[Mutant]): seq[string] =
  ## What keeps `run` from proving `mutants` rejected in `file`, for the expected
  ## reason and on the mutant's own lines. A message that binds to no mutant is a
  ## problem too: the copy was then rejected for something else.
  if run.timedOut: return @["nim check timed out"]
  if run.code == 0: return @["nim check accepted the mutants: " & run.outp]
  let errors = errorsOf(run.outp)
  var bound = newSeq[bool](errors.len)
  for m in mutants:
    var hit = false
    for i, e in errors:
      let names = if m.named.len > 0: m.named else: m.id
      let where = if m.file.len > 0: m.file else: file
      if e.file.extractFilename == where and e.line in m.first .. m.last and names in e.text:
        bound[i] = true
        if m.expected in e.text: hit = true
      elif m.viaLib.len > 0 and e.file.extractFilename == m.viaLib and names in e.text:
        # The stdlib routine the mutant instantiates reports under the mutant's options.
        bound[i] = true
      elif m.followOn.len > 0 and e.file.extractFilename == (if m.file.len > 0: m.file else: file) and
           e.line in m.first .. m.last and m.followOn in e.text:
        bound[i] = true
    if not hit:
      result.add m.id & ": no message with '" & m.expected & "' on lines " &
                 $m.first & ".." & $m.last & " of " & (if m.file.len > 0: m.file else: file)
  for i, e in errors:
    if not bound[i]:
      result.add "a message no mutant explains: " & e.file & "(" & $e.line & ") " & e.text
  if result.len > 0: result.add "compiler output:\n" & run.outp

# ---- Running ------------------------------------------------------------------

const maxWorkers = 4   # the container has 8 GB

proc workerCount(): int =
  ## The nim checks run at once: the cores, at most maxWorkers. dev.ps1 scales its
  ## sweep bound by the same number (tools/gate.ps1, Get-RulesSweepBoundSec).
  min(countProcessors(), maxWorkers)

var longestCheckMs = 0   ## the longest single check of any runAll so far

proc runAll(jobs: seq[Job]; timeoutMs = checkTimeoutMs): seq[ChildRun] =
  ## Every job, at most workerCount() at a time. The deadline is
  ## kept here and not by waitForExit(timeout): on Windows that kills the child at
  ## the timeout and returns 0, a hang that reads as a pass (fact k).
  let limit = workerCount()
  result.setLen(jobs.len)
  var active: seq[(int, Child)]
  var next = 0
  while next < jobs.len or active.len > 0:
    while next < jobs.len and active.len < limit:
      active.add (next, spawn(jobs[next].program, jobs[next].args, merge = true))
      inc next
    var i = 0
    while i < active.len:
      let (index, child) = active[i]
      if not child.running or child.elapsedMs >= timeoutMs:
        longestCheckMs = max(longestCheckMs, child.elapsedMs)
        result[index] = child.finish(0)
        active.del(i)
      else:
        inc i
    sleep(5)

let
  repo = currentSourcePath().parentDir.parentDir.parentDir
  nim = findExe("nim")
  buildFlags = getEnv("WINDD_BUILD_FLAGS").splitWhitespace
  # What a unit test is built with (tools/container.ps1): the release flags without -d:release.
  unitFlags = getEnv("WINDD_UNIT_FLAGS").splitWhitespace

proc copyTree(name: string): string =
  ## The whole src/ tree and nim.cfg in a fresh directory: siblings import and the
  ## project config applies by parent lookup, exactly as in the checkout.
  result = scratchPath("rules", name)
  copyDir(repo / "src", result / "src")
  copyFile(repo / "nim.cfg", result / "nim.cfg")
  # What the unused-import mutants import, one beside src/windd and one beside vendor.
  writeFile(result / "src" / "windd" / (stubModule & ".nim"), "const cfWarnStubValue* = 1\n")
  writeFile(result / "src" / "vendor" / (vendorStub & ".nim"), "const cfWarnVendorValue* = 1\n")

proc exeReached(tree: string): HashSet[string] =
  ## The src/windd modules the compiler processes when it checks windd.nim in `tree`,
  ## read from its own [Processing] hints (no parsing of Nim source here). The exe
  ## build job below proves a strict row only for a module in it: a module windd.nim
  ## does not import yet cannot reach the compiler through that root, so its mutants
  ## would be accepted. The unit root proves such a row either way.
  let run = spawn(nim, @["check", "--errorMax:0", "--nimcache:" & tree / "nimcache"] & buildFlags &
                  @["--hints:on", "--hint:Processing:on", "--processing:filenames", "--listFullPaths", tree / "src" / "windd.nim"],
                  merge = true).finishOk(checkTimeoutMs)
  for line in run.outp.splitLines:
    let at = line.find(" [Processing]")
    if at < 0: continue
    # "Hint: <module>: import: <path> [Processing]": the path follows the last marker.
    var path = line[0 ..< at]
    for marker in ["import: ", "include: "]:
      let m = path.find(marker)
      if m >= 0: path = path[m + marker.len .. ^1]
    path = path.replace("\\", "/")
    if "/src/windd/" in path: result.incl path.extractFilename
  # A reading that found nothing would skip every module silently: refuse it.
  doAssert "errors.nim" in result and "engine.nim" in result,
           "the Processing hints named no windd module; the exe's reach cannot be read: " & run.outp

proc exitClassTree(name: string; arm, row: bool): tuple[tree: string; caseLine, docLine: int] =
  ## A copy of the tree whose ExitClass has one more member, with an `exitCode` arm
  ## for it when `arm`, and an `exitDoc` row when `row`. The lines are where the
  ## compiler reports a missing arm and a missing row.
  result.tree = copyTree(name)
  let path = result.tree / "src" / "windd" / "errors.nim"
  var lines = readFile(path).splitLines
  var at = 0
  while at < lines.len:
    let line = lines[at]
    if line.startsWith(exitClassEnumLast): lines.insert("    " & exitClassMember, at + 1)
    elif line == exitClassArmAfter and arm: lines.insert("  of " & exitClassMember & ": 7", at + 1)
    elif line.startsWith(exitClassRowLast) and row:
      lines[at] = line[0 ..< line.high] & ","
      lines.insert("  " & exitClassMember & ": \"probe\"]", at + 1)
    inc at
  let exitCodeAt = lines.find("func exitCode*(c: ExitClass): int =")
  doAssert exitCodeAt >= 0
  result.caseLine = exitCodeAt + 1 + lines[exitCodeAt + 1 .. ^1].find(exitClassCase) + 1
  result.docLine = lines.find(exitClassDoc) + 1
  doAssert result.docLine > 0
  writeFile(path, lines.join("\n"))

proc whyTree(name: string; arm: bool): tuple[tree: string; caseLine: int] =
  ## A copy of the tree whose WhyKind has one more member, with a `render` arm for it
  ## when `arm`. `caseLine` is where the compiler reports a `render` that does not cover.
  result.tree = copyTree(name)
  let path = result.tree / "src" / "windd" / whyModule
  var lines = readFile(path).splitLines
  var at = 0
  while at < lines.len:
    let line = lines[at]
    if line.startsWith(whyEnumLast): lines.insert("    " & whyMember, at + 1)
    elif line in whyBranchEnds:
      lines[at] = line[0 ..< line.high] & ", " & whyMember & ":"
    elif line == whyArmBefore and arm:
      lines.insert("    of " & whyMember & ": \"probe\"", at)
      inc at
    inc at
  result.caseLine = lines.find(whyCase) + 1
  doAssert result.caseLine > 0
  writeFile(path, lines.join("\n"))

proc whySpanTree(name: string; inSpan: bool): tuple[tree: string; assertLine: int] =
  ## A copy of the tree whose WhyKind has one more member, inside the unsided span
  ## (between wNoLength and wSameFile) or, when not `inSpan`, after wOverlap; with its
  ## payload-less branch and its `render` arm, so that only the named set of
  ## `unsidedKinds` is short of it.
  result.tree = copyTree(name)
  let path = result.tree / "src" / "windd" / whyModule
  var lines = readFile(path).splitLines
  var at = 0
  while at < lines.len:
    let line = lines[at]
    if line.startsWith(if inSpan: whySpanAfter else: whyOverlapAfter): lines.insert("    " & whyMember, at + 1)
    elif line in whyBranchEnds:
      lines[at] = line[0 ..< line.high] & ", " & whyMember & ":"
    elif line == whyArmBefore:
      lines.insert("    of " & whyMember & ": \"probe\"", at)
      inc at
    inc at
  result.assertLine = lines.find(whySpanAssert) + 1
  doAssert result.assertLine > 0
  writeFile(path, lines.join("\n"))

proc engineLines(path: string; erased: bool): seq[string] =
  ## The engine's lines. A tree whose issuers take swapped tags drops the pipelined
  ## shell (the part from `shellMarker` on), which nothing else in the tree uses: its
  ## issue lines join these rows when the step loop goes (RFC-0003 s13).
  result = readFile(path).splitLines
  if erased:
    let at = result.find(shellMarker)
    doAssert at >= 0, shellMarker
    result.setLen(at)
    for l in result.mitems:   # and the imports only the shell uses
      if l.startsWith("import alignedbuf,"):
        l = l.replace(", pipeline", "").replace(", win32io", "")

proc posEngineTree(name: string; erased: bool):
    tuple[tree: string; lines: seq[int]] =
  ## A copy of the tree whose engine swaps the spaces at every issuer's call; with
  ## `erased` the issuers take the swapped tags too. `lines` are the swapped lines.
  result.tree = copyTree(name)
  if erased:
    let issuers = result.tree / "src" / "windd" / posIssuers
    var text = readFile(issuers)
    for (old, tag) in posIssuerTags:
      doAssert old in text, old
      text = text.replace(old, tag)
    writeFile(issuers, text)
  let path = result.tree / "src" / "windd" / posEngine
  var lines = engineLines(path, erased)
  var swaps = 0
  for at in 0 ..< lines.len:
    for (old, swapped) in posEdits:
      if old in lines[at]:
        lines[at] = lines[at].replace(old, swapped)
        result.lines.add at + 1
        inc swaps
  doAssert swaps == posEdits.len + 1, "the source's read is issued at two places, the others at one"
  writeFile(path, lines.join("\n"))

proc endEngineTree(name: string; erased: bool): tuple[tree: string; lines: seq[int]] =
  ## A copy of the tree whose engine issues each transfer to the other end's endpoint;
  ## with `erased` the issuers take the swapped ends too. `lines` are the swapped lines.
  ## A refused `let r = ...` would abort the proc's analysis (a cascade the check
  ## cannot attribute to one line), so the refused tree puts a `discard` of each swapped
  ## end set before the real line, and the control swaps the real line itself.
  result.tree = copyTree(name)
  if erased:
    let issuers = result.tree / "src" / "windd" / posIssuers
    var text = readFile(issuers)
    for (old, tag) in endIssuerTags:
      doAssert old in text, old
      text = text.replace(old, tag)
    writeFile(issuers, text)
  let path = result.tree / "src" / "windd" / posEngine
  let source = engineLines(path, erased)
  var lines: seq[string]
  for l in source:
    var swapped = false
    for (old, to) in endEdits:
      if old in l:
        lines.add l.replace(old, to)
        result.lines.add lines.len
        swapped = true
    for (old, to) in endEofLets:
      if not swapped and old in l:
        if erased:
          lines.add l.replace(old, "let r = " & to)
        else:
          lines.add l.replace(old, "discard " & to)
          result.lines.add lines.len
          lines.add l
        if erased: result.lines.add lines.len
        swapped = true
    if not swapped:
      lines.add l
  doAssert result.lines.len == endSwapLines, "an issue was added or removed in the engine"
  writeFile(path, lines.join("\n"))

proc xferTree(name: string; open: bool): tuple[tree: string; direct: seq[tuple[line, which: int]]] =
  ## A copy of the tree whose engine names an `Xfer` in each of `xferDirects` (the
  ## ones the control keeps, when `open`), after the first source read. With `open`
  ## the type's fields and constructor are exported and its requiresInit is gone.
  result.tree = copyTree(name)
  if open:
    let path = result.tree / "src" / "windd" / posIssuers
    # The fields' needle spans lines; a gate worktree checks the source out CRLF.
    var text = readFile(path).replace("\r\n", "\n")
    for (old, opened) in [(xferFieldsClosed, xferFieldsOpen), (xferRequiresInit, "Xfer* = object"),
                          (xferCtor, "func xfer*(kind: IoKind;")]:
      doAssert old in text, old
      text = text.replace(old, opened)
    writeFile(path, text)
  let path = result.tree / "src" / "windd" / posEngine
  var lines = readFile(path).splitLines
  let at = block:
    var found = -1
    for i, l in lines:
      if xferAnchor in l:
        found = i
        break
    found
  doAssert at >= 0, xferAnchor
  let indent = lines[at].len - lines[at].strip(trailing = false).len
  var n = at
  for which, d in xferDirects:
    if open and not d[4]: continue
    inc n
    lines.insert(repeat(' ', indent) & d[0], n)
    result.direct.add (line: n + 1, which: which)
  writeFile(path, lines.join("\n"))

proc mintTree(name: string; open: bool): tuple[tree: string; direct: seq[tuple[line, which: int]]] =
  ## A copy of the tree whose cli names an `Ended` in each of `mintDirects` (the ones
  ## the control keeps, when `open`) before the source file's `asEnd`. With `open` the
  ## type's field is exported and its requiresInit is gone.
  result.tree = copyTree(name)
  if open:
    let path = result.tree / "src" / "windd" / posIssuers
    var text = readFile(path).replace("\r\n", "\n")
    for (old, opened) in [(mintRequiresInit, mintOpenInit), (mintField, mintFieldOpen)]:
      doAssert text.count(old) == 1, old & " must occur exactly once"
      text = text.replace(old, opened)
    writeFile(path, text)
  let path = result.tree / "src" / "windd" / mintModule
  var lines = readFile(path).splitLines
  var at = -1
  for i, l in lines:
    if l.strip(leading = false) == mintAnchor:
      at = i
      break
  doAssert at >= 0, mintAnchor
  var n = at
  for which, d in mintDirects:
    if open and not d[4]: continue
    lines.insert("    " & d[0], n)
    inc n
    result.direct.add (line: n, which: which)
  writeFile(path, lines.join("\n"))

proc posPlanTree(name, field: string): tuple[tree: string; line: int] =
  ## A copy of the tree whose plan builds its CopyPlan with `field`.
  result.tree = copyTree(name)
  let path = result.tree / "src" / "windd" / posPlan
  var lines = readFile(path).splitLines
  let at = lines.find(posField)
  doAssert at >= 0
  lines[at] = field
  result.line = at + 1
  writeFile(path, lines.join("\n"))

proc tableTree(name: string; t: typeof(tableEnums[0]);
               arm, row: bool): tuple[tree: string; specLine, caseLine: int] =
  ## A copy of the tree whose enum `t` has one more member, with a row for it when
  ## `row`, and (for Operand and Switch) an arm in the parse loop's `case` when `arm`. The lines
  ## are where the compiler reports a short table and a case that does not cover.
  result.tree = copyTree(name)
  let path = result.tree / "src" / "windd" / tableModule
  var lines = readFile(path).splitLines
  var at = 0
  while at < lines.len:
    let line = lines[at]
    if line == t.enumLast: lines[at] = line & ", " & t.member & " = \"cfprobe\""
    elif line.startsWith(t.rowLast) and row:
      doAssert line.endsWith(t.closer)
      lines[at] = line[0 ..< line.len - t.closer.len] & t.rowValue
    elif t.armAfter.len > 0 and line == t.armAfter and arm:
      let indent = repeat(' ', t.caseHead.len - t.caseHead.strip(trailing = false).len)
      lines.insert(indent & "of " & t.member & ": discard", at + 1)
    inc at
  for i, line in lines:
    if line.startsWith(t.specDecl): result.specLine = i + 1
  doAssert result.specLine > 0
  let parseAt = lines.find(tableParse & "args: openArray[string]): Result[Operands, UsageError] =")
  doAssert parseAt >= 0
  if t.caseHead.len > 0:
    result.caseLine = parseAt + 1 + lines[parseAt + 1 .. ^1].find(t.caseHead) + 1
  writeFile(path, lines.join("\n"))

proc addBridge(tree: string) =
  ## The module the bridge mutant imports: it reaches win32 only through wide.
  writeFile(tree / "src" / "windd" / (bridgeModule & ".nim"), "import wide\nexport wide\n")

proc poisonBinding(tree: string): tuple[carriers: array[2, string]; lines: array[2, int]] =
  ## Where the poison messages will be: win32.nim for the direct import, wide.nim
  ## for the bridge. A carrier with no poison line has line 0 and binds nothing.
  result.carriers = [poisonCarriers[0], poisonCarriers[1]]
  for i, c in poisonCarriers:
    result.lines[i] = poisonLine(readFile(tree / "src" / "windd" / c))

proc stripPoison(tree: string) =
  for c in poisonCarriers:
    let path = tree / "src" / "windd" / c
    writeFile(path, withoutPoison(readFile(path)))

proc checkJob(label, tree, module: string; defines: seq[string]; flags = buildFlags): Job =
  result = Job(label: label, program: nim,
               args: @["check", "--errorMax:0", "--nimcache:" & tree / "nimcache"] & flags)
  for d in defines: result.args.add "-d:" & d
  result.args.add tree / "src" / "windd" / module

proc generateJob(label, tree, module: string): Job =
  ## Like checkJob, but through code generation without the C compiler: the compiler
  ## places the lifetime hooks after the semantic check, so `nim check` never sees a
  ## `=copy` that is an error.
  result = checkJob(label, tree, module, @[])
  result.args[0] = "c"
  result.args.insert("--compileOnly", 1)

proc sourceFiles(): seq[string] =
  for f in walkDirRec(repo / "src"):
    if f.endsWith(".nim"):
      result.add f.relativePath(repo / "src").replace('\\', '/')

proc loadRows(): seq[Row] =
  let problems = parseRows(readFile(repo / "src" / "windd" / "rules.list"), result)
  if problems.len > 0:
    raise newException(ValueError, "rules.list:\n" & problems.join("\n"))

proc addedRows(): HashSet[string] =
  for key in getEnv("WINDD_RULES_ADDED").split(';'):
    if key.len > 0: result.incl key

# ---- Vectors for the machinery itself: a harness that cannot fail proves nothing.

const row1 = "raises | plan.nim | - | push | raise | can raise"

proc parsed(text: string): seq[string] =
  var rows: seq[Row]
  parseRows(text, rows)

suite "the table's grammar":
  test "two good rows parse":
    var rows: seq[Row]
    check parseRows(row1 & "\r\n# comment\r\n\r\ntags | faults.nim | winddNobufSeam | push | getenv | x\r\n", rows).len == 0
    check rows.len == 2
    check rows[0].expected == "can raise"
    check rows[1].defines == @["winddNobufSeam"]

  test "a wrong column count, unknown words and a duplicate are refused":
    check parsed("raises | plan.nim | - | push | raise").len == 1
    check parsed("raises | plan.nim | - | nope | raise | x").len == 1
    check parsed("raises | plan.nim | - | push | nope | x").len == 1
    check parsed("raises | plan.nim | - | push | raise | -").len == 1
    check parsed(row1 & "\n" & row1).len == 1

  test "a pending row is refused as an unknown rule":
    # The kind once marked a module no slice had classified; every module is now
    # classified or exempt, so a row naming it is a typo or a stale table.
    check parsed("pending | plan.nim | - | - | - | -") == @["line 1: unknown rule 'pending'"]
    check parsed("pending | plan.nim | - | push | raise | x").len == 1

suite "the completeness lint":
  let sources = @["windd.nim", "vendor/results.nim", "windd/cli.nim", "windd/plan.nim"]
  let planRow = Row(rule: "raises", module: "plan.nim")

  test "every source classified or exempt holds":
    check completenessProblems(@[planRow], sources).len == 0

  test "an unclassified module fails":
    check completenessProblems(@[], sources).len == 1

  test "a listed module that is gone fails":
    check completenessProblems(@[planRow, Row(rule: "raises", module: "gone.nim")], sources).len == 1

  test "an exempt module listed fails":
    check completenessProblems(@[planRow, Row(rule: "raises", module: "cli.nim")], sources).len == 1

  test "a classified module with no raises row fails, whatever other rows it carries":
    check completenessProblems(@[Row(rule: "warning", module: "plan.nim")], sources).len == 1
    check completenessProblems(@[planRow, Row(rule: "tags", module: "plan.nim")], sources).len == 0

suite "the vendor lint":
  const readme = "# Vendored code\n\n## results.nim\n\n- Upstream: x\n\nImported as `import vendor/results`; exempt from the per-module rules.\n"
  let files = @["results.nim"]
  let listed = @["windd/cli.nim", "windd.nim", "vendor/results.nim"]

  test "files, exempt entries and headings agreeing, with the note, hold":
    check vendorProblems(listed, files, readme).len == 0
    check vendorProblems(listed, files, readme.replace("\n", "\r\n")).len == 0

  test "a vendored file the exempt list does not name fails":
    check vendorProblems(@["windd/cli.nim"], files, readme).len == 1

  test "an exempt vendor entry with no file fails":
    check vendorProblems(listed & "vendor/gone.nim", files, readme).len == 1

  test "a vendored file with no heading fails":
    check vendorProblems(listed, files & "stray.nim", readme).len == 2

  test "a heading with no file fails":
    check vendorProblems(listed, files, readme & "\n## ghost.nim\n").len == 1

  test "a section that does not say the file is exempt fails":
    check vendorProblems(listed, files, readme.replace("exempt from the per-module rules", "kept")).len == 1

suite "the CLAUDE.md lint":
  test "a line naming the rules file holds, in either line ending":
    check claudeMdProblems("- see `src/windd/rules.list`\r\n").len == 0

  test "a CLAUDE.md that does not name it fails":
    check claudeMdProblems("- see rules.list\n").len == 1

suite "the sweep-runner lint":
  const yml = "      - name: Full rules sweep\n        run: pwsh dev.ps1 rules\n"
  const ps1 = "& pwsh -NoProfile -File (Join-Path $wt 'dev.ps1') rules *>&1\n"

  test "a workflow step and a script line that run the sweep hold":
    check sweepRunnerProblems(yml, ps1).len == 0

  test "a step whose first key is run holds, and is gated by a later if":
    check sweepRunnerProblems("      - run: pwsh dev.ps1 rules\n", ps1).len == 0
    check sweepRunnerProblems("      - run: pwsh dev.ps1 rules\n        if: false\n", ps1).len == 1
    check sweepRunnerProblems("      - run: pwsh dev.ps1 rules\n        continue-on-error: true\n", ps1).len == 1

  test "a nested list under with: starts no step":
    check sweepRunnerProblems("      - name: s\n        with:\n          paths:\n            - a\n            - b\n        run: pwsh dev.ps1 rules\n", ps1).len == 0
    check sweepRunnerProblems("      - name: s\n        if: false\n        with:\n          paths:\n            - a\n        run: pwsh dev.ps1 rules\n", ps1).len == 1
    check sweepRunnerProblems("      - name: s\n        run: pwsh dev.ps1 rules\n        with:\n          paths:\n            - if: x\n", ps1).len == 0

  test "a host.yml without the step fails":
    check sweepRunnerProblems("        run: pwsh dev.ps1 test tests\n", ps1).len == 1

  test "a commented-out step does not count":
    check sweepRunnerProblems("        # run: pwsh dev.ps1 rules\n", ps1).len == 1

  test "a step with an if: or continue-on-error: key does not count":
    check sweepRunnerProblems("      - name: s\n        if: false\n        run: pwsh dev.ps1 rules\n", ps1).len == 1
    check sweepRunnerProblems("      - if: false\n        run: pwsh dev.ps1 rules\n", ps1).len == 1
    check sweepRunnerProblems("      - name: s\n        run: pwsh dev.ps1 rules\n        continue-on-error: true\n", ps1).len == 1
    check sweepRunnerProblems("      - name: a\n        if: false\n        run: x\n      - name: s\n        run: pwsh dev.ps1 rules\n", ps1).len == 0

  test "a certify.ps1 without the sweep fails":
    check sweepRunnerProblems(yml, "& pwsh -NoProfile -File (Join-Path $wt 'dev.ps1') test tests\n").len == 1

suite "the push lint":
  const good = "## doc\nimport std/os\nimport a,\n  b\n{.push raises: [], tags: [], noSideEffect.}\nproc f() = discard\n"

  test "a push carrying the pragma holds, per rule":
    check pushProblem(good, "raises") == ""
    check pushProblem(good, "tags") == ""
    check pushProblem(good, "noSideEffect") == ""

  test "another rule's push does not count":
    check pushProblem("{.push raises: [].}\nproc f() = discard\n", "tags") != ""
    check pushProblem("{.push raises: [].}\nproc f() = discard\n", "noSideEffect") != ""

  test "no push at all fails":
    check pushProblem("import a\n", "raises") != ""

  test "a commented-out push does not count":
    check pushProblem("# {.push raises: [].}\nproc f() = discard\n", "raises") != ""

  test "removing a rule leaves the others":
    check pushProblem(withoutRule(good, "raises"), "raises") != ""
    check pushProblem(withoutRule(good, "raises"), "tags") == ""
    check pushProblem(withoutRule(good, "noSideEffect"), "noSideEffect") != ""
    check pushProblem(withoutRule(good, "noSideEffect"), "raises") == ""
    check "{.push" notin withoutRule("{.push raises: [].}\nproc f() = discard\n", "raises")

  test "a pop that closes the push is reported, a pop of another push is not":
    check pushProblem(good & "{.pop.}\n", "raises") != ""
    check pushProblem(good & "{.pop.}\n", "noSideEffect") != ""
    const nested = "{.push raises: [].}\n{.push stdcall.}\nproc f() = discard\n{.pop.}\nproc g() = discard\n"
    check pushProblem(nested, "raises") == ""
    check pushProblem("{.push stdcall.}\n{.push raises: [].}\nproc f() = discard\n{.pop.}\n{.pop.}\n", "raises") != ""

  test "a routine above the push is outside the claim":
    check pushProblem("proc f() = discard\n" & good, "raises") == ""

  test "two push lines carrying the pragma are reported":
    check pushProblem(good & "{.push raises: [].}\n", "raises") != ""
    check pushProblem(good & "{.push stdcall.}\n", "raises") == ""

suite "the include files":
  let warnRow = Row(rule: "warning", module: "nobuf.nim", pragma: "UnsafeSetLen")
  let strictRow = Row(rule: "strict", module: "help.nim", pragma: "strictDefs")
  const warnInc = "# why\n{.warningAsError[UnsafeSetLen]: on.}\n{.warningAsError[UnsafeDefault]: on.}\n{.warningAsError[Deprecated]: on.}\n"
  const strictIncText = "{.experimental: \"strictDefs\".}\n"
  const body = "## doc\ninclude \"warnings.inc\"\n\nimport a\n{.push raises: [].}\n"

  test "warning and strict rows parse, and a lint on the wrong rule is refused":
    var rows: seq[Row]
    check parseRows("warning | nobuf.nim | - | warn:Deprecated | warn | [Deprecated]\n" &
                    "strict | help.nim | - | strict:strictDefs | strict | [Uninit]\n", rows).len == 0
    check rows[0].pragma == "Deprecated" and rows[1].pragma == "strictDefs"
    check parsed("warning | nobuf.nim | - | push | warn | x").len > 0
    check parsed("raises | nobuf.nim | - | warn:Deprecated | raise | x").len > 0
    check parsed("warning | nobuf.nim | - | warn: | warn | x").len > 0
    check parsed("warning | nobuf.nim | - | warn:Deprecated | raise | x").len > 0

  test "two warning rows on one module are not duplicates, the same warning twice is":
    check parsed("warning | a.nim | - | warn:A | warn | x\nwarning | a.nim | - | warn:B | warn | x").len == 0
    check parsed("warning | a.nim | - | warn:A | warn | x\nwarning | a.nim | - | warn:A | warn | x").len == 1

  test "a module holds a rule through its include line and the file's pragma line":
    check incProblem(body, warnInc, warnRow) == ""
    check incProblem("import a\n", warnInc, warnRow) != ""
    check incProblem("# include \"warnings.inc\"\n", warnInc, warnRow) != ""
    check incProblem(body, "{.warningAsError[Deprecated]: on.}\n", warnRow) != ""
    check incProblem(body.replace("warnings", "strict"), strictIncText, strictRow) == ""

  test "removing a rule drops its line, and the line that fires with it":
    let gone = withoutIncLines(warnInc, warnRow)
    check "UnsafeSetLen" notin gone and "UnsafeDefault" notin gone and "Deprecated" in gone
    check "strictDefs" notin withoutIncLines(strictIncText, strictRow)

  test "every module includes warnings, exactly the pure ones strict, and the files hold the rows":
    let rows = @[warnRow, strictRow, Row(rule: "poison", module: "help.nim")]
    let inc = "{.warningAsError[UnsafeSetLen]: on.}\n"
    let pure = body.replace("include \"warnings.inc\"", "include \"warnings.inc\"\ninclude \"strict.inc\"")
    check includeProblems(rows, @[("nobuf.nim", body), ("help.nim", pure)], inc, strictIncText).len == 0
    check includeProblems(rows, @[("nobuf.nim", "import a\n"), ("help.nim", pure)], inc, strictIncText).len == 1
    check includeProblems(rows, @[("nobuf.nim", pure), ("help.nim", pure)], inc, strictIncText).len == 1
    check includeProblems(rows, @[("nobuf.nim", body), ("help.nim", body)], inc, strictIncText).len == 1
    check includeProblems(rows, @[("nobuf.nim", body), ("help.nim", pure)],
                          inc & "{.warningAsError[Deprecated]: on.}\n", strictIncText).len == 1
    check includeProblems(rows, @[("nobuf.nim", body), ("help.nim", pure)], "", strictIncText).len == 1

  test "every trigger names the mutant it belongs to":
    for name in ["ProveInit", "UnsafeDefault", "UnsafeSetLen", "Uninit", "ResultShadowed",
                 "UnreachableCode", "CStringConv", "PtrToCStringConv", "Deprecated",
                 "UnusedImport", "strictDefs", "strictCaseObjects", "strictFuncs"]:
      let t = trigger(name, "cfMutantX" & name)
      check t.lines.len > 0 and t.named.len > 0

suite "the effect rows":
  const src = "{.push raises: [].}\nproc keep(): int = 1\nproc gen[T](x: T): T =\n  x\nfunc a(x: int): int =\n  x\nproc b(x: int): int =\n  x + 1\n"

  test "effect and global rows parse, and a wrong pairing is refused":
    check parsed("effect | m.nim | - | push | effect | can have side effects").len == 0
    check parsed("global | m.nim | - | push | global | accesses global state").len == 0
    check parsed("effect | m.nim | - | push | raise | x").len == 1
    check parsed("raises | m.nim | - | push | effect | x").len == 1
    check parsed("global | m.nim | - | push | effect | x").len == 2
    check parsed("func | m.nim | - | func:a | effect | x").len > 0

  test "both rules are held by the one noSideEffect push":
    check pushPragma("effect") == "noSideEffect"
    check pushPragma("global") == "noSideEffect"
    check pushPragma("raises") == "raises"

  test "the effect and the raise are appended routines, the effect's helper a plain proc":
    var mutants: seq[Mutant]
    let lines = mutate(src, @[Row(rule: "effect", module: "m.nim", mutation: "effect", expected: "x"),
                              Row(rule: "raises", module: "m.nim", mutation: "raise", expected: "y")],
                       mutants).splitLines
    check mutants.len == 2
    check mutants[0].id == "cfMutantEffectAppended"
    check lines[mutants[0].first - 1].startsWith("proc cfMutantEffectAppendedHelper() {.sideEffect.}")
    check lines[mutants[0].last - 1] == "  cfMutantEffectAppendedHelper()"
    check mutants[1].id == "cfMutantRaisesAppended"
    check mutants[1].first > mutants[0].last
    check lines[mutants[1].first].contains("raise newException")

  test "the global mutant appends a global and a routine reading it":
    var mutants: seq[Mutant]
    let lines = mutate(src, @[Row(rule: "global", module: "m.nim", mutation: "global", expected: "x")],
                       mutants).splitLines
    check mutants.len == 1
    check lines[mutants[0].first - 1].startsWith("var cfMutantGlobalAppendedV")
    check lines[mutants[0].last - 1] == "  cfMutantGlobalAppendedV"

suite "the init rows":
  const src = "{.push raises: [].}\ntype Box* {.requiresInit.} = object\n  n: int\ntype Boxes = int\n"
  const row = "init | m.nim | - | init:Box=initBox(1) | construct | requires"

  test "an init row parses with its type and control, and a wrong pairing is refused":
    var rows: seq[Row]
    check parseRows(row, rows).len == 0
    check rows[0].initType == "Box" and rows[0].initControl == "initBox(1)"
    check parsed("init | m.nim | - | push | construct | x").len > 0
    check parsed("init | m.nim | - | init:Box | construct | x").len > 0
    check parsed("init | m.nim | - | init:=f() | construct | x").len > 0
    check parsed("init | m.nim | - | init:Box=f() | raise | x").len == 1
    check parsed("raises | m.nim | - | init:Box=f() | raise | x").len > 0
    check parsed("raises | m.nim | - | push | construct | x").len == 1

  test "the declaration carries the pragma, and its absence is named":
    check initProblem(src, "Box") == ""
    check initProblem(src.replace(" {.requiresInit.}", ""), "Box").len > 0
    check initProblem(src, "Gone").len > 0
    check initProblem(src, "Boxe").len > 0
    check initProblem("# type Box {.requiresInit.} = object\ntype Box = object\n", "Box").len > 0

  test "removing the rule leaves the type and nothing else":
    let back = withoutInit(src, "Box")
    check "type Box* = object" in back and "type Boxes = int" in back
    check "requiresInit" notin back

  test "the mutant builds the default value, and the control is no mutant":
    var mutants: seq[Mutant]
    let lines = mutate(src, @[Row(rule: "init", module: "m.nim", mutation: "construct",
                                  expected: "requires", initType: "Box", initControl: "initBox(1)")],
                       mutants).splitLines
    check mutants.len == 1
    check lines[mutants[0].first - 1] == "  discard Box()"
    check mutants[0].named == "The Box type"
    check lines[^1] == "proc cfMutantInitBoxControl*(): Box = initBox(1)"

  test "no module but the owners' closes a handle":
    # closeHandle stays exported because a generic owner must reach it, and Nim has no
    # visibility narrower than a module: this holds what the compiler cannot.
    for path in walkFiles(repo / "src" / "windd" / "*.nim"):
      if path.extractFilename notin ["win32.nim", "win32own.nim"]:
        check "closeHandle(" notin readFile(path)

  test "an owner copy is allowed once the hook's error is gone, and only then":
    check copyHook in "x\n" & copyHook & "\ny"
    check withoutCopyError("a\n" & copyHook & "\nb") == "a\nproc `=copy`*[K](dst: var Owned[K]; src: Owned[K]) = discard\nb"
    check copierSource.splitLines[copierLine - 1] == "  var b = a"

suite "binding a message to a mutant":
  const file = "plan.nim"
  let m = @[Mutant(id: "cfMutantA", expected: "can raise", first: 10, last: 11)]

  proc run(code: int; outp: string; timedOut = false): ChildRun =
    ChildRun(code: code, outp: outp, timedOut: timedOut)

  test "the expected text on the mutant's line, naming it, holds":
    let r = run(1, "C:\\x\\plan.nim(9, 1) template/generic instantiation from here\r\n" &
                   "C:\\x\\plan.nim(10, 3) Error: (msg: \"cfMutantA\") can raise an unlisted\r\n")
    check rejectionProblems(r, file, m).len == 0

  test "an accepted mutant fails":
    check rejectionProblems(run(0, ""), file, m).len > 0

  test "a timeout fails, whatever the exit code":
    check rejectionProblems(run(0, "", timedOut = true), file, m).len > 0

  test "the expected text on another line fails":
    check rejectionProblems(run(1, "C:\\x\\plan.nim(12, 3) Error: cfMutantA can raise\n"), file, m).len > 0

  test "another message on the mutant's line fails":
    check rejectionProblems(run(1, "C:\\x\\plan.nim(10, 3) Error: cfMutantA undeclared\n"), file, m).len > 0

  test "a mutant bound by the routine it names holds on that name only":
    let named = @[Mutant(id: "cfMutantA", named: "roundUp", expected: "side effects", first: 10, last: 12)]
    check rejectionProblems(run(1, "C:\\x\\plan.nim(11, 6) Error: 'roundUp' can have side effects\n"), file, named).len == 0
    check rejectionProblems(run(1, "C:\\x\\plan.nim(11, 6) Error: 'other' can have side effects\n"), file, named).len > 0

  test "the explanation lines under an error belong to it":
    let g = @[Mutant(id: "cfMutantG", expected: "accesses global state", first: 10, last: 12)]
    let both = "C:\\x\\plan.nim(11, 6) Error: 'cfMutantG' can have side effects\n" &
               "> C:\\x\\plan.nim(12, 3) Hint: 'cfMutantG' accesses global state 'v'\n" &
               ">> C:\\x\\plan.nim(10, 5) Hint: 'v' accessed by 'cfMutantG'\n"
    check rejectionProblems(run(1, both), file, g).len == 0
    check rejectionProblems(run(1, both.splitLines[0] & "\n"), file, g).len > 0

  test "a named follow-on message on the mutant's line is explained, on that line only":
    let f = @[Mutant(id: "cfMutantA", named: "The Box type", expected: "requires", followOn: "has no type",
                     first: 10, last: 10)]
    let first = "C:\\x\\plan.nim(10, 3) Error: The Box type requires the following fields\n"
    check rejectionProblems(run(1, first & "C:\\x\\plan.nim(10, 3) Error: expression '' has no type\n"), file, f).len == 0
    check rejectionProblems(run(1, first & "C:\\x\\plan.nim(11, 3) Error: expression '' has no type\n"), file, f).len > 0
    check rejectionProblems(run(1, first & "C:\\x\\plan.nim(10, 3) Error: undeclared identifier\n"), file, f).len > 0

  test "a message in another file fails":
    check rejectionProblems(run(1, "C:\\x\\admit.nim(10, 3) Error: cfMutantA can raise\n"), file, m).len > 0

  test "a rejection for an unrelated reason as well fails":
    let r = run(1, "C:\\x\\plan.nim(10, 3) Error: cfMutantA can raise\n" &
                   "C:\\x\\plan.nim(3, 1) Error: undeclared identifier\n")
    check rejectionProblems(r, file, m).len > 0

  test "a crash with no message fails":
    check rejectionProblems(run(1, "SIGSEGV"), file, m).len > 0

suite "which rows run":
  let rows = @[Row(rule: "raises", module: "b.nim"), Row(rule: "tags", module: "b.nim"),
               Row(rule: "raises", module: "c.nim"), Row(rule: "tags", module: "c.nim"),
               Row(rule: "raises", module: "d.nim")]

  proc keys(r: seq[Row]): seq[string] =
    for x in r: result.add x.rule & ":" & x.module

  test "a gate run takes one canary per rule":
    check selectRows(rows, false, initHashSet[string]()).keys == @["raises:b.nim", "tags:b.nim"]

  test "and the rows this change added":
    check selectRows(rows, false, ["raises:d.nim", "tags:c.nim"].toHashSet).keys ==
      @["raises:b.nim", "tags:b.nim", "tags:c.nim", "raises:d.nim"]

  test "a full run takes every real row":
    check selectRows(rows, true, initHashSet[string]()).len == 5

suite "the runner":
  test "a child past the deadline is killed and reads as timed out":
    let started = getMonoTime()
    let r = runAll(@[Job(label: "hang", program: findExe("ping"),
                         args: @["-n", "30", "127.0.0.1"])], timeoutMs = 200)
    check r[0].timedOut
    check (getMonoTime() - started).inSeconds < 20

suite "the poison rows":
  const poisonRow = "poison | plan.nim | winddPure | pure | import | impure import in a pure module"

  test "a poison row parses, and a wrong pairing is refused":
    check parsed(poisonRow).len == 0
    check parsed(poisonRow.replace("winddPure", "-")).len == 1
    check parsed(poisonRow.replace("winddPure", "winddPur")).len == 1
    check parsed(poisonRow.replace("| pure |", "| push |")).len == 1
    check parsed(poisonRow.replace("| import |", "| raise |")).len == 1
    check parsed("raises | plan.nim | - | pure | raise | x").len == 1
    check parsed("raises | plan.nim | - | push | import | x").len == 1

  test "a pure module without a poison row, or a poison row without tags or effect, fails":
    let tags = Row(rule: "tags", module: "a.nim")
    let effect = Row(rule: "effect", module: "a.nim")
    let effectB = Row(rule: "effect", module: "b.nim")
    let poison = [Row(rule: "poison", module: "a.nim"), Row(rule: "poison", module: "b.nim")]
    check poisonProblems(@[tags, effect, poison[0]]).len == 0
    check poisonProblems(@[tags, effect, effectB, poison[0], poison[1]]).len == 1   # b has no tags
    check poisonProblems(@[tags, poison[0]]).len == 1                              # a has no effect
    check poisonProblems(@[tags, effect]).len == 1                                 # a has no poison
    check poisonProblems(@[effectB]).len == 1
    check poisonProblems(@[tags, effect, Row(rule: "tags", module: "c.nim"), poison[0]]).len == 1

  test "the windd modules a test imports, over lines and lists":
    check windddImports("import std/os\nimport windd/plan\n") == @["plan"]
    check windddImports("import windd/[a, b,\n  c]\nimport ../support/x\n") == @["a", "b", "c"]
    check windddImports("import vendor/results\nimport windd/cli {.all.}\n") == @["cli"]
    check windddImports("import std/unittest\n").len == 0

  test "a test of poisoned modules only must be listed":
    let pure = ["plan.nim", "errors.nim"].toHashSet
    check unlistedPureTests(@[("t_new.nim", "import windd/[plan, errors]\n")], pure).len == 1
    check unlistedPureTests(@[("t_new.nim", "import windd/[plan, wide]\n")], pure).len == 0
    check unlistedPureTests(@[("t_plan_needs.nim", "import windd/plan\n")], pure).len == 0
    check unlistedPureTests(@[("t_other.nim", "import std/os\n")], pure).len == 0

  test "the poison block comes out whole, and its line is found":
    const guarded = "import a\nwhen defined(winddPure):\n  {.error: \"impure import in a pure module\".}\n\nproc f() = discard\n"
    check poisonLine(guarded) == 3
    check withoutPoison(guarded) == "import a\nproc f() = discard\n"
    check poisonLine(withoutPoison(guarded)) == 0

  test "the import mutants are bound to the carriers, not to the mutated module":
    var mutants: seq[Mutant]
    let mutated = mutate("proc f() =\n  discard\n",
                         @[Row(rule: "poison", module: "m.nim", mutation: "import", expected: poisonText)],
                         mutants)
    check "from win32 import nil" in mutated
    check "from cfPoisonBridge import nil" in mutated
    bindPoison(mutants, ["win32.nim", "wide.nim"], [7, 9])
    check (mutants[0].file, mutants[0].first) == ("win32.nim", 7)
    check (mutants[1].file, mutants[1].first) == ("wide.nim", 9)
    let r = ChildRun(code: 1, outp: "C:\\x\\win32.nim(7, 3) Error: impure import in a pure module\n" &
                                    "C:\\x\\wide.nim(9, 3) Error: impure import in a pure module\n")
    check rejectionProblems(r, "m.nim", mutants).len == 0
    # a poison that never engages leaves the imports accepted
    check rejectionProblems(ChildRun(code: 0, outp: ""), "m.nim", mutants).len > 0
    # one carrier silent: the other mutant has no message
    check rejectionProblems(ChildRun(code: 1, outp: r.outp.splitLines[0] & "\n"), "m.nim", mutants).len > 0

suite "the check policy's lints":
  const allLines = "--boundChecks:on\n--overflowChecks:on\n--rangeChecks:on\n" &
                   "--objChecks:on\n--fieldChecks:on\n--assertions:on\n--exceptions:goto\n"
  const stackOff = "@if release:\n  --stacktrace:off\n@end\n"

  test "every check line outside @if and the stack trace under release holds":
    check cfgProblems("--mm:orc\r\n" & allLines & stackOff).len == 0

  test "a check line inside an @if fails":
    check cfgProblems(allLines.replace("--rangeChecks:on\n", "") &
                      "@if release:\n--rangeChecks:on\n@end\n" & stackOff).len == 2

  test "a missing check line fails, a commented one does not count":
    check cfgProblems(allLines.replace("--assertions:on\n", "") & stackOff).len == 1
    check cfgProblems(allLines.replace("--assertions:on\n", "# --assertions:on\n") & stackOff).len == 1

  test "the exception mode is held: missing, inside an @if or another mode fails":
    check cfgProblems(allLines.replace("--exceptions:goto\n", "") & stackOff).len == 1
    check cfgProblems(allLines.replace("--exceptions:goto\n", "") &
                      "@if release:\n--exceptions:goto\n@end\n" & stackOff).len == 2
    check forbiddenFlagProblems("f", "--exceptions:setjmp").len == 1
    check forbiddenFlagProblems("f", "--exceptions=cpp").len == 1
    check forbiddenFlagProblems("f", "--exceptions:goto").len == 0

  test "the stack trace off outside release, or twice, fails":
    check cfgProblems(allLines & "--stacktrace:off\n").len > 0
    check cfgProblems(allLines & stackOff & stackOff).len > 0

  test "a forbidden flag fails in any spelling, and not in a comment":
    check forbiddenFlagProblems("f", "--panics:on").len == 1
    check forbiddenFlagProblems("f", "  & nim c -d:danger x").len == 1
    check forbiddenFlagProblems("f", "--define=danger").len == 1
    check forbiddenFlagProblems("f", "--CHECKS:OFF").len == 1
    check forbiddenFlagProblems("f", "--overflowChecks:off").len == 1
    check forbiddenFlagProblems("f", "# --panics:on must stay off").len == 0
    check forbiddenFlagProblems("f", "--checks:on\n--panics:off").len == 0

  const container = "function Build([string] $out = $exe, [string] $cache = 'c', [string[]] $extra = @()) {\n" &
                    "  & nim c @buildFlags @extra `\n}\n" &
                    "$buildFlags = @('--hints:off', '-d:release', $versionDef)\n" &
                    "Build\nBuild $seamExe 'C:\\nc\\windd-seam' @('-d:winddNobufSeam')\n"

  test "the release and seam pair through one Build holds":
    check seamBuildProblems(container).len == 0

  test "a seam build with another flag, a third build or no release flag fails":
    check seamBuildProblems(container.replace("@('-d:winddNobufSeam')",
                                              "@('-d:winddNobufSeam', '--opt:none')")).len > 0
    check seamBuildProblems(container & "Build 'x'\n").len > 0
    check seamBuildProblems(container.replace("'-d:release', ", "")).len > 0
    check seamBuildProblems(container.replace("[string[]] $extra = @()", "[string[]] $extra = @('--opt:none')")).len > 0
    check seamBuildProblems(container & "& nim c @buildFlags @extra again\n").len > 0

  test "a check turned off in a module fails, in any spelling, not in a comment":
    # every switch name the lint lists, in each spelling Nim reads as the same
    for n in ["checks", "boundChecks", "overflowChecks", "rangeChecks", "objChecks",
              "fieldChecks", "infChecks", "nanChecks"]:
      for spelled in ["{.push " & n & ": off.}", "{.push " & n & ":off.}", "{.push " & n & "=off.}",
                      "{.push " & n & " = off.}", "{." & n & ": off.}",
                      "{.push " & n.toUpperAscii & ": OFF.}", "{.push " & n.toLowerAscii & ": off.}",
                      "{.push " & n[0 .. 0] & "_" & n[1 .. ^1] & ": off.}",
                      "{.push\n  " & n & ":\n  off.}", "{.push stacktrace: on, " & n & ": off.}"]:
        check checksOffProblems("m.nim", spelled & "\n").len >= 1
        check checksOffProblems("m.nim", "# " & spelled.replace("\n", " ") & "\n").len == 0
      check checksOffProblems("m.nim", "{.push " & n & ": on.}\n").len == 0
    check checksOffProblems("m.nim", "{.push overflowChecks:off, rangeChecks:off.}\n").len >= 2
    check checksOffProblems("m.nim", "{.push stacktrace: off.}\n").len == 0

  test "a Nim config other than the root nim.cfg fails, in any directory":
    check strayConfigProblems(@["nim.cfg", "src/windd.nim", "tests/unit/t_x.nim"]).len == 0
    check strayConfigProblems(@["config.nims"]).len == 1
    check strayConfigProblems(@["src/windd/nim.cfg"]).len == 1
    check strayConfigProblems(@["tests/unit/t_x.nims"]).len == 1
    check strayConfigProblems(@["src/windd.nim.cfg"]).len == 1
    check strayConfigProblems(@["tests/CONFIG.NIMS"]).len == 1

  const unitContainer = container & "$unitFlags = @('--hints:off', $versionDef)\n" &
                        "& nim c @unitFlags \"--nimcache:x\" $t\n" &
                        "$env:WINDD_UNIT_FLAGS = $unitFlags -join ' '\n"

  test "the unit flags are defined without release, exported, and the test compile takes them":
    check unitFlagProblems(unitContainer).len == 0
    check unitFlagProblems(container).len > 0
    check unitFlagProblems(unitContainer.replace("'--hints:off', $versionDef", "'-d:release', $versionDef")).len > 0
    check unitFlagProblems(unitContainer.replace("$env:WINDD_UNIT_FLAGS = $unitFlags", "$env:X = $unitFlags")).len > 0
    check unitFlagProblems(unitContainer.replace("& nim c @unitFlags", "& nim c --hints:off")).len > 0
    check unitFlagProblems(unitContainer & "& nim c @unitFlags again\n").len > 0

# ---- The rules, on the real tree ------------------------------------------------

suite "the check policy holds on the real tree":
  test "nim.cfg: every check line outside @if":
    let problems = cfgProblems(readFile(repo / "nim.cfg"))
    for p in problems: echo p
    check problems.len == 0

  test "the release and seam exes differ only by -d:winddNobufSeam":
    let problems = seamBuildProblems(readFile(repo / "tools" / "container.ps1"))
    for p in problems: echo p
    check problems.len == 0

  test "the flags nim ran with, and nim.cfg, keep the checks on and the release defaults":
    # Evidence from the compiler, not from container.ps1's text: the flags the container
    # exported (WINDD_BUILD_FLAGS, the list Build passes to nim) and nim.cfg are given to a
    # compile of a module that asserts, in a `static` block, the options it was compiled with.
    check buildFlags.len > 0
    check forbiddenFlagProblems("WINDD_BUILD_FLAGS", buildFlags.join("\n")).len == 0
    check forbiddenFlagProblems("WINDD_UNIT_FLAGS", unitFlags.join("\n")).len == 0
    let tree = copyTree("flagCanary")
    writeFile(tree / "src" / "windd" / "cfFlagCanary.nim", """
static:
  doAssert compileOption("overflowChecks") and compileOption("boundChecks") and
    compileOption("rangeChecks") and compileOption("objChecks") and
    compileOption("fieldChecks"), "a runtime check is off"
  doAssert not compileOption("panics"), "--panics:on"
when defined(danger): {.error: "-d:danger".}
when not defined(release): {.error: "not -d:release".}
""")
    let r = runAll(@[checkJob("flag canary", tree, "cfFlagCanary.nim", @[])])
    if r[0].code != 0: echo r[0].outp & r[0].err
    check r[0].code == 0 and not r[0].timedOut

  test "nothing sets -d:danger, --checks:off or --panics:on":
    for name in ["tools/container.ps1", "dev.ps1", "nim.cfg"]:
      let problems = forbiddenFlagProblems(name, readFile(repo / name))
      for p in problems: echo p
      check problems.len == 0

  test "the check lint walks every shipped source: the entry point and the vendored code too":
    let tree = scratchPath("rules", "lintwalk")
    createDir tree / "windd"
    createDir tree / "vendor"
    writeFile(tree / "windd.nim", "{.push boundChecks: off.}\n")
    writeFile(tree / "vendor" / "v.nim", "{.push rangeChecks: off.}\n")
    writeFile(tree / "windd" / "m.nim", "let ok = 1\n")
    check checksOffProblemsUnder(tree).len >= 2

  test "no Nim config but nim.cfg exists in the checkout":
    var files: seq[string]
    var dirs = @[repo]
    while dirs.len > 0:
      for kind, path in walkDir(dirs.pop):
        let rel = path.relativePath(repo).replace('\\', '/')
        if kind == pcDir:
          if rel notin [".git", ".claude", "bin"]: dirs.add path
        else:
          files.add rel
    check "nim.cfg" in files
    let problems = strayConfigProblems(files)
    for p in problems: echo p
    check problems.len == 0

  test "the container exports the unit flags and the test compile takes them":
    let problems = unitFlagProblems(readFile(repo / "tools" / "container.ps1"))
    for p in problems: echo p
    check problems.len == 0
    check unitFlags.len > 0
    check "-d:release" notin unitFlags

  test "no module turns a check off but a named hot kernel":
    let problems = checksOffProblemsUnder(repo / "src")
    for p in problems: echo p
    check problems.len == 0

suite "the rules hold on the real sources":
  test "the build flags came from the container script":
    check buildFlags.len > 0

  test "the workers the sweep bound divides by are the workers the sweep runs on":
    # container.ps1 counts the cores with [Environment]::ProcessorCount and scales
    # the bound by that; the nim checks run on countProcessors(). dev.ps1 rules
    # exports the first count, and a disagreement is a bound for the wrong sweep.
    let announced = getEnv("WINDD_RULES_WORKERS")
    if announced.len > 0:
      check announced == $workerCount()

  let rows = loadRows()
  let full = getEnv("WINDD_RULES_FULL") == "1"
  let chosen = selectRows(rows, full, addedRows())
  let started = getMonoTime()

  test "every source module is classified or exempt":
    let problems = completenessProblems(rows, sourceFiles())
    for p in problems: echo p
    check problems.len == 0

  test "the vendor README speaks for the vendored files and the exempt list":
    var vendored: seq[string]
    for f in walkFiles(repo / "src" / "vendor" / "*.nim"): vendored.add f.extractFilename
    let problems = vendorProblems(@exempt, vendored, readFile(repo / "src" / "vendor" / vendorReadme))
    for p in problems: echo p
    check problems.len == 0

  test "CLAUDE.md names the rules file":
    let problems = claudeMdProblems(readFile(repo / "CLAUDE.md"))
    for p in problems: echo p
    check problems.len == 0

  test "host.yml and tools/certify.ps1 run the full rules sweep":
    let problems = sweepRunnerProblems(readFile(repo / ".github" / "workflows" / "host.yml"),
                                       readFile(repo / "tools" / "certify.ps1"))
    for p in problems: echo p
    check problems.len == 0

  test "the poison rows are the pure modules":
    let problems = poisonProblems(rows) & strictProblems(rows)
    for p in problems: echo p
    check problems.len == 0

  test "the poison carriers hold the guard":
    for c in poisonCarriers:
      let source = readFile(repo / "src" / "windd" / c)
      check poisonLine(source) > 0
      check ("when defined(" & poisonDefine & "):") in source

  test "every test of poisoned modules only is in pureTests, and every one listed exists":
    var tests: seq[(string, string)]
    for f in walkFiles(repo / "tests" / "unit" / "t_*.nim"):
      tests.add (f.extractFilename, readFile(f))
    var pureModules = initHashSet[string]()
    for r in rows:
      if r.rule == "poison": pureModules.incl r.module
    let problems = unlistedPureTests(tests, pureModules)
    for p in problems: echo p
    check problems.len == 0
    for t in pureTests: check fileExists(repo / "tests" / "unit" / t)

  test "every module includes warnings.inc, the pure ones strict.inc, and each include file holds its rows' lines":
    var modules: seq[(string, string)]
    for f in walkFiles(repo / "src" / "windd" / "*.nim"):
      modules.add (f.extractFilename, readFile(f))
    let problems = includeProblems(rows, modules, readFile(repo / "src" / "windd" / warningsInc),
                                   readFile(repo / "src" / "windd" / strictInc))
    for p in problems: echo p
    check problems.len == 0

  test "every real row's lint holds":
    for r in rows:
      let source = readFile(repo / "src" / "windd" / r.module)
      if r.lint == "push":
        let why = pushProblem(source, pushPragma(r.rule))
        if why.len > 0: echo r.module, ": ", why
        check why.len == 0
      elif r.pragma.len > 0:
        let why = incProblem(source, readFile(repo / "src" / "windd" / (if r.rule == "warning": warningsInc else: strictInc)), r)
        if why.len > 0: echo r.module, ": ", why
        check why.len == 0
      elif r.initType.len > 0:
        let why = initProblem(source, r.initType)
        if why.len > 0: echo r.module, ": ", why
        check why.len == 0

  # Every module and defines pair once on the unmutated copy, every chosen module
  # with its mutants, and each chosen row with its own rule gone: one batch, so
  # the concurrency is shared.
  var jobs: seq[Job]
  var expected = initOrderedTable[int, tuple[file: string; mutants: seq[Mutant]]]()
  var mustPass = initHashSet[int]()
  var unitRoots: seq[int]
  var unitRootModules: seq[string]

  let pristine = copyTree("pristine")
  let reached = exeReached(pristine)
  var skippedExe: seq[string]
  var controls = initHashSet[string]()
  for r in rows:
    let key = r.module & " " & r.defines.join(" ")
    if key notin controls:
      controls.incl key
      mustPass.incl jobs.len
      jobs.add checkJob("positive control: " & key, pristine, r.module, r.defines)

  var byModule = initOrderedTable[string, seq[Row]]()
  for r in chosen:
    byModule.mgetOrPut(r.module & " " & r.defines.join(" "), @[]).add r

  for key, group in byModule:
    let module = group[0].module
    let source = readFile(repo / "src" / "windd" / module)
    block mutated:
      let tree = copyTree("mutated")
      var mutants: seq[Mutant]
      writeFile(tree / "src" / "windd" / module, mutate(source, group, mutants))
      if group[0].rule == "poison":
        addBridge(tree)
        let b = poisonBinding(tree)
        bindPoison(mutants, b.carriers, b.lines)
      expected[jobs.len] = (module, mutants)
      jobs.add checkJob("mutants: " & key, tree, module, group[0].defines)
    # The strict analyses and the warnings are errors in the exe and in a unit test as
    # they are in the module's own check: the same mutants, rejected where windd.nim
    # is the root and where a test-like file importing the module is.
    let strictRows = group.filterIt(it.rule in ["warning", "strict"])
    if strictRows.len > 0:
      for root in ["exe", "unit"]:
        if root == "exe" and module notin reached:
          skippedExe.add module
          continue
        let tree = copyTree(root)
        var mutants: seq[Mutant]
        writeFile(tree / "src" / "windd" / module, mutate(source, strictRows, mutants))
        # A unit test is built without -d:release (tools/container.ps1), so its root is
        # checked with the unit flags: the exe's with the release flags.
        var job = checkJob(root & " build: " & key, tree, module, group[0].defines,
                           if root == "exe": buildFlags else: unitFlags)
        if root == "exe":
          job.args[^1] = tree / "src" / "windd.nim"
        else:
          writeFile(tree / "cfUnitRoot.nim", "import windd/" & module.changeFileExt("") & "\n")
          job.args[^1] = tree / "cfUnitRoot.nim"
          unitRoots.add jobs.len
          unitRootModules.add module
        expected[jobs.len] = (module, mutants)
        jobs.add job
    for r in group:
      let tree = copyTree("removed")
      var mutants: seq[Mutant]
      let stripped = case r.rule
        of "poison": source        # the rule lives in the carriers
        of "init": withoutInit(source, r.initType)
        of "warning", "strict": source   # the rule lives in the include file
        else: withoutRule(source, pushPragma(r.rule))
      writeFile(tree / "src" / "windd" / module, mutate(stripped, @[r], mutants))
      if r.rule == "poison":
        addBridge(tree)
        stripPoison(tree)
      if r.pragma.len > 0:
        let inc = tree / "src" / "windd" / (if r.rule == "warning": warningsInc else: strictInc)
        writeFile(inc, withoutIncLines(readFile(inc), r))
      mustPass.incl jobs.len
      jobs.add checkJob("rule " & r.rule & " removed: " & key, tree, module, r.defines)

  # The pure tests under the poison, and one that must be refused: a test that
  # reaches wide proves the define engages on a test, not only on a module.
  let unit = repo / "tests" / "unit"
  proc testJob(name: string): Job =
    Job(label: "poisoned test: " & name, program: nim,
        args: @["check", "--errorMax:0", "-d:" & poisonDefine, "--nimcache:" & scratchPath("rules", "ncp")] &
              unitFlags & @[unit / name])
  for t in pureTests:
    mustPass.incl jobs.len
    jobs.add testJob(t)
  let refusedAt = jobs.len
  jobs.add testJob(poisonedTest)

  # The compiler facts the table leans on, in the batch as well: facts b and o by
  # nim check, fact j by the exe it has to behave as.
  let facts = repo / "tests" / "compilefail"
  for fixture in ["cf_defects_pass_raises.nim", "cf_tags_blind_spots.nim"]:
    mustPass.incl jobs.len
    jobs.add Job(label: "fact: " & fixture, program: nim,
                 args: @["check", "--errorMax:0", "--nimcache:" & scratchPath("rules", "nc")] &
                       buildFlags & @[facts / fixture])
  # The open's injection points (review M12): a test sets a hook field, so the
  # unit build accepts the fixture and the release build, which has no hooks to
  # set, refuses it.
  mustPass.incl jobs.len
  jobs.add Job(label: "fact: cf_release_hooks under the unit flags", program: nim,
               args: @["check", "--errorMax:0", "--nimcache:" & scratchPath("rules", "ncu")] &
                     unitFlags & @[facts / "cf_release_hooks.nim"])
  let releaseHooksAt = jobs.len
  jobs.add Job(label: "cf_release_hooks refused under the release flags", program: nim,
               args: @["check", "--errorMax:0", "--nimcache:" & scratchPath("rules", "nc")] &
                     buildFlags & @[facts / "cf_release_hooks.nim"])
  let defectExe = scratchPath("rules", "cf_defect_through_raises.exe")
  mustPass.incl jobs.len
  jobs.add Job(label: "fact: build cf_defect_through_raises", program: nim,
               args: @["c", "--nimcache:" & scratchPath("rules", "nc"), "-o:" & defectExe] &
                     buildFlags & @[facts / "cf_defect_through_raises.nim"])

  # An owner copy is refused for =copy (by generation, not nim check: see generateJob), on the line that copies, and a copy of
  # the same shape is accepted once the hook's {.error.} is gone. The control in the
  # same module compiles in both, so the module cannot be rejected for its own typo.
  block copier:
    let refused = copyTree("copier")
    writeFile(refused / "src" / "windd" / copierModule, copierSource)
    expected[jobs.len] = (copierModule, @[Mutant(id: "cfOwnedCopy", expected: copyText,
                                                  first: copierLine, last: copierLine)])
    jobs.add generateJob("owner copy refused", refused, copierModule)
    let allowed = copyTree("copierRemoved")
    writeFile(allowed / "src" / "windd" / copierModule, copierSource)
    let owner = allowed / "src" / "windd" / ownerModule
    writeFile(owner, withoutCopyError(readFile(owner)))
    mustPass.incl jobs.len
    jobs.add generateJob("owner copy allowed once =copy is not an error", allowed, copierModule)

  block releaser:
    let refused = copyTree("releaser")
    writeFile(refused / "src" / "windd" / releaserModule, releaserSource % raisingRelease)
    let line = readFile(refused / "src" / "windd" / ownerModule).splitLines.find(releaseCall) + 1
    expected[jobs.len] = (ownerModule, @[Mutant(id: "release", expected: releaseText,
                                                first: line, last: line)])
    jobs.add generateJob("a release that can raise refused", refused, releaserModule)
    let total = copyTree("releaserTotal")
    writeFile(total / "src" / "windd" / releaserModule, releaserSource % totalRelease)
    mustPass.incl jobs.len
    jobs.add generateJob("the same kind with a total release accepted", total, releaserModule)

  # The kinds (RFC-0007 s12b): a find handle to the kind-erased close, and an event to
  # the file read, are each a type mismatch on their own line; with the distinctions
  # removed the module compiles, so the refusal is the kinds and nothing else.
  block kinds:
    let refused = copyTree("kinds")
    writeFile(refused / "src" / "windd" / kindsModule, kindsSource)
    var found: seq[Mutant]
    for i, line in kindsLines:
      found.add Mutant(id: "cfKinds" & $i, named: kindsText, expected: kindsText,
                       followOn: "has no type",
                       first: line, last: line)
    expected[jobs.len] = (kindsModule, found)
    jobs.add checkJob("kind mismatch refused", refused, kindsModule, @[])
    let aliased = copyTree("kindsAliased")
    writeFile(aliased / "src" / "windd" / kindsModule, kindsSource)
    let types = aliased / "src" / "windd" / kindsTypesModule
    var text = readFile(types)
    for d in kindDistinctions:
      doAssert d in text, d
      text = text.replace(d, d.replace("distinct ", ""))
    writeFile(types, text)
    mustPass.incl jobs.len
    jobs.add checkJob("the same module compiles once the kinds are aliases", aliased, kindsModule, @[])

  # The owned half: an event's owner where a file's is wanted, and its view where a
  # file is, are each refused; with the event an alias of the file the same module
  # compiles, so the refusal is that one distinction.
  block ownedKinds:
    let refused = copyTree("ownedKinds")
    writeFile(refused / "src" / "windd" / ownedKindsModule, ownedKindsSource)
    var found: seq[Mutant]
    for i, line in ownedKindsLines:
      found.add Mutant(id: "cfOwnedKinds" & $i, named: kindsText, expected: kindsText,
                       followOn: "has no type",
                       first: line, last: line)
    expected[jobs.len] = (ownedKindsModule, found)
    jobs.add checkJob("an event refused as a file, owner and view", refused, ownedKindsModule, @[])
    let aliased = copyTree("ownedKindsAliased")
    writeFile(aliased / "src" / "windd" / ownedKindsModule, ownedKindsSource)
    let types = aliased / "src" / "windd" / kindsTypesModule
    let typesText = readFile(types)
    doAssert eventDistinction in typesText
    writeFile(types, typesText.replace(eventDistinction, eventAlias))
    let owner = aliased / "src" / "windd" / ownerModule
    var ownerText = readFile(owner)
    for (hook, renamed) in eventOwnerHooks:
      doAssert hook in ownerText, hook
      ownerText = ownerText.replace(hook, renamed)
    writeFile(owner, ownerText)
    mustPass.incl jobs.len
    jobs.add checkJob("the same module compiles once the event is the file", aliased, ownedKindsModule, @[])

  # The data handle (RFC-0003 s9): no file-object wait takes it.
  block dataHandle:
    let refused = copyTree("dataHandle")
    writeFile(refused / "src" / "windd" / dataHandleModule, dataHandleSource)
    var found: seq[Mutant]
    for i, line in dataHandleLines:
      found.add Mutant(id: "cfDataHandle" & $i, named: kindsText, expected: kindsText,
                       followOn: "has no type",
                       first: line, last: line)
    expected[jobs.len] = (dataHandleModule, found)
    jobs.add checkJob("a data handle refused by a file-object wait", refused, dataHandleModule, @[])
    let aliased = copyTree("dataHandleAliased")
    writeFile(aliased / "src" / "windd" / dataHandleModule, dataHandleSource)
    let types = aliased / "src" / "windd" / kindsTypesModule
    let typesText = readFile(types)
    doAssert dataHandleDistinction in typesText
    writeFile(types, typesText.replace(dataHandleDistinction, "DataHandle* = WinFileHandle"))
    mustPass.incl jobs.len
    jobs.add checkJob("the same module compiles once the data handle is the file handle", aliased,
                      dataHandleModule, @[])

  # The open words (RFC-0007 s13a): each wrong-typed line is a type mismatch, and with
  # the types one DWORD the module compiles.
  block openWords:
    let refused = copyTree("openWords")
    writeFile(refused / "src" / "windd" / openWordsModule, openWordsSource)
    var found: seq[Mutant]
    for i, line in openWordsLines:
      found.add Mutant(id: "cfOpenWords" & $i, named: kindsText, expected: kindsText,
                       followOn: "has no type",
                       first: line, last: line)
    expected[jobs.len] = (openWordsModule, found)
    jobs.add checkJob("a flag, access or share word in another's place refused", refused,
                      openWordsModule, @[])
    let aliased = copyTree("openWordsAliased")
    writeFile(aliased / "src" / "windd" / openWordsModule, openWordsSource)
    let types = aliased / "src" / "windd" / kindsTypesModule
    var text = readFile(types)
    for d in openWordDistinctions:
      doAssert d in text, d
      text = text.replace(d, d.replace("distinct ", ""))
    for o in openWordOrs:
      doAssert o in text, o
      text = text.replace(o, "")
    writeFile(types, text)
    mustPass.incl jobs.len
    jobs.add checkJob("the same module compiles once the words are one DWORD", aliased,
                      openWordsModule, @[])

  # The info classes (RFC-0007 s13b): each wrong-class line is a type mismatch.
  block infoClasses:
    let refused = copyTree("infoClasses")
    writeFile(refused / "src" / "windd" / infoClassModule, infoClassSource)
    var found: seq[Mutant]
    for i, line in infoClassLines:
      found.add Mutant(id: "cfInfoClasses" & $i, named: kindsText, expected: kindsText,
                       followOn: "has no type",
                       first: line, last: line)
    expected[jobs.len] = (infoClassModule, found)
    jobs.add checkJob("a class of one info API refused by another's query", refused,
                      infoClassModule, @[])

  # The pairing (RFC-0007 s14c): each wrong line is a type mismatch.
  block ioctlPair:
    let refused = copyTree("ioctlPair")
    writeFile(refused / "src" / "windd" / ioctlPairModule, ioctlPairSource)
    var found: seq[Mutant]
    for i, line in ioctlPairLines:
      found.add Mutant(id: "cfIoctlPair" & $i, named: kindsText, expected: kindsText,
                       followOn: "has no type",
                       first: line, last: line)
    expected[jobs.len] = (ioctlPairModule, found)
    jobs.add checkJob("a control code called with another's input or reply refused", refused,
                      ioctlPairModule, @[])

  # The property query (RFC-0007 w17): each crossed line is a type mismatch.
  block storageProperty:
    let refused = copyTree("storageProperty")
    writeFile(refused / "src" / "windd" / propertyModule, propertySource)
    var found: seq[Mutant]
    for i, line in propertyLines:
      found.add Mutant(id: "cfProperty" & $i, named: kindsText, expected: kindsText,
                       followOn: "has no type",
                       first: line, last: line)
    expected[jobs.len] = (propertyModule, found)
    jobs.add checkJob("a storage property's reply read as another property's refused", refused,
                      propertyModule, @[])

  # An unregistered structure is refused with the message written for it.
  block noClass:
    let refused = copyTree("noClass")
    writeFile(refused / "src" / "windd" / noClassModule, noClassSource)
    var found: seq[Mutant]
    let handleLines = readFile(refused / "src" / "windd" / noClassHandleModule).splitLines
    for i, line in handleLines:
      if noClassText in line and "{.error" in line:
        found.add Mutant(id: "cfNoClass" & $i, named: noClassText, expected: noClassText,
                         file: noClassHandleModule, first: i + 1, last: i + 1)
    doAssert found.len == 3, "one guard in each query"
    expected[jobs.len] = (noClassModule, found)
    jobs.add checkJob("an unregistered info structure refused with its own message", refused,
                      noClassModule, @[])

  # An ExitClass member needs an exitCode arm and an exitDoc row (RFC-0007 s21).
  block exitClass:
    for (name, arm, row) in [("exitClassNoArm", false, true), ("exitClassNoRow", true, false),
                             ("exitClassNeither", false, false)]:
      let made = exitClassTree(name, arm, row)
      var found: seq[Mutant]
      if not arm:
        found.add Mutant(id: name & "Arm", named: exitClassMember, expected: "not all cases are covered",
                         first: made.caseLine, last: made.caseLine)
        # What the compiler says of the arms once the case cannot cover its type.
        for follow in ["has to be used", "Cannot prove that 'result' is initialized"]:
          found.add Mutant(id: name & follow, named: follow, expected: follow,
                           first: made.caseLine, last: made.caseLine + 8)
      if not row:
        found.add Mutant(id: name & "Row", named: exitClassRowNamed, expected: exitClassRowText,
                         first: made.docLine, last: made.docLine)
      expected[jobs.len] = ("errors.nim", found)
      jobs.add checkJob("a class without " & (if not arm and not row: "an arm or a row" elif not arm: "an arm" else: "a row") &
                        " refused", made.tree, "errors.nim", @[])
    let control = exitClassTree("exitClassBoth", true, true)
    mustPass.incl jobs.len
    jobs.add checkJob("a class with an arm and a row compiles", control.tree, "errors.nim", @[])
  # A WhyKind member needs a render arm (RFC-0007 s17b).
  block whyArms:
    let refused = whyTree("whyNoArm", false)
    var found = @[Mutant(id: "whyNoArm", named: whyMember, expected: "not all cases are covered",
                         first: refused.caseLine, last: refused.caseLine)]
    # Each arm's value is then "has to be used": the compiler names the arm's expression,
    # and on a long one the phrase is on a later line than the message the check reads.
    found.add Mutant(id: "whyNoArmValues", named: "expression '", expected: "expression '",
                     first: refused.caseLine, last: refused.caseLine + 60)
    expected[jobs.len] = (whyModule, found)
    jobs.add checkJob("a reason without a render arm refused", refused.tree, whyModule, @[])
    let control = whyTree("whyArm", true)
    mustPass.incl jobs.len
    jobs.add checkJob("a reason with a render arm compiles", control.tree, whyModule, @[])
  # A kind inserted into the unsided span is refused (RFC-0007 review R3-M2). The control
  # puts the same member after the span, with the same branch and arm: it compiles.
  block whySpan:
    let refused = whySpanTree("whySpanInserted", true)
    expected[jobs.len] = (whyModule, @[Mutant(id: "whySpan", named: whySpanText, expected: whySpanText,
                                              first: refused.assertLine, last: refused.assertLine + 1)])
    jobs.add checkJob("a reason inserted into the unsided span refused", refused.tree, whyModule, @[])
    let control = whySpanTree("whySpanAfterSpan", false)
    mustPass.incl jobs.len
    jobs.add checkJob("the same reason after the span compiles", control.tree, whyModule, @[])
  # A position of one space is refused where the other is wanted (RFC-0007 s22c).
  block posSpaces:
    let refused = posEngineTree("posEngineSwapped", false)
    var found: seq[Mutant]
    for line in refused.lines:
      found.add Mutant(id: "posEngine" & $line, named: posText, expected: posText, followOn: "has no type",
                       first: line, last: line)
    expected[jobs.len] = (posEngine, found)
    jobs.add checkJob("a position of the wrong space at an issuer refused",
                      refused.tree, posEngine, @[])
    let control = posEngineTree("posEngineErased", true)
    mustPass.incl jobs.len
    jobs.add checkJob("the same swaps with the tags moved compile",
                      control.tree, posEngine, @[])
    let field = posPlanTree("posPlanSwapped", posFieldSwapped)
    expected[jobs.len] = (posPlan, @[Mutant(id: "posPlanField", named: posText, expected: posText,
                                            first: field.line, last: field.line)])
    jobs.add checkJob("a source position in a target field refused", field.tree, posPlan, @[])
    let erased = posPlanTree("posPlanErased", posFieldErased)
    mustPass.incl jobs.len
    jobs.add checkJob("the same field with the tag erased compiles", erased.tree, posPlan, @[])
  # An endpoint of one end is refused where the other is wanted (RFC-0007 review R2-M2).
  block endSpaces:
    let refused = endEngineTree("endEngineSwapped", false)
    var found: seq[Mutant]
    for line in refused.lines:
      found.add Mutant(id: "endEngine" & $line, named: posText, expected: posText, followOn: "has no type",
                       first: line, last: line)
    expected[jobs.len] = (posEngine, found)
    jobs.add checkJob("an endpoint of the wrong end at an issuer refused", refused.tree, posEngine, @[])
    let control = endEngineTree("endEngineErased", true)
    mustPass.incl jobs.len
    jobs.add checkJob("the same swaps with the issuers' ends moved compile", control.tree, posEngine, @[])
  # An `Ended` is minted only by `asEnd` (RFC-0007 review R3-M1).
  block mintSeam:
    let refused = mintTree("mintClosed", false)
    var found: seq[Mutant]
    for (line, which) in refused.direct:
      let d = mintDirects[which]
      found.add Mutant(id: "mint" & $line, named: d[1], expected: d[2], followOn: d[3],
                       first: line, last: line)
      if which == 0:   # the field constructor is also an expression with no type
        found.add Mutant(id: "mintNoType" & $line, named: "has no type", expected: "has no type",
                         first: line, last: line)
    expected[jobs.len] = (mintModule, found)
    jobs.add checkJob("an Ended made, declared or converted to outside endpoint.nim refused",
                      refused.tree, mintModule, @[])
    let control = mintTree("mintOpen", true)
    mustPass.incl jobs.len
    jobs.add checkJob("the same lines compile once the type is opened", control.tree, mintModule, @[])
  # A transfer cannot be started but through an issuer (RFC-0007 s23): an `Xfer` is
  # not constructible, declarable or nameable outside endpoint.nim.
  block xferSeam:
    let refused = xferTree("xferClosed", false)
    var found: seq[Mutant]
    for (line, which) in refused.direct:
      let d = xferDirects[which]
      found.add Mutant(id: "xfer" & $line, named: d[1], expected: d[2], followOn: d[3],
                       first: line, last: line)
    expected[jobs.len] = (posEngine, found)
    jobs.add checkJob("a transfer started with a number, or an Xfer built, declared or constructed outside endpoint.nim, refused",
                      refused.tree, posEngine, @[])
    let control = xferTree("xferOpen", true)
    mustPass.incl jobs.len
    jobs.add checkJob("the same lines compile once the type is opened", control.tree, posEngine, @[])
  # A member of each operand enum needs a row in its table (RFC-0007 s18a).
  block tables:
    for t in tableEnums:
      let isOperand = t.caseHead.len > 0   # Operand and Switch: the parse takes a `case`
      for (tag, arm, row) in (if isOperand: @[("NoArm", false, true), ("NoRow", true, false),
                                              ("Neither", false, false)]
                              else: @[("NoRow", true, false)]):
        let name = "table" & t.enumName & tag
        let made = tableTree(name, t, arm, row)
        var found: seq[Mutant]
        if isOperand and not arm:
          found.add Mutant(id: name & "Arm", named: t.member, expected: tableArmText,
                           first: made.caseLine, last: made.caseLine)
        if not row:
          found.add Mutant(id: name & "Row", named: t.named, expected: tableRowText,
                           first: made.specLine, last: made.specLine)
        expected[jobs.len] = (tableModule, found)
        jobs.add checkJob("a " & t.enumName & " member without " &
                          (if not arm and not row: "an arm or a row" elif not arm: "an arm" else: "a row") &
                          " refused", made.tree, tableModule, @[])
      let control = tableTree("table" & t.enumName & "Both", t, true, true)
      mustPass.incl jobs.len
      jobs.add checkJob("a " & t.enumName & " member with its row compiles", control.tree,
                        tableModule, @[])
  # The same module with the guards' condition false: still refused, but by the
  # compiler's words (the test below reads the output).
  let unguardedAt = jobs.len
  block unguarded:
    let tree = copyTree("noClassUnguarded")
    writeFile(tree / "src" / "windd" / noClassModule, noClassSource)
    let handle = tree / "src" / "windd" / noClassHandleModule
    let text = readFile(handle)
    doAssert noClassGuard in text
    writeFile(handle, text.replace(noClassGuard, "when false:"))
    jobs.add checkJob("the guard's condition false gives the compiler's message", tree,
                      noClassModule, @[])

  # The scope (RFC-0007 s10): a warning outside src/windd stays a warning. An unused
  # import appended to vendor/results.nim, and one in a test-like root that imports
  # a windd module, are reported and do not fail the check, in the tree whose
  # windd modules turn the same warning into an error.
  let scopeAt = jobs.len
  block scope:
    let tree = copyTree("scope")
    let results = tree / "src" / "vendor" / "results.nim"
    writeFile(results, readFile(results) & "\nimport " & vendorStub & "\n")
    writeFile(tree / "cfScopeRoot.nim", "import windd/" & stubModule & "\nimport windd/nobuf\n" &
                                         "import vendor/results\n")
    var job = checkJob("warnings outside src/windd stay warnings", tree, "nobuf.nim", @[])
    job.args[^1] = tree / "cfScopeRoot.nim"
    jobs.add job

  # The push lines bind in the shipped build (RFC-0007 w2): the exe's own root, through
  # code generation with the release flags, on a tree carrying one fault of each rule
  # kind in errors.nim, each an appended routine that windd.nim calls so that no pruning of the
  # unused can hide it. Each is refused for its rule's own message; the unmutated copy
  # compiles under the same job, and so do the mutants once the pushes are stripped, so a
  # copy broken some other way cannot pass.
  block shipped:
    let exeRoot = proc(label, tree: string): Job =
      result = generateJob(label, tree, "errors.nim")
      result.args[^1] = tree / "src" / "windd.nim"
    let control = copyTree("shippedControl")
    mustPass.incl jobs.len
    jobs.add exeRoot("the shipped build of the unmutated tree compiles", control)

    # Each fault is a routine appended to errors.nim (exported) and called from the exe's
    # own root, windd.nim, so the exe reaches it. The same tree with errors.nim's push
    # stripped must compile, so a mutant refused for another reason cannot pass.
    var shippedMutants: seq[Mutant]
    proc shippedTree(name: string; stripped: bool): string =
      result = copyTree(name)
      let path = result / "src" / "windd" / "errors.nim"
      var text = readFile(path)
      if stripped:
        for pragma in ["raises", "tags", "noSideEffect"]: text = withoutRule(text, pragma)
      var lines = text.splitLines
      shippedMutants.setLen(0)
      appendLines(lines, ["proc cfShippedFuncHelper() {.sideEffect.} = discard",
                          "proc cfShippedFunc*() =", "  cfShippedFuncHelper()"],
                  "cfShippedFunc", shippedMutants, "can have side effects")
      appendLines(lines, ["import std/envvars",
                          "proc cfShippedTagsHelper() {.tags: [ReadEnvEffect].} = discard",
                          "proc cfShippedTags*() =", "  cfShippedTagsHelper()"],
                  "cfShippedTags", shippedMutants, "can have an unlisted effect: ReadEnvEffect")
      appendLines(lines, ["proc cfShippedRaises*() =",
                          "  raise newException(IOError, \"cfShippedRaises\")"],
                  "cfShippedRaises", shippedMutants, "can raise an unlisted exception: ref IOError")
      writeFile(path, lines.join("\n"))
      let root = result / "src" / "windd.nim"
      writeFile(root, readFile(root) & "\ncfShippedFunc()\ncfShippedTags()\ncfShippedRaises()\n")
    let tree = shippedTree("shipped", false)
    expected[jobs.len] = ("errors.nim", shippedMutants)
    jobs.add exeRoot("the shipped build refuses a raise, a tag and a side effect in a pure module", tree)
    mustPass.incl jobs.len
    jobs.add exeRoot("the shipped mutants compile once errors.nim's pushes are stripped",
                     shippedTree("shippedRemoved", true))

  # Said where it is seen: a module the exe root skipped is proven by the unit root alone
  # until windd.nim imports it (RFC-0003 s11), and then the exe job covers it by itself.
  echo "exe strict job skipped (windd.nim does not reach): ",
       (if skippedExe.len == 0: "none" else: skippedExe.join(", "))

  let runs = runAll(jobs)

  test "every unmutated module and fact fixture passes, and every mutant passes once its rule is gone":
    for i in 0 ..< jobs.len:
      if i in mustPass and (runs[i].timedOut or runs[i].code != 0):
        echo jobs[i].label, " failed:\n", runs[i].outp
        fail()

  test "a Defect through raises: [] frames reaches except, with nothing run after it (fact j)":
    let r = runWindd(defectExe, merge = true)
    echo r.outp
    check r.code == 0
    check "FACT-J: HELD" in r.outp

  test "a test that reaches wide is refused by the poison, so the pure tests prove something":
    check runs[refusedAt].code != 0
    check poisonText in runs[refusedAt].outp

  test "the release open has no hook to set: a field of OpenHooks is an undeclared field":
    check runs[releaseHooksAt].code != 0
    check "undeclared field: 'refuseOpen'" in runs[releaseHooksAt].outp

  test "the message for an unregistered info structure is the guard's, and without it the compiler's own":
    check runs[unguardedAt].code != 0
    check not runs[unguardedAt].timedOut
    check noClassText notin runs[unguardedAt].outp
    check "Error: " in runs[unguardedAt].outp

  test "a warning outside src/windd is still a warning (vendor and a test-like root)":
    if runs[scopeAt].code != 0: echo "scope job output:\n", runs[scopeAt].outp
    check runs[scopeAt].code == 0
    check not runs[scopeAt].timedOut
    for (file, stub) in [("results.nim", vendorStub), ("cfScopeRoot.nim", stubModule)]:
      check runs[scopeAt].outp.splitLines.anyIt(it.contains(file) and it.contains("Warning:") and
                                                "'" & stub & "'" in it and "[UnusedImport]" in it)

  test "a module the exe root skipped is still proven through a unit root":
    for m in skippedExe:
      check m notin reached
      check unitRootModules.anyIt(it == m)

  test "a unit root is checked with the unit flags, and the exe's with the release flags":
    check unitFlags.len > 0
    for i in unitRoots:
      for f in unitFlags: check f in jobs[i].args
      check "-d:release" notin jobs[i].args
    check "-d:release" in buildFlags

  test "every mutant is rejected for the expected reason":
    for i, e in expected:
      let problems = rejectionProblems(runs[i], e.file, e.mutants)
      if problems.len > 0:
        echo jobs[i].label, ":\n", problems.join("\n")
        fail()

  echo "rules: ", (if full: "full" else: "gate"), " run, ", chosen.len, " of ", rows.len,
       " rows, ", jobs.len, " nim checks in ", (getMonoTime() - started).inMilliseconds, " ms on ",
       workerCount(), " workers, longest check ", longestCheckMs, " ms"
