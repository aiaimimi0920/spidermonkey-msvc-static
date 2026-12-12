$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$ProgressPreference = 'SilentlyContinue'
$repo = Split-Path $PSScriptRoot -Parent
$lock = Get-Content -LiteralPath (Join-Path $repo 'source-lock.json') -Raw | ConvertFrom-Json
$root = $env:SM_BUILD_ROOT
if (-not $root -or $root -notmatch '^C:[\\/]') { throw 'SM_BUILD_ROOT must be on C:.' }
New-Item -ItemType Directory -Path $root -Force | Out-Null

function Get-VerifiedFile($Url, $Hash, $Destination) {
    if ($Hash -notmatch '^[a-f0-9]{64}$') { throw 'Invalid pinned SHA256.' }
    & curl.exe --fail --location --retry 3 --output $Destination $Url
    if ($LASTEXITCODE -ne 0) { throw "Download failed: $Url" }
    if ((Get-FileHash -LiteralPath $Destination -Algorithm SHA256).Hash.ToLowerInvariant() -ne $Hash) {
        throw "SHA256 mismatch: $Destination"
    }
}

Get-VerifiedFile $lock.source.url $lock.source.sha256 (Join-Path $root 'source.tar.gz')
New-Item -ItemType Directory -Path (Join-Path $root 'source') -Force | Out-Null
& "$env:SystemRoot\System32\tar.exe" -xzf (Join-Path $root 'source.tar.gz') --strip-components=1 -C (Join-Path $root 'source')
if ($LASTEXITCODE -ne 0) { throw 'Source extraction failed.' }
if ((Get-FileHash -LiteralPath (Join-Path $repo $lock.buildPatch.path) -Algorithm SHA256).Hash.ToLowerInvariant() -ne $lock.buildPatch.sha256) {
    throw 'Build compatibility patch SHA256 mismatch.'
}
Get-VerifiedFile $lock.mozillaBuild.url $lock.mozillaBuild.sha256 (Join-Path $root 'MozillaBuild.exe')
$process = Start-Process -FilePath (Join-Path $root 'MozillaBuild.exe') -ArgumentList @('/S', '/D=C:\mozilla-build') -WindowStyle Hidden -Wait -PassThru
if ($process.ExitCode -ne 0) { throw "MozillaBuild installer failed: $($process.ExitCode)" }
if (-not (Test-Path -LiteralPath 'C:\mozilla-build\msys2\usr\bin\bash.exe')) {
    throw 'MozillaBuild bash is missing.'
}

$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if ($LASTEXITCODE -ne 0 -or -not $vs) { throw 'Visual Studio C++ toolchain is missing.' }
$toolset = @(Get-ChildItem -LiteralPath (Join-Path $vs 'VC/Tools/MSVC') -Directory |
    Where-Object Name -Like "$($lock.msvcToolset).*" | Sort-Object Name -Descending)
if ($toolset.Count -eq 0) { throw 'The pinned MSVC toolset is missing.' }
if (-not (Test-Path -LiteralPath (Join-Path $toolset[0].FullName 'atlmfc/include/atlbase.h'))) {
    if ($env:GITHUB_ACTIONS -ne 'true') {
        throw 'Install the matching MSVC 14.44 ATL/MFC components before building.'
    }
    # 只在一次性 CI runner 补齐固定工具集，不修改本地开发机的 VS。
    $installer = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\setup.exe"
    $install = Start-Process -FilePath $installer -ArgumentList @(
        'modify', '--installPath', "`"$vs`"", '--quiet', '--norestart',
        '--add', 'Microsoft.VisualStudio.Component.VC.14.44.17.14.ATL',
        '--add', 'Microsoft.VisualStudio.Component.VC.14.44.17.14.MFC'
    ) -WindowStyle Hidden -Wait -PassThru
    if ($install.ExitCode -notin @(0, 3010)) {
        throw "ATL/MFC installation failed: $($install.ExitCode)"
    }
    if (-not (Test-Path -LiteralPath (Join-Path $toolset[0].FullName 'atlmfc/include/atlbase.h'))) {
        throw 'Pinned ATL headers are still missing after installation.'
    }
}
$devcmd = Join-Path $vs 'Common7\Tools\VsDevCmd.bat'
$lines = & cmd.exe /d /s /c "`"$devcmd`" -no_logo -arch=x64 -host_arch=x64 -vcvars_ver=$($lock.msvcToolset) >nul && set"
if ($LASTEXITCODE -ne 0) { throw 'VsDevCmd failed.' }
foreach ($line in $lines) {
    if ($line -match '^([^=]+)=(.*)$') {
        [Environment]::SetEnvironmentVariable($Matches[1], $Matches[2], 'Process')
    }
}
if (-not $env:VCToolsVersion.StartsWith("$($lock.msvcToolset).")) {
    throw "Expected MSVC $($lock.msvcToolset), got $env:VCToolsVersion"
}
$link = (Get-Command link.exe -ErrorAction Stop).Source
if ($link -notmatch '\\VC\\Tools\\MSVC\\') { throw 'Expected Microsoft link.exe.' }
$env:SM_MSVC_LINK = $link.Replace('\', '/')
$env:SM_REPO = $repo.Replace('\', '/')
$env:MOZILLABUILD = 'C:\mozilla-build\'
$env:RUSTUP_HOME = Join-Path $root 'rustup'
$env:CARGO_HOME = Join-Path $root 'cargo'
& rustup toolchain install 1.90.0 --profile minimal --target x86_64-pc-windows-msvc
if ($LASTEXITCODE -ne 0) { throw 'Rust toolchain installation failed.' }
$env:PATH = "$env:CARGO_HOME\bin;$env:PATH"
& 'C:\mozilla-build\msys2\usr\bin\bash.exe' --noprofile --norc -c 'export PATH="/c/mozilla-build/python3:/c/mozilla-build/python3/Scripts:/c/mozilla-build/msys2/usr/bin:/c/mozilla-build/msys2/mingw64/bin:$PATH"; bash "$(cygpath -u "$SM_REPO")/scripts/build.sh"'
if ($LASTEXITCODE -ne 0) { throw 'SpiderMonkey build failed.' }
& (Join-Path $PSScriptRoot 'package.ps1')
