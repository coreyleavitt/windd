## The types, constants and layout asserts of the Win32 declarations, split
## from the importc half (win32.nim) so a pure module can name a Win32 structure
## or a flag without reaching a call. This module imports nothing from Win32: it
## is not a poison carrier, and win32.nim re-exports it so call sites do not change.

include "warnings.inc"
include "strict.inc"

{.push raises: [], tags: [], noSideEffect.}

type
  DWORD* = uint32

  EventHandle* = distinct pointer   ## fails with NULL
  ThreadHandle* = distinct pointer  ## fails with NULL
  PortHandle* = distinct pointer    ## CreateIoCompletionPort's; fails with NULL
  FindHandle* = distinct pointer    ## FindFirstVolume's; fails with INVALID_HANDLE_VALUE
  DevInfo* = distinct pointer       ## SetupDiGetClassDevs's; fails with INVALID_HANDLE_VALUE
  TokenHandle* = distinct pointer   ## OpenProcessToken's out value; fails with NULL
  WinFileHandle* = distinct pointer
    ## CreateFileW's and CreateNamedPipeW's; fails with INVALID_HANDLE_VALUE
  DataHandle* = distinct WinFileHandle
    ## An endpoint's data handle from the moment it is established: the one pipeline
    ## transfers run on. It is its own type so that no file-object wait (`settled`
    ## and the Nt queries, which cancel with CancelIoEx(h, nil) and so would abort a
    ## pipeline write) can take it; `raw` is the named way back for the Win32 calls
    ## that legitimately need the file handle.
  LinkHandle* = distinct pointer
    ## NtOpenSymbolicLinkObject's out value; NULL unless the call succeeded
  ProcessHandle* = distinct pointer
    ## GetCurrentProcess's pseudo-handle. Borrowed: it names the caller and closes
    ## nothing, so it has no `release` and no owner.
  PowerRequest* = distinct pointer
    ## PowerCreateRequest's; fails with INVALID_HANDLE_VALUE. Owned.
  OpenedProcess* = distinct pointer
    ## OpenProcess's, a real handle to another process; fails with NULL. Owned.
  StdHandle* = distinct pointer
    ## GetStdHandle's. Borrowed: the process owns it, so it has no `release` and
    ## no owner, and cannot reach the close.
  WindowStation* = distinct pointer
    ## GetProcessWindowStation's. Borrowed: the process owns it, so it has no
    ## `release` and no owner, and CloseWindowStation is never called on it.

  # CreateFileW's access, share and flags words are all DWORDs, and
  # FILE_FLAG_WRITE_THROUGH is GENERIC_READ bit for bit, so as plain integers an
  # access passed as the flags compiles and opens something else. Three types,
  # each combined with itself only.
  Access* = distinct DWORD       ## GENERIC_*: what the handle may do
  ShareMode* = distinct DWORD    ## FILE_SHARE_*: what others may do meanwhile
  OpenFlags* = distinct DWORD
    ## FILE_FLAG_*, FILE_ATTRIBUTE_* and SECURITY_SQOS_*, which CreateFileW takes in
    ## one word

  Disposition* = enum
    ## What CreateFileW does about a file that is or is not there. The values are
    ## the API's, and only the ones windd asks for are named.
    CREATE_NEW = 1
    OPEN_EXISTING = 3
    OPEN_ALWAYS = 4

  CompletionMode* = enum
    ## How a side's completions reach the executor, and what an inline success
    ## does once a handle is associated with a port. The strings are the done
    ## trace line's `srcmode=` and `dstmode=`.
    cmNone = "none"                ## no port handle behind the side (nul, or no copy yet)
    cmSkip = "skip"                ## FILE_SKIP_COMPLETION_PORT_ON_SUCCESS took: an inline success posts no packet
    cmAlwaysDequeue = "dequeue"    ## the flags are not set (or did not take): every completion posts a packet

  Waitable* = distinct pointer
    ## What a wait waits on, of whatever kind: an event, or the file object
    ## win32handle waits on beside the stop. Nil when a record settles inside start.

  Overlapped* {.pure.} = object
    internal*, internalHigh*: uint
    offset*, offsetHigh*: uint32
    hEvent*: EventHandle

  OverlappedEntry* {.pure.} = object
    ## OVERLAPPED_ENTRY: one dequeued completion packet
    key*: uint                      # lpCompletionKey
    ov*: ptr Overlapped             # lpOverlapped
    internal*: uint                 # Internal
    transferred*: uint32            # dwNumberOfBytesTransferred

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

  FileModeInfo* = object              # FILE_MODE_INFORMATION
    mode*: uint32

  FileFsAttributeInfo* = object
    ## FILE_FS_ATTRIBUTE_INFORMATION in the 512 bytes it has always been asked
    ## with: its trailing name is variable, and a query that fills the buffer
    ## answers STATUS_BUFFER_OVERFLOW, which is an answer. Only whether it
    ## answers is read, so the bytes are not named.
    raw: array[512, byte]

  FileNameInfo* = object              # FILE_NAME_INFORMATION
    ## The fixed head of a variable structure: the length in bytes of the name
    ## that follows, and its first UTF-16 unit, where the name begins.
    fileNameLength*: uint32
    fileName*: uint16

  SystemInfoRaw* = object             # SYSTEM_INFO, to the member that is read
    processorArchitecture*, reserved*: uint16
    pageSize*: uint32

  SpDeviceInterfaceData* = object     # SP_DEVICE_INTERFACE_DATA
    cbSize*: uint32
    interfaceClassGuid*: array[16, byte]
    flags*: uint32
    reserved*: uint

  SpDeviceInterfaceDetail* = object   # SP_DEVICE_INTERFACE_DETAIL_DATA_W
    ## The head of a variable structure: the size the API wants in cbSize (the
    ## head padded to 8 on x64), then the path from its first unit.
    cbSize*: uint32
    devicePath*: uint16

  FileTime* = object
    low*, high*: uint32

  PowerRequestType* = enum
    ## POWER_REQUEST_TYPE, the two kinds a copy holds (RFC-0003 s26).
    prtSystemRequired = 1      ## PowerRequestSystemRequired
    prtExecutionRequired = 3   ## PowerRequestExecutionRequired

  AwakeStep* = enum
    ## The step of a power request that failed, as the trace's awake line names it.
    awCreate = "create"
    awSystem = "system"
    awExecution = "execution"

  ReasonContext* = object   # REASON_CONTEXT, with the simple-string arm of its union
    version*: uint32
    flags*: uint32
    simpleReasonString*: pointer   ## LPWSTR, the union's first word
    unionRest: array[2, uint64]    ## the Detailed arm is 24 bytes; this pads to it

  ByHandleFileInformation* = object   # BY_HANDLE_FILE_INFORMATION
    fileAttributes*: uint32
    creationTime*, lastAccessTime*, lastWriteTime*: FileTime
    volumeSerialNumber*: uint32
    fileSizeHigh*, fileSizeLow*: uint32
    numberOfLinks*: uint32
    fileIndexHigh*, fileIndexLow*: uint32

