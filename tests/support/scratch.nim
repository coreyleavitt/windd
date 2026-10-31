## Scratch directories that do not outlive the test process, however a test
## ends. `scratchDir` makes an empty directory and registers it; the exit
## procedure removes every registered tree, junctions and symbolic links
## included: a link is removed itself (RemoveDirectoryW / DeleteFileW), never
## followed, so a test that left a junction to somewhere else cannot make the
## cleanup delete what it points at.

import std/[exitprocs, os]

const
  attrDirectory = 0x10'u32
  attrReparse = 0x400'u32

proc getFileAttributesW(name: pointer): uint32 {.importc: "GetFileAttributesW", stdcall, dynlib: "kernel32".}
proc removeDirectoryW(name: pointer): int32 {.importc: "RemoveDirectoryW", stdcall, dynlib: "kernel32".}
proc deleteFileW(name: pointer): int32 {.importc: "DeleteFileW", stdcall, dynlib: "kernel32".}

proc wide(s: string): seq[uint16] =
  for c in s: result.add uint16(ord(c))        # scratch names are ASCII
  result.add 0

proc removeTree*(path: string) =
  ## Remove `path` and everything under it; never raises.
  var w = wide(path)
  let a = getFileAttributesW(addr w[0])
  if a == 0xFFFFFFFF'u32: return
  if (a and attrReparse) != 0:
    if (a and attrDirectory) != 0: discard removeDirectoryW(addr w[0])
    else: discard deleteFileW(addr w[0])
    return
  if (a and attrDirectory) == 0:
    try: removeFile(path) except OSError: discard
    return
  try:
    for _, child in walkDir(path): removeTree(child)
  except OSError: discard
  discard removeDirectoryW(addr w[0])

var made: seq[string]
var hooked = false

proc cleanupAll() {.noconv.} =
  for i in countdown(made.high, 0): removeTree(made[i])

proc scratchDir*(root, name: string): string =
  ## `<temp>/<root>/<name>`, emptied first and removed at exit.
  let dir = getTempDir() / root / name
  removeTree(dir)
  createDir(dir)
  if not hooked:
    hooked = true
    addExitProc(cleanupAll)
  made.add dir
  made.add getTempDir() / root       # the root, once its children are gone
  dir

proc track*(path: string): string =
  ## Register a file or directory a test is about to make; removed at exit
  ## (links not followed). Returns `path`.
  if not hooked:
    hooked = true
    addExitProc(cleanupAll)
  made.add path
  path
