## A large file that costs no disk and no write time: marked sparse, then
## extended with SetEndOfFile. Reads of the extension return zeros at memory
## speed, so a copy of it runs for as long as its size demands without the test
## paying for the bytes. Used to make a copy outlast whatever the test needs to
## observe or do (an interrupt, a progress interval) by construction.
##
## Everything here is a direct Win32 call on one handle: fixture setup starts
## no child process.

import windd/win32

const FSCTL_SET_SPARSE* = ctlCode(dtFileSystem, 0x31, imBuffered, caAny)

{.push stdcall, dynlib: "kernel32".}
proc SetFilePointerEx(h: WinFileHandle; dist: int64; newPos: ptr int64; whence: uint32): int32 {.importc.}
proc SetEndOfFile(h: WinFileHandle): int32 {.importc.}
proc GetLastError(): uint32 {.importc.}
{.pop.}

proc extendSparse*(path: string; size: int64) =
  ## Make `path` (which must exist) sparse and `size` bytes long. Whatever it
  ## held before `size` stays; the rest reads as zeros. Raises, failing the
  ## calling test, when the volume cannot do it: the precondition of the tests
  ## that use it, not a reason to skip them.
  var w = newSeq[uint16]()
  for c in path: w.add uint16(ord(c))          # scratch names are ASCII
  w.add 0
  let h = createFile(addr w[0], GENERIC_WRITE,
                     FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE,
                     OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL)
  if pointer(h) == cast[pointer](-1):
    raise newException(CatchableError, "open " & path & " failed, error " & $GetLastError())
  defer: discard closeHandle(h)
  var returned: DWORD
  if deviceIoControl(h, FSCTL_SET_SPARSE, nil, 0, nil, 0, addr returned, nil) == 0:
    raise newException(CatchableError, "FSCTL_SET_SPARSE on " & path &
                       " failed, error " & $GetLastError())
  var pos: int64
  if SetFilePointerEx(h, size, addr pos, 0) == 0 or SetEndOfFile(h) == 0:
    raise newException(CatchableError, "extending " & path & " to " & $size &
                       " bytes failed, error " & $GetLastError())
