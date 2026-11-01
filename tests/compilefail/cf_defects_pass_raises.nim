## Fact b (RFC-0007): `raises: []` ignores Defects. nim check must accept this file:
## a bounds check, an overflow check, a doAssert and a raised Defect all stay legal
## in a `raises: []` module, which is why the shell's handler still has to exist.

{.push raises: [].}

proc indexed(d: seq[int]; i: int): int = d[i]
proc overflowed(i: int): int = i + high(int)
proc asserted() = doAssert false
proc raised() = raise newException(IndexDefect, "a Defect")
