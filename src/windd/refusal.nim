## A pure layer's "no" as data: why it refused, and render, the one place a
## reason becomes the words the user reads. Near a leaf: it imports errors (for
## Role, Cause and the line an open failure prints) and sysfacts (for the
## SystemRole a guard verdict names), and reaches nothing of the OS.

include "warnings.inc"
include "strict.inc"

import std/strutils
import errors, printable, sysfacts
export printable  # `$` on Unread.item must resolve wherever the record is seen

{.push raises: [], tags: [], noSideEffect.}

type
  PlannedRfc* = enum
    ## The RFCs that will take what windd refuses today, spelled as a refusal names
    ## them. `plannedTopic` is the one place each says what it is about.
    rfc0005 = "RFC-0005"
    rfc0006 = "RFC-0006"

  Feature* = enum
    ## What windd does not (yet) do, named once. Each has a row in `featureInfo`, and
    ## the words that name it come from there wherever it is refused.
    fStdin          ## reading standard input
    fStdout         ## writing standard output
    fPipe           ## a pipe or character device as an endpoint

  WhyKind* = enum
    wSourceIdentityUnverifiable ## the source's identity cannot be read, so the same-file check cannot run
    wTargetIdentityUnverifiable ## the target's identity cannot be read, so the same-file check cannot run
    wCannotRead           ## the source lacks the read capability
    wCannotWrite          ## the target lacks the write capability
    wNoTargetRead         ## keeping the target's bytes needs a read the target lacks
    wTransferTooSmall     ## the endpoints' maximum transfer cannot carry one sector
    wTargetTooSmall       ## the target cannot grow and is shorter than the write (carries both sizes)
    wNoLength             ## a source with no length and no count
    wSameFile             ## source and target are one file, without conv=notrunc
    wOverlap              ## one file, and a forward copy would overwrite unread bytes
    wNulSource            ## nul is not something to read
    wSourceDirectory      ## the source is a directory
    wTargetDirectory      ## the target is a directory
    wDeviceExists         ## conv=excl on a disk or volume: a device exists and cannot be created
    wFeature              ## a capability windd does not (yet) have, named by Feature
    wBadDisk              ## a disk: spelling with no valid number
    wBadVolume            ## a vol: spelling that names no volume
    wDriveRelative        ## `X:` alone is a drive-relative path, not the volume
    wInvalidPath          ## GetFullPathNameW refused the spelling
    wTargetChanged        ## the target is not what the probe saw
    wIdentityUnreadable   ## the probed file's identity cannot be read, so it cannot be held to it
    wReopenUnpinned       ## the identity of the file this run opened was never read, so a buffered reopen cannot be held to it
    wDanglingLink         ## the leaf is a link to nothing, and windd does not create through a link
    wStreamOnLink         ## a new stream of a link, which windd does not create
    wGuard                ## the guard refused the disk: the verdict says why (never gkOk)
    wSourceOnTarget       ## a handle of this run lives on the target, so the lock could not take the disk
    wNoTerminal           ## a device write needs the user to type the token, and there is no console to type at
    wNotConfirmed         ## the typed answer was empty or was not the token
    wVolumesChanged       ## the disk's volume set, enumerated again once the locks were held, is not the set that was confirmed and locked

  What* = enum
    ## The handles of a run that live somewhere and would defeat a lock of the
    ## target's volumes, in the order the source check reports them.
    whSource = "the source"
    whTrace = "the trace file"
    whCwd = "the current directory"
    whImage = "windd.exe's own image"

  GuardKind* = enum
    ## What the guard says of a disk, in priority order: the verdict is the first
    ## member that fires (guard.verdict), so the order here is the RFC-0002 s2a row's.
    ## Each member's word (`guardWord`) is both the refusal's words and the GUARD
    ## column's. The first five are one per `SystemRole`, in its order.
    gkSystem    ## the disk hosts the system volume
    gkBoot      ## the disk hosts the boot (firmware system) partition
    gkPagefile  ## the disk hosts a pagefile
    gkDump      ## the disk hosts the dedicated dump file
    gkHost      ## the disk hosts the volume holding the booted VHD
    gkUnread    ## a fact that decides the disk was not read
    gkPool      ## a Storage Spaces pool member or an LDM dynamic disk
    gkSpanned   ## a volume of the disk has extents on another disk
    gkReadOnly  ## the disk is marked read-only
    gkOffline   ## the disk is offline
    gkFixed     ## not removable media, USB or SD, and --allow-fixed was not given
    gkOk        ## cleared; never a refusal

  UnreadKind* = enum
    ukDisk      ## the disk's own descriptor, attributes or partition table
    ukVolume    ## a volume of the disk, or any volume that maps to no disk, was not read
    ukFact      ## a system fact, which refuses every disk it could be about
    ukPlace     ## where one of the run's handles lives

  Unread* = object
    ## What was not read, as data.
    case kind*: UnreadKind
    of ukFact: role*: SystemRole
    of ukPlace: what*: What
    of ukDisk, ukVolume:
      item*: Printable
        ## What was not read and why (the disk's problem or the first missing fact;
        ## a volume's spelling and problem); "" when not known. Printable: the type
        ## holds that its system text is sanitised.

  GuardVerdict* = object
    ## The one value the GUARD column and the refusal both read.
    case kind*: GuardKind
    of gkSystem .. gkHost: hosts*: set[SystemRole]   ## every role the disk hosts; kind is the first
    of gkUnread: unread*: Unread
    of gkReadOnly: protectedMedium*: bool   ## the medium is write-protected; the disk attribute is not set
    of gkPool, gkSpanned, gkOffline, gkFixed, gkOk: discard

  Why* = object
    ## A reason as data, with no operand's spelling in it: the spelling the user
    ## gave for a side belongs to the `Refusal`'s role, and `render` takes it
    ## from there. What a variant carries is evidence: the feature refused, and
    ## the code GetFullPathNameW answered.
    case kind*: WhyKind
    of wInvalidPath:
      cause*: Cause
    of wFeature:
      feature*: Feature
    of wGuard:
      guard*: GuardVerdict
    of wTargetTooSmall:
      have*, need*: int64   ## the target's length; what the write needs of it, rounded up to the unit
    of wSourceOnTarget:
      what*: What
    of wNulSource, wSourceDirectory, wTargetDirectory, wDeviceExists,
       wBadDisk, wBadVolume, wDriveRelative, wTargetChanged, wIdentityUnreadable,
       wReopenUnpinned, wDanglingLink, wStreamOnLink,
       wSourceIdentityUnverifiable, wTargetIdentityUnverifiable, wCannotRead,
       wCannotWrite, wNoTargetRead, wTransferTooSmall, wNoLength, wSameFile,
       wNoTerminal, wNotConfirmed, wVolumesChanged,
       wOverlap:
      discard

  UnsidedKind* = range[wTransferTooSmall .. wOverlap]
    ## The reasons about no one side: the two ends' geometry, a missing length, the
    ## one file. Only these can be a refusal with no role (`refusal`); every other
    ## kind names an operand, so it is made with the side it is about.

  Refusal* {.requiresInit.} = object
    ## A reason and, for a refusal about one side, which side: `render` takes the
    ## spelling the user gave for it from the caller (the pure layers never see
    ## spellings). The fields are private: a refusal is made by `refusal` (about
    ## no side, of a kind that names no operand) or `aboutSide`, so a kind that
    ## names an operand always has the role that names it. `requiresInit` refuses a
    ## defaulted one, which would have no kind of its own to render.
    why: Why
    case sided: bool
    of true: role: Role
    of false: discard

  Spellings* = array[Role, string]
    ## What the user typed for each end, the one thing `render` needs besides the
    ## refusal.

