## Win32 importc declarations. Every importc in windd lives here; the types,
## constants and layout asserts they use are in win32types, re-exported below
## so a call site imports one module.

include "warnings.inc"

{.push raises: [].}

# A unit that must stay off Win32 (the modules with a poison row in rules.list)
# is checked with -d:winddPure, which refuses to compile this module.
when defined(winddPure):
  {.error: "impure import in a pure module".}

import win32types, wincodes
export win32types

{.push stdcall.}

proc virtualAlloc*(address: pointer; size: csize_t; allocType, protect: DWORD): pointer
  {.importc: "VirtualAlloc".}

proc virtualFree*(address: pointer; size: csize_t; freeType: DWORD): int32
  {.importc: "VirtualFree".}

proc getLastErrorRaw*(): DWORD {.importc: "GetLastError".}

proc getStdHandle*(which: DWORD): StdHandle {.importc: "GetStdHandle".}

proc getConsoleMode*(h: StdHandle; mode: ptr DWORD): int32
  {.importc: "GetConsoleMode".}

proc readConsoleW*(h: StdHandle; buf: pointer; toRead: DWORD; read: ptr DWORD;
                   inputControl: pointer): int32 {.importc: "ReadConsoleW".}

proc writeConsoleW*(h: StdHandle; buf: pointer; chars: DWORD; written: ptr DWORD;
                    reserved: pointer): int32 {.importc: "WriteConsoleW".}

proc createFileRaw(name: pointer; access, share: DWORD; security: pointer;
                   disposition, flags: DWORD; templateFile: pointer): WinFileHandle
  {.importc: "CreateFileW".}

proc createFile*(name: pointer; access: Access; share: ShareMode;
                 disposition: Disposition; flags: OpenFlags): WinFileHandle =
  ## CreateFileW with its five words in five types, so none can stand in another's
  ## place. Adopt the result as the argument, so nothing runs before its failure
  ## code is read. `disposition` is 1, 3 or 4, so the conversion cannot truncate.
  createFileRaw(name, DWORD(access), DWORD(share), nil, DWORD(ord(disposition)),
                DWORD(flags), nil)

proc closeKernelObject(h: pointer): int32 {.importc: "CloseHandle".}

proc closeHandle*[K: EventHandle | ThreadHandle | PortHandle | TokenHandle | WinFileHandle | LinkHandle |
                     OpenedProcess | PowerRequest](h: K): int32 =
  ## CloseHandle, for the kinds it closes: the owners' `release`, and a test's raw
  ## handle. A standard or pseudo handle is nobody's to close, and a find handle or
  ## device list has its own call, so none of those reach here.
  closeKernelObject(pointer(h))

proc createNamedPipeW*(name: pointer; openMode, pipeMode, maxInstances, outBuf,
                       inBuf, defaultTimeout: DWORD; security: pointer): WinFileHandle
  {.importc: "CreateNamedPipeW".}

proc connectNamedPipe*(h: WinFileHandle; ov: ptr Overlapped): int32
  {.importc: "ConnectNamedPipe".}

proc readFile*(h: WinFileHandle; buf: pointer; toRead: DWORD; read: ptr DWORD;
               ov: ptr Overlapped): int32 {.importc: "ReadFile".}

proc writeFile*(h: WinFileHandle; buf: pointer; toWrite: DWORD; written: ptr DWORD;
                ov: ptr Overlapped): int32 {.importc: "WriteFile".}

proc writeStdFile*(h: StdHandle; buf: pointer; toWrite: DWORD; written: ptr DWORD;
                ov: ptr Overlapped): int32 =
  ## The same call for a standard handle, which WriteFile takes like any other.
  writeFile(WinFileHandle(h), buf, toWrite, written, ov)

proc getOverlappedResult*(h: WinFileHandle; ov: ptr Overlapped; transferred: ptr DWORD;
                          wait: int32): int32
  {.importc: "GetOverlappedResult".}

proc cancelIoEx*(h: WinFileHandle; ov: ptr Overlapped): int32
  {.importc: "CancelIoEx".}

proc createIoCompletionPort*(file: pointer; existing: PortHandle; key: uint;
                             threads: DWORD): PortHandle
  {.importc: "CreateIoCompletionPort".}
  ## `file` is INVALID_HANDLE_VALUE to create a port, or a handle to associate with
  ## `existing`. Either way it returns the port, or NULL.

