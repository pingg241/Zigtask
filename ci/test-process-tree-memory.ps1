$ErrorActionPreference = 'Stop'
. ./ci/process-tree-memory.ps1
$epoch = [datetime]::new(2026, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)
function New-Fixture([int] $Id, [int] $Parent, [int] $Seconds) {
    [pscustomobject]@{ ProcessId = $Id; ParentProcessId = $Parent; CreationDate = $epoch.AddSeconds($Seconds) }
}
$rows = @(
    (New-Fixture 100 0 10), (New-Fixture 200 100 11), (New-Fixture 300 200 13),
    (New-Fixture 400 200 1), (New-Fixture 500 400 14), (New-Fixture 600 0 1),
    [pscustomobject]@{ ProcessId = 700; ParentProcessId = 300; CreationDate = $null }
)
$members = @(Get-ObservedDescendants $rows 100 ($epoch.AddSeconds(10)))
if (($members.ProcessId -join ',') -ne '100,200,300,700') {
    throw 'Observed ancestry did not retain exact root, child and grandchild safely.'
}
if (@(Get-ObservedDescendants $rows 100 ($epoch.AddSeconds(9))).Count -ne 0) {
    throw 'Stale root process identity accepted.'
}
Write-Host 'Process-tree memory fixtures checked exact root identity, descendants and recycled parents.'

$profile = 'C:\Test Folder\zigtask-profile-123'
if (-not (Test-WebViewProfile 'msedgewebview2.exe --user-data-dir="C:\Test Folder\zigtask-profile-123\EBWebView" --type=renderer' $profile)) {
    throw 'Quoted WebView2 profile was not associated.'
}
if (-not (Test-WebViewProfile 'msedgewebview2.exe "--user-data-dir=C:\Test Folder\zigtask-profile-123" --type=gpu-process' $profile)) {
    throw 'Whole quoted WebView2 profile switch was not associated.'
}
if (Test-WebViewProfile 'msedgewebview2.exe --user-data-dir="C:\Test Folder\zigtask-profile-123-other"' $profile) {
    throw 'Unrelated similarly named WebView2 profile was accepted.'
}
Write-Host 'WebView2 profile fixtures verified exact argument parsing and excluded another profile.'
