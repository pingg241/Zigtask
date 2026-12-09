param([Parameter(Mandatory)][ValidateSet('model','view','history')][string]$Suite)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$source = "src/$Suite.zig"
$cases = @(Select-String -Path $source -Pattern '^test "([^"]+)"' | ForEach-Object { $_.Matches[0].Groups[1].Value })
if (!$cases.Count) { throw "No named cases in $source" }
$failed = @()
foreach ($case in $cases) {
    Write-Host "Running $case"
    & zig test $source --test-filter $case
    if ($LASTEXITCODE -ne 0) { $failed += $case }
}
if ($failed.Count) { throw ("Failed: " + ($failed -join ', ')) }
