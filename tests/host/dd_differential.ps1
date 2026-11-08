# dd_differential.ps1 - the host half of RFC-0002 s0c: the same operands through
# GNU dd (Git for Windows' usr\bin\dd.exe) on temporary files, the outcomes
# written to tests\fuzz\dd_differential.corpus, which the container gate
# tests\e2e\t_dd_differential.nim replays against windd alone (the servercore
# image has no dd). Unelevated; no device is ever named.
#
#   dd_differential.ps1              regenerate into a temp file and compare the
#                                    case lines with the committed corpus (the
#                                    host.yml gate: the corpus is reproducible
#                                    from the runner's dd); DD-DIFFERENTIAL: PASS
#   dd_differential.ps1 -Write       regenerate the committed corpus in place
#   dd_differential.ps1 -Compare X   also run windd.exe X on every case and print
#                                    each difference (discovery; the gate's
#                                    deviation table lives in the Nim test, so
#                                    the differences printed here decide nothing;
#                                    bin\windd.exe when present and -Compare is
#                                    not given, as on the runner)
#
# Corpus line (tab-separated key=value):
#   id=N  src=SIZE:SEED|-  dst=SIZE:SEED|-  args=<operands after if= and of=>
#   gnu=ok|fail  exit=N  out=LEN:SHA1|-
# SIZE:SEED names a file of SIZE bytes of xorshift32 output seeded with SEED
# (Get-Bytes here, `bytes` in the Nim test; the header's prng-check line pins
# the two to one stream). `-` is an absent file. `out` is the target after
# GNU dd ran: its length and SHA-1, or absent.
#requires -Version 7
[CmdletBinding()]
param(
  [switch] $Write,
  [string] $Compare = '',
  [int] $Cases = 320,
  [uint32] $Seed = 1
)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$corpusPath = Join-Path $repo 'tests\fuzz\dd_differential.corpus'

function Find-GnuDd {
  $candidates = @()
  $exec = & git --exec-path 2>$null
  if ($LASTEXITCODE -eq 0 -and $exec) {
    # <git>\mingw64\libexec\git-core -> <git>\usr\bin\dd.exe
    $candidates += Join-Path (Split-Path (Split-Path (Split-Path $exec))) 'usr\bin\dd.exe'
  }
  $candidates += 'C:\Program Files\Git\usr\bin\dd.exe'
  foreach ($c in $candidates) { if (Test-Path -LiteralPath $c) { return (Resolve-Path -LiteralPath $c).Path } }
  throw 'GNU dd not found: Git for Windows (usr\bin\dd.exe) is required'
}

# ---- xorshift32: the one generator both halves implement -------------------
function New-Rng([uint32] $S) {
  $s = $S -bxor [uint32]2654435769
  if ($s -eq 0) { $s = [uint32]1 }
  [pscustomobject]@{ State = [uint32]$s }
}
function Next-U32($rng) {
  $s = [uint32]$rng.State
  $s = $s -bxor ($s -shl 13)
  $s = $s -bxor ($s -shr 17)
  $s = $s -bxor ($s -shl 5)
  $rng.State = $s
  $s
}
function Get-Bytes([int] $Size, [uint32] $S) {
  $out = [byte[]]::new($Size)
  $rng = New-Rng $S
  $i = 0
  while ($i -lt $Size) {
    $w = Next-U32 $rng
    $n = [Math]::Min(4, $Size - $i)
    for ($k = 0; $k -lt $n; $k++) { $out[$i + $k] = [byte](($w -shr (8 * $k)) -band 255) }
    $i += $n
  }
  , $out
}
function Pick($rng, [object[]] $From) { $From[(Next-U32 $rng) % $From.Count] }
function Chance($rng, [int] $Percent) { ((Next-U32 $rng) % 100) -lt $Percent }

function Get-Sha1Hex([byte[]] $Data) {
  $h = [System.Security.Cryptography.SHA1]::Create()
  try { ($h.ComputeHash($Data) | ForEach-Object { $_.ToString('x2') }) -join '' } finally { $h.Dispose() }
}

# ---- cases -------------------------------------------------------------------
$sizes = @(0, 1, 3, 511, 512, 513, 1000, 1024, 1536, 4095, 4096, 4097, 8192, 10000, 65536, 70000)
$blocks = @('1', '3', '7', '100', '512', '513', '1000', '1k', '1K', '2b', '4K', '1x512', '1kB', '8K', '64K', '1KiB')
$offsets = @('0', '1', '2', '3', '10', '100', '1kB', '512B', '2K', '1k')
$counts = @('0', '1', '2', '5', '100', '1kB', '3K', '1k')
$convs = @('notrunc', 'excl', 'nocreat', 'fsync', 'fdatasync', 'notrunc,fsync', 'notrunc,nocreat')
$unsupported = @('conv=noerror', 'conv=sync', 'conv=sparse', 'conv=swab', 'conv=lcase', 'conv=ucase',
                 'conv=ascii', 'conv=ebcdic', 'conv=ibm', 'conv=block', 'conv=unblock', 'oflag=append',
                 'conv=noerror,sync')

