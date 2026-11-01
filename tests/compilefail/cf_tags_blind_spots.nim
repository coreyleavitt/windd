## Fact o (RFC-0007): what `tags: []` and `func` do not see. nim check must accept
## this file: an importc with no tags pragma carries no effect, a func may call it
## (the compiler exempts importc from noSideEffect), and echo carries no tag. So a
## mutation proving `tags` uses a tagged stdlib proc, and the wall around win32 in a
## pure module is the poison import, not these pragmas.

{.push raises: [], tags: [].}

proc tickCount(): uint32 {.importc: "GetTickCount", stdcall, dynlib: "kernel32".}
proc callsImportc(): uint32 = tickCount()
func funcCallsImportc(): uint32 = tickCount()
proc callsEcho() = echo "untagged"
