# awake_e2e.ps1 - s26 host check (RFC-0003): a copy holds a system power request
# for as long as it runs. Requires elevation (powercfg /requests, and a read of
# \\.\PhysicalDrive0) and bin\windd.exe (dev.ps1 build). Not run by the container.
#
# windd copies 40 GiB (8 GiB under GITHUB_ACTIONS) of \\.\PhysicalDrive0 to nul; mid-copy `powercfg /requests` must list
# windd.exe under SYSTEM and under EXECUTION with the reason text "windd: copying",
# and after the process exits neither section may list it. The trace's awake line
# must read `awake ok`. Ends with AWAKE-E2E: PASS. Only reads the disk; writes
# nothing but the trace file.
$ErrorActionPreference = 'Stop'

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  [Console]::Error.WriteLine('awake_e2e: this script must run from an elevated shell')
  exit 1
}
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$exe = Join-Path $repo 'bin\windd.exe'
Import-Module "$PSScriptRoot\WinddBuild.psm1" -Force
Import-Module "$PSScriptRoot\HostRun.psm1" -Force
Assert-WinddBuild -Exe $exe -Repo $repo | Out-Null
$results = Join-Path $repo 'testresults'
[IO.Directory]::CreateDirectory($results) | Out-Null
$trace = Join-Path $results 'awake_e2e.trace.txt'
Remove-Item -LiteralPath $trace -ErrorAction SilentlyContinue

$failures = 0
function Check([bool] $ok, [string] $what) {
  if ($ok) { Write-Host "ok   $what" } else { Write-Host "FAIL $what"; $script:failures++ }
}

function Get-RequestSection([string[]] $lines, [string] $name) {
  ## The lines of one `powercfg /requests` section (SYSTEM:, EXECUTION:, ...), up
  ## to the next section heading.
  $out = @(); $in = $false
  foreach ($l in $lines) {
    if ($l -match '^[A-Z ]+:\s*$') { $in = ($l.Trim() -eq "${name}:"); continue }
    if ($in) { $out += $l }
  }
  $out
}

$env:WINDD_TRACE = $trace
# A bounded read (40 GiB, several seconds on the system NVMe) so the copy ends on
# its own and the trace is complete; nothing here kills it unless it overruns.
# Process exit releases a request as well, so the after-exit check shows the
# request does not outlive windd, not which of the two released it.
#
# On the hosted CI runner the disk is a network-backed VM disk of unknown speed, and
# the 120 s bound below must hold. 8 GiB overran it on two of four runs (2026-11-30,
# Actions runs 46485183234 and 46490885390), so the runner's rate there fell below
# about 68 MB/s; the read is 2 GiB, which stays under the bound down to about 17 MB/s
# and still lasts about 2 s at 1 GB/s, longer than the poll needs
# (the request is listed within a second of the copy starting). The
# runner has no battery, so the mains-only caveat does not apply to it; a runner
# that grants no power request fails the first check by name, as it should.
$countMiB = if ($env:GITHUB_ACTIONS) { 2048 } else { 40960 }
$p = Start-Process -FilePath $exe -ArgumentList @('if=\\.\PhysicalDrive0', 'of=nul', 'bs=1M', "count=$countMiB", 'status=none') `
  -PassThru -WindowStyle Hidden
try {
  # Give the copy time to set the request.
  $deadline = [DateTime]::UtcNow.AddSeconds(20)
  $mid = $null
  while ([DateTime]::UtcNow -lt $deadline -and -not $p.HasExited) {
    Start-Sleep -Milliseconds 500
    $lines = @(powercfg /requests)
    if (($lines -join "`n") -match 'windd\.exe') { $mid = $lines; break }
  }
  Check ($null -ne $mid) 'powercfg /requests lists windd.exe during the copy'
  if ($null -ne $mid) {
    foreach ($section in 'SYSTEM', 'EXECUTION') {
      $text = (Get-RequestSection $mid $section) -join "`n"
      Check ($text -match 'windd\.exe') "windd.exe is listed under $section"
      Check ($text -match 'windd: copying') "the $section entry carries the reason string"
    }
  }
} finally {
  if (-not $p.WaitForExit(120000)) { $p.Kill(); $p.WaitForExit(); Check $false "the bounded copy finished within 120 s ($countMiB MiB)" }
  Remove-Item Env:\WINDD_TRACE -ErrorAction SilentlyContinue
}
Check ($p.ExitCode -eq 0) "windd exited 0 (got $($p.ExitCode))"

$after = @(powercfg /requests)
Check (-not (($after -join "`n") -match 'windd\.exe')) 'windd.exe is gone from powercfg /requests after exit'
$awake = @(Get-Content -LiteralPath $trace | Where-Object { $_ -like 'awake *' })
Check ($awake.Count -eq 1 -and $awake[0] -eq 'awake ok') "the trace says awake ok (got: $($awake -join '; '))"

if ($failures -gt 0) { Write-Host "AWAKE-E2E: FAIL ($failures)"; exit 1 }
Write-Host 'AWAKE-E2E: PASS'
