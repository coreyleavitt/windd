# New-FixedVhd.ps1 - fixed-format VHD fixture builder (RFC-0001 s7).
#
# Dot-source it:   . "$PSScriptRoot\New-FixedVhd.ps1"
#
# A fixed VHD is the raw payload followed by a 512-byte footer, so a fixture
# has known contents without windd ever writing to a device. Attach it
# read-only (Mount-TestVhd) so Windows mounts nothing writable on it.
#
#   Get-VhdChs -SizeBytes n                     spec CHS algorithm
#   New-VhdFooter -SizeBytes n [-UniqueId b[16]] [-Timestamp u32]
#   New-FixedVhd -Path p -Payload b[] | -PayloadFile f | -ZeroBytes n
#   New-FormattedVhd -Path p -SizeBytes n [-FileSystem NTFS|FAT32|exFAT]
#                    [-PartitionOffset o] [-Label s] [-KnownFile f] [-KnownBytes b[]]
#                                               formatted volume (NTFS by default); needs elevation
#                                               (FAT32 needs a volume of at least ~33 MiB).
#                                               The partition starts at o (0: Windows' default),
#                                               the label is s (WINDDFIX) and the volume holds f
#                                               (known.bin) with b (a fixed 64 KiB pattern); the
#                                               defaults give the fixture every gate shares, the
#                                               parameters a second one that differs from it
#                                               (RFC-0002 s11's image). The result also carries
#                                               ClusterBytes and KnownExtents, the known file's
#                                               data as absolute byte ranges on the disk (fsutil
#                                               file queryExtents), for a byte-exact check that
#                                               survives a mount.
#   Mount-TestVhd -Path p [-ReadWrite] [-WaitForVolume]
#       returns [pscustomobject]@{ Number; Volume } where Volume is
#       @{ Path; DriveLetter } or $null
#   Dismount-TestVhd -Path p
#   Read-VhdSlice -Path p -Offset o -Length n   the oracle for a volume image

Import-Module (Join-Path $PSScriptRoot 'HostGuards.psm1')

$script:VhdEpoch =[DateTime]::new(2000, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)
$script:MinPayload = 3MB

function Resolve-FullPath([string] $p) {
  $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($p)
}

# Payload-sized arrays must never be sliced with $a[x..y]: PowerShell
# materialises the whole index range (133 million elements for 127 MiB).
#   Test-BytesEqual a aOff b bOff len   span comparison, no copy
#   Get-ByteRange a off len             Array.Copy into a sized buffer
if (-not ('WinddBytes' -as [type])) {
  Add-Type -Language CSharp -TypeDefinition @'
using System;
public static class WinddBytes {
  public static bool Equal(byte[] a, int ao, byte[] b, int bo, int len) {
    return new ReadOnlySpan<byte>(a, ao, len).SequenceEqual(new ReadOnlySpan<byte>(b, bo, len));
  }
}
'@
}
function Test-BytesEqual([byte[]] $A, [int] $AOffset, [byte[]] $B, [int] $BOffset, [int] $Length) {
  [WinddBytes]::Equal($A, $AOffset, $B, $BOffset, $Length)
}
function Get-ByteRange([byte[]] $Bytes, [int] $Offset, [int] $Length) {
  $r = New-Object byte[] $Length
  [Array]::Copy($Bytes, $Offset, $r, 0, $Length)
  , $r
}

# CHS per the "Virtual Hard Disk Image Format Specification" v1.0, appendix
# "CHS Calculation". All divisions are integer divisions.
function Get-VhdChs {
  param([Parameter(Mandatory)][uint64] $SizeBytes)
  [long] $total = [long] ($SizeBytes / 512)
  if ($total -gt 65535 * 16 * 255) { $total = 65535 * 16 * 255 }
  if ($total -ge 65535 * 16 * 63) {
    $spt = 255; $heads = 16
    $cth = [long][Math]::Floor($total / $spt)
  } else {
    $spt = 17
    $cth = [long][Math]::Floor($total / $spt)
    $heads = [long][Math]::Floor(($cth + 1023) / 1024)
    if ($heads -lt 4) { $heads = 4 }
    if ($cth -ge $heads * 1024 -or $heads -gt 16) {
      $spt = 31; $heads = 16
      $cth = [long][Math]::Floor($total / $spt)
    }
    if ($cth -ge $heads * 1024) {
      $spt = 63; $heads = 16
      $cth = [long][Math]::Floor($total / $spt)
    }
  }
  [pscustomobject]@{
    Cylinders = [int][Math]::Floor($cth / $heads)
    Heads = [int] $heads
    SectorsPerTrack = [int] $spt
  }
}

