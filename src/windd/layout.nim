## Field access by name over a declared object, for the kernel's fixed-header
## descriptors (RFC-0007 B5). A descriptor buffer is untrusted device data and
## is not aligned, so a field is never reached through a cast: `present` asks
## whether the field's bytes lie inside the limit, and `read` copies them out
## into a local of the field's own type. The minimum length of a parser is then
## the end of the last field it reads, taken from the struct and not from a
## hand-written constant. BOOLEAN and bitfield members are declared as `byte`
## and read as bytes.

include "warnings.inc"
include "strict.inc"

{.push raises: [], tags: [], noSideEffect.}

func fits(limit, off, size: int): bool =
  ## Whether [off, off + size) lies inside [0, limit). Written as differences
  ## so no sum can overflow, whatever a driver reported.
  off >= 0 and size >= 0 and off <= limit and size <= limit - off

func readAt[F](b: openArray[byte]; off: int): F =
  ## The caller proved the field present against a limit it derived from the
  ## bytes returned; the buffer itself is checked again here, so a limit that
  ## was ever wider than the buffer stops at a Defect, never a read past it.
  doAssert fits(b.len, off, sizeof(F)), "layout: field read outside the buffer"
  result = default(F)
  copyMem(addr result, unsafeAddr b[off], sizeof(F))

template present*(limit: int; T: typedesc; f: untyped): bool =
  ## Whether field `f` of object type `T` lies wholly inside `limit` bytes.
  fits(limit, offsetOf(T, f), sizeof(default(T).f))

template read*(b: openArray[byte]; T: typedesc; f: untyped): auto =
  ## The value of field `f` of `T` in `b`. Only after `present` held.
  readAt[typeof(default(T).f)](b, offsetOf(T, f))
