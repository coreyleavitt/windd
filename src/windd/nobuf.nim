## When a refusal of unbuffered I/O means "this filesystem cannot do it".
## Pure: no handles, no I/O.

import endpoint

type
  OpenPhase* = enum
    phOpen       ## CreateFileW with FILE_FLAG_NO_BUFFERING
    phProbe      ## establishing the unbuffered path after a successful open: the
                 ## unit query and the one-unit aligned probe
    phTransfer   ## any read or write of the copy itself

const
  errorNotSupported* = 50'u32          # ERROR_NOT_SUPPORTED
  errorInvalidParameter* = 87'u32      # ERROR_INVALID_PARAMETER

proc fallsBack*(code: uint32; phase: OpenPhase): bool =
  ## Only a refusal at open or at the probe, and only with the two codes
  ## filesystems use for it. A transfer failure is also what a wrong alignment
  ## looks like, so it is never absorbed: it stays a copy error (exit 3).
  phase in {phOpen, phProbe} and (code == errorInvalidParameter or code == errorNotSupported)

proc directRefusal*(role: Role; reason: string): string =
  ## The open failure for a refusal that would have fallen back, when the
  ## operand for that role (iflag=direct / oflag=direct) forbids the fallback.
  "the filesystem refused unbuffered I/O, which " &
    (if role == rSrc: "iflag=direct" else: "oflag=direct") & " requires" &
    (if reason.len > 0: ": " & reason else: "")

proc bufferedNotice*(role: Role; spelling, reason: string): string =
  ## The line printed before the summary for each endpoint opened buffered.
  "windd: " & (if role == rSrc: "source " else: "target ") & spelling &
    " was opened buffered (the filesystem refused unbuffered I/O: " & reason & ")"

proc bufferedNotice*(i: OpenInfo): string =
  ## The notice for an endpoint, from what it says of itself: its line and
  ## newline when it was opened buffered, else nothing. A decorator forwards
  ## the description it decorates, so the notice survives the decoration.
  if i.buffered: bufferedNotice(i.role, i.endpoint, i.bufferedWhy) & "\n"
  else: ""
