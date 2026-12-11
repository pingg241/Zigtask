param([ValidateSet('x64','arm64')][string]$Architecture = 'x64')
$ErrorActionPreference = 'Stop'
$version = (Get-Content VERSION -Raw).Trim()
if ($version -cnotmatch '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$') {
    throw "Invalid release version: $version"
}
if (!(Test-Path "docs/releases/v$version.md" -PathType Leaf)) {
    throw "Missing release notes for $version"
}
$exe = 'zig-out/bin/Zigtask.exe'
if (!(Test-Path $exe -PathType Leaf)) { throw "Cannot package missing executable: $exe" }
New-Item -ItemType Directory -Force dist | Out-Null
$name = "Zigtask-v$version-windows-$Architecture.zip"
Compress-Archive -LiteralPath $exe -DestinationPath "dist/$name" -Force
$hash = (Get-FileHash "dist/$name" -Algorithm SHA256).Hash.ToLowerInvariant()
"$hash  $name" | Set-Content -Encoding ascii dist/SHA256SUMS.txt
Expand-Archive "dist/$name" dist/smoke -Force
if ((Get-FileHash $exe).Hash -ne (Get-FileHash dist/smoke/Zigtask.exe).Hash) {
    throw 'Packaged executable does not match the build'
}
