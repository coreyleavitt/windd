# relaunch_operator_fixture.ps1 - RFC-0009 s5c: the elevated fixture service for
# bench\relaunch_operator.ps1.
#
# Attaching a VHD and reading a physical disk need administrator rights, and the
# operator script must run UNELEVATED (the relaunch under test only happens from a
# limited token). So this half runs in an ELEVATED shell, started by the operator
# before the walk (the operator script prints the command), and serves requests
# the operator script drops in a channel directory:
#
#   pwsh -NoProfile -File bench\relaunch_operator_fixture.ps1
#
# It creates ONE formatted NTFS fixed VHD template with the same helpers the host
# tests use (tests\host\New-FixedVhd.ps1, HostRun.psm1), and then, per request:
#   new     a fresh copy of the template attached read-write, volume up: returns the
#           PhysicalDrive number
#   check   Assert-VhdDisk on a number this service created (identity, file-backed
#           virtual, size) - the operator script asks before every write
#   hash    SHA-256 of the first <length> bytes of \\.\PhysicalDriveN (plain ReadFile)
#   remove  detach and delete a fixture
#   stop    end the service
# It acts ONLY on VHDs it created itself, in its own temp directory: a request names
# no path and a number it did not create is refused, so a request can never reach a
# real disk. Every wait is bounded: the service ends by itself after -IdleMinutes
# without a request or -MaxMinutes in all, detaching and deleting everything.
[CmdletBinding()]
param(
  [string] $Channel = (Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'windd-operator'),
  [int] $IdleMinutes = 30,
  [int] $MaxMinutes = 360,
  [int] $SizeMB = 64
)
$ErrorActionPreference = 'Stop'

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  [Console]::Error.WriteLine('relaunch_operator_fixture: this service must run from an ELEVATED shell')
  exit 1
}
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
. (Join-Path $repo 'tests\host\New-FixedVhd.ps1')
Import-Module (Join-Path $repo 'tests\host\HostRun.psm1') -Force

