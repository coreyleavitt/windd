# Win32 declarations. Every importc in windd lives here.

include "warnings.inc"

{.push raises: [].}

# A unit that must stay off Win32 (the modules with a poison row in rules.list)
# is checked with -d:winddPure, which refuses to compile this module.
when defined(winddPure):
  {.error: "impure import in a pure module".}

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

  FileFsDeviceInfo* = object
    deviceType*, characteristics*: uint32

  FileStandardInfo* = object          # FILE_STANDARD_INFORMATION
    allocationSize*, endOfFile*: int64
    numberOfLinks*: uint32
    deletePending*, directory*: uint8
    pad: uint16

  FileIdInfo* = object                # FILE_ID_INFO
    volumeSerialNumber*: uint64
    fileId*: array[16, uint8]

  FileTime* = object
    low*, high*: uint32

  ByHandleFileInformation* = object   # BY_HANDLE_FILE_INFORMATION
    fileAttributes*: uint32
    creationTime*, lastAccessTime*, lastWriteTime*: FileTime
    volumeSerialNumber*: uint32
    fileSizeHigh*, fileSizeLow*: uint32
    numberOfLinks*: uint32
    fileIndexHigh*, fileIndexLow*: uint32

# Hand-laid structs are only as right as their size: each is checked against
# the x64 SDK size of the structure it stands for.
static:
  doAssert sizeof(Overlapped) == 32            # OVERLAPPED
  doAssert sizeof(IoStatusBlock) == 16         # IO_STATUS_BLOCK
  doAssert sizeof(FileStorageInfo) == 28       # FILE_STORAGE_INFO
  doAssert sizeof(FileBasicInfo) == 40         # FILE_BASIC_INFO
  doAssert sizeof(FileEndOfFileInfo) == 8      # FILE_END_OF_FILE_INFO
  doAssert sizeof(FileFsDeviceInfo) == 8       # FILE_FS_DEVICE_INFORMATION
  doAssert sizeof(FileStandardInfo) == 24      # FILE_STANDARD_INFO
  doAssert sizeof(FileIdInfo) == 24            # FILE_ID_INFO
  doAssert sizeof(FileTime) == 8               # FILETIME
  doAssert sizeof(ByHandleFileInformation) == 52  # BY_HANDLE_FILE_INFORMATION