function New-Cases([int] $N, [uint32] $S) {
  $rng = New-Rng $S
  for ($i = 1; $i -le $N; $i++) {
    $src = if (Chance $rng 3) { '-' } else { "$(Pick $rng $sizes):$i" }
    $dst = if (Chance $rng 40) { '-' } else { "$(Pick $rng $sizes):$(1000 + $i)" }
    $ops = [System.Collections.Generic.List[string]]::new()
    switch ((Next-U32 $rng) % 4) {
      0 { }
      1 { $ops.Add("bs=$(Pick $rng $blocks)") }
      2 { $ops.Add("ibs=$(Pick $rng $blocks)"); $ops.Add("obs=$(Pick $rng $blocks)") }
      3 { $ops.Add("bs=$(Pick $rng $blocks)"); $ops.Add("obs=$(Pick $rng $blocks)") }
    }
    $iflags = [System.Collections.Generic.List[string]]::new()
    $oflags = [System.Collections.Generic.List[string]]::new()
    if (Chance $rng 50) {
      $ops.Add("skip=$(Pick $rng $offsets)")
      if (Chance $rng 30) { $iflags.Add('skip_bytes') }
    }
    if (Chance $rng 50) {
      $ops.Add("seek=$(Pick $rng $offsets)")
      if (Chance $rng 30) { $oflags.Add('seek_bytes') }
    }
    if (Chance $rng 50) {
      $ops.Add("count=$(Pick $rng $counts)")
      if (Chance $rng 30) { $iflags.Add('count_bytes') }
    }
    if (Chance $rng 10) { $iflags.Add('fullblock') }
    if (Chance $rng 10) { $oflags.Add((Pick $rng @('sync', 'dsync'))) }
    if ($iflags.Count -gt 0) { $ops.Add("iflag=$($iflags -join ',')") }
    if ($oflags.Count -gt 0) { $ops.Add("oflag=$($oflags -join ',')") }
    if (Chance $rng 45) { $ops.Add("conv=$(Pick $rng $convs)") }
    if (Chance $rng 12) { $ops.Add((Pick $rng $unsupported)) }
    if (Chance $rng 30) { $ops.Add("status=$(Pick $rng @('none', 'noxfer', 'progress'))") }
    [pscustomobject]@{ Id = $i; Src = $src; Dst = $dst; Args = @($ops) }
  }
}

# ---- running a tool ----------------------------------------------------------
function Invoke-Tool([string] $Exe, [string[]] $ArgList) {
  $psi = [System.Diagnostics.ProcessStartInfo]::new($Exe)
  foreach ($a in $ArgList) { $psi.ArgumentList.Add($a) }
  $psi.UseShellExecute = $false
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.RedirectStandardInput = $true
  $p = [System.Diagnostics.Process]::Start($psi)
  $p.StandardInput.Close()
  $outTask = $p.StandardOutput.ReadToEndAsync()
  $err = $p.StandardError.ReadToEnd()
  if (-not $p.WaitForExit(60000)) { $p.Kill($true); throw "$Exe did not exit within 60 s: $($ArgList -join ' ')" }
  $p.WaitForExit()
  [pscustomobject]@{ Exit = $p.ExitCode; Out = $outTask.Result; Err = $err }
}

function Set-Spec([string] $Path, [string] $Spec) {
  if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Force }
  if ($Spec -eq '-') { return }
  $size, $seed = $Spec.Split(':')
  [IO.File]::WriteAllBytes($Path, (Get-Bytes ([int]$size) ([uint32]$seed)))
}
function Get-OutSpec([string] $Path) {
  if (-not (Test-Path -LiteralPath $Path)) { return '-' }
  $bytes = [IO.File]::ReadAllBytes($Path)
  "$($bytes.Length):$(Get-Sha1Hex $bytes)"
}

