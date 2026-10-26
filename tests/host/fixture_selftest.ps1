# fixture_selftest.ps1 - s7 gate: the fixed-VHD fixture builder, end to end.
# Requires elevation. Attaches read-only, checks what Windows sees, detaches.
$ErrorActionPreference = 'Stop'

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  [Console]::Error.WriteLine('fixture_selftest: this script must run from an elevated shell')
  exit 1
}
. "$PSScriptRoot\New-FixedVhd.ps1"

$failures = 0
function Check([string] $what, $got, $want) {
  if ("$got" -ne "$want") {
    Write-Host "FAIL $what : got $got, want $want"
    $script:failures++
  } else { Write-Host "ok   $what" }
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("windd-fixture-" + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($tmp) | Out-Null
try {
  # Raw variant.
  $raw = Join-Path $tmp 'raw.vhd'
  $payload = New-Object byte[] (4MB)
  [Random]::new(1234).NextBytes($payload)
  if ($payload[510] -eq 0x55 -and $payload[511] -eq 0xAA) { $payload[511] = 0 }
  New-FixedVhd -Path $raw -Payload $payload | Out-Null
  try {
    $m = Mount-TestVhd -Path $raw
    $n = $m.Number
    $disk = Get-Disk -Number $n
    Check 'raw: disk size equals payload' $disk.Size $payload.Length
    Check 'raw: disk is read-only' $disk.IsReadOnly True
    $parts = @(Get-Partition -DiskNumber $n -ErrorAction SilentlyContinue)
    Check 'raw: no partitions' $parts.Count 0
    $fs = New-Object IO.FileStream("\\.\PhysicalDrive$n", [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite, 1)
    try {
      $sector = New-Object byte[] 512
      $got = $fs.Read($sector, 0, 512)
      Check 'raw: first sector read length' $got 512
      Check 'raw: first sector equals payload' (Test-BytesEqual $sector 0 $payload 0 512) True
    } finally { $fs.Dispose() }
  } finally { Dismount-TestVhd -Path $raw }

  # Formatted variant.
  $fmtPath = Join-Path $tmp 'fmt.vhd'
  $fmt = New-FormattedVhd -Path $fmtPath -SizeBytes 64MB
  Check 'fmt: partition size nonzero' ($fmt.PartitionSize -gt 0) True
  $oracle = Read-VhdSlice -Path $fmtPath -Offset $fmt.PartitionOffset -Length $fmt.PartitionSize
  Check 'fmt: oracle slice length equals partition size' $oracle.Length $fmt.PartitionSize
  try {
    $m = Mount-TestVhd -Path $fmtPath -WaitForVolume
    Check 'fmt: volume path exists' ([bool]$m.Volume.Path) True
    Check 'fmt: volume path is accessible' ([IO.Directory]::Exists($m.Volume.Path)) True
    $back = [IO.File]::ReadAllBytes($m.Volume.Path + $fmt.KnownFile)
    Check 'fmt: known file reads back' ($back.Length -eq $fmt.KnownBytes.Length -and (Test-BytesEqual $back 0 ([byte[]]$fmt.KnownBytes) 0 $back.Length)) True
    Write-Host "fmt: volume $($m.Volume.Path) letter $($m.Volume.DriveLetter)"
  } finally { Dismount-TestVhd -Path $fmtPath }
} catch {
  Write-Host "FAIL exception: $($_.Exception.Message)"
  $failures++
} finally {
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

if ($failures -gt 0) { Write-Host "FIXTURE-SELFTEST: FAIL ($failures)"; exit 1 }
Write-Host 'FIXTURE-SELFTEST: PASS'