function Set-BigEndian([byte[]] $buf, [int] $off, [uint64] $value, [int] $len) {
  for ($i = 0; $i -lt $len; $i++) {
    $buf[$off + $len - 1 - $i] = [byte](($value -shr (8 * $i)) -band 0xFF)
  }
}

function New-VhdFooter {
  param(
    [Parameter(Mandatory)][uint64] $SizeBytes,
    [byte[]] $UniqueId,
    [Nullable[uint32]] $Timestamp
  )
  if (-not $UniqueId) { $UniqueId = [Guid]::NewGuid().ToByteArray() }
  if ($UniqueId.Length -ne 16) { throw 'UniqueId must be 16 bytes' }
  if ($null -eq $Timestamp) {
    $Timestamp = [uint32]([DateTime]::UtcNow - $script:VhdEpoch).TotalSeconds
  }
  $chs = Get-VhdChs -SizeBytes $SizeBytes
  $f = New-Object byte[] 512
  [Text.Encoding]::ASCII.GetBytes('conectix').CopyTo($f, 0)         # cookie
  Set-BigEndian $f 8 2 4                                            # features: reserved bit
  Set-BigEndian $f 12 0x00010000 4                                  # file format version
  Set-BigEndian $f 16 ([uint64]::MaxValue) 8                        # data offset: fixed disk
  Set-BigEndian $f 24 $Timestamp 4                                  # seconds since 2000-01-01 UTC
  [Text.Encoding]::ASCII.GetBytes('wndd').CopyTo($f, 28)            # creator application
  Set-BigEndian $f 32 0x00010000 4                                  # creator version
  [Text.Encoding]::ASCII.GetBytes('Wi2k').CopyTo($f, 36)            # creator host OS
  Set-BigEndian $f 40 $SizeBytes 8                                  # original size
  Set-BigEndian $f 48 $SizeBytes 8                                  # current size
  Set-BigEndian $f 56 $chs.Cylinders 2
  $f[58] = [byte] $chs.Heads
  $f[59] = [byte] $chs.SectorsPerTrack
  Set-BigEndian $f 60 2 4                                           # disk type: fixed
  $UniqueId.CopyTo($f, 68)
  $f[84] = 0                                                        # saved state
  [uint64] $sum = 0
  foreach ($b in $f) { $sum += $b }                                 # checksum field is still zero
  Set-BigEndian $f 64 ([uint64]4294967295 - ($sum -band 4294967295)) 4
  , $f
}

function New-FixedVhd {
  [CmdletBinding(DefaultParameterSetName = 'Bytes')]
  param(
    [Parameter(Mandatory)][string] $Path,
    [Parameter(Mandatory, ParameterSetName = 'Bytes')][byte[]] $Payload,
    [Parameter(Mandatory, ParameterSetName = 'File')][string] $PayloadFile,
    # Zero-filled payload of this many bytes (used by New-FormattedVhd).
    [Parameter(Mandatory, ParameterSetName = 'Zero')][uint64] $ZeroBytes
  )
  $full = Resolve-FullPath $Path
  switch ($PSCmdlet.ParameterSetName) {
    'Bytes' { $length = [uint64] $Payload.Length; $head = $Payload }
    'Zero' { $length = $ZeroBytes; $head = New-Object byte[] 512 }
    'File' {
      $src = Resolve-FullPath $PayloadFile
      if ($src -ieq $full) { throw 'PayloadFile and Path must differ' }
      $length = [uint64] ([IO.FileInfo] $src).Length
      $fs = [IO.File]::OpenRead($src)
      try {
        $head = New-Object byte[] ([Math]::Min(512, $length))
        [void] $fs.Read($head, 0, $head.Length)
      } finally { $fs.Dispose() }
    }
  }
  if ($length -lt $script:MinPayload) { throw "payload is $length bytes; the minimum is 3 MiB" }
  if ($length % 512 -ne 0) { throw "payload length $length is not a multiple of 512" }
  if ($head[510] -eq 0x55 -and $head[511] -eq 0xAA) {
    throw 'sector 0 ends in 0x55AA; Windows would see an MBR'
  }
  $footer = New-VhdFooter -SizeBytes $length

  $out = [IO.File]::Open($full, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::None)
  try {
    switch ($PSCmdlet.ParameterSetName) {
      'Bytes' { $out.Write($Payload, 0, $Payload.Length) }
      'Zero' { $out.SetLength([long] $length) ; [void] $out.Seek(0, [IO.SeekOrigin]::End) }
      'File' {
        $in = [IO.File]::OpenRead($src)
        try { $in.CopyTo($out) } finally { $in.Dispose() }
      }
    }
    $out.Write($footer, 0, 512)
  } finally { $out.Dispose() }
  Get-Item -LiteralPath $full
}

