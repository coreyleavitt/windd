## A pure layer's "no" as data: why it refused, and render, the one place a
## reason becomes the words the user reads. A leaf: it imports only errors (for
## Role and the line an open failure prints) and wincodes, and reaches nothing
## of the OS.

include "warnings.inc"
include "strict.inc"

import std/[options, strutils]
import errors, wincodes

{.push raises: [], tags: [].}

type
  Feature* = enum
    ## What windd does not (yet) do, named once. Each has a row in `featureInfo`, and
    ## the words that name it come from there wherever it is refused.
    fStdin          ## reading standard input
    fStdout         ## writing standard output
    fDeviceTarget   ## a disk or volume as the target
    fPipe           ## a pipe or character device as an endpoint

  WhyKind* = enum
    wSourceIdentityUnverifiable ## the source's identity cannot be read, so the same-file check cannot run
    wTargetIdentityUnverifiable ## the target's identity cannot be read, so the same-file check cannot run
    wCannotRead           ## the source lacks the read capability
    wCannotWrite          ## the target lacks the write capability
    wNoTargetRead         ## keeping the target's bytes needs a read the target lacks
    wTransferTooSmall     ## the endpoints' maximum transfer cannot carry one sector
    wNoLength             ## a source with no length and no count
    wSameFile             ## source and target are one file, without conv=notrunc
    wOverlap              ## one file, and a forward copy would overwrite unread bytes
    wNulSource            ## nul is not something to read
    wSourceDirectory      ## the source is a directory
    wTargetDirectory      ## the target is a directory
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

  Why* = object
    ## A variant where a reason carries data: the spelling the user gave, or
    ## the spelling and the code GetFullPathNameW answered.
    case kind*: WhyKind
    of wNulSource, wSourceDirectory, wTargetDirectory,
       wBadDisk, wBadVolume, wDriveRelative, wTargetChanged, wIdentityUnreadable,
       wReopenUnpinned, wDanglingLink, wStreamOnLink:
      spelling*: string
    of wInvalidPath:
      badPath*: string
      code*: Win32Code
    of wFeature:
      feature*: Feature
      operand*: string    ## the spelling the user gave, empty for `-`
    of wSourceIdentityUnverifiable, wTargetIdentityUnverifiable, wCannotRead,
       wCannotWrite, wNoTargetRead, wTransferTooSmall, wNoLength, wSameFile,
       wOverlap:
      discard

  Refusal* = object
    ## `role` is set when the refusal is about one side, so the caller can
    ## append the spelling the user gave for it (the pure layers never see
    ## spellings).
    why*: Why
    role*: Option[Role]

const featureInfo*: array[Feature, tuple[rfc, topic, what, help: string]] = [
  fStdin: (rfc: "RFC-0006", topic: "streams and images", what: "reading standard input",
           help: "standard input as the source"),
  fStdout: (rfc: "RFC-0006", topic: "streams and images", what: "writing standard output",
            help: "standard output as the target"),
  fDeviceTarget: (rfc: "RFC-0002", topic: "safe device writes",
                  what: "device targets are not supported",
                  help: "a disk or volume as the target"),
  fPipe: (rfc: "RFC-0006", topic: "streams",
          what: "pipes and character devices are not supported",
          help: "a pipe or character device as an endpoint")]
  ## The one table of what is not supported yet: the RFC that owns it, the topic that
  ## RFC names, the words that open its refusal, and a line for help. The usage errors
  ## for a missing if= or of= read it too (`missingOperand`); they are not Whys.

func missingOperand*(f: Feature; operand: string): string =
  ## The usage text for an if= or of= left out, which would have meant `f`.
  "missing " & operand & "= (" & featureInfo[f].what & " is planned: " &
    featureInfo[f].rfc & ", " & featureInfo[f].topic & ")"

func refusal*(why: Why): Refusal =
  ## A refusal whose reason names its own spelling, so it names no side.
  Refusal(why: why)