proc getQueuedCompletionStatusEx*(port: PortHandle; entries: ptr OverlappedEntry;
                                  count: uint32; removed: ptr uint32; ms: DWORD;
                                  alertable: int32): int32
  {.importc: "GetQueuedCompletionStatusEx".}

proc postQueuedCompletionStatus*(port: PortHandle; transferred: DWORD; key: uint;
                                 ov: ptr Overlapped): int32
  {.importc: "PostQueuedCompletionStatus".}

proc setFileCompletionNotificationModes*(h: WinFileHandle; flags: uint8): int32
  {.importc: "SetFileCompletionNotificationModes".}

proc getFullPathNameW*(name: pointer; bufLen: DWORD; buf: pointer;
                       filePart: pointer): DWORD
  {.importc: "GetFullPathNameW".}

proc getFileSizeEx*(h: WinFileHandle; size: ptr int64): int32
  {.importc: "GetFileSizeEx".}

proc getFileInformationByHandleExRaw(h: WinFileHandle; cls: int32; info: pointer;
                                     size: DWORD): int32
  {.importc: "GetFileInformationByHandleEx".}

proc getFileInformationByHandleEx*(h: WinFileHandle; cls: ExInfoClass; info: pointer;
                                   size: DWORD): int32 =
  ## The class is the API's own enum, so another API's word cannot stand in it. The
  ## typed `getInfoEx` (win32handle) is the way to ask for a structure.
  getFileInformationByHandleExRaw(h, int32(ord(cls)), info, size)

proc getFileInformationByHandle*(h: WinFileHandle; info: ptr ByHandleFileInformation): int32
  {.importc: "GetFileInformationByHandle".}

proc setFileInformationByHandleRaw(h: WinFileHandle; cls: int32; info: pointer;
                                   size: DWORD): int32
  {.importc: "SetFileInformationByHandle".}

proc setFileInformationByHandle*(h: WinFileHandle; cls: ExInfoClass; info: pointer;
                                 size: DWORD): int32 =
  setFileInformationByHandleRaw(h, int32(ord(cls)), info, size)

proc formatMessageW*(flags: DWORD; source: pointer; messageId, languageId: DWORD;
                     buf: pointer; size: DWORD; args: pointer): DWORD
  {.importc: "FormatMessageW".}

proc multiByteToWideChar*(codePage, flags: DWORD; s: cstring; n: int32;
                          wide: pointer; wideLen: int32): int32
  {.importc: "MultiByteToWideChar".}

proc wideCharToMultiByte*(codePage, flags: DWORD; wide: pointer; n: int32;
                          s: pointer; sLen: int32; defChar, usedDef: pointer): int32
  {.importc: "WideCharToMultiByte".}

proc deviceIoControl*(h: WinFileHandle; code: DWORD; inBuf: pointer; inSize: DWORD;
                      outBuf: pointer; outSize: DWORD; returned: ptr DWORD;
                      ov: ptr Overlapped): int32
  {.importc: "DeviceIoControl".}

proc getSystemInfo*(info: pointer) {.importc: "GetSystemInfo".}

proc getFileAttributesW*(name: pointer): DWORD
  {.importc: "GetFileAttributesW".}

proc getSystemDirectoryW*(buf: pointer; size: uint32): uint32
  {.importc: "GetSystemDirectoryW".}

proc processIdToSessionId*(processId: DWORD; sessionId: ptr DWORD): int32
  {.importc: "ProcessIdToSessionId".}

proc getCommandLineW*(): ptr UncheckedArray[uint16]
  {.importc: "GetCommandLineW".}

proc localFree*(p: pointer): pointer {.importc: "LocalFree".}

proc flushFileBuffers*(h: DataHandle): int32
  {.importc: "FlushFileBuffers".}

proc getConsoleScreenBufferInfo*(h: StdHandle; info: ptr ConsoleScreenBufferInfo): int32
  {.importc: "GetConsoleScreenBufferInfo".}

proc findFirstVolumeW*(name: pointer; len: DWORD): FindHandle
  {.importc: "FindFirstVolumeW".}

proc findNextVolumeW*(h: FindHandle; name: pointer; len: DWORD): int32
  {.importc: "FindNextVolumeW".}

proc findVolumeClose*(h: FindHandle): int32 {.importc: "FindVolumeClose".}

proc getVolumePathNamesForVolumeNameW*(volume: pointer; names: pointer; len: DWORD;
                                       returned: ptr DWORD): int32
  {.importc: "GetVolumePathNamesForVolumeNameW".}

proc queryDosDeviceW*(name: pointer; target: pointer; max: DWORD): DWORD
  {.importc: "QueryDosDeviceW".}

