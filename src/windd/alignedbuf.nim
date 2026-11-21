## Page-aligned memory for unbuffered I/O, owned by one value.

include "warnings.inc"

import vendor/results
import errors, win32, win32error

{.push raises: [].}

type
  AlignedBufObj = object
    p: ptr UncheckedArray[byte]
    n: int

  AlignedBuf* = ref AlignedBufObj
    ## A reference so a fallible constructor can return it in a Result; the
    ## pages are released when the last reference goes.

  AllocResult* = Result[AlignedBuf, Cause]
    ## The buffer, or why VirtualAlloc failed: a Win32 code (8 and 1455 are the
    ## usual ones on a commit-limited machine) with the system's text.

  BufAlloc* = proc (size: int): AllocResult {.closure, raises: [], gcsafe.}
    ## The allocation seam: the engine takes one so a test can make an
    ## allocation fail where a real machine would have to be exhausted.

proc `=destroy`(b: AlignedBufObj) =
  if b.p != nil:
    discard virtualFree(b.p, 0, MEM_RELEASE)

proc newAlignedBuf*(size: int): AllocResult =
  ## Zeroed, page-aligned memory. Failure is a value, never a raise: sizes
  ## come from the user's `bs=` and can exceed what the machine can commit.
  let p = virtualAlloc(nil, csize_t(size), MEM_COMMIT or MEM_RESERVE, PAGE_READWRITE)
  if p == nil:
    # lastCause reads the code before it formats the text, and nothing runs
    # between the failed call and it.
    return AllocResult.err(lastCause())
  AllocResult.ok(AlignedBuf(p: cast[ptr UncheckedArray[byte]](p), n: size))

proc len*(b: AlignedBuf): int = b.n

proc data*(b: AlignedBuf): ptr UncheckedArray[byte] = b.p

proc carve*(b: AlignedBuf; at, len, unit: int): ptr UncheckedArray[byte] =
  ## The part of the one allocation that starts `at` bytes in and is `len` long:
  ## a slot or a stage. There is no further allocation; the offset must sit on
  ## a multiple of `unit` (the sector size an unbuffered transfer needs) and the
  ## part inside the allocation, or it is a Defect.
  doAssert unit > 0 and at >= 0 and at mod unit == 0, "a carve off the sector grid"
  doAssert len >= 0 and at + len <= b.n, "a carve past the end of the arena"
  cast[ptr UncheckedArray[byte]](cast[int](b.p) + at)
