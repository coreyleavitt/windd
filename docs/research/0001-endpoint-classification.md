# Classifying an opened object: file, directory or device

Research for RFC-0001 s6, 2026-10-26. Labels: *documented* means Microsoft Learn or WDK text, or Microsoft-published source (the FastFAT sample). *Reimpl.* means ReactOS or Wine source. *Empirical* means a field report, verified by windd's own gates.

## Mechanism
- **CreateFileW with dwDesiredAccess = 0.** CreateFileW adds SYNCHRONIZE | FILE_READ_ATTRIBUTES. When the remaining name is empty, the I/O manager performs a *direct device open*: no filesystem takes part, and no mount or verify happens (reimpl.: ReactOS `IopParseDevice`). Microsoft's own DeviceIoControl sample opens `\\.\PhysicalDrive0` this way without elevation (documented).
- **Queries on a direct device open.** Only `FileFsDeviceInformation` can be queried; everything else fails with STATUS_INVALID_DEVICE_REQUEST, which maps to error 1 (documented: ZwQueryVolumeInformationFile).
- **Device types.** `FileFsDeviceInformation` (FS_INFORMATION_CLASS 4) returns `FILE_FS_DEVICE_INFORMATION { DeviceType, Characteristics }`. A regular file on NTFS also reports FILE_DEVICE_DISK (7), so DeviceType alone cannot separate a file from a raw disk or volume (documented: "FILE_DEVICE_DISK covers disk partitions and any object that appears as a disk").
- **DeviceType values:** DISK 0x07, CD_ROM 0x02, DVD 0x33, VIRTUAL_DISK 0x24, TAPE 0x1F, NAMED_PIPE 0x11, NULL 0x15, CONSOLE 0x50, DISK_FILE_SYSTEM 0x08, NETWORK_FILE_SYSTEM 0x14, UNKNOWN 0x22.
- **Volume opens have no file name.** A volume or device file object has an empty FileName. FastFAT `create.c` treats `FileName.Length == 0` as a volume open and rejects file-information queries on one (documented sample). So `FileNameInformation`, `FileStandardInformation` and `FileFsAttributeInformation` all fail on raw disk, volume and partition handles, and all succeed on a file or directory.
- **Reparse points are followed.** Without FILE_FLAG_OPEN_REPARSE_POINT the open follows symlinks, junctions and mount points. A mount point can name a device (`\??\Volume{GUID}\`, ImDisk's `\Device\ImDiskN`), so a link to `\??\PhysicalDrive0` resolves to the device object. Classifying the opened object therefore covers every spelling.
- **GetFileType cannot decide.** It is a map over FsDeviceInformation and returns FILE_TYPE_DISK for raw volumes and disks as well as files (reimpl.: Wine kernelbase). It is useful only as a PIPE/CHAR pre-filter.
- **The console is the exception.** A zero-access open of `CON` fails with ERROR_INVALID_PARAMETER.

## The rule windd implements
Probe: `CreateFileW(path, 0, SHARE_READ|WRITE|DELETE, nil, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS)`, without OPEN_REPARSE_POINT, so the probe sees what the write open will reach. Then:
1. `NtQueryVolumeInformationFile(FileFsDeviceInformation = 4)`:
   - 0x11 is a pipe: refuse.
   - 0x15 is the null device.
   - Anything outside {0x07, 0x02, 0x33, 0x24, 0x1F, 0x2D, 0x08, 0x03, 0x09, 0x14} is a character device: refuse. This includes the console (0x50) and UNKNOWN (0x22).
2. `NtQueryVolumeInformationFile(FileFsAttributeInformation = 5)`, `NtQueryInformationFile(FileStandardInformation = 5)` and `NtQueryInformationFile(FileNameInformation = 9)`:
   - If all three succeed and FileNameLength > 0, it is a filesystem object. `Directory` TRUE makes it a directory; otherwise it is a regular file.
   - Any failure means a storage device (disk, volume, partition, CD/DVD): refuse it as a target.
3. Optional positive confirmation, for messages only: `IOCTL_STORAGE_GET_DEVICE_NUMBER` (0x002D1080, FILE_ANY_ACCESS) succeeds only on a device or volume open.

## The race between probe and write
A link can be repointed between the probe and the write open. windd closes this as follows:
- The write open never truncates (OPEN_ALWAYS, CREATE_NEW or OPEN_EXISTING; never CREATE_ALWAYS or TRUNCATE_EXISTING). Length changes go through FileEndOfFileInformation after planning.
- Step 2 runs again on the write handle before the first write. A write handle to a volume is a filesystem DASD open, so FileFsAttributeInformation may now succeed; the discriminators that stay reliable are FileNameInformation (empty) and FileStandardInformation.
- When the probe found an existing file, the write handle must have the same `FileIdInfo` (class 18: VolumeSerialNumber plus a 128-bit FileId).
- CREATE_NEW alone protects nothing, because device drivers ignore the disposition.

## Sources
- Microsoft Learn: CreateFileW; ZwQueryVolumeInformationFile; FILE_FS_DEVICE_INFORMATION; Specifying Device Types; DEVICE_OBJECT; Calling DeviceIoControl; IOCTL_STORAGE_GET_DEVICE_NUMBER; FILE_ID_INFO; GetFileType; "Determining whether a directory is a mounted folder".
- Windows-driver-samples, filesys/fastfat: `create.c`, `fileinfo.c`, `volinfo.c`, `devctrl.c`.
- ReactOS: `ntoskrnl/io/iomgr/file.c` (IopParseDevice) and `iofunc.c`; `kernel32/client/file/create.c`.
- Wine: `dlls/kernelbase/file.c` (GetFileType).
- Go: `src/os/stat_windows.go` and `types_windows.go`. Rust: `library/std/src/sys/fs/windows.rs`.
- Python tracker messages by eryksun: bpo msg289517, msg313463, msg261569.
- Project Zero symboliclink-testing-tools; the ImDisk API docs.