type UserObjectFlags* = object     # USEROBJECTFLAGS
  inherit*, reserved*: int32       # fInherit, fReserved (BOOL)
  flags*: uint32                   # dwFlags

const
  powerRequestContextVersion* = 0'u32          # POWER_REQUEST_CONTEXT_VERSION
  powerRequestContextSimpleString* = 1'u32     # POWER_REQUEST_CONTEXT_SIMPLE_STRING

template sdkLayout*(T: typedesc; f: untyped; off, size: int) =
  ## Field `f` of the hand-laid `T` is at byte `off` and `size` bytes long in the
  ## SDK structure it stands for, or the build fails naming the field. The size
  ## of the whole catches a field that grew; only this catches two fields of one
  ## size swapped, which leaves the size and every other field's size as they
  ## were. Each number is the x64 SDK's, never read back from this compiler.
  static:
    doAssert offsetOf(T, f) == off,
      "sdkLayout: " & astToStr(T) & "." & astToStr(f) & " is not at its SDK offset"
    doAssert sizeof(default(T).f) == size,
      "sdkLayout: " & astToStr(T) & "." & astToStr(f) & " is not its SDK size"

# Hand-laid structs are only as right as their size: each is checked against
# the x64 SDK size of the structure it stands for, and the fields something
# reads against their SDK offsets just below it.
static:
  doAssert sizeof(Overlapped) == 32            # OVERLAPPED
  doAssert sizeof(IoStatusBlock) == 16         # IO_STATUS_BLOCK
  doAssert sizeof(OverlappedEntry) == 32       # OVERLAPPED_ENTRY
  doAssert sizeof(FileStorageInfo) == 28       # FILE_STORAGE_INFO
  doAssert sizeof(FileBasicInfo) == 40         # FILE_BASIC_INFO
  doAssert sizeof(FileEndOfFileInfo) == 8      # FILE_END_OF_FILE_INFO
  doAssert sizeof(FileFsDeviceInfo) == 8       # FILE_FS_DEVICE_INFORMATION
  doAssert sizeof(FileStandardInfo) == 24      # FILE_STANDARD_INFO
  doAssert sizeof(FileIdInfo) == 24            # FILE_ID_INFO
  doAssert sizeof(FileModeInfo) == 4           # FILE_MODE_INFORMATION
  doAssert sizeof(FileFsAttributeInfo) == 512  # the buffer the attribute query was always given
  doAssert sizeof(FileNameInfo) == 8           # FILE_NAME_INFORMATION with one unit of name
  doAssert sizeof(SpDeviceInterfaceData) == 32   # SP_DEVICE_INTERFACE_DATA
  doAssert sizeof(SpDeviceInterfaceDetail) == 8  # the size cbSize carries on x64
  doAssert sizeof(FileTime) == 8              # FILETIME
  doAssert sizeof(ReasonContext) == 32        # REASON_CONTEXT
  doAssert sizeof(ByHandleFileInformation) == 52  # BY_HANDLE_FILE_INFORMATION
  doAssert sizeof(UserObjectFlags) == 12       # USEROBJECTFLAGS

