# Self-test of the LOT offset guard patterns. Fails when a known hard-coded form is NOT caught
# or when a layout-driven form is flagged.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lot-layout-offset-patterns.ps1')

$mustFlag = @(
    'var gear = lot[12];',
    'var g = lot.Substring(12, 1);',
    'var k = lot.Substring(0, 13);',
    'var k = lot.Substring(0,20);',
    'var k = lot.Substring( 0 , 28 );',
    'if (value.Length == 28) return value;',
    'if (lot.Length >= 20)',
    'SELECT SUBSTRING(LotNo,13,1)',
    'SELECT SUBSTRING(LotNo,1,13)',
    'SELECT substring(LOT,0,14)',
    'SELECT LEFT(LOT,20)',
    'SELECT LEFT(LTRIM(RTRIM(LOT)), 20)',
    'SELECT LEFT(ISNULL(a,b),13)',
    'WHERE LEN(LotNo)>=20'
)
$mustPass = @(
    'var p = LotNoLayoutReader.TryRead(layout, lot, out parts, out error);',
    'string head = lot.Substring(0, layout.TotalLength);',
    'if (lot.Length == layout.TotalLength + 8) { }',
    'SELECT LEFT(i.LotNo,6)',
    'SELECT SUBSTRING(@LotNo,s.StartPosition,s.SegmentLength)',
    'WHERE LEN(@Search) > @MinLength',
    'var shift = code[1];'
)

$failures = @()
foreach ($line in $mustFlag) {
    $hit = $false
    foreach ($p in $script:LotOffsetPatterns) { if ([regex]::IsMatch($line, $p)) { $hit = $true; break } }
    if (-not $hit) { $failures += "NOT flagged: $line" }
}
foreach ($line in $mustPass) {
    foreach ($p in $script:LotOffsetPatterns) {
        if ([regex]::IsMatch($line, $p)) { $failures += "Wrongly flagged: $line  (pattern $p)"; break }
    }
}
if ($failures.Count -gt 0) { $failures | ForEach-Object { Write-Error $_ }; throw 'LOT offset guard self-test failed.' }
Write-Host 'LOT offset guard self-test passed.'
