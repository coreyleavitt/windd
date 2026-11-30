# WinddBuild_selftest.ps1 - unelevated check of Assert-WinddBuild's dirty-build
# allowance (F62). Uses a stub .cmd as the exe, so no container build is needed.
# The allowance must be explicit per call (-AllowDirty) or the user's own
# WINDD_ALLOW_DIRTY=1; dev.ps1 must not leak it into the caller's shell.
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
Import-Module (Join-Path $PSScriptRoot 'WinddBuild.psm1') -Force

$failures = 0
function Check([string] $what, $got, $want) {
  if ("$got" -ne "$want") { Write-Host "FAIL $what : got $got, want $want"; $script:failures++ }
  else { Write-Host "ok   $what" }
}
function Try-Assert([hashtable] $extra) {
  try { Assert-WinddBuild -Exe $script:stub -Repo $repo @extra | Out-Null; 'accepted' }
  catch { 'refused' }
}

$head = (& git -C $repo rev-parse --short HEAD | Out-String).Trim()
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("windd-build-" + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($tmp) | Out-Null
$saved = $env:WINDD_ALLOW_DIRTY
try {
  $stub = Join-Path $tmp 'windd.cmd'
  Set-Content -LiteralPath $stub -Value "@echo windd 0.0.0-1-g$head-dirty" -Encoding ascii
  $env:WINDD_ALLOW_DIRTY = $null

  Check 'dirty exe refused with no allowance' (Try-Assert @{}) 'refused'
  Check 'dirty exe accepted with -AllowDirty' (Try-Assert @{ AllowDirty = $true }) 'accepted'
  Check '-AllowDirty leaves the env var unset' ([string]$env:WINDD_ALLOW_DIRTY) ''
  Check 'dirty exe refused again after an -AllowDirty call' (Try-Assert @{}) 'refused'
  $env:WINDD_ALLOW_DIRTY = '1'
  Check 'user-set WINDD_ALLOW_DIRTY=1 still accepted' (Try-Assert @{}) 'accepted'
  $env:WINDD_ALLOW_DIRTY = $null

  # -Ptyrun (s10a): ptyrun.exe must sit beside the exe, and name the same build.
  Check '-Ptyrun refuses a build with no ptyrun.exe beside it' (Try-Assert @{ AllowDirty = $true; Ptyrun = $true }) 'refused'
  Check 'without -Ptyrun a missing ptyrun.exe is no matter' (Try-Assert @{ AllowDirty = $true }) 'accepted'

  # -Seam (RFC-0009 s5b): bin\seam\windd.exe beside the exe, the same version.
  Check '-Seam refuses a build with no seam\windd.exe beside it' (Try-Assert @{ AllowDirty = $true; Seam = $true }) 'refused'
  $seamDir = Join-Path $tmp 'seam'
  [IO.Directory]::CreateDirectory($seamDir) | Out-Null
  Set-Content -LiteralPath (Join-Path $seamDir 'windd.exe') -Value 'x'
  Check '-Seam refuses a seam exe that is not runnable or names another build' (Try-Assert @{ AllowDirty = $true; Seam = $true }) 'refused'
  Check 'without -Seam the seam exe is no matter' (Try-Assert @{ AllowDirty = $true }) 'accepted'

  $dev = Get-Content -Raw -LiteralPath (Join-Path $repo 'dev.ps1')
  Check 'dev.ps1 does not set WINDD_ALLOW_DIRTY' ($dev -match '(?m)^\s*\$env:WINDD_ALLOW_DIRTY\s*=') $false
  Check 'dev.ps1 passes -AllowDirty' ($dev -match 'Assert-WinddBuild[^\r\n]*-AllowDirty') $true
  Check 'dev.ps1 passes -Ptyrun' ($dev -match 'Assert-WinddBuild[^\r\n]*-Ptyrun') $true
} finally {
  $env:WINDD_ALLOW_DIRTY = $saved
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

if ($failures -gt 0) { Write-Host "WINDDBUILD-SELFTEST: FAIL ($failures)"; exit 1 }
Write-Host 'WINDDBUILD-SELFTEST: PASS'