# Offset, then size, from a C program run against the SDK headers in the
# container image (offsetof/sizeof on the x64 structures); the two NT structures
# the SDK does not ship (FILE_FS_DEVICE_INFORMATION, FILE_MODE_INFORMATION) are
# from their ntifs.h definitions. The Nim name is the SDK's with the Hungarian
# prefix dropped (dwFileAttributes, nNumberOfLinks). Left unasserted because
# nothing reads them: FileStorageInfo's other six members, FileBasicInfo's four
# times, FileStandardInfo's allocationSize, endOfFile, numberOfLinks and
# deletePending (directory, which follows them, pins their widths),
# FileFsDeviceInfo.characteristics, SystemInfoRaw's members before pageSize,
# SpDeviceInterfaceData's GUID, flags and reserved, FileTime and ByHandleFileInformation's times,
# size, link count and attributes, and FileFsAttributeInfo's bytes.
sdkLayout(ReasonContext, version, 0, 4)               # Version
sdkLayout(ReasonContext, flags, 4, 4)                 # Flags
sdkLayout(ReasonContext, simpleReasonString, 8, 8)    # Reason.SimpleReasonString
sdkLayout(UserObjectFlags, flags, 8, 4)               # dwFlags
sdkLayout(Overlapped, internal, 0, 8)             # Internal
sdkLayout(Overlapped, internalHigh, 8, 8)         # InternalHigh
sdkLayout(Overlapped, offset, 16, 4)              # Offset
sdkLayout(Overlapped, offsetHigh, 20, 4)          # OffsetHigh
sdkLayout(Overlapped, hEvent, 24, 8)
sdkLayout(OverlappedEntry, key, 0, 8)             # lpCompletionKey
sdkLayout(OverlappedEntry, ov, 8, 8)              # lpOverlapped
sdkLayout(OverlappedEntry, internal, 16, 8)       # Internal
sdkLayout(OverlappedEntry, transferred, 24, 4)    # dwNumberOfBytesTransferred
sdkLayout(IoStatusBlock, status, 0, 8)            # Status/Pointer union
sdkLayout(IoStatusBlock, information, 8, 8)       # Information
sdkLayout(FileStorageInfo, logicalBytesPerSector, 0, 4)   # LogicalBytesPerSector
sdkLayout(FileBasicInfo, fileAttributes, 32, 4)   # FileAttributes
sdkLayout(FileEndOfFileInfo, endOfFile, 0, 8)     # EndOfFile
sdkLayout(FileFsDeviceInfo, deviceType, 0, 4)     # DeviceType
sdkLayout(FileStandardInfo, directory, 21, 1)     # Directory
sdkLayout(FileIdInfo, volumeSerialNumber, 0, 8)   # VolumeSerialNumber
sdkLayout(FileIdInfo, fileId, 8, 16)              # FileId (FILE_ID_128)
sdkLayout(FileModeInfo, mode, 0, 4)               # Mode
sdkLayout(FileNameInfo, fileNameLength, 0, 4)     # FileNameLength
sdkLayout(FileNameInfo, fileName, 4, 2)           # FileName[0]
sdkLayout(SystemInfoRaw, pageSize, 4, 4)          # dwPageSize
sdkLayout(SpDeviceInterfaceData, cbSize, 0, 4)    # cbSize
sdkLayout(SpDeviceInterfaceDetail, cbSize, 0, 4)  # cbSize
sdkLayout(SpDeviceInterfaceDetail, devicePath, 4, 2)  # DevicePath[0]
sdkLayout(ByHandleFileInformation, volumeSerialNumber, 28, 4)  # dwVolumeSerialNumber
sdkLayout(ByHandleFileInformation, fileIndexHigh, 44, 4)       # nFileIndexHigh
sdkLayout(ByHandleFileInformation, fileIndexLow, 48, 4)        # nFileIndexLow

type
  # The class words of the info APIs. FileStorageInfoClass and
  # FileModeInformationClass are both 16, and FileFsAttributeInformationClass and
  # FileStandardInformationClass both 5, for different calls, so as plain integers
  # a class of one API compiles in another's query. One enum per API.
  ExInfoClass* = enum
    ## FILE_INFO_BY_HANDLE_CLASS: Get/SetFileInformationByHandle
    FileBasicInfoClass = 0
    FileEndOfFileInfoClass = 6
    FileStorageInfoClass = 16
    FileIdInfoClass = 18

  NtFileClass* = enum
    ## FILE_INFORMATION_CLASS: NtQueryInformationFile
    FileStandardInformationClass = 5
    FileNameInformationClass = 9
    FileModeInformationClass = 16

  NtFsClass* = enum
    ## FS_INFORMATION_CLASS: NtQueryVolumeInformationFile
    FileFsDeviceInformationClass = 4
    FileFsAttributeInformationClass = 5

# The class a structure is asked with. A structure belongs to one API's family
# and the type of its class says which; none is asked through both.
func cls*(_: typedesc[FileBasicInfo]): ExInfoClass = FileBasicInfoClass
func cls*(_: typedesc[FileEndOfFileInfo]): ExInfoClass = FileEndOfFileInfoClass
func cls*(_: typedesc[FileStorageInfo]): ExInfoClass = FileStorageInfoClass
func cls*(_: typedesc[FileIdInfo]): ExInfoClass = FileIdInfoClass
func cls*(_: typedesc[FileStandardInfo]): NtFileClass = FileStandardInformationClass
func cls*(_: typedesc[FileModeInfo]): NtFileClass = FileModeInformationClass
func cls*(_: typedesc[FileFsDeviceInfo]): NtFsClass = FileFsDeviceInformationClass
func cls*(_: typedesc[FileFsAttributeInfo]): NtFsClass = FileFsAttributeInformationClass

func `or`*(a, b: Access): Access {.borrow.}
func `or`*(a, b: ShareMode): ShareMode {.borrow.}
func `or`*(a, b: OpenFlags): OpenFlags {.borrow.}

func raw*(d: DataHandle): WinFileHandle = WinFileHandle(d)
  ## The file handle behind a data handle, for a Win32 call that takes one. Never
  ## for a file-object wait (`settled`): see `DataHandle`.

func dataHandle*(h: WinFileHandle): DataHandle = DataHandle(h)
  ## The one conversion the other way, made where a handle becomes an endpoint's.

