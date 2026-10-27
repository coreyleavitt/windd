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
#     kind): the demoted S-denied file vector below goes red (a plain file
#     is not a device endpoint). The container vectors in
#     tests/e2e/t_errors.nim run elevated, where the hint is suppressed
#     whatever the decision, so they cannot catch this.
#   * a decision that only drops the elevation test but keeps the device
#     test: not observable here or in the container (an elevated device open
#     is never access denied); t_elevation_hint.nim's truth table catches it.
#   * a decision that never hints: only the demoted vectors here catch it
#     (and the truth table).
#   * a decision that hints only in openDevice (not on the zero-access probe):
#     caught only by the demoted volume vectors (vol:X, \\.\X:, \\?\Volume{GUID}),
#     whose image-file DACL refuses the probe itself with error 5 (s20).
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
Import-Module "$PSScriptRoot\WinddBuild.psm1" -Force
Assert-WinddBuild -Exe $exe -Repo $repo | Out-Null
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
$fmtVhd = $null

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

  # ---- volume spellings (s20): the zero-access probe is refused, not the open ----
  # Mount-DiskImage attaches with no security descriptor, so the volume device
  # takes the image file's DACL (SYSTEM, Administrators, the admin) and a
  # demoted zero-access open of the volume is error 5 while the disk opens.
  # Do not grant the demotion user access to this image.
  $script:fmtVhd = Join-Path $tmp 'fmt.vhd'
  $fmt = New-FormattedVhd -Path $fmtVhd -SizeBytes 64MB
  $mf = Mount-TestVhd -Path $fmtVhd -WaitForVolume
  $letter = $mf.Volume.DriveLetter
  if (-not $letter) {
    try {
      Get-Partition -DiskNumber $mf.Number | Where-Object { $_.Type -ne 'Reserved' } |
        Add-PartitionAccessPath -AssignDriveLetter -ErrorAction Stop
    } catch { Write-Host "note: could not assign a drive letter: $($_.Exception.Message)" }
    $v = Get-Partition -DiskNumber $mf.Number | Get-Volume | Where-Object { $_.DriveLetter } | Select-Object -First 1
    if ($v) { $letter = "$($v.DriveLetter):" }
  }
  $guid = [regex]::Match($mf.Volume.Path, '\{[0-9a-fA-F-]+\}').Value
  $volSpellings = @("\\?\Volume$guid")
  if ($letter) {
    $L = $letter.TrimEnd(':').ToUpperInvariant()
    $volSpellings = @("vol:$L", "\\.\${L}:") + $volSpellings
  } else {
    Write-Host 'note: no drive letter; only the Volume{GUID} spelling is exercised'
  }
  Write-Host "volume fixture: PhysicalDrive$($mf.Number), spellings: $($volSpellings -join ' ')"
  $imgBytes = Read-VhdSlice -Path $fmtVhd -Offset $fmt.PartitionOffset -Length 1MB

  foreach ($spell in $volSpellings) {
    $tag = 'vol_' + ($spell -replace '[^A-Za-z0-9]', '_')
    $of = Join-Path $outDir ("demoted$tag.bin")
    $run = Invoke-Demoted -FilePath $exe -ArgumentList @("if=$spell", "of=$of", 'bs=1M', 'count=1')
    [IO.File]::WriteAllText((Join-Path $results "unelevated_errors_demoted$tag.txt"),
      "exit=$($run.ExitCode)`n--- stderr ---`n$($run.StdErr)")
    $err = $run.StdErr.Trim()
    Vector "demoted if=$spell exits 2" ($run.ExitCode -eq 2) "exit=$($run.ExitCode) stderr=$err"
    Vector "demoted if=$spell names 'opening source' and the endpoint" `
      ($err.Contains('opening source') -and $err.Contains($spell)) $err
    Vector "demoted if=$spell carries (error 5)" ($err.Contains('(error 5)')) $err
    Vector "demoted if=$spell carries the hint '$hint'" ($err.Contains($hint)) $err

    $of2 = Join-Path $outDir ("elevated$tag.bin")
    $o = & $exe "if=$spell" "of=$of2" 'bs=1M' 'count=1' 2>&1 | Out-String
    $code = $LASTEXITCODE
    [IO.File]::WriteAllText((Join-Path $results "unelevated_errors_elevated$tag.txt"),
      "exit=$code`n--- output ---`n$o")
    Vector "elevated if=$spell exits 0" ($code -eq 0) "exit=$code $o"
    Vector "elevated if=$spell carries no hint" (-not $o.Contains($hint)) $o
    $same = $false
    if ($code -eq 0 -and (Test-Path $of2) -and (Get-Item $of2).Length -ge 1MB) {
      $got = [IO.File]::ReadAllBytes($of2)
      $same = Test-BytesEqual $got 0 $imgBytes 0 1MB
    }
    Vector "elevated if=$spell copies the first MiB of the partition" $same
  }

  # ---- demoted of= device (s28): the target-side probe is refused ----
  # Only raw-path spellings reach the target probe's error handling: disk:N
  # and vol:X are devices by spelling and are refused (exit 1) before any
  # probe result is read. \\.\X: and \\?\Volume{GUID} carry no hint, so the
  # zero-access probe of the target runs, the image file's DACL refuses it
  # with error 5, and complainProbe(dst) must name the target and carry the
  # hint. Exit 2 here is distinct from the exit-1 RFC-0002 refusal, which a
  # successful probe (an elevated run) produces. The source is a plain file
  # the demoted user can read.
  # Mutation: dropping the hint from the dst complainProbe turns the hint
  # vector red; the source-side vectors above stay green.
  $devSrc = Join-Path $outDir 'devtarget_src.bin'
  [IO.File]::WriteAllBytes($devSrc, (New-Object byte[] 4096))
  $devTargets = @("\\?\Volume$guid")
  if ($letter) { $devTargets = @("\\.\${L}:") + $devTargets }
  foreach ($spell in $devTargets) {
    $tag = 'of_' + ($spell -replace '[^A-Za-z0-9]', '_')
    $run = Invoke-Demoted -FilePath $exe -ArgumentList @("if=$devSrc", "of=$spell")
    [IO.File]::WriteAllText((Join-Path $results "unelevated_errors_demoted$tag.txt"),
      "exit=$($run.ExitCode)`n--- stderr ---`n$($run.StdErr)")
    $err = $run.StdErr.Trim()
    Vector "demoted of=$spell exits 2" ($run.ExitCode -eq 2) "exit=$($run.ExitCode) stderr=$err"
    Vector "demoted of=$spell names 'opening target' and the endpoint" `
      ($err.Contains('opening target') -and $err.Contains($spell)) $err
    Vector "demoted of=$spell carries (error 5)" ($err.Contains('(error 5)')) $err
    Vector "demoted of=$spell carries the hint '$hint'" ($err.Contains($hint)) $err
  }

  # ---- demoted copy from a file whose zero-access probe is denied (s28) ----
  # CreateFile adds SYNCHRONIZE to even a zero-access synchronous open, so a
  # DACL denying (S) fails the probe with error 5. A plain file is not a
  # device endpoint, so there is no hint. Everyone is denied: the demoted
  # token may be the caller's own user (linked, SAFER) or a local user, so no
  # single account is addressable. The control run, with the deny removed,
  # proves the ACL alone caused the failure.
  # Mutation: passing true for isDeviceEndpoint in the source complainProbe
  # (src/windd/cli.nim) turns the no-hint vector red.
  $denied = Join-Path $outDir 'probedenied.bin'
  [IO.File]::WriteAllBytes($denied, (New-Object byte[] 4096))
  $ofDenied = Join-Path $outDir 'probedenied_out.bin'
  & icacls.exe $denied /deny '*S-1-1-0:(S)' | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "icacls deny failed: $LASTEXITCODE" }
  try {
    $run = Invoke-Demoted -FilePath $exe -ArgumentList @("if=$denied", "of=$ofDenied")
  } finally {
    & icacls.exe $denied /remove:d '*S-1-1-0' | Out-Null
  }
  [IO.File]::WriteAllText((Join-Path $results 'unelevated_errors_demoted_probedenied.txt'),
    "exit=$($run.ExitCode)`n--- stderr ---`n$($run.StdErr)")
  $err = $run.StdErr.Trim()
  Vector 'demoted if=<S-denied file> exits 2' ($run.ExitCode -eq 2) "exit=$($run.ExitCode) stderr=$err"
  Vector 'demoted if=<S-denied file> names opening source' ($err.Contains('opening source')) $err
  Vector 'demoted if=<S-denied file> carries (error 5)' ($err.Contains('(error 5)')) $err
  Vector 'demoted if=<S-denied file> carries no hint' (-not $err.Contains($hint)) $err
  $ctl = Invoke-Demoted -FilePath $exe -ArgumentList @("if=$denied", "of=$ofDenied")
  Vector 'demoted if=<same file, deny removed> exits 0' ($ctl.ExitCode -eq 0) "exit=$($ctl.ExitCode) stderr=$($ctl.StdErr.Trim())"

} catch {
  Write-Host "FAIL exception: $($_.Exception.Message)"
  Write-Host $_.ScriptStackTrace
  $failures++
} finally {
  try { Remove-DemotionUser } catch { Write-Host "warning: Remove-DemotionUser: $($_.Exception.Message)" }
  if ($fmtVhd) {
    try { Dismount-TestVhd -Path $fmtVhd } catch { Write-Host "warning: could not detach ${fmtVhd}: $($_.Exception.Message)" }
  }
  try { Dismount-TestVhd -Path $vhd } catch { Write-Host "warning: could not detach ${vhd}: $($_.Exception.Message)" }
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

if ($failures -gt 0) { Write-Host "UNELEVATED-ERRORS: FAIL ($failures)"; exit 1 }
Write-Host 'UNELEVATED-ERRORS: PASS'
