## Scratch directories that do not outlive the test process, however a test
## ends. `scratchDir` makes an empty directory and registers it; the exit
## procedure removes every registered tree, junctions and symbolic links
## included: a link is removed itself (RemoveDirectoryW / DeleteFileW), never
## followed, so a test that left a junction to somewhere else cannot make the
## cleanup delete what it points at.
##
## The registry is plain shared memory, not a Nim global: Nim has already
## destroyed its globals when exit procedures run, and a string or seq read
## there faults.

import std/[exitprocs, os, strutils]
import windd/wide

const
  attrDirectory = 0x10'u32
  attrReparse = 0x400'u32

proc getFileAttributesW(name: pointer): uint32 {.importc: "GetFileAttributesW", stdcall, dynlib: "kernel32".}
proc removeDirectoryW(name: pointer): int32 {.importc: "RemoveDirectoryW", stdcall, dynlib: "kernel32".}
proc deleteFileW(name: pointer): int32 {.importc: "DeleteFileW", stdcall, dynlib: "kernel32".}

proc wide(s: string): seq[uint16] =
  ## A real UTF-8 to UTF-16 conversion: a temp path with a non-ASCII character
  ## (a user name, say) must name the same directory the narrow calls do, or
  ## the tree is never removed.
  toWide(s)

proc comparable(p: string): string =
  ## Separators unified, `.` and `..` resolved, no trailing separator, ASCII
  ## case folded: enough to tell whether two spellings name one directory.
  var s = normalizedPath(p.replace('/', '\\')).replace('/', '\\')
  while s.len > 3 and s.endsWith('\\'): s.setLen(s.len - 1)
  s.toLowerAscii

proc scratchRefusal*(path, tempRoot: string): string =
  ## Why `path` may not be registered for removal at exit, or "" when it may:
  ## an empty path, the temp root itself (removing it would delete every
  ## other process's temp files), or anything outside the temp root.
  if path.len == 0: return "empty path"
  let p = comparable(path)
  let r = comparable(tempRoot)
  if p == r: return "the temp root itself"
  if not p.startsWith(r.strip(leading = false, chars = {'\\'}) & "\\"):
    return "outside the temp root"
  ""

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

type Entry = object
  path: cstring               # shared memory, owned by the registry
  next: ptr Entry

var head: ptr Entry           # newest first: children are removed before parents
var hooked = false

proc cleanupAll() {.noconv.} =
  var e = head
  while e != nil:
    removeTree($e.path)
    e = e.next

proc register(path: string) =
  let why = scratchRefusal(path, getTempDir())
  if why.len > 0:
    raise newException(ValueError, "scratch: refusing to register '" & path & "' for removal: " & why)
  if not hooked:
    hooked = true
    addExitProc(cleanupAll)
  let e = cast[ptr Entry](allocShared0(sizeof(Entry)))
  e.path = cast[cstring](allocShared0(path.len + 1))
  if path.len > 0: copyMem(e.path, unsafeAddr path[0], path.len)
  e.next = head
  head = e

proc scratchDir*(root, name: string): string =
  ## `<temp>/<root>/<name>`, emptied first and removed at exit. An empty
  ## `root` or `name` would name the temp root (or `<temp>/<root>`) itself: refused
  ## before anything is emptied.
  if root.len == 0 or name.len == 0:
    raise newException(ValueError, "scratch: scratchDir needs a non-empty root and name")
  let dir = getTempDir() / root / name
  let why = scratchRefusal(dir, getTempDir())
  if why.len > 0:
    raise newException(ValueError, "scratch: refusing '" & dir & "': " & why)
  removeTree(dir)
  createDir(dir)
  register(getTempDir() / root)       # the root, once its children are gone
  register(dir)
  dir

proc track*(path: string): string =
  ## Register a file or directory a test is about to make; removed at exit
  ## (links not followed). Returns `path`.
  register(path)
  path

var counter = 0

proc scratchPath*(tag, name: string): string =
  ## A fresh, registered path under the temp root, unique to this process and
  ## call; `tag` names the test file's slice so stray files are attributable.
  inc counter
  track(getTempDir() / ("windd_" & tag & "_" & $getCurrentProcessId() & "_" & $counter & "_" & name))