function Invoke-Case([string] $Exe, [string] $Dir, $Case) {
  # Forward slashes: GNU dd under msys reads them as written, and so does windd.
  $src = (Join-Path $Dir 'src.bin').Replace('\', '/')
  $dst = (Join-Path $Dir 'dst.bin').Replace('\', '/')
  Set-Spec $src $Case.Src
  Set-Spec $dst $Case.Dst
  $r = Invoke-Tool $Exe (@("if=$src", "of=$dst") + $Case.Args)
  [pscustomobject]@{ Exit = $r.Exit; Err = $r.Err; Out = (Get-OutSpec $dst) }
}

function Format-Line($Case, $Gnu) {
  $ok = if ($Gnu.Exit -eq 0) { 'ok' } else { 'fail' }
  "id=$($Case.Id)`tsrc=$($Case.Src)`tdst=$($Case.Dst)`targs=$($Case.Args -join ' ')`tgnu=$ok`texit=$($Gnu.Exit)`tout=$($Gnu.Out)"
}

# ---- main --------------------------------------------------------------------
$dd = Find-GnuDd
$ddVersion = (& $dd --version 2>&1 | Select-Object -First 1)
if (-not $Compare) {
  $built = Join-Path $repo 'bin\windd.exe'
  if (Test-Path -LiteralPath $built) { $Compare = $built }
}
if ($Compare) { Write-Host "comparing with $Compare" }
$work = Join-Path ([IO.Path]::GetTempPath()) ('windd-dddiff-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force $work | Out-Null
$lines = [System.Collections.Generic.List[string]]::new()
$lines.Add("# windd dd differential corpus (RFC-0002 s0c): GNU dd's outcomes, replayed against windd by tests/e2e/t_dd_differential.nim")
$lines.Add("# regenerate: pwsh -NoProfile -File tests/host/dd_differential.ps1 -Write -Cases $Cases -Seed $Seed")
$lines.Add("# dd: $ddVersion")
$lines.Add("# prng-check: size=4096 seed=7 sha1=$(Get-Sha1Hex (Get-Bytes 4096 7))")
$differences = 0
$okCount = 0
try {
  $caseList = @(New-Cases $Cases $Seed)
  foreach ($c in $caseList) {
    $gnu = Invoke-Case $dd $work $c
    if ($gnu.Exit -eq 0) { $okCount++ }
    $lines.Add((Format-Line $c $gnu))
    if ($Compare) {
      $w = Invoke-Case $Compare $work $c
      $gnuOk = $gnu.Exit -eq 0
      $wOk = $w.Exit -eq 0
      if ($gnuOk -ne $wOk -or $gnu.Out -ne $w.Out) {
        $differences++
        Write-Host "DIFF id=$($c.Id) src=$($c.Src) dst=$($c.Dst) args=[$($c.Args -join ' ')]"
        $gnuSaid = @($gnu.Err -split "`n" | Where-Object { $_.Trim() }) | Select-Object -Last 1
        $wSaid = @($w.Err -split "`n" | Where-Object { $_ -match 'windd:' }) | Select-Object -First 1
        Write-Host "     gnu exit=$($gnu.Exit) out=$($gnu.Out) $("$gnuSaid".Trim())"
        Write-Host "     windd exit=$($w.Exit) out=$($w.Out) $("$wSaid".Trim())"
      }
    }
  }
} finally {
  Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}
Write-Host "cases: $($caseList.Count) (GNU ok: $okCount, failed: $($caseList.Count - $okCount)); $ddVersion"
if ($Compare) { Write-Host "windd differences: $differences" }

if ($Write) {
  [IO.File]::WriteAllText($corpusPath, (($lines -join "`n") + "`n"), [Text.UTF8Encoding]::new($false))
  Write-Host "wrote $corpusPath"
  exit 0
}

# The gate: the committed corpus is what this machine's dd reproduces, case for
# case. The header's dd line may differ (another version); everything else
# must not.
if (-not (Test-Path -LiteralPath $corpusPath)) { Write-Host "DD-DIFFERENTIAL: FAIL (no corpus at $corpusPath; run with -Write)"; exit 1 }
$committed = @(Get-Content -LiteralPath $corpusPath | Where-Object { $_ -notlike '# dd:*' -and $_ -notlike '# regenerate:*' })
$fresh = @($lines | Where-Object { $_ -notlike '# dd:*' -and $_ -notlike '# regenerate:*' })
$bad = 0
$n = [Math]::Max($committed.Count, $fresh.Count)
for ($i = 0; $i -lt $n; $i++) {
  $a = if ($i -lt $committed.Count) { $committed[$i] } else { '<missing>' }
  $b = if ($i -lt $fresh.Count) { $fresh[$i] } else { '<missing>' }
  if ($a -ne $b) {
    $bad++
    if ($bad -le 20) { Write-Host "MISMATCH line $($i + 1):`n  committed: $a`n  here:      $b" }
  }
}
if ($bad -gt 0) {
  Write-Host "DD-DIFFERENTIAL: FAIL ($bad line(s) differ from the committed corpus; this dd: $ddVersion)"
  exit 1
}
Write-Host "DD-DIFFERENTIAL: PASS ($($caseList.Count) cases reproduced; $ddVersion)"
exit 0