proc getSystemWindowsDirectoryW*(buf: pointer; size: DWORD): DWORD
  {.importc: "GetSystemWindowsDirectoryW".}

proc getVolumePathNameW*(file: pointer; volumePath: pointer; len: DWORD): int32
  {.importc: "GetVolumePathNameW".}

proc getVolumeNameForVolumeMountPointW*(mountPoint: pointer; volumeName: pointer;
                                        len: DWORD): int32
  {.importc: "GetVolumeNameForVolumeMountPointW".}

proc getCurrentProcess*(): ProcessHandle {.importc: "GetCurrentProcess".}

proc getCurrentThread*(): ThreadHandle {.importc: "GetCurrentThread".}
  ## A pseudo-handle, meaningful on the calling thread alone: another thread needs
  ## the duplicate `duplicateHandle` makes of it.

proc currentProcessId*(): DWORD {.importc: "GetCurrentProcessId".}
  ## Named apart from std/os's getCurrentProcessId, which returns an int.

proc powerCreateRequest*(ctx: ptr ReasonContext): PowerRequest
  {.importc: "PowerCreateRequest".}
proc powerSetRequest*(h: PowerRequest; kind: PowerRequestType): int32
  {.importc: "PowerSetRequest".}
proc powerClearRequest*(h: PowerRequest; kind: PowerRequestType): int32
  {.importc: "PowerClearRequest".}

proc openProcess*(access: DWORD; inherit: int32; pid: DWORD): OpenedProcess
  {.importc: "OpenProcess".}

proc getProcessTimesRaw(p: pointer; creation, exit, kernel, user: ptr FileTime): int32
  {.importc: "GetProcessTimes".}

proc getProcessTimes*(p: ProcessHandle; creation, exit, kernel, user: ptr FileTime): int32 =
  ## The calling process's times (the pseudo-handle); `creation` is the parent's
  ## identity the relaunch wire carries.
  getProcessTimesRaw(pointer(p), creation, exit, kernel, user)

proc getProcessTimes*(p: OpenedProcess; creation, exit, kernel, user: ptr FileTime): int32 =
  ## Another process's, which needs PROCESS_QUERY_LIMITED_INFORMATION.
  getProcessTimesRaw(pointer(p), creation, exit, kernel, user)

proc getExitCodeProcessRaw(p: pointer; code: ptr DWORD): int32
  {.importc: "GetExitCodeProcess".}

proc getExitCodeProcess*(p: OpenedProcess; code: ptr DWORD): int32 =
  ## STILL_ACTIVE (259) while the process runs.
  getExitCodeProcessRaw(pointer(p), code)

proc getConsoleWindow*(): pointer {.importc: "GetConsoleWindow".}
  ## NULL when the process has no console window.

proc exitProcess*(code: uint32) {.importc: "ExitProcess".}
  ## Ends the process with all 32 bits of `code`; `quit(int)` saturates above 2^31-1,
  ## which the relaunched child's attach codes (0xE...) are.

proc freeConsole*(): int32 {.importc: "FreeConsole".}

proc attachConsole*(pid: DWORD): int32 {.importc: "AttachConsole".}

proc setStdHandle*(which: DWORD; h: pointer): int32 {.importc: "SetStdHandle".}

proc setCurrentDirectoryW*(path: pointer): int32 {.importc: "SetCurrentDirectoryW".}

proc getDriveTypeW*(rootPath: pointer): DWORD {.importc: "GetDriveTypeW".}
  ## DRIVE_*; the root names a drive, or NULL for the current directory's.

proc createProcessW*(application, commandLine, processAttrs, threadAttrs: pointer;
                     inherit: int32; flags: DWORD; environment, directory: pointer;
                     startup: ptr StartupInfo; info: ptr ProcessInformation): int32
  {.importc: "CreateProcessW".}
  ## The seam launcher's (RFC-0009 s3c-seam). The caller closes both handles of `info`.

proc queryFullProcessImageNameW*(p: OpenedProcess; flags: DWORD; name: pointer;
                                 size: ptr DWORD): int32
  {.importc: "QueryFullProcessImageNameW".}

proc getFileType*(h: WinFileHandle): DWORD {.importc: "GetFileType".}
  ## FILE_TYPE_DISK, _CHAR, _PIPE or _UNKNOWN. Answered by the I/O manager without
  ## the file object's lock, so it never blocks on a handle with an I/O in flight.

