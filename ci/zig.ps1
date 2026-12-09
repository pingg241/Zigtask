$ErrorActionPreference = 'Stop'
$version = '0.14.1'
$archive = Join-Path $env:RUNNER_TEMP 'zigtask-compiler.zip'
$name = "zig-x86_64-windows-$version"
$checksum = '554f5378228923ffd558eac35e21af020c73789d87afeabf4bfd16f2e6feed2c'
$ready = $false
foreach ($base in @("https://ziglang.org/download/$version", 'https://zigtools-releases.nyc3.digitaloceanspaces.com/zig')) {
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