function Mount-TestVhd {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string] $Path,
    [switch] $ReadWrite,
    [switch] $WaitForVolume
  )
  $full = Resolve-FullPath $Path
  $access = if ($ReadWrite) { 'ReadWrite' } else { 'ReadOnly' }
  Mount-DiskImage -ImagePath $full -StorageType VHD -Access $access | Out-Null

  # Once the image is attached, a failure below must not leave it attached for
  # the caller (which never received a handle to detach it by).
  try {
    $deadline = [DateTime]::UtcNow.AddSeconds(30)
    $number = $null
    while ([DateTime]::UtcNow -lt $deadline) {
      $img = Get-DiskImage -ImagePath $full
      $np = $img.PSObject.Properties['Number']
      if ($img.Attached -and $np -and $null -ne $np.Value) { $number = [int] $np.Value; break }
      Start-Sleep -Milliseconds 250
    }
    if ($null -eq $number) { throw "timed out waiting for $full to attach" }

    $volume = $null
    if ($WaitForVolume) {
      while ([DateTime]::UtcNow -lt $deadline) {
        $v = Get-Partition -DiskNumber $number -ErrorAction SilentlyContinue |
          Get-Volume -ErrorAction SilentlyContinue | Where-Object { $_.Path } | Select-Object -First 1
        if ($v) {
          $letter = if ($v.DriveLetter) { "$($v.DriveLetter):" } else { $null }
          $volume = [pscustomobject]@{ Path = $v.Path; DriveLetter = $letter }
          break
        }
        Start-Sleep -Milliseconds 250
      }
      if (-not $volume) { throw "timed out waiting for a volume on disk $number" }
    }
  } catch {
    $why = $_
    try { Dismount-TestVhd -Path $full } catch { Write-Warning "Mount-TestVhd: detach after failure: $($_.Exception.Message)" }
    throw $why
  }
  [pscustomobject]@{ Number = $number; Volume = $volume }
}

# Throws unless disk $DiskNumber is the fixed VHD at $Path (it is attached as
# that number, is file-backed virtual, and has the payload's size). Called
# immediately before each step that writes to the disk: the number came from a
# query made some time ago and a disk number can be reused.
function Assert-VhdDisk {
  [CmdletBinding()]
  param([Parameter(Mandatory)][string] $Path, [Parameter(Mandatory)][int] $DiskNumber, [Parameter(Mandatory)][uint64] $SizeBytes)
  $full = Resolve-FullPath $Path
  $img = Get-DiskImage -ImagePath $full -ErrorAction Stop
  $np = $img.PSObject.Properties['Number']
  $imageNumber = if ($img.Attached -and $np) { $np.Value } else { $null }
  $disk = Get-Disk -Number $DiskNumber -ErrorAction Stop
  $bad = @(Test-VhdDiskIdentity -Disk $disk -ImageNumber $imageNumber -DiskNumber $DiskNumber -SizeBytes $SizeBytes)
  if ($bad.Count -gt 0) { throw "refusing to write to disk ${DiskNumber}: $($bad -join '; ')" }
}

function Dismount-TestVhd {
  [CmdletBinding()]
  param([Parameter(Mandatory)][string] $Path)
  $full = Resolve-FullPath $Path
  # No file, nothing can be attached. Any other query failure is real: it is
  # retried, then thrown, never read as "detached" (that would leave the image
  # mounted for the next run).
  if (-not (Test-Path -LiteralPath $full)) { return }
  $img = $null
  for ($try = 1; $try -le 3; $try++) {
    try { $img = Get-DiskImage -ImagePath $full -ErrorAction Stop; break }
    catch {
      if ($try -eq 3) { throw "cannot query the attach state of ${full}: $($_.Exception.Message)" }
      Start-Sleep -Milliseconds 500
    }
  }
  if ($img.Attached) { Dismount-DiskImage -ImagePath $full | Out-Null }
}

