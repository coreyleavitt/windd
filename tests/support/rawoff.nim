## The tests' way to a FileOff from a bare number. windd itself has none: the
## engine's only way is an issuer, from a position. A test that calls `start`
## directly is the one caller with no position to give, so this reaches past the
## private field, here and nowhere in src/windd (t_compile_rules holds that).

import std/importutils
import windd/endpoint

privateAccess(FileOff)

func rawOff*(n: int64): FileOff {.inline.} = FileOff(bytes: n)
