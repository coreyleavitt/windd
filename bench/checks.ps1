# checks.ps1 - RFC-0007 s0b: process CPU cost of the copy loop.
#
# Copies a cached multi-GiB file to nul with the release exe and reports the
# median process CPU time (user plus kernel) over N runs. CPU time, not wall
# time: the figure is what the engine's per-block work costs, not device speed
# (a cached source and a nul sink take the device out of it). s2b re-runs this
# against the same sha built with and without the check lines and records the
# delta; the Definition of done re-runs it at the certified sha.
#
# Exits non-zero if any run fails (non-zero exit, or a byte count that is not
# the file's size). Needs no elevation. Requires bin\windd.exe (dev.ps1 build),
# which must name HEAD. The scratch file lives under the system temp directory
# and is removed on every exit path.
#
#   pwsh -NoProfile -File bench\checks.ps1
$ErrorActionPreference = 'Stop'

$N = 9               # runs per measurement; the figure is their median
$SizeMiB = 4096      # source size
$BlockSize = '1M'

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$exe = Join-Path $repo 'bin\windd.exe'
Import-Module (Join-Path $repo 'tests\host\WinddBuild.psm1') -Force

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('windd-bench-' + [guid]::NewGuid().ToString('N'))
$failed = $false
try {
  $version = Assert-WinddBuild -Exe $exe -Repo $repo
  [IO.Directory]::CreateDirectory($tmp) | Out-Null
  $src = Join-Path $tmp 'src.bin'

  # Real bytes, not a sparse or lazily zeroed file; one random MiB repeated.
  $block = New-Object byte[] (1MB)
  [Random]::new(7007).NextBytes($block)
  $fs = [IO.File]::Create($src)
  try { for ($i = 0; $i -lt $SizeMiB; $i++) { $fs.Write($block, 0, $block.Length) } }
  finally { $fs.Dispose() }
  $size = (Get-Item -LiteralPath $src).Length

  function Invoke-Copy {
    $psi = [Diagnostics.ProcessStartInfo]::new($exe)
    foreach ($a in @("if=$src", 'of=nul', "bs=$BlockSize")) { $psi.ArgumentList.Add($a) }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardOutput = $true
    $p = [Diagnostics.Process]::Start($psi)
    $so = $p.StandardOutput.ReadToEndAsync()
    $se = $p.StandardError.ReadToEndAsync()
    $p.WaitForExit()
    $text = $so.Result + $se.Result
    if ($p.ExitCode -ne 0) { throw "windd exited $($p.ExitCode): $text" }
    if ($text -notmatch "(?m)^$size bytes ") { throw "unexpected byte count (want $size): $text" }
    $p.TotalProcessorTime.TotalMilliseconds
  }

  Invoke-Copy | Out-Null   # warm the file cache; not measured
  $runs = @(1..$N | ForEach-Object { Invoke-Copy })
  $sorted = $runs | Sort-Object
  $median = $sorted[[int][math]::Floor($N / 2)]
  Write-Host ("runs (ms CPU): " + (($runs | ForEach-Object { '{0:N0}' -f $_ }) -join ' '))
  Write-Host ("CHECKS-BENCH: median {0:N0} ms CPU over N={1}, {2} MiB at bs={3}, windd {4}" -f $median, $N, $SizeMiB, $BlockSize, $version)
} catch {
  Write-Host "FAIL $($_.Exception.Message)"
  $failed = $true
} finally {
  Remove-Item -Recurse -Force -LiteralPath $tmp -ErrorAction SilentlyContinue
}
if ($failed) { exit 1 }
