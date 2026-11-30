# fixture_selftest.ps1 - s7 gate: the fixed-VHD fixture builder, end to end; and
# (s10a) bin\ptyrun.exe, the pseudo-console driver the host gates use.
# The ptyrun rows need no elevation and run first. The fixture rows require
# elevation: attach read-only, check what Windows sees, detach.
$ErrorActionPreference = 'Stop'

$failures = 0
function Check([string] $what, $got, $want) {
  if ("$got" -ne "$want") {
    Write-Host "FAIL $what : got $got, want $want"
    $script:failures++
  } else { Write-Host "ok   $what" }
}

# ---- ptyrun (s10a) -----------------------------------------------------------
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$ptyrun = Join-Path $repoRoot 'bin\ptyrun.exe'
$windd = Join-Path $repoRoot 'bin\windd.exe'
function Invoke-Ptyrun([string[]] $PtyArgs) {
  $out = & $ptyrun @PtyArgs | Out-String
  @{ Code = $LASTEXITCODE; Out = $out }
}
function Get-StandIn([string] $Script) {
  # A powershell.exe that runs $Script: a prompt stand-in, since no windd prompt is
  # reachable without elevation (the disk prompt needs a physical disk).
  @('powershell.exe', '-NoProfile', '-EncodedCommand',
    [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Script)))
}
if (-not (Test-Path -LiteralPath $ptyrun)) {
  Write-Host "FAIL ptyrun: $ptyrun not found; build it with dev.ps1 build"
  $failures++
} else {
  $h = Invoke-Ptyrun @('--', $windd, '--help')
  Check 'ptyrun: windd --help returns its exit code' $h.Code 0
  Check 'ptyrun: windd --help output passes through' ($h.Out -match 'usage: windd if=') $true
  $b = Invoke-Ptyrun @('--', $windd, 'bogus=1')
  Check 'ptyrun: a failing windd returns its nonzero exit code' ($b.Code -ne 0 -and $b.Code -lt 125) $true

  $prompt = 'Write-Host "Type ABCD to write disk 9:"; $a = [Console]::In.ReadLine(); Write-Host "got=[$a]"; exit 7'
  $a = Invoke-Ptyrun (@('--answer', 'ABCD', '--') + (Get-StandIn $prompt))
  Check 'ptyrun: the answer is typed at the prompt and the exit code returned' $a.Code 7
  Check 'ptyrun: the child read the typed answer' ($a.Out -match 'got=\[ABCD\]') $true

  # --pause-at / --resume-file: the answer waits for the script (s12's renumber race).
  $tmpPty = Join-Path ([IO.Path]::GetTempPath()) ("windd-ptyrun-" + [guid]::NewGuid().ToString('N'))
  [IO.Directory]::CreateDirectory($tmpPty) | Out-Null
  try {
    $resume = Join-Path $tmpPty 'go'
    $outFile = Join-Path $tmpPty 'out.txt'
    $p = Start-Process -FilePath $ptyrun -NoNewWindow -PassThru -RedirectStandardOutput $outFile `
      -ArgumentList (@('--answer', 'ABCD', '--pause-at', '"to write disk"', '--resume-file', "`"$resume`"", '--') +
                     (Get-StandIn $prompt))
    $null = $p.Handle
    $deadline = [DateTime]::UtcNow.AddSeconds(60)
    while (-not (Test-Path -LiteralPath "$resume.paused") -and [DateTime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 100 }
    Check 'ptyrun: pause reports itself with <resume-file>.paused' (Test-Path -LiteralPath "$resume.paused") $true
    Start-Sleep -Milliseconds 700
    Check 'ptyrun: no answer is typed while paused' ($p.HasExited -or ((Get-Content -Raw -LiteralPath $outFile) -match 'got=')) $false
    New-Item -ItemType File -Path $resume | Out-Null
    $null = $p.WaitForExit(60000)
    Check 'ptyrun: after the resume the answer is typed' ((Get-Content -Raw -LiteralPath $outFile) -match 'got=\[ABCD\]') $true
    Check 'ptyrun: the paused run returns the child exit code' $p.ExitCode 7
  } finally {
    Remove-Item -Recurse -Force $tmpPty -ErrorAction SilentlyContinue
  }

  # --break-after: CTRL_BREAK once a progress line shows N >= BYTES. A real windd
  # copy of a 4 GiB zero file in 4 KiB transfers outlasts the break by construction;
  # windd answers CTRL_BREAK with exit 4.
  $srcFile = Join-Path ([IO.Path]::GetTempPath()) ("windd-ptyrun-src-" + [guid]::NewGuid().ToString('N') + '.bin')
  $savedInterval = $env:WINDD_PROGRESS_INTERVAL_MS
  try {
    & fsutil.exe file createnew $srcFile 4294967296 | Out-Null
    $env:WINDD_PROGRESS_INTERVAL_MS = '1'
    $k = Invoke-Ptyrun @('--break-after', '1048576', '--timeout', '120', '--', $windd, "if=$srcFile", 'of=nul',
                         'bs=4096', '--transfer-size=4096', 'status=progress')
    Check 'ptyrun: CTRL_BREAK stops windd, exit 4' $k.Code 4
    Check 'ptyrun: the progress it waited for is in the output' ($k.Out -match '[0-9]+ bytes \(') $true
    # --ctrl-c-after: the same with CTRL_C (RFC-0002 s12's mid-copy vector).
    $c = Invoke-Ptyrun @('--ctrl-c-after', '1048576', '--timeout', '120', '--', $windd, "if=$srcFile", 'of=nul',
                         'bs=4096', '--transfer-size=4096', 'status=progress')
    Check 'ptyrun: CTRL_C stops windd, exit 4' $c.Code 4
    $both = Invoke-Ptyrun @('--ctrl-c-after', '1', '--break-after', '1', '--', $windd, '--help')
    Check 'ptyrun: --break-after and --ctrl-c-after together are a usage error (125)' $both.Code 125

    # --ctrl-c-on (RFC-0009 s5a-ii): CTRL_C once TEXT is in the output. The child prints
    # MARK after a delay, then would sleep on and print `survived` and exit 7. A press
    # lands after MARK and not before: MARK is in the output and the child died without
    # reaching `survived`. Text that never appears sends no press: the child ends by itself.
    # ptyrun starts the child in a new process group, which starts with Ctrl+C ignored; a console
    # program that wants it (windd installs a handler) turns it back on, as this stand-in does.
    $enable = 'Add-Type -Namespace W -Name K -MemberDefinition ''[System.Runtime.InteropServices.DllImport("kernel32.dll")] public static extern bool SetConsoleCtrlHandler(System.IntPtr h, bool add);''; [W.K]::SetConsoleCtrlHandler([System.IntPtr]::Zero, $false) | Out-Null; '
    $slow = $enable + 'Write-Host "A"; Start-Sleep -Seconds 2; Write-Host "MARK"; Start-Sleep -Seconds 8; Write-Host "survived"; exit 7'
    $on = Invoke-Ptyrun (@('--ctrl-c-on', 'MARK', '--timeout', '60', '--') + (Get-StandIn $slow))
    Check 'ptyrun: --ctrl-c-on: the text had appeared when the press landed' ($on.Out -match 'MARK') $true
    Check 'ptyrun: --ctrl-c-on: the child was stopped by the press' (($on.Out -notmatch 'survived') -and $on.Code -ne 7 -and $on.Code -lt 124) $true
    $never = Invoke-Ptyrun (@('--ctrl-c-on', 'NEVER-APPEARS', '--timeout', '60', '--') + (Get-StandIn $slow))
    Check 'ptyrun: --ctrl-c-on: no text, no press (the child ends by itself)' (($never.Out -match 'survived') -and $never.Code -eq 7) $true
    $onBoth = Invoke-Ptyrun @('--ctrl-c-on', 'x', '--break-after', '1', '--', $windd, '--help')
    Check 'ptyrun: --ctrl-c-on with --break-after is a usage error (125)' $onBoth.Code 125

    # --ctrl-c-after more than once (RFC-0009 s5b's second press): each value is one press at
    # its own threshold, in order. The stand-in prints a progress line every 1.5 s, counts the
    # presses through a handler it installs after re-enabling Ctrl+C, and logs the progress
    # each press arrived at.
    $twoChild = $enable + @'
Add-Type -TypeDefinition 'public static class P { public static int N; public static int[] At = new int[3]; public static int Cur; public static void Init() { System.Console.CancelKeyPress += H; } static void H(object s, System.ConsoleCancelEventArgs e) { e.Cancel = true; if (N < 2) At[N] = Cur; N++; } }'
[P]::Init()
for ($i = 1; $i -le 6; $i++) { [P]::Cur = $i * 1000; Write-Host ("{0} bytes (x) copied" -f ($i * 1000)); Start-Sleep -Milliseconds 1500 }
Write-Host ("press1 at={0} press2 at={1} presses={2}" -f [P]::At[0], [P]::At[1], [P]::N)
exit ([P]::N + 10)
'@
    $two = Invoke-Ptyrun (@('--ctrl-c-after', '3500', '--ctrl-c-after', '1500', '--timeout', '90', '--') + (Get-StandIn $twoChild))
    $m = [regex]::Match($two.Out, 'press1 at=(\d+) press2 at=(\d+) presses=(\d+)')
    Check 'ptyrun: two --ctrl-c-after values reach the child as two presses' $(if ($m.Success) { $m.Groups[3].Value } else { 'no result line: ' + $two.Out }) 2
    Check 'ptyrun: the presses arrive in threshold order, each at its own progress' ($m.Success -and [int]$m.Groups[1].Value -ge 1500 -and [int]$m.Groups[1].Value -lt 3500 -and [int]$m.Groups[2].Value -ge 3500) $true
    Check 'ptyrun: the child saw exactly two presses (exit 12)' $two.Code 12
    $twoOn = Invoke-Ptyrun @('--ctrl-c-after', '1', '--ctrl-c-on', 'x', '--', $windd, '--help')
    Check 'ptyrun: --ctrl-c-after with --ctrl-c-on is a usage error (125)' $twoOn.Code 125
    $twoNeg = Invoke-Ptyrun @('--ctrl-c-after', '-5', '--', $windd, '--help')
    Check 'ptyrun: a negative --ctrl-c-after is a usage error (125)' $twoNeg.Code 125
    $twoBad = Invoke-Ptyrun @('--ctrl-c-after', 'x', '--', $windd, '--help')
    Check 'ptyrun: a non-numeric --ctrl-c-after is a usage error (125)' $twoBad.Code 125

    # A child's exit code above int32 (a console-control end, 0xC000013A) is relayed exactly.
    $big = Invoke-Ptyrun (@('--') + (Get-StandIn '[Environment]::Exit(-1073741510)'))
    Check 'ptyrun: a child exiting 0xC000013A is relayed exactly' ([BitConverter]::ToUInt32([BitConverter]::GetBytes([int] $big.Code), 0)) 3221225786
  } finally {
    $env:WINDD_PROGRESS_INTERVAL_MS = $savedInterval
    Remove-Item -Force $srcFile -ErrorAction SilentlyContinue
  }

  # --stderr-file (RFC-0009 s5a-ii): the child's stderr is on the file; its stdin and
  # stdout stay the pseudo console's (the typed answer reaches it, its stdout is in the output).
  $errFile = Join-Path ([IO.Path]::GetTempPath()) ("windd-ptyrun-err-" + [guid]::NewGuid().ToString('N') + '.txt')
  try {
    $bothStreams = 'Write-Host "Type ABCD to write disk 9:"; $a = [Console]::In.ReadLine(); Write-Host "OUTMARK got=[$a]"; [Console]::Error.WriteLine("ERRMARK"); exit 3'
    $e = Invoke-Ptyrun (@('--stderr-file', $errFile, '--answer', 'ABCD', '--timeout', '60', '--') + (Get-StandIn $bothStreams))
    Check 'ptyrun: --stderr-file: the child exit code is returned' $e.Code 3
    Check 'ptyrun: --stderr-file: stdout still reaches the console' ($e.Out -match 'OUTMARK') $true
    Check 'ptyrun: --stderr-file: stdin is still the console (the typed answer arrives)' ($e.Out -match 'got=\[ABCD\]') $true
    Check 'ptyrun: --stderr-file: stderr is not on the console' ($e.Out -notmatch 'ERRMARK') $true
    Check 'ptyrun: --stderr-file: stderr is in the file' ((Test-Path -LiteralPath $errFile) -and ((Get-Content -Raw -LiteralPath $errFile) -match 'ERRMARK')) $true
  } finally {
    Remove-Item -Force $errFile -ErrorAction SilentlyContinue
  }
}

