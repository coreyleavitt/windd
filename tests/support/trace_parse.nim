## The one reader of a WINDD_TRACE line, for tests. A line is an event word then
## space-separated `key=value` words; the reader returns them as a record in
## order. A value that holds whitespace or a double quote is written in double
## quotes with inner quotes doubled (trace.nim `traceValue`, RFC-0001 Trace), so
## whitespace splits words only outside quotes and the quotes are stripped. A
## value may hold `=`: the key ends at the first one. Test-only: src never reads
## a trace.

type TraceRecord* = object
  event*: string                      ## the first word: probe, open, xfer, flush, fault, system
  pairs*: seq[(string, string)]       ## the later words in order; a word with no `=` is a key with value ""

proc words(line: string): seq[string] =
  ## The words of `line`, split at whitespace outside double quotes, with a
  ## quoted run unquoted (`""` inside it is one quote).
  var cur = ""
  var open = false          # a word has started (an empty quoted value is a word)
  var quoted = false
  var i = 0
  while i < line.len:
    let c = line[i]
    if quoted:
      if c == '"':
        if i + 1 < line.len and line[i + 1] == '"':
          cur.add '"'
          inc i
        else:
          quoted = false
      else: cur.add c
    elif c == '"':
      quoted = true
      open = true
    elif c in {' ', '\t', '\n', '\r', '\v', '\f'}:
      if open:
        result.add cur
        cur = ""
        open = false
    else:
      cur.add c
      open = true
    inc i
  if open: result.add cur

proc parseTraceLine*(line: string): TraceRecord =
  var first = true
  for word in line.words:
    if first:
      result.event = word
      first = false
    else:
      var eq = -1
      for j, c in word:
        if c == '=':
          eq = j
          break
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