const unsidedKinds* = {wTransferTooSmall, wTargetTooSmall, wNoLength, wSameFile, wOverlap}
  ## The unsided reasons, named: `UnsidedKind` is the span between two of them, so
  ## a kind inserted into the enum between them would be in the span without being
  ## named here, and the assert below refuses it.

when {UnsidedKind.low .. UnsidedKind.high} != unsidedKinds:
  {.error: "WhyKind has a member between wTransferTooSmall and wOverlap that is not unsided".}

const guardWord*: array[GuardKind, string] = [
  gkSystem: "system", gkBoot: "boot", gkPagefile: "pagefile", gkDump: "dump", gkHost: "host",
  gkUnread: "unread", gkPool: "pool", gkSpanned: "spanned", gkReadOnly: "read-only",
  gkOffline: "offline", gkFixed: "fixed", gkOk: "ok"]
  ## The one table of guard words: the refusal quotes it and `windd list`'s GUARD
  ## column prints it, so the two cannot drift.

const plannedTopic*: array[PlannedRfc, string] = [
  rfc0005: "rescue reads",
  rfc0006: "streams and images"]
  ## What each planned RFC is about: read by every refusal that names one, whether
  ## a feature's or a flag spelling's (operands).

const featureInfo*: array[Feature, tuple[rfc: PlannedRfc, what: string]] = [
  fStdin: (rfc: rfc0006, what: "reading standard input"),
  fStdout: (rfc: rfc0006, what: "writing standard output"),
  fPipe: (rfc: rfc0006, what: "pipes and character devices are not supported")]
  ## The one table of what is not supported yet: the RFC that owns it and the words
  ## that open its refusal. The usage errors for a missing
  ## if= or of= read it too (`missingOperand`); they are not Whys. Help's `-`, volume
  ## and pipe lines read it through their Feature; the conv flag lines keep their
  ## literals, which t_operands holds to `plannedSpellings`, and it holds the rest of
  ## the prose to these rows.

