# unelevated_errors.ps1 - s17 gate: ERROR_ACCESS_DENIED opening a device
# under a NON-ELEVATED token says "run from an elevated prompt"; the same open
# under an elevated token succeeds or fails without that text (RFC-0001 s17).
# Requires elevation (to attach the fixture and to start the demoted process)
# and bin\windd.exe (dev.ps1 build).
#
# Fixture: a 1 MiB raw fixed VHD attached read-only, detached in `finally`.
# windd runs through Invoke-Demoted (the token ci_probe selected: UAC linked,
# SAFER, or a standard local user), first proven not to carry the high
# integrity label, against \\.\PhysicalDriveN and disk:N. Then the same two
# copies run elevated.
#
# What catches what (mutation record):
#   * a decision that hints on every code 5 (ignores elevation and endpoint
#     kind): the container vector (tests/e2e/t_errors.nim, elevated, a file
#     whose ACL denies read data) goes red.
#   * a decision that only drops the elevation test but keeps the device
#     test: not observable here or in the container (an elevated device open
#     is never access denied); t_elevation_hint.nim's truth table catches it.
#   * a decision that never hints: only the demoted vectors here catch it
#     (and the truth table).
$ErrorActionPreference = 'Stop'

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  [Console]::Error.WriteLine('unelevated_errors: this script must run from an elevated shell')
  exit 1
}
. "$PSScriptRoot\New-FixedVhd.ps1"
Import-Module "$PSScriptRoot\Demote.psm1" -Force

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$exe = Join-Path $repo 'bin\windd.exe'
if (-not (Test-Path $exe)) {
  [Console]::Error.WriteLine("unelevated_errors: $exe not found; build it with dev.ps1 build")
  exit 1
}
$results = Join-Path $repo 'testresults'
[IO.Directory]::CreateDirectory($results) | Out-Null

$hint = 'run from an elevated prompt'
$failures = 0
function Vector([string] $name, [bool] $ok, [string] $detail = '') {
  if ($ok) { Write-Host "ok   $name" }
  else {
    Write-Host "FAIL $name $detail"
    $script:failures++
  }
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('windd-unelev-' + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($tmp) | Out-Null
$outDir = Join-Path $tmp 'out'
[IO.Directory]::CreateDirectory($outDir) | Out-Null
$vhd = Join-Path $tmp 'raw.vhd'

try {
  $payload = New-Object byte[] (4MB)
  [Random]::new(1717).NextBytes($payload)
  New-FixedVhd -Path $vhd -Payload $payload | Out-Null
  $m = Mount-TestVhd -Path $vhd
  $n = $m.Number
  Write-Host "fixture: PhysicalDrive$n"

  # The demoted process writes its target (when it gets that far) in $outDir.
  Grant-DemotionAccess -Path $outDir -Rights M

  $who = Invoke-Demoted -FilePath 'whoami.exe' -ArgumentList '/groups'
  Vector "demoted process ($($who.TokenKind) via $($who.Method)) lacks the high integrity label" `
    ($who.ExitCode -eq 0 -and $who.StdOut -notmatch 'S-1-16-12288') "exit=$($who.ExitCode) $($who.StdErr)"

  $spellings = @("\\.\PhysicalDrive$n", "disk:$n")
  foreach ($spell in $spellings) {
    $tag = ($spell -replace '[^A-Za-z0-9]', '_')
    $of = Join-Path $outDir ("demoted$tag.bin")

    # ---- demoted: exit 2 with the hint ----
    $run = Invoke-Demoted -FilePath $exe -ArgumentList @("if=$spell", "of=$of")
    [IO.File]::WriteAllText((Join-Path $results "unelevated_errors_demoted$tag.txt"),
      "exit=$($run.ExitCode)`n--- stderr ---`n$($run.StdErr)")
    $err = $run.StdErr.Trim()
    Vector "demoted if=$spell exits 2" ($run.ExitCode -eq 2) "exit=$($run.ExitCode) stderr=$err"
    Vector "demoted if=$spell names 'opening source' and the endpoint" `
      ($err.Contains('opening source') -and $err.Contains($spell)) $err
    Vector "demoted if=$spell carries (error 5)" ($err.Contains('(error 5)')) $err
    Vector "demoted if=$spell carries the hint '$hint'" ($err.Contains($hint)) $err

    # ---- elevated: no hint whatever happens ----
    $of2 = Join-Path $outDir ("elevated$tag.bin")
    $o = & $exe "if=$spell" "of=$of2" 2>&1 | Out-String
    $code = $LASTEXITCODE
    [IO.File]::WriteAllText((Join-Path $results "unelevated_errors_elevated$tag.txt"),
      "exit=$code`n--- output ---`n$o")
    Vector "elevated if=$spell carries no hint (exit $code)" (-not $o.Contains($hint)) $o
    Vector "elevated if=$spell is not access denied" (-not $o.Contains('(error 5)')) $o
  }
} catch {
  Write-Host "FAIL exception: $($_.Exception.Message)"
  Write-Host $_.ScriptStackTrace
  $failures++
} finally {
  try { Remove-DemotionUser } catch { Write-Host "warning: Remove-DemotionUser: $($_.Exception.Message)" }
  try { Dismount-TestVhd -Path $vhd } catch { Write-Host "warning: could not detach ${vhd}: $($_.Exception.Message)" }
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

if ($failures -gt 0) { Write-Host "UNELEVATED-ERRORS: FAIL ($failures)"; exit 1 }
Write-Host 'UNELEVATED-ERRORS: PASS'
