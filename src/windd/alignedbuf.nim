## Page-aligned memory for unbuffered I/O, owned by one value.

import win32

type
  AlignedBuf* = object
    p: ptr UncheckedArray[byte]
    n: int

proc `=destroy`(b: AlignedBuf) =
  if b.p != nil:
    discard virtualFree(b.p, 0, MEM_RELEASE)

proc `=copy`(dst: var AlignedBuf; src: AlignedBuf) {.error.}

proc newAlignedBuf*(size: int): AlignedBuf =
  let p = virtualAlloc(nil, csize_t(size), MEM_COMMIT or MEM_RESERVE, PAGE_READWRITE)
  if p == nil:
    raise newException(OutOfMemDefect, "VirtualAlloc failed")
  AlignedBuf(p: cast[ptr UncheckedArray[byte]](p), n: size)

proc len*(b: AlignedBuf): int = b.n

proc data*(b: AlignedBuf): ptr UncheckedArray[byte] = b.p
