# Build identity from git (F16). Dot-sourced by dev.ps1, which runs on the host
# where git works in a checkout and in a `git worktree` alike; the container
# cannot see a worktree's gitdir, so it is handed the result (container.ps1).
#
#   Get-WinddVersion <repo>   -> @{ Str = ...; Quad = ... }, or throws
#
# vX.Y.Z-N-gSHA[-dirty] becomes X.Y.Z-N-gSHA[-dirty]; with no tag it is
# 0.0.0-<commit count>-g<sha>[-dirty]. It never returns a version without a
# commit: if git cannot name HEAD it throws.

$script:versionPattern = '^\d+\.\d+\.\d+-\d+-g[0-9a-f]{7,40}(-dirty)?$'

function Get-WinddVersion([string] $Repo) {
  # git writes to stderr when there is no tag; Windows PowerShell 5.1 (the
  # container's) turns that into a terminating error under 'Stop'. Failures are
  # decided from exit codes below.
  $ErrorActionPreference = 'Continue'
  $sha = (& git -C $Repo rev-parse --short HEAD 2>&1 | Out-String).Trim()
  if ($LASTEXITCODE -ne 0 -or $sha -notmatch '^[0-9a-f]{7,40}$') {
    throw "version: git cannot name HEAD of ${Repo} ($sha); refusing to build an unidentified windd.exe"
  }
  $dirty = if ((& git -C $Repo status --porcelain 2>$null | Out-String).Trim()) { '-dirty' } else { '' }
  $d = (& git -C $Repo describe --tags --long --match 'v*' 2>$null | Out-String).Trim()
  if ($LASTEXITCODE -eq 0) {
    # A tag was found. One that is not vX.Y.Z (v1.2, v2-beta, v1.2.3-rc1) is an
    # error, not a reason to quietly call the build 0.0.0.
    return ConvertFrom-WinddDescribe $d $dirty
  }
  $count = [int](& git -C $Repo rev-list --count HEAD)
  @{ Str = "0.0.0-$count-g$sha$dirty"; Quad = "0,0,0,$([Math]::Min($count, 65535))" }
}

# `git describe --tags --long` output -> version, or throws when it is not
# vX.Y.Z-N-g<sha>. Pure, so the self-test can feed it.
function ConvertFrom-WinddDescribe([string] $Described, [string] $Dirty = '') {
  # Each of X, Y, Z is a 16-bit field of the numeric quad.
  if ($Described -notmatch '^v(\d{1,5})\.(\d{1,5})\.(\d{1,5})-(\d+)-g([0-9a-f]+)$' -or
      ($Matches[1], $Matches[2], $Matches[3] | Where-Object { [int]$_ -gt 65535 })) {
    throw "version: the nearest tag '$Described' is not vX.Y.Z-N-g<sha> (X, Y, Z at most 65535); fix or delete that v* tag"
  }
  $m = $Matches
  @{ Str = "$($m[1]).$($m[2]).$($m[3])-$($m[4])-g$($m[5])$Dirty"
     Quad = "$($m[1]),$($m[2]),$($m[3]),$([Math]::Min([int]$m[4], 65535))" }
}

function Assert-WinddVersionShape([string] $Str, [string] $Quad) {
  if ($Str -notmatch $script:versionPattern) {
    throw "version: '$Str' is not X.Y.Z-N-g<sha>[-dirty]"
  }
  if ($Quad -notmatch '^\d+,\d+,\d+,\d+$') { throw "version: '$Quad' is not a numeric quad" }
}
