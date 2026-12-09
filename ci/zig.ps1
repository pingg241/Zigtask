$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$version = '0.17.1'
$archive = Join-Path $env:RUNNER_TEMP 'zigtask-compiler.zip'
$name = "zig-x86_64-windows-$version"
$checksum = 'b03f477a1943673e02aca0f570e8030dffd536ce1f45cbc4d3326ec31159562e'
$ready = (Test-Path $archive -PathType Leaf) -and ((Get-FileHash $archive -Algorithm SHA256).Hash -eq $checksum)
foreach ($base in @("https://ziglang.org/download/$version", 'https://zigmirror.com')) {
    if ($ready) { break }
    try {
        Invoke-WebRequest "$base/$name.zip" -OutFile $archive -MaximumRetryCount 2
        if ((Get-FileHash $archive -Algorithm SHA256).Hash -ne $checksum) { throw 'Compiler checksum mismatch' }
        $ready = $true
        break
    } catch { Write-Warning $_ }
}
if (!$ready) { throw 'Verified Zig compiler unavailable' }
Expand-Archive $archive $env:RUNNER_TEMP
$bin = Join-Path $env:RUNNER_TEMP $name
if ((& "$bin/zig.exe" version) -ne $version) { throw 'Unexpected Zig version' }
$bin >> $env:GITHUB_PATH
