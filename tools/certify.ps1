#requires -Version 7
# The certifying gate: the whole container gate and the full rules sweep, run
# from a clean detached worktree at one sha (gates never run in the live
# checkout), with a verdict that names the sha. It does not push.
#   pwsh tools/certify.ps1 <sha>
param([Parameter(Mandatory)][string] $Sha)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
if ($Sha -notmatch '^[0-9A-Za-z][0-9A-Za-z._/~^-]*$') { Write-Host "certify: $Sha is not a revision"; exit 2 }
$full = (& git -C $repo rev-parse --verify --end-of-options "$Sha^{commit}" 2>$null)
if ($LASTEXITCODE -ne 0) { Write-Host "certify: $Sha is not a commit"; exit 2 }
$full = "$full".Trim()
if ($full -notmatch '^[0-9a-f]{40}$') { Write-Host "certify: $Sha did not resolve to a commit id"; exit 2 }
$short = $full.Substring(0, 9)
# A worktree path no one can predict: a fresh random directory name per run.
$tmp = [IO.Path]::GetTempPath()
$run = [IO.Path]::GetRandomFileName().Replace('.', '')
$wt = Join-Path $tmp "windd-certify-$short-$run"
$log = Join-Path $tmp "windd-certify-$short-$run.log"
# Keep the newest 20 of its own logs; older ones are pruned.
Get-ChildItem -LiteralPath $tmp -Filter 'windd-certify-*.log' -File -ErrorAction SilentlyContinue |
  Sort-Object LastWriteTime -Descending | Select-Object -Skip 20 |
  Remove-Item -Force -ErrorAction SilentlyContinue
& git -C $repo worktree add --detach -- $wt $full 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) {
  Write-Host "certify: worktree add failed at $wt"
  if (Test-Path -LiteralPath $wt) { Remove-Item -LiteralPath $wt -Recurse -Force -ErrorAction SilentlyContinue }
  & git -C $repo worktree prune 2>&1 | Out-Null
  exit 2
}
$sw = [Diagnostics.Stopwatch]::StartNew()
Remove-Item -LiteralPath $log -ErrorAction SilentlyContinue
$code = 1
Push-Location $wt
try {
  & pwsh -NoProfile -File (Join-Path $wt 'dev.ps1') test tests *>&1 | Out-File -FilePath $log -Encoding utf8
  $code = $LASTEXITCODE
  Write-Host ('tests stage: {0:N1} min' -f $sw.Elapsed.TotalMinutes)
  if ($code -eq 0) {
    & pwsh -NoProfile -File (Join-Path $wt 'dev.ps1') rules *>&1 | Out-File -FilePath $log -Encoding utf8 -Append
    $code = $LASTEXITCODE
  }
} finally {
  Pop-Location
  & git -C $repo worktree remove --force $wt 2>&1 | Out-Null
}
Get-Content $log | Select-String -Pattern '^(FAILED|PASSED|TIMEOUT)|exit [1-9]\d* in|Error:|dev\.ps1:' |
  Select-Object -Last 30 | ForEach-Object { $_.Line }
$verdict = if ($code -eq 0) { 'CERTIFIED' } else { 'NOT CERTIFIED' }
Write-Host ('{0} {1}: exit {2} in {3:N1} min; log {4}' -f $verdict, $full, $code, $sw.Elapsed.TotalMinutes, $log)
exit $code
