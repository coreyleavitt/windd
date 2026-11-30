## The ambient facts of a run, by value: the trace path, the progress interval
## and the invocation text the advice quotes. A pure leaf: the parent's read of
## the environment and of the raw command line is cli.nim's; the child builds
## the same object from the wire.

include "warnings.inc"
include "strict.inc"

import std/options
import relaunchwire

{.push raises: [], tags: [], noSideEffect.}

type
  Ambient* = object
    tracePath*: string          ## empty: no trace
    invocation*: string         ## the command line as the advice repeats it
    progressInterval*: Option[uint32]

const
  imageName* = "windd.exe"      ## what the child's invocation names: it has no
                                ## typed program token, and never the hidden header

func newAmbient*(tracePath, invocation: string;
                 progressInterval: Option[uint32]): Ambient =
  Ambient(tracePath: tracePath, invocation: invocation,
          progressInterval: progressInterval)

func ambientOf*(r: Relaunch; tail: string): Ambient =
  ## The child's: the trace path and interval from the wire; the invocation the
  ## image name and the user's tail, which is the raw text after the header.
  newAmbient(r.tracePath,
             if tail.len == 0: imageName else: imageName & " " & tail,
             r.progressInterval)
