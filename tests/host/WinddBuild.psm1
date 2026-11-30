# WinddBuild.psm1 - shared build-identity check for the host scripts (F17).
#
# Every host script that runs bin\windd.exe calls Assert-WinddBuild first, so a
# gate can never certify a stale or foreign binary. The version is
# `git describe` output baked in by the container build (for example
# `0.0.0-77-gfc4a7d9`, with `-dirty` appended when the tree was dirty at
# build); its `g<sha>` part must name this checkout's HEAD.
#
#   Assert-WinddBuild -Exe path -Repo root [-Ptyrun] [-Seam]
#                                              throws unless `windd --version`
#                                              names HEAD; returns the version.
#                                              -Ptyrun also requires ptyrun.exe beside
#                                              the exe (RFC-0002 s10a), built from the
#                                              same commit: its `--version` is
#                                              `ptyrun <the same version>`
#
#                                              -Seam likewise requires bin\seam\windd.exe beside it
#                                              (RFC-0009 s5b), the same version
#
# A dirty build is rejected too (it does not describe any commit). Set
# WINDD_ALLOW_DIRTY=1 in your own shell, or pass -AllowDirty (dev.ps1 does, for
# its one call), to run a gate locally against uncommitted work; that run
# certifies nothing and says so. dev.ps1 never sets the environment variable.

function Assert-WinddBuild {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string] $Exe,
    [Parameter(Mandatory)][string] $Repo,
    [switch] $AllowDirty,
    [switch] $Ptyrun,
    [switch] $Seam
  )
  if (-not (Test-Path -LiteralPath $Exe)) {
    throw "build check: $Exe not found; build it with dev.ps1 build"
  }
  $head = (& git -C $Repo rev-parse --short HEAD 2>&1 | Out-String).Trim()
  if ($LASTEXITCODE -ne 0 -or $head -notmatch '^[0-9a-f]{7,40}$') {
    throw "build check: cannot read HEAD of ${Repo}: $head"
  }
  $out = (& $Exe --version 2>&1 | Out-String).Trim()
  if ($LASTEXITCODE -ne 0) { throw "build check: '$Exe --version' exited $LASTEXITCODE`: $out" }
  if ($out -notmatch '^windd (?<v>\S+)$') { throw "build check: unexpected --version output: '$out'" }
  $version = $Matches['v']
  if ($version -notmatch '-g(?<sha>[0-9a-f]{7,40})(?<dirty>-dirty)?$') {
    throw "build check: version '$version' carries no commit (expected ...-g<sha>); rebuild from a git checkout"
  }
  $sha = $Matches['sha']
  $dirty = [bool] $Matches['dirty']
  # The two abbreviations may differ in length: compare as prefixes.
  if (-not ($head.StartsWith($sha) -or $sha.StartsWith($head))) {
    throw "build check: $Exe is version $version but HEAD is $head; rebuild (dev.ps1 build)"
  }
  if ($dirty) {
    if ($AllowDirty -or $env:WINDD_ALLOW_DIRTY -eq '1') {
      Write-Host "build check: WARNING $version is a dirty build; this run certifies no commit"
    } else {
      throw "build check: $Exe is a dirty build ($version); commit and rebuild, or set WINDD_ALLOW_DIRTY=1 for a local run"
    }
  }
  Write-Host "build check: windd $version matches HEAD $head"
  if ($Ptyrun) {
    $pty = Join-Path (Split-Path -Parent $Exe) 'ptyrun.exe'
    if (-not (Test-Path -LiteralPath $pty)) { throw "build check: $pty not found; build it with dev.ps1 build" }
    $ptyOut = (& $pty --version 2>&1 | Out-String).Trim()
    if ($ptyOut -ne "ptyrun $version") {
      throw "build check: $pty reports ${ptyOut}, expected ptyrun $version; rebuild (dev.ps1 build)"
    }
    Write-Host "build check: ptyrun $version beside the exe"
  }
  if ($Seam) {
    $seamExe = Join-Path (Split-Path -Parent $Exe) 'seam\windd.exe'
    if (-not (Test-Path -LiteralPath $seamExe)) { throw "build check: $seamExe not found; build it with dev.ps1 build" }
    $seamOut = (& $seamExe --version 2>&1 | Out-String).Trim()
    if ($seamOut -ne "windd $version") {
      throw "build check: $seamExe reports ${seamOut}, expected windd $version; rebuild (dev.ps1 build)"
    }
    Write-Host "build check: the seam exe is windd $version too"
  }
  $version
}

Export-ModuleMember -Function Assert-WinddBuild
