## The two kinds of status a Win32 call answers with, as types that cannot be
## mixed: a Win32 error code (GetLastError, a DWORD) and an NTSTATUS (an Nt call's
## return, whose high bit says it failed). Each code windd names has one spelling
## here. Imports nothing from Win32: a pure module can state and compare a code
## without reaching a call.

include "warnings.inc"
include "strict.inc"

{.push raises: [], tags: [], noSideEffect.}

type
  Win32Code* = distinct uint32
  NtStatus* = distinct uint32

func `==`*(a, b: Win32Code): bool {.borrow.}
func `$`*(a: Win32Code): string {.borrow.}
func `==`*(a, b: NtStatus): bool {.borrow.}

const
  errSuccess* = Win32Code(0)
  errInvalidFunction* = Win32Code(1)
  errFileNotFound* = Win32Code(2)
  errPathNotFound* = Win32Code(3)
  errAccessDenied* = Win32Code(5)
  errInvalidHandle* = Win32Code(6)
  errHandleEof* = Win32Code(38)
  errNotEnoughMemory* = Win32Code(8)
  errWriteProtect* = Win32Code(19)
  errNoMoreFiles* = Win32Code(18)
  errSharingViolation* = Win32Code(32)
  errLockViolation* = Win32Code(33)
  errNotSupported* = Win32Code(50)
  errFileExists* = Win32Code(80)
  errInvalidParameter* = Win32Code(87)
  errInsufficientBuffer* = Win32Code(122)
  errAlreadyExists* = Win32Code(183)
  errMoreData* = Win32Code(234)
  errNoMoreItems* = Win32Code(259)
  errIoIncomplete* = Win32Code(996)
  errOperationAborted* = Win32Code(995)
  errIoPending* = Win32Code(997)
  errIoDevice* = Win32Code(1117)
  errNotFound* = Win32Code(1168)

  STATUS_PENDING* = NtStatus(0x103'u32)
  STATUS_BUFFER_OVERFLOW* = NtStatus(0x80000005'u32)
  STATUS_INFO_LENGTH_MISMATCH* = NtStatus(0xC0000004'u32)
  STATUS_ACCESS_DENIED* = NtStatus(0xC0000022'u32)
  STATUS_BUFFER_TOO_SMALL* = NtStatus(0xC0000023'u32)
  STATUS_INVALID_HANDLE* = NtStatus(0xC0000008'u32)
  STATUS_CANCELLED* = NtStatus(0xC0000120'u32)
  STATUS_OBJECT_NAME_NOT_FOUND* = NtStatus(0xC0000034'u32)
  STATUS_OBJECT_PATH_NOT_FOUND* = NtStatus(0xC000003A'u32)

func ntFailed*(s: NtStatus): bool =
  ## The severity bit: an error or a warning. What an NTSTATUS read as a signed
  ## integer called negative.
  (uint32(s) and 0x80000000'u32) != 0

func ntOk*(s: NtStatus): bool =
  ## Success, or the warning that a long name was truncated into the buffer.
  not ntFailed(s) or s == STATUS_BUFFER_OVERFLOW

func ntAnswers*(s: NtStatus; mayTruncate: bool): bool =
  ## Whether a query's status is an answer. A structure that ends in a name may be
  ## cut to its buffer (STATUS_BUFFER_OVERFLOW); in a fixed-size one the same
  ## status means the reply did not fit, and its bytes are not the structure.
  if s == STATUS_BUFFER_OVERFLOW: mayTruncate else: ntOk(s)
