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