func missingOperand*(f: Feature; operand: string): string =
  ## The usage text for an if= or of= left out, which would have meant `f`.
  "missing " & operand & "= (" & featureInfo[f].what & " is planned: " &
    $featureInfo[f].rfc & ", " & plannedTopic[featureInfo[f].rfc] & ")"

func refusal*(kind: static UnsidedKind): Refusal =
  ## A refusal about no one side. A kind that carries evidence has its own
  ## constructor (`targetTooSmall`).
  when kind == wTargetTooSmall:
    {.error: "wTargetTooSmall carries both sizes: use targetTooSmall".}
  Refusal(why: Why(kind: kind), sided: false)

func targetTooSmall*(have, need: int64): Refusal =
  ## The target cannot grow and holds `have` bytes, and the write needs `need`
  ## of them (the end of the write rounded up to the unit). About no one side.
  Refusal(why: Why(kind: wTargetTooSmall, have: have, need: need), sided: false)

func aboutSide*(why: Why; role: Role): Refusal =
  ## A refusal about one side, which `render` names by the spelling given for it.
  ## A kind about no side is made by `refusal`, so here it is a Defect.
  doAssert why.kind notin unsidedKinds, "an unsided reason was given a side"
  case why.kind
  of wGuard: doAssert why.guard.kind != gkOk, "a cleared disk is not a refusal"
  else: discard
  Refusal(why: why, sided: true, role: role)

func spelled*(src, dst: string): Spellings =
  ## The spellings of a run's two operands, for `render`.
  [rSrc: src, rDst: dst]

func emptyTargetNote*(target: string): string =
  "; the empty target " & target & " was created"

func openingTarget(spelling, why: string): string =
  ## The line an open failure of the target prints, for a reason of windd's own.
  $WinddError(op: opOpen, role: rDst, endpoint: spelling, cause: ownCause(why))

func named(words, name: string): string =
  ## Words that end with the operand they are about.
  words & ": " & name

