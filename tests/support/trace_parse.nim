## The one reader of a WINDD_TRACE line, for tests. A line is an event word then
## space-separated `key=value` words; the reader returns them as a record in
## order. The format has no quoting: a value ends at the next whitespace, so a
## value holding a space (an `endpoint=` spelling with one) reads as the value up
## to the space and a bare word after it. A value may hold `=`: the key ends at
## the first one. Test-only: src never reads a trace.

import std/strutils

type TraceRecord* = object
  event*: string                      ## the first word: probe, open, xfer, flush, fault
  pairs*: seq[(string, string)]       ## the later words in order; a word with no `=` is a key with value ""

proc parseTraceLine*(line: string): TraceRecord =
  var first = true
  for word in line.splitWhitespace:
    if first:
      result.event = word
      first = false
    else:
      let eq = word.find('=')
      if eq < 0: result.pairs.add (word, "")
      else: result.pairs.add (word[0 ..< eq], word[eq + 1 .. ^1])

proc keys*(r: TraceRecord): seq[string] =
  for (k, _) in r.pairs: result.add k

proc get*(r: TraceRecord; key: string): string =
  ## The first value of `key`; "" when the key is absent.
  for (k, v) in r.pairs:
    if k == key: return v

proc has*(r: TraceRecord; key: string): bool =
  for (k, _) in r.pairs:
    if k == key: return true
