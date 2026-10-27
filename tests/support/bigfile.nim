## A large file that costs no disk and no write time: marked sparse, then
## extended with SetEndOfFile. Reads of the extension return zeros at memory
## speed, so a copy of it runs for as long as its size demands without the test
## paying for the bytes. Used to make a copy outlast whatever the test needs to
## observe or do (an interrupt, a progress interval) by construction.

import std/[os, osproc, strutils]

{.push stdcall, dynlib: "kernel32".}
proc CreateFileW(name: pointer; access, share: uint32; sa: pointer; disp, flags: uint32;
                 tmpl: pointer): pointer {.importc.}
proc CloseHandle(h: pointer): int32 {.importc.}
proc SetFilePointerEx(h: pointer; dist: int64; newPos: ptr int64; whence: uint32): int32 {.importc.}
proc SetEndOfFile(h: pointer): int32 {.importc.}
proc GetLastError(): uint32 {.importc.}
{.pop.}

proc extendSparse*(path: string; size: int64) =
  ## Make `path` (which must exist) sparse and `size` bytes long. Whatever it
  ## held before `size` stays; the rest reads as zeros. Raises, failing the
  ## calling test, when the volume cannot do it: the precondition of the tests
  ## that use it, not a reason to skip them.
  let (o, rc) = execCmdEx("fsutil sparse setflag \"" & path & "\"")
  if rc != 0:
    raise newException(CatchableError, "fsutil sparse setflag " & path & " exited " &
                       $rc & ": " & o.strip)
  var w = newSeq[uint16]()
  for c in path: w.add uint16(ord(c))          # scratch names are ASCII
  w.add 0
  const
    genericWrite = 0x40000000'u32
    shareAll = 7'u32
    openExisting = 3'u32
    normal = 0x80'u32
  let h = CreateFileW(addr w[0], genericWrite, shareAll, nil, openExisting, normal, nil)
  if h == cast[pointer](-1):
    raise newException(CatchableError, "open " & path & " failed, error " & $GetLastError())
  defer: discard CloseHandle(h)
  var pos: int64
  if SetFilePointerEx(h, size, addr pos, 0) == 0 or SetEndOfFile(h) == 0:
    raise newException(CatchableError, "extending " & path & " to " & $size &
                       " bytes failed, error " & $GetLastError())
