## s1 gate: the built exe embeds a VERSIONINFO and exactly one manifest, and
## links the CRT statically. Everything is read back from the exe itself.

import std/[os, strutils, unittest]
import windd/version

let exe = getEnv("WINDD_EXE")

type
  Handle = pointer
  EnumNameProc = proc (module: Handle, kind, name: pointer,
                       param: int): int32 {.stdcall.}

  FixedFileInfo {.pure.} = object
    signature, strucVersion: uint32
    fileVersionMS, fileVersionLS: uint32
    productVersionMS, productVersionLS: uint32
    fileFlagsMask, fileFlags, fileOS, fileType, fileSubtype: uint32
    fileDateMS, fileDateLS: uint32

const
  LOAD_LIBRARY_AS_DATAFILE = 0x2'u32
  LOAD_LIBRARY_AS_IMAGE_RESOURCE = 0x20'u32
  RT_MANIFEST = 24

proc getFileVersionInfoSize(path: WideCString, handle: ptr uint32): uint32
  {.importc: "GetFileVersionInfoSizeW", stdcall, dynlib: "version.dll".}
proc getFileVersionInfo(path: WideCString, handle, len: uint32,
                        data: pointer): int32
  {.importc: "GetFileVersionInfoW", stdcall, dynlib: "version.dll".}
proc verQueryValue(block0: pointer, subBlock: WideCString,
                   buf: ptr pointer, len: ptr uint32): int32
  {.importc: "VerQueryValueW", stdcall, dynlib: "version.dll".}

proc loadLibraryEx(path: WideCString, file: Handle, flags: uint32): Handle
  {.importc: "LoadLibraryExW", stdcall, dynlib: "kernel32.dll".}
proc freeLibrary(module: Handle): int32
  {.importc: "FreeLibrary", stdcall, dynlib: "kernel32.dll".}
proc enumResourceNames(module: Handle, kind: pointer, cb: EnumNameProc,
                       param: int): int32
  {.importc: "EnumResourceNamesW", stdcall, dynlib: "kernel32.dll".}
proc findResource(module: Handle, name, kind: pointer): Handle
  {.importc: "FindResourceW", stdcall, dynlib: "kernel32.dll".}
proc loadResource(module, res: Handle): Handle
  {.importc: "LoadResource", stdcall, dynlib: "kernel32.dll".}
proc lockResource(res: Handle): pointer
  {.importc: "LockResource", stdcall, dynlib: "kernel32.dll".}
proc sizeofResource(module, res: Handle): uint32
  {.importc: "SizeofResource", stdcall, dynlib: "kernel32.dll".}

proc versionString(block0: pointer, name: string): string =
  var p: pointer
  var n: uint32
  let q = newWideCString("\\StringFileInfo\\040904b0\\" & name)
  if verQueryValue(block0, q, addr p, addr n) == 0 or n == 0: return ""
  $cast[WideCString](p)

proc versionQuad(numeric: string): array[4, int] =
  # "1.2.3-4-gabc" -> [1, 2, 3, 4]
  let parts = numeric.split('-')
  let dots = parts[0].split('.')
  for i in 0 ..< 3: result[i] = parseInt(dots[i])
  result[3] = if parts.len > 1: min(parseInt(parts[1]), 65535) else: 0

var manifestCount = 0
proc countManifest(module: Handle, kind, name: pointer,
                   param: int): int32 {.stdcall.} =
  inc manifestCount
  1

proc manifestText(): string =
  let m = loadLibraryEx(newWideCString(exe), nil,
                        LOAD_LIBRARY_AS_DATAFILE or LOAD_LIBRARY_AS_IMAGE_RESOURCE)
  doAssert m != nil, "LoadLibraryExW failed"
  defer: discard freeLibrary(m)
  manifestCount = 0
  discard enumResourceNames(m, cast[pointer](RT_MANIFEST), countManifest, 0)
  let res = findResource(m, cast[pointer](1), cast[pointer](RT_MANIFEST))
  if res == nil: return ""
  let size = int(sizeofResource(m, res))
  let data = lockResource(loadResource(m, res))
  result = newString(size)
  if size > 0: copyMem(addr result[0], data, size)

# Minimal PE reader: imported DLL names from the import directory.
proc u16(s: string, o: int): int = int(cast[uint8](s[o])) or (int(cast[uint8](s[o+1])) shl 8)
proc u32(s: string, o: int): int = u16(s, o) or (u16(s, o+2) shl 16)

proc cstringAt(s: string, o: int): string =
  var i = o
  while i < s.len and s[i] != '\0': inc i
  s[o ..< i]

proc importedDlls(path: string): seq[string] =
  let b = readFile(path)
  doAssert b.len > 0x40 and b[0] == 'M' and b[1] == 'Z', "not a PE file"
  let pe = u32(b, 0x3c)
  doAssert b[pe ..< pe + 4] == "PE\0\0", "bad PE signature"
  let nSections = u16(b, pe + 6)
  let optSize = u16(b, pe + 20)
  let opt = pe + 24
  doAssert u16(b, opt) == 0x20b, "not PE32+"
  let importRva = u32(b, opt + 112 + 8)
  if importRva == 0: return
  let sections = opt + optSize
  proc rvaToOffset(rva: int): int =
    for i in 0 ..< nSections:
      let s = sections + i * 40
      let va = u32(b, s + 12)
      let raw = max(u32(b, s + 8), u32(b, s + 16))
      if rva >= va and rva < va + raw: return rva - va + u32(b, s + 20)
    raise newException(ValueError, "RVA not in any section: " & $rva)
  var d = rvaToOffset(importRva)
  while u32(b, d + 12) != 0:
    result.add cstringAt(b, rvaToOffset(u32(b, d + 12)))
    d += 20

suite "windd.exe resources":
  test "WINDD_EXE names a built exe":
    check exe.len > 0
    check fileExists(exe)

  test "VERSIONINFO strings and fixed info match winddVersion":
    var dummy: uint32
    let size = getFileVersionInfoSize(newWideCString(exe), addr dummy)
    require size > 0
    var data = newString(int(size))
    require getFileVersionInfo(newWideCString(exe), 0, size, addr data[0]) != 0
    check versionString(addr data[0], "ProductVersion") == winddVersion
    check versionString(addr data[0], "FileVersion") == winddVersion
    check versionString(addr data[0], "ProductName") == "windd"
    var p: pointer
    var n: uint32
    require verQueryValue(addr data[0], newWideCString("\\"), addr p, addr n) != 0
    let fi = cast[ptr FixedFileInfo](p)[]
    let q = versionQuad(winddVersion)
    check [int(fi.fileVersionMS shr 16), int(fi.fileVersionMS and 0xffff),
           int(fi.fileVersionLS shr 16), int(fi.fileVersionLS and 0xffff)] == q
    check [int(fi.productVersionMS shr 16), int(fi.productVersionMS and 0xffff),
          int(fi.productVersionLS shr 16), int(fi.productVersionLS and 0xffff)] == q

  test "exactly one manifest, with the required settings":
    let text = manifestText()
    check manifestCount == 1
    check "asInvoker" in text
    check "UTF-8" in text
    let i = text.find("longPathAware")
    check i >= 0
    check ">true<" in text[max(i, 0) .. ^1]

  test "the CRT is linked statically":
    let dlls = importedDlls(exe)
    check dlls.len > 0
    var lower: seq[string]
    for d in dlls: lower.add d.toLowerAscii
    check "kernel32.dll" in lower
    for d in lower:
      check not d.startsWith("vcruntime")
      check not d.startsWith("msvcp")
      check not d.startsWith("api-ms-win-crt-")