proc duplicateHandleRaw(srcProcess, src, dstProcess: pointer; dst: ptr pointer;
                        access: DWORD; inherit: int32; options: DWORD): int32
  {.importc: "DuplicateHandle".}

proc duplicateHandle*(srcProcess: ProcessHandle; src: ThreadHandle;
                      dstProcess: ProcessHandle; dst: ptr ThreadHandle;
                      access: DWORD; inherit: int32; options: DWORD): int32 =
  ## A thread handle of this process (the interrupt's main-thread handle).
  duplicateHandleRaw(pointer(srcProcess), pointer(src), pointer(dstProcess),
                     cast[ptr pointer](dst), access, inherit, options)

proc duplicateForeignHandle*(srcProcess: OpenedProcess; src: uint; dst: ptr WinFileHandle;
                             access: DWORD; options: DWORD): int32 =
  ## Another process's handle, by the value the system handle table lists for it,
  ## duplicated into this process as a file handle (holders.nim names it). The
  ## caller has checked the entry is a File; a duplicate of anything else is
  ## still only a handle, which GetFileType then calls unknown.
  duplicateHandleRaw(pointer(srcProcess), cast[pointer](src), pointer(getCurrentProcess()),
                     cast[ptr pointer](dst), access, 0, options)

proc duplicateForeignEvent*(srcProcess: OpenedProcess; src: uint; dst: ptr EventHandle;
                            access: DWORD): int32 =
  ## The parent's event, by the value the wire names, duplicated into this
  ## process with only the `access` asked for (no inheritance, no options).
  duplicateHandleRaw(pointer(srcProcess), cast[pointer](src), pointer(getCurrentProcess()),
                     cast[ptr pointer](dst), access, 0, 0)

# The handler runs on a thread the system creates and has side effects, so the type lives
# here and not in the pure win32types, whose noSideEffect push would make it a noSideEffect proc type.
type CtrlHandler* = proc (ctrlType: DWORD): int32 {.stdcall.}

proc setConsoleCtrlHandler*(handler: CtrlHandler; add: int32): int32
  {.importc: "SetConsoleCtrlHandler".}

proc createEventW*(attrs: pointer; manualReset, initialState: int32; name: pointer): EventHandle
  {.importc: "CreateEventW".}

proc setEvent*(h: EventHandle): int32 {.importc: "SetEvent".}

proc resetEvent*(h: EventHandle): int32 {.importc: "ResetEvent".}

proc waitForSingleObject*(h: Waitable; ms: DWORD): DWORD
  {.importc: "WaitForSingleObject".}

proc sleepMs*(ms: DWORD) {.importc: "Sleep".}

proc getTickCount64*(): uint64 {.importc: "GetTickCount64".}
  ## Milliseconds since boot; allocates nothing, so a console handler may use it.

proc cancelSynchronousIo*(thread: ThreadHandle): int32
  {.importc: "CancelSynchronousIo".}
  ## Cancels a synchronous (non-overlapped) call another thread is blocked in;
  ## that call fails with ERROR_OPERATION_ABORTED. The handle needs
  ## THREAD_TERMINATE access (a duplicate of the thread's own handle has it).

proc initializeSRWLock*(l: ptr SrwLock) {.importc: "InitializeSRWLock".}

proc acquireSRWLockExclusive*(l: ptr SrwLock) {.importc: "AcquireSRWLockExclusive".}

proc releaseSRWLockExclusive*(l: ptr SrwLock) {.importc: "ReleaseSRWLockExclusive".}

proc waitForMultipleObjects*(count: DWORD; handles: ptr Waitable; waitAll: int32;
                             ms: DWORD): DWORD
  {.importc: "WaitForMultipleObjects".}

{.push dynlib: "ntdll".}

proc ntQueryVolumeInformationFileRaw(h: WinFileHandle; iosb: ptr IoStatusBlock; info: pointer;
                                     length: uint32; cls: int32): int32
  {.importc: "NtQueryVolumeInformationFile".}

proc ntQueryInformationFileRaw(h: WinFileHandle; iosb: ptr IoStatusBlock; info: pointer;
                               length: uint32; cls: int32): int32
  {.importc: "NtQueryInformationFile".}

proc ntOpenSymbolicLinkObjectRaw(h: ptr LinkHandle; access: uint32;
                                  attrs: ptr ObjectAttributes): int32
  {.importc: "NtOpenSymbolicLinkObject".}

proc ntQuerySymbolicLinkObjectRaw(h: LinkHandle; target: ptr UnicodeString;
                                     returned: ptr uint32): int32
  {.importc: "NtQuerySymbolicLinkObject".}