if (-not [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
      [Security.Principal.WindowsBuiltInRole]::Administrator)) {
  [Console]::Error.WriteLine('fixture_selftest: the fixture rows must run from an elevated shell')
  if ($failures -gt 0) { Write-Host "FIXTURE-SELFTEST: FAIL ($failures)" }
  exit 1
}
. "$PSScriptRoot\New-FixedVhd.ps1"

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("windd-fixture-" + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($tmp) | Out-Null
try {
  # Raw variant.
  $raw = Join-Path $tmp 'raw.vhd'
  $payload = New-Object byte[] (4MB)
  [Random]::new(1234).NextBytes($payload)
  if ($payload[510] -eq 0x55 -and $payload[511] -eq 0xAA) { $payload[511] = 0 }
  New-FixedVhd -Path $raw -Payload $payload | Out-Null
  try {
    $m = Mount-TestVhd -Path $raw
    $n = $m.Number
    $disk = Get-Disk -Number $n
    Check 'raw: disk size equals payload' $disk.Size $payload.Length
    Check 'raw: disk is read-only' $disk.IsReadOnly True
    $parts = @(Get-Partition -DiskNumber $n -ErrorAction SilentlyContinue)
    Check 'raw: no partitions' $parts.Count 0
    $fs = New-Object IO.FileStream("\\.\PhysicalDrive$n", [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite, 1)
    try {
      $sector = New-Object byte[] 512
      $got = $fs.Read($sector, 0, 512)
      Check 'raw: first sector read length' $got 512
      Check 'raw: first sector equals payload' (Test-BytesEqual $sector 0 $payload 0 512) True
    } finally { $fs.Dispose() }
  } finally { Dismount-TestVhd -Path $raw }

  # Formatted variant.
  $fmtPath = Join-Path $tmp 'fmt.vhd'
  $fmt = New-FormattedVhd -Path $fmtPath -SizeBytes 64MB
  Check 'fmt: partition size nonzero' ($fmt.PartitionSize -gt 0) True
  $oracle = Read-VhdSlice -Path $fmtPath -Offset $fmt.PartitionOffset -Length $fmt.PartitionSize
  Check 'fmt: oracle slice length equals partition size' $oracle.Length $fmt.PartitionSize
  try {
    $m = Mount-TestVhd -Path $fmtPath -WaitForVolume
    Check 'fmt: volume path exists' ([bool]$m.Volume.Path) True
    Check 'fmt: volume path is accessible' ([IO.Directory]::Exists($m.Volume.Path)) True
    $back = [IO.File]::ReadAllBytes($m.Volume.Path + $fmt.KnownFile)
    Check 'fmt: known file reads back' ($back.Length -eq $fmt.KnownBytes.Length -and (Test-BytesEqual $back 0 ([byte[]]$fmt.KnownBytes) 0 $back.Length)) True
    Write-Host "fmt: volume $($m.Volume.Path) letter $($m.Volume.DriveLetter)"
  } finally { Dismount-TestVhd -Path $fmtPath }
} catch {
  Write-Host "FAIL exception: $($_.Exception.Message)"
  $failures++
} finally {
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

if ($failures -gt 0) { Write-Host "FIXTURE-SELFTEST: FAIL ($failures)"; exit 1 }
Write-Host 'FIXTURE-SELFTEST: PASS'
