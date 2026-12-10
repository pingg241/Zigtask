$ErrorActionPreference = 'Stop'
$version = (Get-Content -LiteralPath VERSION -Raw).Trim()
$parts = $version.Split('.')
if ($parts.Length -ne 3) { throw "Expected three parts in VERSION" }
$exe = (Resolve-Path -LiteralPath dist/smoke/Zigtask.exe).Path
$info = [Diagnostics.FileVersionInfo]::GetVersionInfo($exe)
$numeric = "$($info.FileMajorPart).$($info.FileMinorPart).$($info.FileBuildPart).$($info.FilePrivatePart)"
$product = "$($info.ProductMajorPart).$($info.ProductMinorPart).$($info.ProductBuildPart).$($info.ProductPrivatePart)"
if ($numeric -cne "$($version).0" -or $product -cne "$($version).0" -or
    $info.FileVersion -cne $version -or $info.ProductVersion -cne $version -or
    $info.ProductName -cne 'Zigtask' -or $info.OriginalFilename -cne 'Zigtask.exe') {
    throw 'Packaged executable VERSIONINFO does not match VERSION and Zigtask metadata'
}
Write-Host "Native packaged VERSIONINFO verified: Zigtask $version ($numeric)"