proc ntQuerySystemInformationRaw(cls: int32; info: pointer; length: uint32;
                                 returned: ptr uint32): int32
  {.importc: "NtQuerySystemInformation".}

proc ntQueryObjectRaw(h: WinFileHandle; cls: int32; info: pointer; length: uint32;
                      returned: ptr uint32): int32
  {.importc: "NtQueryObject".}

proc ntQueryInformationProcessRaw(p: OpenedProcess; cls: int32; info: pointer; length: uint32;
                                  returned: ptr uint32): int32
  {.importc: "NtQueryInformationProcess".}

proc rtlNtStatusToDosError*(status: NtStatus): DWORD
  {.importc: "RtlNtStatusToDosError".}
  ## ERROR_MR_MID_NOT_FOUND (317) for a status with no Win32 equivalent.

{.pop.}

proc ntQueryVolumeInformationFile*(h: WinFileHandle; iosb: ptr IoStatusBlock; info: pointer;
                                   length: uint32; cls: NtFsClass): NtStatus =
  NtStatus(cast[uint32](ntQueryVolumeInformationFileRaw(h, iosb, info, length, int32(ord(cls)))))

proc ntQueryInformationFile*(h: WinFileHandle; iosb: ptr IoStatusBlock; info: pointer;
                             length: uint32; cls: NtFileClass): NtStatus =
  NtStatus(cast[uint32](ntQueryInformationFileRaw(h, iosb, info, length, int32(ord(cls)))))

proc ntOpenSymbolicLinkObject*(h: ptr LinkHandle; access: uint32;
                               attrs: ptr ObjectAttributes): NtStatus =
  NtStatus(cast[uint32](ntOpenSymbolicLinkObjectRaw(h, access, attrs)))

proc ntQuerySymbolicLinkObject*(h: LinkHandle; target: ptr UnicodeString;
                                returned: ptr uint32): NtStatus =
  NtStatus(cast[uint32](ntQuerySymbolicLinkObjectRaw(h, target, returned)))

proc ntQuerySystemInformation*(cls: int32; info: pointer; length: uint32;
                               returned: ptr uint32): NtStatus =
  NtStatus(cast[uint32](ntQuerySystemInformationRaw(cls, info, length, returned)))

proc ntQueryInformationProcess*(p: OpenedProcess; cls: int32; info: pointer; length: uint32;
                                returned: ptr uint32): NtStatus =
  ## ProcessBasicInformation (processBasicInformationClass) names the parent pid.
  NtStatus(cast[uint32](ntQueryInformationProcessRaw(p, cls, info, length, returned)))

proc ntQueryObject*(h: WinFileHandle; cls: int32; info: pointer; length: uint32;
                    returned: ptr uint32): NtStatus =
  ## ObjectNameInformation blocks for as long as a synchronous I/O on the handle
  ## is in flight (the file object's lock): call it only on a worker the caller
  ## can abandon (holders.nim), and only after GetFileType said disk.
  NtStatus(cast[uint32](ntQueryObjectRaw(h, cls, info, length, returned)))

{.push dynlib: "virtdisk".}

proc getStorageDependencyInformation*(h: WinFileHandle; flags: DWORD; size: uint32;
                                      info: pointer; used: ptr uint32): DWORD
  {.importc: "GetStorageDependencyInformation".}

{.pop.}

{.push dynlib: "user32".}

proc getProcessWindowStation*(): WindowStation
  {.importc: "GetProcessWindowStation".}

proc getUserObjectInformationW*(obj: WindowStation; index: int32; info: pointer;
                                length: DWORD; needed: ptr DWORD): int32
  {.importc: "GetUserObjectInformationW".}

{.pop.}

{.push dynlib: "shell32".}

proc shellExecuteExW*(info: ptr ShellExecuteInfo): int32 {.importc: "ShellExecuteExW".}
  ## FALSE with the last error on failure; with SEE_MASK_NOCLOSEPROCESS a TRUE may
  ## still leave hProcess NULL, which the caller treats as a failure.

proc commandLineToArgvW*(cmd: pointer; argc: ptr int32): ptr UncheckedArray[ptr UncheckedArray[uint16]]
  {.importc: "CommandLineToArgvW".}

{.pop.}

{.push dynlib: "ole32".}

