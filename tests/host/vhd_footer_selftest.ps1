# vhd_footer_selftest.ps1 - unelevated check of the VHD footer builder.
# Builds raw VHD files and parses every footer field back independently.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\New-FixedVhd.ps1"

$failures = 0
function Check([string] $what, $got, $want) {
  if ("$got" -ne "$want") {
    Write-Host "FAIL $what : got $got, want $want"
    $script:failures++
  }
}
function BE([byte[]] $b, [int] $off, [int] $len) {
  [uint64] $v = 0
  for ($i = 0; $i -lt $len; $i++) { $v = ($v * 256) + $b[$off + $i] }
  $v
}

# CHS worked by hand from the spec algorithm (spt=17 branch).
#   3 MiB   = 6144 sectors:   cth = 6144/17 = 361;   heads = (361+1023)/1024 = 1 -> 4;
#             361 < 4096 so spt stays 17;            cylinders = 361/4 = 90      -> 90/4/17
#   4 MiB   = 8192 sectors:   cth = 8192/17 = 481;   heads -> 4; cylinders = 120 -> 120/4/17
#   127 MiB = 260096 sectors: cth = 260096/17 = 15299; heads = (15299+1023)/1024 = 15;
#             15299 < 15*1024 = 15360 so spt stays 17; cylinders = 15299/15 = 1019 -> 1019/15/17
$expectChs = @{ 3MB = '90/4/17'; 4MB = '120/4/17'; 127MB = '1019/15/17' }

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("windd-footer-" + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($tmp) | Out-Null
try {
  foreach ($size in 3MB, 4MB, 127MB) {
    $label = "$($size / 1MB)MiB"
    $payload = New-Object byte[] $size
    [Random]::new(42).NextBytes($payload)
    $payload[510] = 0; $payload[511] = 0
    $vhd = Join-Path $tmp "$label.vhd"
    New-FixedVhd -Path $vhd -Payload $payload | Out-Null

    $all = [IO.File]::ReadAllBytes($vhd)
    Check "$label file length" $all.Length ($size + 512)
    Check "$label payload intact" ([Linq.Enumerable]::SequenceEqual([byte[]]$all[0..($size - 1)], $payload)) True
    $f = [byte[]]$all[$size..($size + 511)]

    Check "$label cookie" ([Text.Encoding]::ASCII.GetString($f, 0, 8)) 'conectix'
    Check "$label features" (BE $f 8 4) 2
    Check "$label version" ('0x{0:X8}' -f (BE $f 12 4)) '0x00010000'
    Check "$label data offset" ('0x{0:X16}' -f (BE $f 16 8)) '0xFFFFFFFFFFFFFFFF'
    $ts = [int64](BE $f 24 4)
    $now = [int64]([DateTime]::UtcNow - [DateTime]::new(2000, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)).TotalSeconds
    Check "$label timestamp within 120s of now" ([Math]::Abs($now - $ts) -lt 120) True
    Check "$label creator app" ([Text.Encoding]::ASCII.GetString($f, 28, 4)) 'wndd'
    Check "$label creator host os" ([Text.Encoding]::ASCII.GetString($f, 36, 4)) 'Wi2k'
    Check "$label original size" (BE $f 40 8) $size
    Check "$label current size" (BE $f 48 8) $size
    Check "$label chs" ("{0}/{1}/{2}" -f (BE $f 56 2), $f[58], $f[59]) $expectChs[$size]
    Check "$label disk type" (BE $f 60 4) 2
    # Checksum: one's complement of the byte sum with the checksum field zeroed.
    [uint64] $sum = 0
    for ($i = 0; $i -lt 512; $i++) { if ($i -lt 64 -or $i -ge 68) { $sum += $f[$i] } }
    Check "$label checksum" (BE $f 64 4) ([uint64]4294967295 - ($sum -band 4294967295))
    Check "$label unique id nonzero" (($f[68..83] | Where-Object { $_ -ne 0 }).Count -gt 0) True
    Check "$label saved state" $f[84] 0
    Check "$label reserved zero" (($f[85..511] | Where-Object { $_ -ne 0 }).Count) 0

    # Two builds must get distinct unique ids.
    $vhd2 = Join-Path $tmp "$label-b.vhd"
    New-FixedVhd -Path $vhd2 -Payload $payload | Out-Null
    $f2 = [IO.File]::ReadAllBytes($vhd2)[$size..($size + 511)]
    Check "$label unique ids differ" (-join $f[68..83] -ne -join $f2[68..83]) True
    Remove-Item $vhd, $vhd2
  }

  # -PayloadFile and -ZeroBytes produce the same layout.
  $pf = Join-Path $tmp 'p.bin'
  [IO.File]::WriteAllBytes($pf, (New-Object byte[] 3MB))
  New-FixedVhd -Path (Join-Path $tmp 'pf.vhd') -PayloadFile $pf | Out-Null
  Check 'PayloadFile length' ((Get-Item (Join-Path $tmp 'pf.vhd')).Length) (3MB + 512)
  New-FixedVhd -Path (Join-Path $tmp 'z.vhd') -ZeroBytes 3MB | Out-Null
  Check 'ZeroBytes length' ((Get-Item (Join-Path $tmp 'z.vhd')).Length) (3MB + 512)

  # Preconditions refuse.
  function Refuses([string] $what, [scriptblock] $sb) {
    $threw = $false
    try { & $sb | Out-Null } catch { $threw = $true }
    Check "refuses $what" $threw True
  }
  $bad = Join-Path $tmp 'bad.vhd'
  Refuses 'payload under 3 MiB' { New-FixedVhd -Path $bad -Payload (New-Object byte[] (3MB - 512)) }
  Refuses 'non-512 multiple' { New-FixedVhd -Path $bad -Payload (New-Object byte[] (3MB + 1)) }
  Refuses '0x55AA sector 0' {
    $p = New-Object byte[] 3MB; $p[510] = 0x55; $p[511] = 0xAA
    New-FixedVhd -Path $bad -Payload $p
  }
} finally {
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

if ($failures -gt 0) { Write-Host "VHD-FOOTER-SELFTEST: FAIL ($failures)"; exit 1 }
Write-Host 'VHD-FOOTER-SELFTEST: PASS'