func featureWords(why: Why; name: string): string =
  ## A feature's refusal. `-` names both standard streams, so the stream features
  ## share one words, with no operand after them; the others end with it.
  case why.kind
  of wFeature:
    let info = featureInfo[why.feature]
    case why.feature
    of fStdin, fStdout:
      "'-' (standard streams) is not supported yet (planned: " & $info.rfc & ", " &
        plannedTopic[info.rfc] & ")"
    of fPipe:
      named(info.what & " (planned: " & $info.rfc & ", " & plannedTopic[info.rfc] & ")",
            name)
  else: ""

func invalidPathWords(why: Why; name: string): string =
  case why.kind
  of wInvalidPath:
    name & ": not a valid path: " & $why.cause
  else: ""

func rolesWords(hosts: set[SystemRole]): string =
  ## "the system, pagefile and host volumes" / "the boot volume", in role order.
  var names: seq[string] = @[]
  for r in SystemRole:
    if r in hosts: names.add $r
  if names.len == 0: return "no volume"
  if names.len == 1: return "the " & names[0] & " volume"
  "the " & names[0 .. ^2].join(", ") & " and " & names[^1] & " volumes"

func itemWords(item: Printable): string =
  ## " (item)"; "" when there is none.
  if item.len == 0: "" else: " (" & $item & ")"

func unreadWords(u: Unread): string =
  ## What was not read and what that leaves unknown.
  case u.kind
  of ukDisk, ukVolume:
    if u.kind == ukDisk:
      "the disk's descriptor, attributes or partition table could not be read" &
        itemWords(u.item) & ", so what it is and what it hosts are not known"
    else:
      "a volume could not be read" & itemWords(u.item) &
        ", so the volumes the write must lock are not known"
  of ukFact:
    case u.role
    of srSystem: "the system volume could not be found, so no disk can be cleared"
    of srBoot: "the boot partition could not be found, so no disk can be cleared"
    of srPagefile: "the pagefile list could not be read, so no disk can be cleared"
    of srDump: "the dedicated dump file's volume could not be read, so no disk can be cleared"
    of srHost: "the booted VHD's host volume could not be read, so no disk can be cleared"
  of ukPlace:
    "where " & $u.what & " lives could not be read, so it is not known to be off the target"

func guardWords(why: Why; name: string): string =
  ## The guard's refusal: the word the GUARD column prints, then the reason, then
  ## the target; a remedy where one exists.
  case why.kind
  of wGuard:
    let v = why.guard
    let head = "refused (" & guardWord[v.kind] & "): "
    case v.kind
    of gkSystem .. gkHost:
      named(head & "the disk hosts " & rolesWords(v.hosts) & ", which windd never writes", name)
    of gkUnread: named(head & unreadWords(v.unread), name)
    of gkPool:
      named(head & "the disk is a Storage Spaces pool member or an LDM dynamic disk, whose " &
            "volumes live outside its own partitions (--allow-fixed does not override this)",
            name)
    of gkSpanned:
      named(head & "a volume of the disk has extents on another disk, which a write to " &
            "this one would corrupt", name)
    of gkReadOnly:
      if v.protectedMedium:
        named(head & "the medium is write-protected (a hardware switch, or a disk attached " &
              "read-only; remove the protection and rescan)", name)
      else:
        named(head & "the disk is marked read-only (clear it with Set-Disk -IsReadOnly $false, " &
              "or diskpart: attributes disk clear readonly)", name)
    of gkOffline:
      named(head & "the disk is offline (bring it online with Set-Disk -IsOffline $false, " &
            "or diskpart: online disk)", name)
    of gkFixed:
      named(head & "the disk is not removable media, USB or SD; pass --allow-fixed to write it",
            name)
    of gkOk: ""
  else: ""