$diskBytes = [uint64]$SizeMB * 1MB
$work = Join-Path ([IO.Path]::GetTempPath()) ('windd-operator-fx-' + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($work) | Out-Null
Initialize-HostRun -Tmp $work -Prefix 'operator_fixture' `
  -AssertVhdDisk { param($p, $n, $s) Assert-VhdDisk -Path $p -DiskNumber $n -SizeBytes $s }

# The channel is writable by the operator script's account, which may be another
# one (the over-the-shoulder standard user). Removed at the end.
[IO.Directory]::CreateDirectory($Channel) | Out-Null
$sys32 = [Environment]::GetFolderPath('System')
& (Join-Path $sys32 'icacls.exe') $Channel /grant '*S-1-5-11:(OI)(CI)M' 2>&1 | Out-Null
Get-ChildItem -LiteralPath $Channel -Force -ErrorAction SilentlyContinue | Remove-Item -Force -Recurse -ErrorAction SilentlyContinue

$fixtures = @{}   # PhysicalDrive number -> vhd path
$template = Join-Path $work 'template.vhd'
$seq = 0

function Write-Response([string] $id, $obj) {
  $tmpf = Join-Path $Channel "res-$id.tmp"
  $obj | ConvertTo-Json -Compress | Set-Content -LiteralPath $tmpf -Encoding utf8
  Move-Item -LiteralPath $tmpf -Destination (Join-Path $Channel "res-$id.json") -Force
}

function New-OpFixture {
  $script:seq++
  $vhd = Join-Path $work "fx$($script:seq).vhd"
  Copy-Item -LiteralPath $template -Destination $vhd
  $m = Mount-TestVhd -Path $vhd -ReadWrite
  try {
    Set-FixtureWritable -Path $vhd -Number $m.Number -SizeBytes $diskBytes
    Wait-FixtureVolume $m.Number | Out-Null
  } catch {
    $why = $_
    try { Dismount-TestVhd -Path $vhd } catch { Write-Warning "detach after failure: $($_.Exception.Message)" }
    throw $why
  }
  $fixtures[[int]$m.Number] = $vhd
  [pscustomobject]@{ ok = $true; number = [int]$m.Number; size = [long]$diskBytes }
}

function Remove-OpFixture([int] $n) {
  $vhd = $fixtures[$n]
  Dismount-TestVhd -Path $vhd
  $fixtures.Remove($n)
  Remove-Item -LiteralPath $vhd -Force -ErrorAction SilentlyContinue
}

function Invoke-Request($req) {
  switch ($req.op) {
    'ping' { return [pscustomobject]@{ ok = $true; pid = $PID; user = [Environment]::UserName; size = [long]$diskBytes; fixtures = @($fixtures.Keys) } }
    'new' { return (New-OpFixture) }
    'check' {
      $n = [int]$req.number
      if (-not $fixtures.ContainsKey($n)) { return [pscustomobject]@{ ok = $false; error = "disk $n is not a fixture this service created" } }
      Assert-VhdDisk -Path $fixtures[$n] -DiskNumber $n -SizeBytes $diskBytes
      return [pscustomobject]@{ ok = $true; number = $n }
    }
    'hash' {
      $n = [int]$req.number
      $len = [long]$req.length
      if (-not $fixtures.ContainsKey($n)) { return [pscustomobject]@{ ok = $false; error = "disk $n is not a fixture this service created" } }
      if ($len -le 0 -or $len -gt $diskBytes) { return [pscustomobject]@{ ok = $false; error = "length $len is outside 1..$diskBytes" } }
      Assert-VhdDisk -Path $fixtures[$n] -DiskNumber $n -SizeBytes $diskBytes
      return [pscustomobject]@{ ok = $true; number = $n; length = $len; sha256 = (Get-Hash (Read-PhysicalDisk $n $len)) }
    }
    'remove' {
      $n = [int]$req.number
      if (-not $fixtures.ContainsKey($n)) { return [pscustomobject]@{ ok = $false; error = "disk $n is not a fixture this service created" } }
      Remove-OpFixture $n
      return [pscustomobject]@{ ok = $true; number = $n }
    }
    default { return [pscustomobject]@{ ok = $false; error = "unknown op" } }
  }
}

$started = [DateTime]::UtcNow
$lastRequest = $started
$stop = $false
try {
  Write-Host "fixture service: building the $SizeMB MiB NTFS template ..."
  New-FormattedVhd -Path $template -SizeBytes $diskBytes | Out-Null
  $info = [pscustomobject]@{ pid = $PID; user = [Environment]::UserName; started = $started.ToString('o'); sizeMB = $SizeMB }
  $info | ConvertTo-Json -Compress | Set-Content -LiteralPath (Join-Path $Channel 'server.json') -Encoding utf8
  Write-Host "fixture service: ready; channel $Channel; ends after $IdleMinutes idle or $MaxMinutes total minutes, or when the operator script asks. Leave this window open."
  while (-not $stop) {
    $now = [DateTime]::UtcNow
    if (($now - $lastRequest).TotalMinutes -ge $IdleMinutes) { Write-Host 'fixture service: idle timeout'; break }
    if (($now - $started).TotalMinutes -ge $MaxMinutes) { Write-Host 'fixture service: total time limit'; break }
    $reqs = @(Get-ChildItem -LiteralPath $Channel -Filter 'req-*.json' -File -ErrorAction SilentlyContinue)
    foreach ($f in $reqs) {
      $lastRequest = [DateTime]::UtcNow
      $id = $f.BaseName.Substring(4)
      if ($id -notmatch '^[0-9a-f]{32}$') { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue; continue }
      $res = $null
      try {
        $req = Get-Content -Raw -LiteralPath $f.FullName | ConvertFrom-Json
        Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
        Write-Host "fixture service: $($req.op) $($req.number)"
        if ($req.op -eq 'stop') { $res = [pscustomobject]@{ ok = $true }; $stop = $true }
        else { $res = Invoke-Request $req }
      } catch {
        $res = [pscustomobject]@{ ok = $false; error = $_.Exception.Message }
        Write-Host "fixture service: request failed: $($_.Exception.Message)"
      }
      Write-Response $id $res
      if ($stop) { break }
    }
    Start-Sleep -Milliseconds 300
  }
} finally {
  foreach ($n in @($fixtures.Keys)) {
    try { Remove-OpFixture $n } catch { Write-Host "warning: could not detach fixture ${n}: $($_.Exception.Message)" }
  }
  Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath $Channel -Recurse -Force -ErrorAction SilentlyContinue
  Write-Host 'fixture service: stopped, fixtures detached and deleted'
}