func aboutSide*(why: WhyKind; role: Role): Refusal =
  ## A payload-less refusal about one side.
  Refusal(why: Why(kind: why), role: some(role))

func emptyTargetNote*(target: string): string =
  "; the empty target " & target & " was created"

func openingTarget(spelling, why: string): string =
  ## The line an open failure of the target prints, for a reason of windd's own.
  $WinddError(op: opOpen, role: rDst, endpoint: spelling, cause: ownCause(why))

func spellingOf(why: Why): string =
  ## The spelling a reason carries. strictCaseObjects accepts a variant-field read in
  ## the first arm of a `case` only, so each payload is read once, here, in the first
  ## arm of its own `case`, and `render` takes it as a value.
  case why.kind
  of wNulSource, wSourceDirectory, wTargetDirectory,
     wBadDisk, wBadVolume, wDriveRelative, wTargetChanged, wIdentityUnreadable,
     wReopenUnpinned, wDanglingLink, wStreamOnLink:
    why.spelling
  of wInvalidPath, wFeature, wSourceIdentityUnverifiable, wTargetIdentityUnverifiable,
     wCannotRead, wCannotWrite, wNoTargetRead, wTransferTooSmall, wNoLength, wSameFile,
     wOverlap:
    ""

func featureWords(why: Why): string =
  ## A feature's refusal. `-` names both standard streams, so the stream features
  ## share one and the refusal cannot say which side it was typed for.
  case why.kind
  of wFeature:
    let info = featureInfo[why.feature]
    case why.feature
    of fStdin, fStdout:
      "'-' (standard streams) is not supported yet (planned: " & info.rfc & ", streams)"
    of fDeviceTarget, fPipe:
      info.what & " (planned: " & info.rfc & ", " & info.topic & "): " & why.operand
  else: ""

func invalidPathWords(why: Why): string =
  case why.kind
  of wInvalidPath:
    why.badPath & ": not a valid path (error " & $why.code & ")"
  else: ""

func render*(rf: Refusal; src = ""; dst = ""; targetCreated = false): string =
  ## The refusal in words, naming the operand it is about. The plan runs after
  ## the open, so a target the open created is there, empty, and the message
  ## says so (the file is reported, not deleted).
  let name = spellingOf(rf.why)
  result = case rf.why.kind
    of wSourceIdentityUnverifiable:
      "the source's identity could not be established, so the same-file check cannot run"
    of wTargetIdentityUnverifiable:
      "the target's identity could not be established, so the same-file check cannot run"
    of wCannotRead: "the source does not support reading"
    of wCannotWrite: "the target does not support writing"
    of wNoTargetRead:
      "the target does not support reading, which keeping its existing bytes needs"
    of wTransferTooSmall:
      "the endpoints' maximum transfer is too small for the sector size"
    of wNoLength: "the source has no length, so a count is required"
    of wSameFile:
      "source and target are the same file (copying a file onto itself needs conv=notrunc)"
    of wOverlap:
      "source and target are the same file and their ranges overlap with the target " &
        "ahead of the source: a forward copy would overwrite bytes it has not read yet"
    of wNulSource: "nul is not a source: " & name
    of wSourceDirectory: "source is a directory: " & name
    of wTargetDirectory: "target is a directory: " & name
    of wFeature: featureWords(rf.why)
    of wBadDisk: "bad disk number in '" & name & "' (expected disk:N, e.g. disk:0)"
    of wBadVolume: "bad volume in '" & name & "' (expected vol:X, vol:X: or vol:{GUID})"
    of wDriveRelative:
      "'" & name & "' is a drive-relative path on Windows, not the volume; " &
        "use vol:" & name[0].toUpperAscii & " for the volume"
    of wInvalidPath: invalidPathWords(rf.why)
    of wTargetChanged: "target changed while opening: " & name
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
  if rf.role.isSome:
    result.add ": " & (if rf.role.get == rSrc: src else: dst)
  if targetCreated: result.add emptyTargetNote(dst)