# Like every dynlib push in this file, this resolves ole32 when the program starts
# and not on the first call, so ole32 loads eagerly in every run: the accepted cost
# RFC-0009 (s3c-decl) states, paid for the one launcher that needs COM.
proc coInitializeEx*(reserved: pointer; coInit: DWORD): int32 {.importc: "CoInitializeEx".}
  ## An HRESULT: S_OK (0), S_FALSE (1, already initialised on this thread) or a failure (negative).

{.pop.}

{.push dynlib: "secur32".}

# Like every dynlib push in this file, this resolves secur32 when the program starts
# and not on the first call, so secur32 loads eagerly in every run, as ole32 does:
# the accepted cost of the one lookup of the account's name (RFC-0009 s3e).
proc getUserNameExW*(format: int32; buf: pointer; size: ptr uint32): uint8
  {.importc: "GetUserNameExW".}
  ## A BOOLEAN. Fails with ERROR_MORE_DATA and the size needed (with the NUL) when
  ## the buffer is short; on success the size is the count written, without the NUL.

{.pop.}

{.push dynlib: "setupapi".}

proc setupDiGetClassDevsW*(classGuid: pointer; enumerator: pointer; hwnd: pointer;
                           flags: DWORD): DevInfo
  {.importc: "SetupDiGetClassDevsW".}

proc setupDiEnumDeviceInterfaces*(devs: DevInfo; devInfo: pointer; classGuid: pointer;
                                  index: DWORD; data: pointer): int32
  {.importc: "SetupDiEnumDeviceInterfaces".}

proc setupDiGetDeviceInterfaceDetailW*(devs: DevInfo; data: pointer; detail: pointer;
                                       size: DWORD; required: ptr DWORD;
                                       devInfo: pointer): int32
  {.importc: "SetupDiGetDeviceInterfaceDetailW".}

proc setupDiDestroyDeviceInfoList*(devs: DevInfo): int32
  {.importc: "SetupDiDestroyDeviceInfoList".}

{.pop.}

{.push dynlib: "advapi32".}

proc openProcessToken*(process: ProcessHandle; access: DWORD; token: ptr TokenHandle): int32
  {.importc: "OpenProcessToken".}

proc getTokenInformation*(token: TokenHandle; infoClass: uint32; info: pointer;
                          infoLen: DWORD; returned: ptr DWORD): int32
  {.importc: "GetTokenInformation".}

proc lookupPrivilegeValueW*(systemName, name: pointer; luid: ptr Luid): int32
  {.importc: "LookupPrivilegeValueW".}

proc adjustTokenPrivileges*(token: TokenHandle; disableAll: int32; newState: ptr TokenPrivileges;
                            bufLen: DWORD; previous: pointer; returned: ptr DWORD): int32
  {.importc: "AdjustTokenPrivileges".}
  ## Succeeds with ERROR_NOT_ALL_ASSIGNED as the last error when the token does not
  ## hold a privilege asked for, so the last error is part of the answer.

proc convertSidToStringSidW*(sid: pointer; str: ptr pointer): int32
  {.importc: "ConvertSidToStringSidW".}
  ## On success `str` is a NUL-terminated UTF-16 string the caller frees with LocalFree.

proc regGetValueW*(hkey: pointer; subKey, value: pointer; flags: DWORD; kind: ptr DWORD;
                   data: pointer; size: ptr DWORD): int32
  {.importc: "RegGetValueW".}

{.pop.}

{.pop.}

proc getFinalPathNameByHandleW*(h: WinFileHandle; buf: pointer; bufLen: DWORD;
                                flags: DWORD): DWORD
  {.importc: "GetFinalPathNameByHandleW".}

proc getComputerNameExW*(nameType: DWORD; buf: pointer; size: ptr DWORD): int32
  {.importc: "GetComputerNameExW".}
  ## Fails with ERROR_MORE_DATA and the size needed (with the NUL) when the buffer
  ## is short; on success the size is the count written, without the NUL.

proc getCurrentDirectoryW*(bufLen: DWORD; buf: pointer): DWORD
  {.importc: "GetCurrentDirectoryW".}

proc getModuleFileNameW*(module: pointer; buf: pointer; size: DWORD): DWORD
  {.importc: "GetModuleFileNameW".}

proc netShareGetInfo*(server: pointer; netName: pointer; level: DWORD; buf: ptr pointer): DWORD
  {.importc: "NetShareGetInfo", dynlib: "netapi32".}
  ## Level 2 names the share's local path, and takes an administrator.

proc netApiBufferFree*(buf: pointer): DWORD
  {.importc: "NetApiBufferFree", dynlib: "netapi32".}
