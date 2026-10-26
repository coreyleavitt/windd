# Win32 declarations. Every importc in windd lives here.

type
  DWORD* = uint32
  Handle* = pointer

  Overlapped* {.pure.} = object
    internal*, internalHigh*: uint
    offset*, offsetHigh*: uint32
    hEvent*: Handle

  IoStatusBlock* = object
    status*: pointer
    information*: uint

  FileStorageInfo* = object
    logicalBytesPerSector*: uint32
    physicalBytesPerSectorForAtomicity*: uint32
    physicalBytesPerSectorForPerformance*: uint32
    fileSystemEffectivePhysicalBytesPerSectorForAtomicity*: uint32
    flags*: uint32
    byteOffsetForSectorAlignment*: uint32
    byteOffsetForPartitionAlignment*: uint32

  FileBasicInfo* = object
    creationTime*, lastAccessTime*, lastWriteTime*, changeTime*: int64
    fileAttributes*: uint32
    pad: uint32

  FileEndOfFileInfo* = object
    endOfFile*: int64

const
  MEM_COMMIT* = 0x1000'u32
  MEM_RESERVE* = 0x2000'u32
  MEM_RELEASE* = 0x8000'u32
  PAGE_READWRITE* = 0x04'u32

  GENERIC_READ* = 0x80000000'u32
  GENERIC_WRITE* = 0x40000000'u32
  FILE_SHARE_READ* = 0x1'u32
  FILE_SHARE_WRITE* = 0x2'u32
  FILE_SHARE_DELETE* = 0x4'u32
  OPEN_EXISTING* = 3'u32
  OPEN_ALWAYS* = 4'u32
  FILE_ATTRIBUTE_NORMAL* = 0x80'u32
  FILE_FLAG_NO_BUFFERING* = 0x20000000'u32

  ERROR_HANDLE_EOF* = 38'u32
  ERROR_IO_PENDING* = 997'u32

  FileBasicInfoClass* = 0'i32
  FileEndOfFileInfoClass* = 6'i32
  FileStorageInfoClass* = 16'i32
  FileModeInformationClass* = 16'i32

  FORMAT_MESSAGE_IGNORE_INSERTS* = 0x200'u32
  FORMAT_MESSAGE_FROM_SYSTEM* = 0x1000'u32

  CP_UTF8* = 65001'u32

let invalidHandleValue* = cast[Handle](-1)

proc virtualAlloc*(address: pointer; size: csize_t; allocType, protect: DWORD): pointer
  {.importc: "VirtualAlloc", stdcall.}

proc virtualFree*(address: pointer; size: csize_t; freeType: DWORD): int32
  {.importc: "VirtualFree", stdcall.}

proc getLastError*(): DWORD {.importc: "GetLastError", stdcall.}

proc createFileW*(name: pointer; access, share: DWORD; security: pointer;
                  disposition, flags: DWORD; templateFile: Handle): Handle
  {.importc: "CreateFileW", stdcall.}

proc closeHandle*(h: Handle): int32 {.importc: "CloseHandle", stdcall.}

proc readFile*(h: Handle; buf: pointer; toRead: DWORD; read: ptr DWORD;
               ov: ptr Overlapped): int32 {.importc: "ReadFile", stdcall.}

proc writeFile*(h: Handle; buf: pointer; toWrite: DWORD; written: ptr DWORD;
                ov: ptr Overlapped): int32 {.importc: "WriteFile", stdcall.}

proc getOverlappedResult*(h: Handle; ov: ptr Overlapped; transferred: ptr DWORD;
                          wait: int32): int32
  {.importc: "GetOverlappedResult", stdcall.}

proc getFullPathNameW*(name: pointer; bufLen: DWORD; buf: pointer;
                       filePart: pointer): DWORD
  {.importc: "GetFullPathNameW", stdcall.}

proc getFileSizeEx*(h: Handle; size: ptr int64): int32
  {.importc: "GetFileSizeEx", stdcall.}

proc getFileInformationByHandleEx*(h: Handle; cls: int32; info: pointer;
                                   size: DWORD): int32
  {.importc: "GetFileInformationByHandleEx", stdcall.}

proc setFileInformationByHandle*(h: Handle; cls: int32; info: pointer;
                                 size: DWORD): int32
  {.importc: "SetFileInformationByHandle", stdcall.}

proc formatMessageW*(flags: DWORD; source: pointer; messageId, languageId: DWORD;
                     buf: pointer; size: DWORD; args: pointer): DWORD
  {.importc: "FormatMessageW", stdcall.}

proc multiByteToWideChar*(codePage, flags: DWORD; s: cstring; n: int32;
                          wide: pointer; wideLen: int32): int32
  {.importc: "MultiByteToWideChar", stdcall.}

proc wideCharToMultiByte*(codePage, flags: DWORD; wide: pointer; n: int32;
                          s: pointer; sLen: int32; defChar, usedDef: pointer): int32
  {.importc: "WideCharToMultiByte", stdcall.}

proc ntQueryInformationFile*(h: Handle; iosb: ptr IoStatusBlock; info: pointer;
                             length: uint32; cls: int32): int32
  {.importc: "NtQueryInformationFile", stdcall, dynlib: "ntdll".}