function Read-VhdSlice {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string] $Path,
    [Parameter(Mandatory)][uint64] $Offset,
    [Parameter(Mandatory)][uint64] $Length
  )
  $fs = [IO.File]::Open((Resolve-FullPath $Path), [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
  try {
    [void] $fs.Seek([long] $Offset, [IO.SeekOrigin]::Begin)
    $buf = New-Object byte[] ([int] $Length)
    $got = 0
    while ($got -lt $buf.Length) {
      $n = $fs.Read($buf, $got, $buf.Length - $got)
      if ($n -le 0) { throw 'short read from VHD file' }
      $got += $n
    }
    , $buf
  } finally { $fs.Dispose() }
}

function New-FormattedVhd {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string] $Path,
    [Parameter(Mandatory)][uint64] $SizeBytes,
    [ValidateSet('NTFS', 'FAT32', 'exFAT')][string] $FileSystem = 'NTFS',
    # 0: New-Partition's default alignment. Anything else is passed as -Offset.
    [uint64] $PartitionOffset = 0,
    [string] $Label = 'WINDDFIX',
    [string] $KnownFile = 'known.bin',
    [byte[]] $KnownBytes
  )
  New-FixedVhd -Path $Path -ZeroBytes $SizeBytes | Out-Null
  $known = $KnownBytes
  if (-not $known) {
    $known = New-Object byte[] 65536
    for ($i = 0; $i -lt $known.Length; $i++) { $known[$i] = [byte](($i * 7 + 13) -band 0xFF) }
  }

  $m = Mount-TestVhd -Path $Path -ReadWrite
  try {
    $n = $m.Number
    Assert-VhdDisk -Path $Path -DiskNumber $n -SizeBytes $SizeBytes
    $disk = Get-Disk -Number $n
    if ($disk.IsOffline) { Set-Disk -Number $n -IsOffline $false }
    if ($disk.IsReadOnly) { Set-Disk -Number $n -IsReadOnly $false }
    Assert-VhdDisk -Path $Path -DiskNumber $n -SizeBytes $SizeBytes
    Initialize-Disk -Number $n -PartitionStyle MBR
    Assert-VhdDisk -Path $Path -DiskNumber $n -SizeBytes $SizeBytes
    $part = if ($PartitionOffset -eq 0) {
      New-Partition -DiskNumber $n -UseMaximumSize -AssignDriveLetter
    } else {
      New-Partition -DiskNumber $n -Offset $PartitionOffset -UseMaximumSize -AssignDriveLetter
    }
    if ($part.DiskNumber -ne $n) { throw "new partition is on disk $($part.DiskNumber), not the VHD disk $n; not formatting it" }
    Assert-VhdDisk -Path $Path -DiskNumber $n -SizeBytes $SizeBytes
    Format-Volume -Partition $part -FileSystem $FileSystem -NewFileSystemLabel $Label -Confirm:$false -Force | Out-Null
    $part = Get-Partition -DiskNumber $n -PartitionNumber $part.PartitionNumber
    if (-not $part.DriveLetter) { throw 'formatted partition has no drive letter' }
    $knownPath = "$($part.DriveLetter):\$KnownFile"
    [IO.File]::WriteAllBytes($knownPath, $known)
    # Where the known file's data lies on the disk, as absolute byte ranges:
    # fsutil's retrieval pointers (FSCTL_GET_RETRIEVAL_POINTERS, one line per
    # extent, `VCN: 0x.. Clusters: 0x.. LCN: 0x..`) times the cluster size, from
    # the partition's start. A gate that images this volume onto a disk can
    # then compare those bytes alone, since a mount rewrites NTFS's own
    # metadata but never a file's allocated clusters (RFC-0002 s11). Empty when
    # fsutil printed nothing the pattern reads; the raw text is kept beside it.
    $clusterBytes = [uint64] (Get-Volume -DriveLetter $part.DriveLetter).AllocationUnitSize
    $extentText = @(& fsutil.exe file queryExtents $knownPath 2>&1 | ForEach-Object { "$_" })
    $extents = @()
    foreach ($l in $extentText) {
      if ($l -match 'VCN:\s*0x(?<vcn>[0-9a-fA-F]+)\s+Clusters:\s*0x(?<n>[0-9a-fA-F]+)\s+LCN:\s*0x(?<lcn>[0-9a-fA-F]+)') {
        $extents += [pscustomobject]@{
          Offset = [uint64] $part.Offset + [Convert]::ToUInt64($Matches.lcn, 16) * $clusterBytes
          Length = [Convert]::ToUInt64($Matches.n, 16) * $clusterBytes
        }
      }
    }
    [pscustomobject]@{
      Path = (Resolve-FullPath $Path)
      PartitionOffset = [uint64] $part.Offset
      PartitionSize = [uint64] $part.Size
      Label = $Label
      KnownFile = $KnownFile
      KnownBytes = $known
      ClusterBytes = $clusterBytes
      KnownExtents = $extents
      KnownExtentsText = $extentText
    }
  } finally {
    Dismount-TestVhd -Path $Path
  }
}
