# Win32 declarations. Every importc in windd lives here.

type
  DWORD* = uint32

const
  MEM_COMMIT* = 0x1000'u32
  MEM_RESERVE* = 0x2000'u32
  MEM_RELEASE* = 0x8000'u32
  PAGE_READWRITE* = 0x04'u32

proc virtualAlloc*(address: pointer; size: csize_t; allocType, protect: DWORD): pointer
  {.importc: "VirtualAlloc", stdcall.}

proc virtualFree*(address: pointer; size: csize_t; freeType: DWORD): int32
  {.importc: "VirtualFree", stdcall.}