func sourceOnTargetWords(why: Why; name: string): string =
  ## Which handle of the run is on the target. The refusal is about the target,
  ## so the operand it ends with is the target's.
  case why.kind
  of wSourceOnTarget:
    named("refused: " & $why.what & " is on the target disk, which the lock needs free",
          name)
  else: ""

func `$`*(rf: Refusal): string {.error: "a refusal names its operand: render(rf, spellings)".}
  ## The generic object `$` would print the fields; a refusal has words only with the
  ## operands' spellings.

func render*(rf: Refusal; spellings: Spellings; targetCreated = false): string =
  ## The refusal in words, naming the operand it is about: the spelling that
  ## `spellings` gives for the side the refusal names, the one place a refusal
  ## gets a spelling. Each kind states its words once, with the operand where it
  ## belongs. The plan runs after the open, so a target the open created is
  ## there, empty, and the message says so (the file is reported, not deleted).
  let name = case rf.sided
             of true: spellings[rf.role]
             of false: ""
  result = case rf.why.kind
    of wSourceIdentityUnverifiable:
      named("the source's identity could not be established, so the same-file check cannot run",
            name)
    of wTargetIdentityUnverifiable:
      named("the target's identity could not be established, so the same-file check cannot run",
            name)
    of wCannotRead: named("the source does not support reading", name)
    of wCannotWrite: named("the target does not support writing", name)
    of wNoTargetRead:
      named("the target does not support reading, which keeping its existing bytes needs",
            name)
    of wTransferTooSmall:
      "the endpoints' maximum transfer is too small for the sector size"
    of wTargetTooSmall:
      "the write needs " & $rf.why.need & " bytes of the target but it holds " & $rf.why.have
    of wNoLength: "the source has no length, so a count is required"
    of wSameFile:
      "source and target are the same file (copying a file onto itself needs conv=notrunc)"
    of wOverlap:
      "source and target are the same file and their ranges overlap with the target " &
        "ahead of the source: a forward copy would overwrite bytes it has not read yet"
    of wNulSource: named("nul is not a source", name)
    of wSourceDirectory: named("source is a directory", name)
    of wTargetDirectory: named("target is a directory", name)
    of wDeviceExists: named("conv=excl: the target exists (a device cannot be created)", name)
    of wFeature: featureWords(rf.why, name)
    of wBadDisk: "bad disk number in '" & name & "' (expected disk:N, e.g. disk:0)"
    of wBadVolume: "bad volume in '" & name & "' (expected vol:X, vol:X: or vol:{GUID})"
    of wDriveRelative:
      "'" & name & "' is a drive-relative path on Windows, not the volume; " &
        "use vol:" & name.substr(0, 0).toUpperAscii & " for the volume"
    of wInvalidPath: invalidPathWords(rf.why, name)
    of wTargetChanged: named("target changed while opening", name) & "; nothing was written"
    of wIdentityUnreadable:
      openingTarget(name, "the probe could not read the file's identity, " &
                          "so it cannot be checked to be the file the probe saw")
    of wReopenUnpinned:
      openingTarget(name, "the file's identity could not be read, so " &
                          "it cannot be checked on the buffered reopen")
    of wDanglingLink:
      openingTarget(name, "the target is a symbolic link or junction whose target " &
                          "does not exist; windd does not create a file through a link")
    of wStreamOnLink:
      openingTarget(name, "the target names a new stream of a symbolic link or " &
                          "junction; windd does not create a stream on a link")
    of wGuard: guardWords(rf.why, name)
    of wSourceOnTarget: sourceOnTargetWords(rf.why, name)
    of wNoTerminal:
      named("refused: confirming a write needs a console to type at (pass --yes to write without asking)",
            name)
    of wNotConfirmed:
      named("not confirmed: the answer was not the token shown, so nothing was written", name)
    of wVolumesChanged:
      named("refused: the disk's volumes are not the ones confirmed (the set changed before " &
            "the lock was held), so nothing was written", name)
  if targetCreated: result.add emptyTargetNote(spellings[rDst])
