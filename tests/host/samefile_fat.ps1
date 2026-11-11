# samefile_fat.ps1 - the same-file refusal on filesystems without FileIdInfo
# (RFC-0001 "Endpoints", Files): FAT32 and exFAT answer only
# GetFileInformationByHandle, so identity comes from the volume serial and the
# file index, and the trace's open line says `id=index`. Requires elevation and
# bin\windd.exe (dev.ps1 build).
#
# Each fixture is a small fixed VHD formatted with the file system, attached
# read-write and detached in `finally`. One line per vector; ends with
# SAMEFILE-FAT: PASS.
#
# Mutation note (host only): making fileId() in src/windd/probe.nim return no
# identity when FileIdInfo fails (dropping the GetFileInformationByHandle
# fallback) is caught here and by no container test, because NTFS always
# answers FileIdInfo. Without the fallback windd refuses these copies for an
# unestablished identity, so "different file copies byte-exact" fails with
# exit 1, and the same-file vectors fail on the missing id=index and on the
# message (the refusal then names the identity, not the same file).
$ErrorActionPreference = 'Stop'

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  [Console]::Error.WriteLine('samefile_fat: this script must run from an elevated shell')
  exit 1
}
. "$PSScriptRoot\New-FixedVhd.ps1"

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$exe = Join-Path $repo 'bin\windd.exe'
Import-Module "$PSScriptRoot\WinddBuild.psm1" -Force
Import-Module "$PSScriptRoot\HostRun.psm1" -Force
Assert-WinddBuild -Exe $exe -Repo $repo | Out-Null
$results = Join-Path $repo 'testresults'
[IO.Directory]::CreateDirectory($results) | Out-Null

$failures = 0
function Vector([string] $name, [bool] $ok, [string] $detail = '') {
  if ($ok) { Write-Host "ok   $name" }
  else {
    Write-Host "FAIL $name $detail"
    $script:failures++
  }
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('windd-samefile-' + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($tmp) | Out-Null
Initialize-HostRun -Exe $exe -Tmp $tmp -Results $results -Prefix 'samefile_fat'

# The id= key of the role's single open line, or $null.
function Get-OpenId($run, [string] $role) {
  $o = Get-TraceLine $run "open role=$role "
  if ($o.Count -ne 1) { return $null }
  Get-Field $o[0] 'id'
}

function Get-Sha([string] $path) {
  (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
}

function Test-FileSystem([string] $fs) {
  $vhd = Join-Path $tmp "$fs.vhd"
  try {
    New-FormattedVhd -Path $vhd -SizeBytes (100MB) -FileSystem $fs | Out-Null
    $m = Mount-TestVhd -Path $vhd -ReadWrite -WaitForVolume
    $letter = $m.Volume.DriveLetter
    if (-not $letter) {
      $part = Get-Partition -DiskNumber $m.Number | Where-Object { $_.Type -ne 'Reserved' } | Select-Object -First 1
      Add-PartitionAccessPath -DiskNumber $m.Number -PartitionNumber $part.PartitionNumber -AssignDriveLetter
      $letter = "$((Get-Partition -DiskNumber $m.Number -PartitionNumber $part.PartitionNumber).DriveLetter):"
    }
    $root = "$letter\"

    $name = 'Same_File.bin'
    $file = Join-Path $root $name
    $bytes = New-Object byte[] (3MB + 17)
    (New-Object Random 12).NextBytes($bytes)
    [IO.File]::WriteAllBytes($file, $bytes)
    $before = Get-Sha $file

    $spellings = @(
      @{ Label = 'upper case'; Target = (Join-Path $root $name.ToUpperInvariant()) },
      @{ Label = 'the \\?\ form'; Target = "\\?\$file" }
    )
    foreach ($s in $spellings) {
      $r = Invoke-Windd "$fs-same-$($s.Label)" @("if=$file", "of=$($s.Target)")
      $srcId = Get-OpenId $r 'src'
      $dstId = Get-OpenId $r 'dst'
      $ok = ($r.Code -eq 1) -and ($r.Output -match 'source and target are the same file') -and
            ($srcId -eq 'index') -and ($dstId -eq 'index') -and ((Get-Sha $file) -eq $before)
      Vector "$fs same file, $($s.Label): refused, id=index, file unchanged" $ok `
        "(exit $($r.Code), src id=$srcId, dst id=$dstId, output: $($r.Output.Trim()))"
    }

    $other = Join-Path $root 'other.bin'
    $copy = Join-Path $root 'Copy.bin'
    $obytes = New-Object byte[] (3MB + 513)
    (New-Object Random 34).NextBytes($obytes)
    [IO.File]::WriteAllBytes($other, $obytes)
    $r = Invoke-Windd "$fs-different" @("if=$other", "of=$copy")
    $ok = ($r.Code -eq 0) -and (Test-Path -LiteralPath $copy) -and
          ((Get-Sha $copy) -eq (Get-Sha $other)) -and ((Get-Sha $file) -eq $before)
    Vector "$fs different file on the same volume: byte-exact, exit 0" $ok `
      "(exit $($r.Code), output: $($r.Output.Trim()))"
  } finally {
    # Unconditional: Mount-TestVhd attaches before its waits, so it can throw
    # with the image mounted. Dismount-TestVhd is a no-op when not attached.
    Dismount-TestVhd -Path $vhd
  }
}

try {
  foreach ($fs in @('FAT32', 'exFAT')) { Test-FileSystem $fs }
} finally {
  Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures -gt 0) {
  Write-Host "SAMEFILE-FAT: FAIL ($failures)"
  exit 1
}
Write-Host 'SAMEFILE-FAT: PASS'
