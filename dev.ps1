# windd developer entry point (host side).
#
#   pwsh dev.ps1 build              build bin\windd.exe in the container
#   pwsh dev.ps1 test <path>...     build windd.exe, then compile and run each
#                                   test file (a directory means its t_*.nim)
#
# Everything runs in one Windows container per invocation, built FROM
# ghcr.io/coreyleavitt/nim:2.2.10-windows. The engine is chosen by asking each
# candidate endpoint for its OSType rather than trusting the docker context:
# on this machine Docker Desktop serves Windows containers on
# docker_engine_windows while the desktop-windows context names a pipe that
# does not exist. Never run two invocations at once.
param(
  [Parameter(Position = 0)][string] $Command,
  [Parameter(Position = 1, ValueFromRemainingArguments = $true)][string[]] $Paths = @()
)
$ErrorActionPreference = 'Stop'
$repo = $PSScriptRoot
$image = 'windd-dev'

function Fail([string] $msg) { [Console]::Error.WriteLine("dev.ps1: $msg"); exit 1 }

if ($Command -notin @('build', 'test')) {
  Fail "usage: dev.ps1 build | dev.ps1 test <path>..."
}
if ($Command -eq 'test' -and $Paths.Count -eq 0) { Fail 'test needs at least one path' }

# Pick the first engine that reports a Windows OSType.
$candidates = @($env:DOCKER_HOST,
                'npipe:////./pipe/docker_engine_windows',
                'npipe:////./pipe/docker_engine',
                'npipe:////./pipe/dockerDesktopWindowsEngine') | Where-Object { $_ }
$engine = $null
foreach ($c in $candidates) {
  $os = & docker -H $c info --format '{{.OSType}}' 2>$null
  if ($LASTEXITCODE -eq 0 -and "$os".Trim() -eq 'windows') { $engine = $c; break }
}
if (-not $engine) {
  Fail ("no Docker engine reports OSType windows (tried: $($candidates -join ', ')). " +
        'Switch Docker Desktop to Windows containers.')
}

& docker -H $engine build --quiet -t $image $repo | Out-Null
if ($LASTEXITCODE -ne 0) { Fail "docker build of $image failed" }

# Test paths are passed repo-relative so they resolve under C:\app.
$rel = @(foreach ($p in $Paths) {
  $full = [IO.Path]::GetFullPath((Join-Path (Get-Location) $p))
  if (-not $full.StartsWith($repo, [StringComparison]::OrdinalIgnoreCase)) {
    Fail "$p is outside the repository"
  }
  $full.Substring($repo.Length).TrimStart('\', '/').Replace('/', '\')
})

& docker -H $engine run --rm -m 8g `
  -v "${repo}:C:\app" -v 'windd-nimcache:C:\nc' `
  $image powershell -NoProfile -File 'C:\app\tools\container.ps1' $Command @rel
exit $LASTEXITCODE
