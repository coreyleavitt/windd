## A pure layer's "no" as data: why it refused, and render, the one place a
## reason becomes the words the user reads. A leaf: it imports only errors (for
## Role) and reaches nothing of the OS.

include "warnings.inc"
include "strict.inc"

import std/options
import errors

{.push raises: [], tags: [].}

type
  WhyKind* = enum
    wText                 ## transitional: a reason still held as its finished words
    wIdentityUnverifiable ## a side's identity cannot be read, so the same-file check cannot run
    wCannotRead           ## the source lacks the read capability
    wCannotWrite          ## the target lacks the write capability
    wNoTargetRead         ## keeping the target's bytes needs a read the target lacks
    wTransferTooSmall     ## the endpoints' maximum transfer cannot carry one sector
    wNoLength             ## a source with no length and no count
    wSameFile             ## source and target are one file, without conv=notrunc
    wOverlap              ## one file, and a forward copy would overwrite unread bytes

  Why* = object
    ## A variant only where a reason carries data: `wText` carries its words.
    case kind*: WhyKind
    of wText: msg*: string
    of wIdentityUnverifiable, wCannotRead, wCannotWrite, wNoTargetRead,
       wTransferTooSmall, wNoLength, wSameFile, wOverlap: discard

  Refusal* = object
    ## `role` is set when the refusal is about one side, so the caller can
    ## append the spelling the user gave for it (the pure layers never see
    ## spellings).
    why*: Why
    role*: Option[Role]

func textRefusal*(msg: string): Refusal =
  ## A refusal whose words are already written.
  Refusal(why: Why(kind: wText, msg: msg))

func aboutSide*(why: WhyKind; role: Role): Refusal =
  ## A payload-less refusal about one side.
  Refusal(why: Why(kind: why), role: some(role))

func emptyTargetNote*(target: string): string =
  "; the empty target " & target & " was created"

func render*(rf: Refusal; src = ""; dst = ""; targetCreated = false): string =
  ## The refusal in words, naming the operand it is about. The plan runs after
  ## the open, so a target the open created is there, empty, and the message
  ## says so (the file is reported, not deleted).
  result = case rf.why.kind
    of wText: rf.why.msg
    of wIdentityUnverifiable:
      "the " & (if rf.role.get(rSrc) == rSrc: "source" else: "target") &
        "'s identity could not be established, so the same-file check cannot run"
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
  if rf.role.isSome:
    result.add ": " & (if rf.role.get == rSrc: src else: dst)
  if targetCreated: result.add emptyTargetNote(dst)
