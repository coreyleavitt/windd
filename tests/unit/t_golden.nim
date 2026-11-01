## The goldens (RFC-0007 s0a): the text every renderer produced before the
## hardening slices began, one file per vector in tests/golden. A slice that
## claims a text byte-identical is held to these files; one that changes a text
## on purpose regenerates the file (tests/support/golden_regen.nim) and says so.
## Reading only, except the vectors tests/support/golden_vectors.nim names as
## coming from a child process or a real open.

import std/[os, sets, unittest]
import ../support/golden_vectors

childMain()

suite "golden texts":
  let all = vectors()

  test "every vector is unique":
    var seen = initHashSet[string]()
    for v in all:
      check v.name notin seen
      seen.incl v.name

  test "every file in tests/golden is a vector":
    var names = initHashSet[string]()
    for v in all: names.incl v.name & ".txt"
    for f in walkFiles(goldenDir() / "*.txt"):
      check extractFilename(f) in names

  for v in all:
    test v.name:
      let path = goldenDir() / v.name & ".txt"
      check fileExists(path)
      if fileExists(path):
        let want = readFile(path)
        # A text can be tens of kilobytes: do not echo it on a mismatch.
        let same = v.text == want
        check same
