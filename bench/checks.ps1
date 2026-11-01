# checks.ps1 - RFC-0007 s0b: process CPU cost of the copy loop.
#
# Copies a cached file to nul with the release exe in 512-byte blocks and
# reports the median process CPU cost in cycles (user plus kernel, from
# QueryProcessCycleTime) over N runs. Cycles, not wall time or the 15.6 ms
# process-time tick: the figure is what the engine's per-block work costs, not
# device speed (a cached source and a nul sink take the device out of it), and
# it resolves a few percent. The block size is the smallest the exe takes and
# the file is as large as the file cache holds (a run is about 3 s): the
# checks' cost scales with the iteration count (blocks), not with bytes, so
# iterations are what is maximised. The spread is printed beside the median, as
# (max-min)/median and IQR/median, so a reader can see what the figure can
# resolve.
#
# s2b re-runs this against the same sha built with and without the check lines
# and records the delta; the Definition of done re-runs it at the certified sha.
#
# Exits non-zero if any run fails (non-zero exit, or a byte count that is not
# the file's size). Needs no elevation. Requires bin\windd.exe (dev.ps1 build),
# which must name HEAD. The scratch file lives under the system temp directory
# and is removed on every exit path.
#
#   pwsh -NoProfile -File bench\checks.ps1
$ErrorActionPreference = 'Stop'

$N = 15              # runs per measurement; the figure is their median
$SizeMiB = 12288     # source size; must fit in the file cache with the runs
$BlockSize = 512     # bytes per block: the iteration count is size / this

# One core, raised priority: pinned invocations had an IQR/median of 1.6 to 4.2%
# against 4.4 to 37% unpinned (core migration). The highest core in the allowed
# set is used: core 0 takes the interrupts.
$mask = [int64] [Diagnostics.Process]::GetCurrentProcess().ProcessorAffinity
$core = [int64] 1 -shl ([int][math]::Floor([math]::Log2([double] $mask)))

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$exe = Join-Path $repo 'bin\windd.exe'
Import-Module (Join-Path $repo 'tests\host\WinddBuild.psm1') -Force

Add-Type -Namespace Bench -Name Native -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)]
public static extern bool QueryProcessCycleTime(System.IntPtr process, out ulong cycles);
'@

function Get-Quantile([double[]] $sorted, [double] $q) {
  # Linear interpolation between order statistics.
  $pos = ($sorted.Count - 1) * $q
  $lo = [math]::Floor($pos)
  $hi = [math]::Ceiling($pos)
  $sorted[$lo] + ($sorted[$hi] - $sorted[$lo]) * ($pos - $lo)
}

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
  $iterations = $size / $BlockSize

  function Invoke-Copy {
    $psi = [Diagnostics.ProcessStartInfo]::new($exe)
    foreach ($a in @("if=$src", 'of=nul', "bs=$BlockSize")) { $psi.ArgumentList.Add($a) }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardOutput = $true
    $p = [Diagnostics.Process]::Start($psi)
    $p.PriorityClass = 'High'
    $p.ProcessorAffinity = [IntPtr] $core
    try {
      $so = $p.StandardOutput.ReadToEndAsync()
      $se = $p.StandardError.ReadToEndAsync()
      $p.WaitForExit()
      $text = $so.Result + $se.Result
      if ($p.ExitCode -ne 0) { throw "windd exited $($p.ExitCode): $text" }
      if ($text -notmatch "(?m)^$size bytes ") { throw "unexpected byte count (want $size): $text" }
      # The handle stays open until Dispose, so the exited process is still queryable.
      [uint64] $cycles = 0
      if (-not [Bench.Native]::QueryProcessCycleTime($p.Handle, [ref] $cycles)) {
        throw "QueryProcessCycleTime failed: $([Runtime.InteropServices.Marshal]::GetLastWin32Error())"
      }
      [double] $cycles
    } finally { $p.Dispose() }
  }

  Invoke-Copy | Out-Null   # warm the file cache; not measured
  $runs = [double[]] @(1..$N | ForEach-Object { Invoke-Copy })
  $sorted = [double[]] ($runs | Sort-Object)
  $median = Get-Quantile $sorted 0.5
  $range = ($sorted[-1] - $sorted[0]) / $median
  $iqr = ((Get-Quantile $sorted 0.75) - (Get-Quantile $sorted 0.25)) / $median
  Write-Host ("runs (Mcycles): " + (($runs | ForEach-Object { '{0:N0}' -f ($_ / 1e6) }) -join ' '))
  Write-Host ("CHECKS-BENCH: median {0:N0} Mcycles, (max-min)/median {1:P1}, IQR/median {2:P1}" -f ($median / 1e6), $range, $iqr)
  Write-Host ("CHECKS-BENCH: N={0}, {1:N0} iterations ({2} MiB at bs={3}), windd {4}" -f $N, $iterations, $SizeMiB, $BlockSize, $version)
} catch {
  Write-Host "FAIL $($_.Exception.Message)"
  $failed = $true
} finally {
  Remove-Item -Recurse -Force -LiteralPath $tmp -ErrorAction SilentlyContinue
}
if ($failed) { exit 1 }