const
  FILE_FLAG_BACKUP_SEMANTICS* =0x02000000'u32
  ERROR_FILE_NOT_FOUND* = 2'u32
  ERROR_ACCESS_DENIED* = 5'u32
  ERROR_PATH_NOT_FOUND* = 3'u32
  ERROR_FILE_EXISTS* = 80'u32
  ERROR_ALREADY_EXISTS* = 183'u32
  FILE_ATTRIBUTE_REPARSE_POINT* = 0x400'u32
  STATUS_BUFFER_OVERFLOW* = cast[int32](0x80000005'u32)
  STATUS_CANCELLED* = cast[int32](0xC0000120'u32)
  STATUS_PENDING* = 0x103'i32
  STATUS_INVALID_HANDLE* = cast[int32](0xC0000008'u32)

  # FS_INFORMATION_CLASS and FILE_INFORMATION_CLASS values for the Nt calls
  FileFsDeviceInformationClass* = 4'i32
  FileFsAttributeInformationClass* = 5'i32
  FileStandardInformationClass* = 5'i32
  FileNameInformationClass* = 9'i32
  FileIdInfoClass* = 18'i32

  MEM_COMMIT* = 0x1000'u32
  MEM_RESERVE* = 0x2000'u32
  MEM_RELEASE* = 0x8000'u32
  PAGE_READWRITE* = 0x04'u32

  GENERIC_READ* = 0x80000000'u32
  GENERIC_WRITE* = 0x40000000'u32
  FILE_SHARE_READ* = 0x1'u32
  FILE_SHARE_WRITE* = 0x2'u32
  FILE_SHARE_DELETE* = 0x4'u32
  CREATE_NEW* = 1'u32
  OPEN_EXISTING* = 3'u32
  OPEN_ALWAYS* = 4'u32
  FILE_ATTRIBUTE_NORMAL* = 0x80'u32
  FILE_FLAG_OPEN_REPARSE_POINT* = 0x00200000'u32
  FILE_FLAG_NO_BUFFERING* = 0x20000000'u32
  FILE_FLAG_OVERLAPPED* = 0x40000000'u32
  FILE_FLAG_WRITE_THROUGH* = 0x80000000'u32

  ERROR_HANDLE_EOF* = 38'u32
  ERROR_IO_PENDING* = 997'u32
  ERROR_OPERATION_ABORTED* = 995'u32   # a cancelled transfer's completion
  ERROR_NOT_FOUND* = 1168'u32          # CancelIoEx: nothing was in flight

  FileBasicInfoClass* = 0'i32
  FileEndOfFileInfoClass* = 6'i32
  FileStorageInfoClass* = 16'i32
  FileModeInformationClass* = 16'i32

  FORMAT_MESSAGE_IGNORE_INSERTS* = 0x200'u32
  FORMAT_MESSAGE_FROM_SYSTEM* = 0x1000'u32

  CP_UTF8* = 65001'u32
  WC_ERR_INVALID_CHARS* = 0x80'u32

let invalidHandleValue* = cast[Handle](-1)

proc virtualAlloc*(address: pointer; size: csize_t; allocType, protect: DWORD): pointer
  {.importc: "VirtualAlloc", stdcall.}

proc virtualFree*(address: pointer; size: csize_t; freeType: DWORD): int32
  {.importc: "VirtualFree", stdcall.}

proc getLastError*(): DWORD {.importc: "GetLastError", stdcall.}

proc getStdHandle*(which: DWORD): Handle {.importc: "GetStdHandle", stdcall.}

proc getConsoleMode*(h: Handle; mode: ptr DWORD): int32
  {.importc: "GetConsoleMode", stdcall.}

proc writeConsoleW*(h: Handle; buf: pointer; chars: DWORD; written: ptr DWORD;
                    reserved: pointer): int32 {.importc: "WriteConsoleW", stdcall.}

proc createFileW*(name: pointer; access, share: DWORD; security: pointer;
                  disposition, flags: DWORD; templateFile: Handle): Handle
  {.importc: "CreateFileW", stdcall.}

proc closeHandle*(h: Handle): int32 {.importc: "CloseHandle", stdcall.}

const
  PIPE_ACCESS_INBOUND* = 0x00000001'u32
  PIPE_ACCESS_OUTBOUND* = 0x00000002'u32
  PIPE_TYPE_BYTE* = 0'u32
  PIPE_WAIT* = 0'u32
  ERROR_INVALID_HANDLE* = 6'u32

proc createNamedPipeW*(name: pointer; openMode, pipeMode, maxInstances, outBuf,
                       inBuf, defaultTimeout: DWORD; security: pointer): Handle
  {.importc: "CreateNamedPipeW", stdcall.}

proc connectNamedPipe*(h: Handle; ov: ptr Overlapped): int32
  {.importc: "ConnectNamedPipe", stdcall.}

proc readFile*(h: Handle; buf: pointer; toRead: DWORD; read: ptr DWORD;
               ov: ptr Overlapped): int32 {.importc: "ReadFile", stdcall.}

proc writeFile*(h: Handle; buf: pointer; toWrite: DWORD; written: ptr DWORD;
                ov: ptr Overlapped): int32 {.importc: "WriteFile", stdcall.}

proc getOverlappedResult*(h: Handle; ov: ptr Overlapped; transferred: ptr DWORD;
                          wait: int32): int32
  {.importc: "GetOverlappedResult", stdcall.}

proc cancelIoEx*(h: Handle; ov: ptr Overlapped): int32
  {.importc: "CancelIoEx", stdcall.}

proc getFullPathNameW*(name: pointer; bufLen: DWORD; buf: pointer;
                       filePart: pointer): DWORD
  {.importc: "GetFullPathNameW", stdcall.}

proc getFileSizeEx*(h: Handle; size: ptr int64): int32
  {.importc: "GetFileSizeEx", stdcall.}

proc getFileInformationByHandleEx*(h: Handle; cls: int32; info: pointer;
                                   size: DWORD): int32
  {.importc: "GetFileInformationByHandleEx", stdcall.}

proc getFileInformationByHandle*(h: Handle; info: ptr ByHandleFileInformation): int32
  {.importc: "GetFileInformationByHandle", stdcall.}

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

proc ntQueryVolumeInformationFile*(h: Handle; iosb: ptr IoStatusBlock; info: pointer;
                                   length: uint32; cls: int32): int32
  {.importc: "NtQueryVolumeInformationFile", stdcall, dynlib: "ntdll".}

proc ntQueryInformationFile*(h: Handle; iosb: ptr IoStatusBlock; info: pointer;
                             length: uint32; cls: int32): int32
  {.importc: "NtQueryInformationFile", stdcall, dynlib: "ntdll".}

proc deviceIoControl*(h: Handle; code: DWORD; inBuf: pointer; inSize: DWORD;
                      outBuf: pointer; outSize: DWORD; returned: ptr DWORD;
                      ov: ptr Overlapped): int32
  {.importc: "DeviceIoControl", stdcall.}

proc getSystemInfo*(info: pointer) {.importc: "GetSystemInfo", stdcall.}

const
  IOCTL_DISK_GET_DRIVE_GEOMETRY_EX* = 0x000700A0'u32
  IOCTL_DISK_GET_PARTITION_INFO_EX* = 0x00070048'u32
  IOCTL_DISK_GET_LENGTH_INFO* = 0x0007405C'u32
  IOCTL_STORAGE_QUERY_PROPERTY* = 0x002D1400'u32
  FSCTL_ALLOW_EXTENDED_DASD_IO* = 0x00090083'u32
  FSCTL_SET_SPARSE* = 0x000900C4'u32      # test fixtures: mark a file sparse
  FSCTL_REQUEST_OPLOCK* = 0x00090240'u32 # pends on a granted oplock until another open breaks it

  StorageAdapterProperty* = 1'u32
  StorageAccessAlignmentProperty* = 6'u32
  PropertyStandardQuery* = 0'u32

type
  StoragePropertyQuery* = object      # STORAGE_PROPERTY_QUERY, one AdditionalParameters byte
    propertyId*, queryType*: uint32
    additional*: array[4, uint8]

static: doAssert sizeof(StoragePropertyQuery) == 12

const FILE_ATTRIBUTE_READONLY* = 0x1'u32

proc getFileAttributesW*(name: pointer): DWORD
  {.importc: "GetFileAttributesW", stdcall.}

proc getCommandLineW*(): ptr UncheckedArray[uint16]
  {.importc: "GetCommandLineW", stdcall.}

proc commandLineToArgvW*(cmd: pointer; argc: ptr int32): ptr UncheckedArray[ptr UncheckedArray[uint16]]
  {.importc: "CommandLineToArgvW", stdcall, dynlib: "shell32".}

proc localFree*(p: pointer): pointer {.importc: "LocalFree", stdcall.}

proc flushFileBuffers*(h: Handle): int32
  {.importc: "FlushFileBuffers", stdcall.}

type ConsoleScreenBufferInfo* = object
  sizeX*, sizeY*, cursorX*, cursorY*: int16
  attributes*: uint16
  windowLeft*, windowTop*, windowRight*, windowBottom*: int16
  maxX*, maxY*: int16

static: doAssert sizeof(ConsoleScreenBufferInfo) == 22   # CONSOLE_SCREEN_BUFFER_INFO

proc getConsoleScreenBufferInfo*(h: Handle; info: ptr ConsoleScreenBufferInfo): int32
  {.importc: "GetConsoleScreenBufferInfo", stdcall.}

# ---- inventory (windd list): volumes, extents, disk interfaces ----

const
  IOCTL_STORAGE_GET_DEVICE_NUMBER* = 0x002D1080'u32
  IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS* = 0x00560000'u32
  StorageDeviceProperty* = 0'u32

  ERROR_INVALID_FUNCTION* = 1'u32
  ERROR_MORE_DATA* = 234'u32
  ERROR_INSUFFICIENT_BUFFER* = 122'u32
  ERROR_NO_MORE_ITEMS* = 259'u32
  ERROR_NO_MORE_FILES* = 18'u32

  DIGCF_PRESENT* = 0x2'u32
  DIGCF_DEVICEINTERFACE* = 0x10'u32

proc findFirstVolumeW*(name: pointer; len: DWORD): Handle
  {.importc: "FindFirstVolumeW", stdcall.}

proc findNextVolumeW*(h: Handle; name: pointer; len: DWORD): int32
  {.importc: "FindNextVolumeW", stdcall.}

proc findVolumeClose*(h: Handle): int32 {.importc: "FindVolumeClose", stdcall.}

proc getVolumePathNamesForVolumeNameW*(volume: pointer; names: pointer; len: DWORD;
                                       returned: ptr DWORD): int32
  {.importc: "GetVolumePathNamesForVolumeNameW", stdcall.}

proc setupDiGetClassDevsW*(classGuid: pointer; enumerator: pointer; hwnd: Handle;
                           flags: DWORD): Handle
  {.importc: "SetupDiGetClassDevsW", stdcall, dynlib: "setupapi".}

proc setupDiEnumDeviceInterfaces*(devs: Handle; devInfo: pointer; classGuid: pointer;
                                  index: DWORD; data: pointer): int32
  {.importc: "SetupDiEnumDeviceInterfaces", stdcall, dynlib: "setupapi".}

proc setupDiGetDeviceInterfaceDetailW*(devs: Handle; data: pointer; detail: pointer;
                                       size: DWORD; required: ptr DWORD;
                                       devInfo: pointer): int32
  {.importc: "SetupDiGetDeviceInterfaceDetailW", stdcall, dynlib: "setupapi".}

proc setupDiDestroyDeviceInfoList*(devs: Handle): int32
  {.importc: "SetupDiDestroyDeviceInfoList", stdcall, dynlib: "setupapi".}

# Mapping a volume without opening it: its \??\ link, the disks' partition
# links in the object namespace, and the partition table.

const
  IOCTL_DISK_GET_DRIVE_LAYOUT_EX* = 0x00070050'u32
  SYMBOLIC_LINK_QUERY* = 0x0001'u32
  OBJ_CASE_INSENSITIVE* = 0x40'u32

type
  UnicodeString* = object             # UNICODE_STRING: byte counts, not NUL-terminated
    length*, maximumLength*: uint16
    buffer*: pointer

  ObjectAttributes* = object          # OBJECT_ATTRIBUTES
    length*: uint32
    rootDirectory*: Handle
    objectName*: ptr UnicodeString
    attributes*: uint32
    securityDescriptor*, securityQualityOfService*: pointer

static:
  doAssert sizeof(UnicodeString) == 16     # UNICODE_STRING
  doAssert sizeof(ObjectAttributes) == 48  # OBJECT_ATTRIBUTES

proc queryDosDeviceW*(name: pointer; target: pointer; max: DWORD): DWORD
  {.importc: "QueryDosDeviceW", stdcall.}

proc ntOpenSymbolicLinkObject*(h: ptr Handle; access: uint32;
                               attrs: ptr ObjectAttributes): int32
  {.importc: "NtOpenSymbolicLinkObject", stdcall, dynlib: "ntdll".}

proc ntQuerySymbolicLinkObject*(h: Handle; target: ptr UnicodeString;
                                returned: ptr uint32): int32
  {.importc: "NtQuerySymbolicLinkObject", stdcall, dynlib: "ntdll".}

const
  TOKEN_QUERY* = 0x0008'u32
  TokenElevationClass* = 20'u32    # TOKEN_INFORMATION_CLASS TokenElevation

proc getCurrentProcess*(): Handle {.importc: "GetCurrentProcess", stdcall.}

proc getCurrentThread*(): Handle {.importc: "GetCurrentThread", stdcall.}

const DUPLICATE_SAME_ACCESS* = 0x2'u32

proc duplicateHandle*(srcProcess, src, dstProcess: Handle; dst: ptr Handle;
                      access: DWORD; inherit: int32; options: DWORD): int32
  {.importc: "DuplicateHandle", stdcall.}

proc openProcessToken*(process: Handle; access: DWORD; token: ptr Handle): int32
  {.importc: "OpenProcessToken", stdcall, dynlib: "advapi32".}

proc getTokenInformation*(token: Handle; infoClass: uint32; info: pointer;
                          infoLen: DWORD; returned: ptr DWORD): int32
  {.importc: "GetTokenInformation", stdcall, dynlib: "advapi32".}

# ---- console control events (interrupt) ----

type CtrlHandler* = proc (ctrlType: DWORD): int32 {.stdcall.}

const
  CTRL_C_EVENT* = 0'u32
  CTRL_BREAK_EVENT* = 1'u32
  CTRL_CLOSE_EVENT* = 2'u32
  WAIT_OBJECT_0* = 0'u32
  INFINITE* = 0xFFFFFFFF'u32

proc setConsoleCtrlHandler*(handler: CtrlHandler; add: int32): int32
  {.importc: "SetConsoleCtrlHandler", stdcall.}

proc createEventW*(attrs: pointer; manualReset, initialState: int32; name: pointer): Handle
  {.importc: "CreateEventW", stdcall.}

proc setEvent*(h: Handle): int32 {.importc: "SetEvent", stdcall.}

proc resetEvent*(h: Handle): int32 {.importc: "ResetEvent", stdcall.}

proc waitForSingleObject*(h: Handle; ms: DWORD): DWORD
  {.importc: "WaitForSingleObject", stdcall.}

proc getTickCount64*(): uint64 {.importc: "GetTickCount64", stdcall.}
  ## Milliseconds since boot; allocates nothing, so a console handler may use it.

proc cancelSynchronousIo*(thread: Handle): int32
  {.importc: "CancelSynchronousIo", stdcall.}
  ## Cancels a synchronous (non-overlapped) call another thread is blocked in;
  ## that call fails with ERROR_OPERATION_ABORTED. The handle needs
  ## THREAD_TERMINATE access (a duplicate of the thread's own handle has it).

type SrwLock* = object
  word: pointer   # SRWLOCK is one pointer; zero is the initial state

proc initializeSRWLock*(l: ptr SrwLock) {.importc: "InitializeSRWLock", stdcall.}
proc acquireSRWLockExclusive*(l: ptr SrwLock) {.importc: "AcquireSRWLockExclusive", stdcall.}
proc releaseSRWLockExclusive*(l: ptr SrwLock) {.importc: "ReleaseSRWLockExclusive", stdcall.}

const
  MAXIMUM_WAIT_OBJECTS* = 64
  WAIT_TIMEOUT* = 0x102'u32
  WAIT_FAILED* = 0xFFFFFFFF'u32

proc waitForMultipleObjects*(count: DWORD; handles: ptr Handle; waitAll: int32;
                             ms: DWORD): DWORD
  {.importc: "WaitForMultipleObjects", stdcall.}