const
  FILE_ATTRIBUTE_REPARSE_POINT* = 0x400'u32
  FILE_ATTRIBUTE_COMPRESSED* = 0x800'u32
  FILE_ATTRIBUTE_ENCRYPTED* = 0x4000'u32

  MEM_COMMIT* = 0x1000'u32
  MEM_RESERVE* = 0x2000'u32
  MEM_RELEASE* = 0x8000'u32
  PAGE_READWRITE* = 0x04'u32

  # FileFsDeviceInformation's DeviceType values (devdesc classifies them).
  FILE_DEVICE_CD_ROM* = 0x02'u32
  FILE_DEVICE_CD_ROM_FILE_SYSTEM* = 0x03'u32
  FILE_DEVICE_DISK* = 0x07'u32
  FILE_DEVICE_DVD* = 0x33'u32
  FILE_DEVICE_NULL* = 0x15'u32
  FILE_DEVICE_NAMED_PIPE* = 0x11'u32

  NO_ACCESS* = Access(0)         ## attributes and identity only: no data access
  FILE_NAME_NORMALIZED* = 0x0'u32      # GetFinalPathNameByHandleW dwFlags
  VOLUME_NAME_NT* = 0x2'u32            # ... the NT device path, \Device\HarddiskVolumeN\...
  GENERIC_READ* = Access(0x80000000'u32)
  GENERIC_WRITE* = Access(0x40000000'u32)
  FILE_APPEND_DATA* = Access(0x4'u32)
  FILE_READ_ATTRIBUTES* = Access(0x80'u32)
  NO_SHARE* = ShareMode(0)
  FILE_SHARE_READ* = ShareMode(0x1'u32)
  FILE_SHARE_WRITE* = ShareMode(0x2'u32)
  FILE_SHARE_DELETE* = ShareMode(0x4'u32)
  NO_FLAGS* = OpenFlags(0)
  FILE_ATTRIBUTE_NORMAL* = OpenFlags(0x80'u32)
  FILE_FLAG_BACKUP_SEMANTICS* = OpenFlags(0x02000000'u32)
  FILE_FLAG_OPEN_REPARSE_POINT* = OpenFlags(0x00200000'u32)
  FILE_FLAG_NO_BUFFERING* = OpenFlags(0x20000000'u32)
  FILE_FLAG_OVERLAPPED* = OpenFlags(0x40000000'u32)
  FILE_FLAG_WRITE_THROUGH* = OpenFlags(0x80000000'u32)

  FORMAT_MESSAGE_IGNORE_INSERTS* = 0x200'u32
  FORMAT_MESSAGE_FROM_SYSTEM* = 0x1000'u32

  CP_UTF8* = 65001'u32
  WC_ERR_INVALID_CHARS* = 0x80'u32

let invalidHandleValue* = cast[pointer](-1)

const
  PIPE_ACCESS_INBOUND* = 0x00000001'u32
  PIPE_ACCESS_OUTBOUND* = 0x00000002'u32
  PIPE_TYPE_BYTE* = 0'u32
  PIPE_WAIT* = 0'u32
  PIPE_TYPE_MESSAGE* = 4'u32
  PIPE_READMODE_MESSAGE* = 2'u32
  FILE_SKIP_COMPLETION_PORT_ON_SUCCESS* = 1'u8   # SetFileCompletionNotificationModes
  FILE_SKIP_SET_EVENT_ON_HANDLE* = 2'u8

type
  # Only the arms a control code here uses; the numbers are the SDK's.
  DeviceType* = enum dtDisk = 7, dtFileSystem = 9, dtStorage = 0x2D, dtVolume = 0x56
  IoMethod* = enum imBuffered = 0, imNeither = 3
  CtlAccess* = enum caAny = 0, caRead = 1  ## FILE_*_ACCESS of a code; not the handle `Access`

func ctlCode*(dev: DeviceType, fn: uint16, meth: IoMethod, acc: CtlAccess): uint32 =
  ## CTL_CODE. Each operand is widened to uint32 before it is shifted.
  (uint32(ord(dev)) shl 16) or (uint32(ord(acc)) shl 14) or (uint32(fn) shl 2) or
    uint32(ord(meth))

type
  Ioctl*[I, O] = distinct uint32
    ## A control code with the input it takes and the reply it gives, so a call
    ## cannot send one code another's structure. `void` is no input or no
    ## reply. The code is `uint32(c)`; no call takes a bare `uint32`.

  ReplyBytes* = object
    ## The reply type of a code whose reply varies in length: the caller's
    ## buffer is the reply and the byte count is the answer (`callBytes`).

const
  IOCTL_DISK_GET_DRIVE_GEOMETRY_EX* = ctlCode(dtDisk, 0x28, imBuffered, caAny)
  IOCTL_DISK_GET_PARTITION_INFO_EX* = ctlCode(dtDisk, 0x12, imBuffered, caAny)
  IOCTL_DISK_GET_LENGTH_INFO* = ctlCode(dtDisk, 0x17, imBuffered, caRead)
  IOCTL_STORAGE_QUERY_PROPERTY* = ctlCode(dtStorage, 0x500, imBuffered, caAny)
  FSCTL_ALLOW_EXTENDED_DASD_IO* = ctlCode(dtFileSystem, 0x20, imNeither, caAny)
  FSCTL_LOCK_VOLUME* = ctlCode(dtFileSystem, 6, imBuffered, caAny)
  FSCTL_UNLOCK_VOLUME* = ctlCode(dtFileSystem, 7, imBuffered, caAny)
  FSCTL_DISMOUNT_VOLUME* = ctlCode(dtFileSystem, 8, imBuffered, caAny)
  IOCTL_DISK_UPDATE_PROPERTIES* = ctlCode(dtDisk, 0x50, imBuffered, caAny)

  PropertyStandardQuery* = 0'u32

type
  StorageProperty* = enum
    ## The properties `windd` asks of a device, by the SDK's STORAGE_PROPERTY_ID
    ## number; each is added with its first asker, and `parseProperty` (devdesc)
    ## gives each its reply.
    spDevice = 0           ## StorageDeviceProperty
    spAdapter = 1          ## StorageAdapterProperty
    spAccessAlignment = 6  ## StorageAccessAlignmentProperty

  StoragePropertyQuery* = object      # STORAGE_PROPERTY_QUERY, one AdditionalParameters byte      # STORAGE_PROPERTY_QUERY, one AdditionalParameters byte
    propertyId*, queryType*: uint32
    additional*: array[4, uint8]

static: doAssert sizeof(StoragePropertyQuery) == 12
static:
  doAssert ord(spDevice) == 0 and ord(spAdapter) == 1 and ord(spAccessAlignment) == 6   # STORAGE_PROPERTY_ID

sdkLayout(StoragePropertyQuery, propertyId, 0, 4)          # PropertyId
sdkLayout(StoragePropertyQuery, queryType, 4, 4)           # QueryType
# AdditionalParameters[1] is one byte at 8; the array is its tail padding, to the SDK's 12.
sdkLayout(StoragePropertyQuery, additional, 8, 4)

const FILE_ATTRIBUTE_READONLY* = 0x1'u32

type ConsoleScreenBufferInfo* = object
  sizeX*, sizeY*, cursorX*, cursorY*: int16
  attributes*: uint16
  windowLeft*, windowTop*, windowRight*, windowBottom*: int16
  maxX*, maxY*: int16

static: doAssert sizeof(ConsoleScreenBufferInfo) == 22   # CONSOLE_SCREEN_BUFFER_INFO

# The COORD and SMALL_RECT members are flattened: srWindow.Left and .Right. The
# rest are not read.
sdkLayout(ConsoleScreenBufferInfo, windowLeft, 10, 2)
sdkLayout(ConsoleScreenBufferInfo, windowRight, 14, 2)

# ---- inventory (windd list): volumes, extents, disk interfaces ----

const
  IOCTL_STORAGE_GET_DEVICE_NUMBER* = ctlCode(dtStorage, 0x420, imBuffered, caAny)
  IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS* = ctlCode(dtVolume, 0, imBuffered, caAny)


  DIGCF_PRESENT* = 0x2'u32
  DIGCF_DEVICEINTERFACE* = 0x10'u32

# Mapping a volume without opening it: its \??\ link, the disks' partition
# links in the object namespace, and the partition table.

const
  IOCTL_DISK_GET_DRIVE_LAYOUT_EX* = ctlCode(dtDisk, 0x14, imBuffered, caAny)
  IOCTL_DISK_IS_WRITABLE* = ctlCode(dtDisk, 0x09, imBuffered, caAny)  ## 0x00070024; ERROR_WRITE_PROTECT on a write-protected medium
  IOCTL_DISK_GET_DISK_ATTRIBUTES* = ctlCode(dtDisk, 0x3C, imBuffered, caAny)  ## FILE_ANY_ACCESS: a zero-access handle may ask

  DISK_ATTRIBUTE_OFFLINE* = 0x1'u64
  DISK_ATTRIBUTE_READ_ONLY* = 0x2'u64

  # The variable-length codes shared by more than one module, typed.
  ioctlDriveGeometryEx* = Ioctl[void, ReplyBytes](IOCTL_DISK_GET_DRIVE_GEOMETRY_EX)
  ioctlVolumeDiskExtents* = Ioctl[void, ReplyBytes](IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS)
  SYMBOLIC_LINK_QUERY* = 0x0001'u32
  OBJ_CASE_INSENSITIVE* = 0x40'u32

type
  UnicodeString* = object             # UNICODE_STRING: byte counts, not NUL-terminated
    length*, maximumLength*: uint16
    buffer*: pointer

  ObjectAttributes* = object          # OBJECT_ATTRIBUTES
    length*: uint32
    rootDirectory*: pointer
    objectName*: ptr UnicodeString
    attributes*: uint32
    securityDescriptor*, securityQualityOfService*: pointer

static:
  doAssert sizeof(UnicodeString) == 16     # UNICODE_STRING
  doAssert sizeof(ObjectAttributes) == 48  # OBJECT_ATTRIBUTES

# The kernel reads every member of both, so every member is held.
sdkLayout(UnicodeString, length, 0, 2)                       # Length
sdkLayout(UnicodeString, maximumLength, 2, 2)                # MaximumLength
sdkLayout(UnicodeString, buffer, 8, 8)                       # Buffer
sdkLayout(ObjectAttributes, length, 0, 4)                    # Length
sdkLayout(ObjectAttributes, rootDirectory, 8, 8)             # RootDirectory
sdkLayout(ObjectAttributes, objectName, 16, 8)               # ObjectName
sdkLayout(ObjectAttributes, attributes, 24, 4)               # Attributes
sdkLayout(ObjectAttributes, securityDescriptor, 32, 8)       # SecurityDescriptor
sdkLayout(ObjectAttributes, securityQualityOfService, 40, 8) # SecurityQualityOfService

# ---- system facts (RFC-0002 s1b) ----

type
  SystemPagefileInformation* = object   # SYSTEM_PAGEFILE_INFORMATION
    nextEntryOffset*, totalSize*, totalInUse*, peakUsage*: uint32
    pageFileName*: UnicodeString        # Buffer points into the same reply

  StorageDependencyInfo* = object       # STORAGE_DEPENDENCY_INFO, header
    version*, numberEntries*: uint32    # the entries follow at 8

  StorageDependencyEntry2* = object     # STORAGE_DEPENDENCY_INFO_TYPE_2
    dependencyTypeFlags*, providerSpecificFlags*: uint32
    deviceId*: uint32                   # VIRTUAL_STORAGE_TYPE.DeviceId
    vendorId*: array[16, uint8]         # VIRTUAL_STORAGE_TYPE.VendorId (GUID)
    ancestorLevel*: uint32
    dependencyDeviceName*, hostVolumeName*: pointer
    dependentVolumeName*, dependentVolumeRelativePath*: pointer

static:
  doAssert sizeof(SystemPagefileInformation) == 32
  doAssert sizeof(StorageDependencyInfo) == 8
  doAssert sizeof(StorageDependencyEntry2) == 64

sdkLayout(SystemPagefileInformation, nextEntryOffset, 0, 4)   # NextEntryOffset
sdkLayout(SystemPagefileInformation, pageFileName, 16, 16)    # PageFileName
sdkLayout(StorageDependencyInfo, version, 0, 4)               # Version
sdkLayout(StorageDependencyInfo, numberEntries, 4, 4)         # NumberEntries
sdkLayout(StorageDependencyEntry2, ancestorLevel, 28, 4)      # AncestorLevel
sdkLayout(StorageDependencyEntry2, hostVolumeName, 40, 8)     # HostVolumeName

const
  systemPageFileInformationClass* = 18'i32       # SystemPageFileInformation
  STORAGE_DEPENDENCY_INFO_VERSION_2* = 2'u32
  GET_STORAGE_DEPENDENCY_FLAG_HOST_VOLUMES* = 1'u32
  RRF_RT_REG_SZ* = 0x2'u32
  RRF_RT_REG_DWORD* = 0x10'u32
  INVALID_FILE_ATTRIBUTES* = 0xFFFFFFFF'u32
  RRF_RT_REG_MULTI_SZ* = 0x20'u32
  HKEY_LOCAL_MACHINE* = 0x80000002'u64

const
  TOKEN_QUERY* = 0x0008'u32
  TokenUserClass* = 1'u32          # TOKEN_INFORMATION_CLASS TokenUser
  TokenElevationClass* = 20'u32    # TOKEN_INFORMATION_CLASS TokenElevation
  TokenElevationTypeClass* = 18'u32  # TOKEN_INFORMATION_CLASS TokenElevationType
  TokenElevationTypeDefault* = 1'u32  # TOKEN_ELEVATION_TYPE: a standard user, no split token
  NameSamCompatible* = 2'i32       # EXTENDED_NAME_FORMAT: DOMAIN\user

const
  UOI_FLAGS* = 1'i32               # GetUserObjectInformation's nIndex for USEROBJECTFLAGS
  WSF_VISIBLE* = 0x1'u32           # USEROBJECTFLAGS.dwFlags, a window station that shows

const
  # GetStdHandle's nStdHandle, the (DWORD) casts of -10, -11 and -12.
  STD_INPUT_HANDLE* = 0xFFFFFFF6'u32
  STD_OUTPUT_HANDLE* = 0xFFFFFFF5'u32
  STD_ERROR_HANDLE* = 0xFFFFFFF4'u32

const DUPLICATE_SAME_ACCESS* = 0x2'u32

type
  GetDiskAttributes* = object        # GET_DISK_ATTRIBUTES
    version*, reserved1*: uint32
    attributes*: uint64

static: doAssert sizeof(GetDiskAttributes) == 16
sdkLayout(GetDiskAttributes, version, 0, 4)       # Version
sdkLayout(GetDiskAttributes, reserved1, 4, 4)     # Reserved1
sdkLayout(GetDiskAttributes, attributes, 8, 8)    # Attributes

const ioctlDiskIsWritable* = Ioctl[void, void](IOCTL_DISK_IS_WRITABLE)
const ioctlDiskAttributes* = Ioctl[void, ReplyBytes](IOCTL_DISK_GET_DISK_ATTRIBUTES)

# ---- console control events (interrupt) ----

func waitable*(e: EventHandle): Waitable = Waitable(e)
  ## The explicit view of an event as what a wait takes.

const
  CTRL_C_EVENT* = 0'u32
  CTRL_BREAK_EVENT* = 1'u32
  CTRL_CLOSE_EVENT* = 2'u32
  WAIT_OBJECT_0* = 0'u32
  INFINITE* = 0xFFFFFFFF'u32

type SrwLock* = object
  word: pointer   # SRWLOCK is one pointer; zero is the initial state

const
  MAXIMUM_WAIT_OBJECTS* = 64
  WAIT_TIMEOUT* = 0x102'u32
  WAIT_FAILED* = 0xFFFFFFFF'u32

type
  DeviceNumber* = object
    ## STORAGE_DEVICE_NUMBER, the reply of IOCTL_STORAGE_GET_DEVICE_NUMBER. Here,
    ## not in devdesc, so probetypes (pure, below the inventory) can carry one.
    deviceType*, deviceNumber*, partitionNumber*: uint32

sdkLayout(DeviceNumber, deviceType, 0, 4)
sdkLayout(DeviceNumber, deviceNumber, 4, 4)
sdkLayout(DeviceNumber, partitionNumber, 8, 4)

# ---- the handle-table walk (RFC-0002 s14) ----
# NT structures the SDK does not ship, laid out as winternl.h and the s14 spike
# (which read them off the live kernel) state for x64. windd builds x64 only;
# the pointer-sized members below are 8 bytes, which the first assert holds.

static: doAssert sizeof(pointer) == 8 and sizeof(uint) == 8, "the NT layouts here are x64's"

type
  SystemHandleInformationEx* = object   # SYSTEM_HANDLE_INFORMATION_EX, the header
    numberOfHandles*, reserved*: uint   # ULONG_PTR each; the entries follow at 16

  SystemHandleTableEntryInfoEx* = object  # SYSTEM_HANDLE_TABLE_ENTRY_INFO_EX
    obj*: pointer                         # the kernel object; not read
    uniqueProcessId*, handleValue*: uint  # ULONG_PTR each
    grantedAccess*: uint32
    creatorBackTraceIndex*, objectTypeIndex*: uint16
    handleAttributes*, reserved*: uint32

  ObjectNameInformation* = object       # OBJECT_NAME_INFORMATION: the characters follow
    name*: UnicodeString                # Buffer points into the same reply

  SystemProcessInformationHead* = object
    ## SYSTEM_PROCESS_INFORMATION to the last member read (96 of its 256 bytes):
    ## the chain offset, the image name and the pid.
    nextEntryOffset*, numberOfThreads*: uint32
    workingSetPrivateSize*: int64
    hardFaultCount*, numberOfThreadsHighWatermark*: uint32
    cycleTime*: uint64
    createTime*, userTime*, kernelTime*: int64
    imageName*: UnicodeString           # Buffer points into the same reply; nil for Idle and System
    basePriority*: int32
    pad: uint32
    uniqueProcessId*, inheritedFromUniqueProcessId*: pointer   # HANDLE-typed pids

  Luid* = object                        # LUID
    lowPart*: uint32
    highPart*: int32

  LuidAndAttributes* = object           # LUID_AND_ATTRIBUTES
    luid*: Luid
    attributes*: uint32

  TokenPrivileges* = object             # TOKEN_PRIVILEGES with its one privilege
    privilegeCount*: uint32
    privileges*: array[1, LuidAndAttributes]

  TokenUser* = object                   # TOKEN_USER (its SID_AND_ATTRIBUTES inlined)
    sid*: pointer                       # PSID, into the buffer the call filled
    attributes*: uint32

static:
  doAssert sizeof(SystemHandleInformationEx) == 16
  doAssert sizeof(SystemHandleTableEntryInfoEx) == 40
  doAssert sizeof(ObjectNameInformation) == 16
  doAssert sizeof(SystemProcessInformationHead) == 96
  doAssert sizeof(Luid) == 8
  doAssert sizeof(LuidAndAttributes) == 12
  doAssert sizeof(TokenPrivileges) == 16
  doAssert sizeof(TokenUser) == 16

sdkLayout(SystemHandleInformationEx, numberOfHandles, 0, 8)      # NumberOfHandles
sdkLayout(SystemHandleTableEntryInfoEx, uniqueProcessId, 8, 8)   # UniqueProcessId
sdkLayout(SystemHandleTableEntryInfoEx, handleValue, 16, 8)      # HandleValue
sdkLayout(SystemHandleTableEntryInfoEx, grantedAccess, 24, 4)    # GrantedAccess
sdkLayout(SystemHandleTableEntryInfoEx, objectTypeIndex, 30, 2)  # ObjectTypeIndex
sdkLayout(ObjectNameInformation, name, 0, 16)                    # Name
sdkLayout(SystemProcessInformationHead, nextEntryOffset, 0, 4)   # NextEntryOffset
sdkLayout(SystemProcessInformationHead, imageName, 0x38, 16)     # ImageName
sdkLayout(SystemProcessInformationHead, uniqueProcessId, 0x50, 8)  # UniqueProcessId
sdkLayout(LuidAndAttributes, luid, 0, 8)                         # Luid
sdkLayout(LuidAndAttributes, attributes, 8, 4)                   # Attributes
sdkLayout(TokenPrivileges, privilegeCount, 0, 4)                 # PrivilegeCount
sdkLayout(TokenPrivileges, privileges, 4, 12)                    # Privileges[1]
sdkLayout(TokenUser, sid, 0, 8)                                  # User.Sid
sdkLayout(TokenUser, attributes, 8, 4)                           # User.Attributes

const
  systemProcessInformationClass* = 5'i32           # SystemProcessInformation
  systemExtendedHandleInformationClass* = 64'i32   # SystemExtendedHandleInformation
  objectNameInformationClass* = 1'i32              # OBJECT_INFORMATION_CLASS ObjectNameInformation
  PROCESS_DUP_HANDLE* = 0x0040'u32
  PROCESS_QUERY_LIMITED_INFORMATION* = 0x1000'u32
  FILE_TYPE_DISK* = 0x0001'u32                     # GetFileType: a disk file or directory
  TOKEN_ADJUST_PRIVILEGES* = 0x0020'u32
  SE_PRIVILEGE_ENABLED* = 0x00000002'u32

# ---- a share's local path (loopback SMB sources) ----

type
  ShareInfo2* = object                  # SHARE_INFO_2
    netname*: pointer
    kind*: uint32                       # shi2_type
    remark*: pointer
    permissions*, maxUses*, currentUses*: uint32
    path*: pointer                      # shi2_path: the local path the share exports
    passwd*: pointer

static:
  doAssert sizeof(ShareInfo2) == 56

sdkLayout(ShareInfo2, kind, 8, 4)           # shi2_type
sdkLayout(ShareInfo2, path, 40, 8)          # shi2_path

const
  STYPE_DISKTREE* = 0'u32                   # shi2_type of a disk share
  ComputerNamePhysicalNetBIOS* = 4'u32      # COMPUTER_NAME_FORMAT: this machine's NetBIOS name
  ComputerNamePhysicalDnsHostname* = 5'u32  # ... and its DNS host name, without the domain
  STYPE_MASK* = 0x000000FF'u32              # the type, without the flag bits

# ---- the relaunch (RFC-0009 s3c-decl): ShellExecuteExW, CreateProcessW, the parent's identity ----

type
  ShellExecuteInfo* = object          # SHELLEXECUTEINFOW
    cbSize*: uint32
    fMask*: uint32
    hwnd*: pointer
    verb*, file*, parameters*, directory*: pointer   # lpVerb, lpFile, lpParameters, lpDirectory (LPCWSTR)
    nShow*: int32
    hInstApp*: pointer                ## HINSTANCE; a value above 32 is success on the legacy return
    lpIDList*, lpClass*, hkeyClass*: pointer
    dwHotKey*: uint32
    hMonitor*: pointer                ## the union of hIcon and hMonitor
    hProcess*: pointer                ## the new process, when SEE_MASK_NOCLOSEPROCESS is set and the call made one

  StartupInfo* = object               # STARTUPINFOW
    cb*: uint32
    lpReserved*, desktop*, title*: pointer           # lpReserved, lpDesktop, lpTitle
    dwX*, dwY*, dwXSize*, dwYSize*: uint32
    dwXCountChars*, dwYCountChars*, dwFillAttribute*: uint32
    dwFlags*: uint32
    wShowWindow*, cbReserved2*: uint16
    lpReserved2*: pointer
    hStdInput*, hStdOutput*, hStdError*: pointer

  ProcessInformation* = object        # PROCESS_INFORMATION
    hProcess*, hThread*: pointer
    dwProcessId*, dwThreadId*: uint32

  ProcessBasicInformation* = object   # PROCESS_BASIC_INFORMATION
    exitStatus*: int32                ## NTSTATUS
    pebBaseAddress*: pointer
    affinityMask*: uint
    basePriority*: int32              ## KPRIORITY
    uniqueProcessId*: uint
    inheritedFromUniqueProcessId*: uint

static:
  doAssert sizeof(ShellExecuteInfo) == 112
  doAssert sizeof(StartupInfo) == 104
  doAssert sizeof(ProcessInformation) == 24
  doAssert sizeof(ProcessBasicInformation) == 48

# x64 offsets from the SDK headers (shellapi.h, processthreadsapi.h) and the
# winternl.h definition of PROCESS_BASIC_INFORMATION.
sdkLayout(ShellExecuteInfo, cbSize, 0, 4)                         # cbSize
sdkLayout(ShellExecuteInfo, fMask, 4, 4)                          # fMask
sdkLayout(ShellExecuteInfo, hwnd, 8, 8)                           # hwnd
sdkLayout(ShellExecuteInfo, verb, 16, 8)                          # lpVerb
sdkLayout(ShellExecuteInfo, file, 24, 8)                          # lpFile
sdkLayout(ShellExecuteInfo, parameters, 32, 8)                    # lpParameters
sdkLayout(ShellExecuteInfo, directory, 40, 8)                     # lpDirectory
sdkLayout(ShellExecuteInfo, nShow, 48, 4)                         # nShow
sdkLayout(ShellExecuteInfo, hInstApp, 56, 8)                      # hInstApp
sdkLayout(ShellExecuteInfo, dwHotKey, 88, 4)                      # dwHotKey
sdkLayout(ShellExecuteInfo, hMonitor, 96, 8)                      # hMonitor
sdkLayout(ShellExecuteInfo, hProcess, 104, 8)                     # hProcess
sdkLayout(StartupInfo, cb, 0, 4)                                  # cb
sdkLayout(StartupInfo, desktop, 16, 8)                            # lpDesktop
sdkLayout(StartupInfo, title, 24, 8)                              # lpTitle
sdkLayout(StartupInfo, dwFlags, 60, 4)                            # dwFlags
sdkLayout(StartupInfo, wShowWindow, 64, 2)                        # wShowWindow
sdkLayout(StartupInfo, cbReserved2, 66, 2)                        # cbReserved2
sdkLayout(StartupInfo, lpReserved2, 72, 8)                        # lpReserved2
sdkLayout(StartupInfo, hStdInput, 80, 8)                          # hStdInput
sdkLayout(StartupInfo, hStdOutput, 88, 8)                         # hStdOutput
sdkLayout(StartupInfo, hStdError, 96, 8)                          # hStdError
sdkLayout(ProcessInformation, hProcess, 0, 8)                     # hProcess
sdkLayout(ProcessInformation, hThread, 8, 8)                      # hThread
sdkLayout(ProcessInformation, dwProcessId, 16, 4)                 # dwProcessId
sdkLayout(ProcessInformation, dwThreadId, 20, 4)                  # dwThreadId
sdkLayout(ProcessBasicInformation, exitStatus, 0, 4)              # ExitStatus
sdkLayout(ProcessBasicInformation, pebBaseAddress, 8, 8)          # PebBaseAddress
sdkLayout(ProcessBasicInformation, basePriority, 24, 4)           # BasePriority
sdkLayout(ProcessBasicInformation, uniqueProcessId, 32, 8)        # UniqueProcessId
sdkLayout(ProcessBasicInformation, inheritedFromUniqueProcessId, 40, 8)  # InheritedFromUniqueProcessId

const
  SEE_MASK_NOCLOSEPROCESS* = 0x00000040'u32    # SHELLEXECUTEINFOW.fMask: hProcess is returned, and the caller closes it
  SEE_MASK_NOASYNC* = 0x00000100'u32           # the call finishes the launch before it returns
  SEE_MASK_FLAG_NO_UI* = 0x00000400'u32        # no error dialog of the shell's own (the elevation prompt is not it)
  SEE_MASK_NOZONECHECKS* = 0x00800000'u32      # no Zone.Identifier warning (RFC-0009 fact j; whether a caller sets it is its decision)
  SW_HIDE* = 0'i32                             # nShow, wShowWindow
  COINIT_APARTMENTTHREADED* = 0x2'u32          # CoInitializeEx
  COINIT_DISABLE_OLE1DDE* = 0x4'u32
  DRIVE_UNKNOWN* = 0'u32                       # GetDriveTypeW
  DRIVE_NO_ROOT_DIR* = 1'u32
  DRIVE_REMOVABLE* = 2'u32
  DRIVE_FIXED* = 3'u32
  DRIVE_REMOTE* = 4'u32
  DRIVE_CDROM* = 5'u32
  DRIVE_RAMDISK* = 6'u32
  STARTF_USESHOWWINDOW* = 0x00000001'u32       # STARTUPINFOW.dwFlags
  STARTF_USESTDHANDLES* = 0x00000100'u32
  CREATE_NEW_CONSOLE* = 0x00000010'u32         # CreateProcessW's creation flags
  CREATE_NEW_PROCESS_GROUP* = 0x00000200'u32   # CreateProcessW's creation flags
  CREATE_UNICODE_ENVIRONMENT* = 0x00000400'u32
  CREATE_NO_WINDOW* = 0x08000000'u32
  processBasicInformationClass* = 0'i32        # PROCESSINFOCLASS ProcessBasicInformation
