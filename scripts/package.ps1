$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$repo = Split-Path $PSScriptRoot -Parent
$lock = Get-Content -LiteralPath (Join-Path $repo 'source-lock.json') -Raw | ConvertFrom-Json
$root = $env:SM_BUILD_ROOT
$source = Join-Path $root 'source'
$obj = Join-Path $source 'obj-msvc'
$out = Join-Path $root 'package'
$clang = Join-Path $root 'mozbuild/clang/bin/clang-cl.exe'
foreach ($dir in @('lib', 'include', 'licenses')) {
    New-Item -ItemType Directory -Path (Join-Path $out $dir) -Force | Out-Null
}

function Assert-Hash($Path, $Expected) {
    if ((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() -ne $Expected) {
        throw "Input hash mismatch: $Path"
    }
}
Assert-Hash (Join-Path $repo $lock.patch.path) $lock.patch.sha256
Assert-Hash (Join-Path $repo $lock.buildPatch.path) $lock.buildPatch.sha256
Assert-Hash (Join-Path $repo 'vendor/mozjs/mozjs.cpp') $lock.shim.cppSha256
Assert-Hash (Join-Path $repo 'vendor/mozjs/mozjs.h') $lock.shim.headerSha256
foreach ($name in @('js_static.lib', 'jsrust.lib')) {
    $files = @(Get-ChildItem -LiteralPath $obj -Recurse -File -Filter $name |
        Sort-Object { $_.FullName.Length })
    if ($files.Count -eq 0) { throw "Missing static library: $name" }
    Copy-Item -LiteralPath $files[0].FullName -Destination (Join-Path $out "lib/$name")
}
Copy-Item -Path (Join-Path $obj 'dist/include/*') -Destination (Join-Path $out 'include') -Recurse -Force
Copy-Item -LiteralPath (Join-Path $repo 'vendor/mozjs/mozjs.h') -Destination (Join-Path $out 'include/mozjs.h')
Copy-Item -LiteralPath (Join-Path $repo 'LICENSE'), (Join-Path $repo 'NOTICE') -Destination $out
Copy-Item -LiteralPath (Join-Path $repo 'licenses/AIStudio2API-MIT.txt') -Destination (Join-Path $out 'licenses')
Copy-Item -LiteralPath (Join-Path $source 'toolkit/content/license.html') -Destination (Join-Path $out 'licenses/Mozilla-third-party.html')

$include = Join-Path $out 'include'
$shimObject = Join-Path $root 'mozjs.obj'
& $clang /nologo /c /O2 /MD /std:c++20 /GR- /EHs-c- /D_HAS_EXCEPTIONS=0 /DNDEBUG /DXP_WIN /DSTATIC_JS_API /DJS_STANDALONE "/I$include" (Join-Path $repo 'vendor/mozjs/mozjs.cpp') "/Fo$shimObject"
if ($LASTEXITCODE -ne 0) { throw 'Shim compilation failed.' }
& lib.exe /nologo "/OUT:$(Join-Path $out 'lib/aistudio_mozjs_shim.lib')" $shimObject
if ($LASTEXITCODE -ne 0) { throw 'Shim archiving failed.' }
$symbols = & dumpbin.exe /symbols (Join-Path $out 'lib/aistudio_mozjs_shim.lib')
if ($LASTEXITCODE -ne 0 -or -not ($symbols -match 'UNDEF.*mzGoNative')) {
    throw 'Shim must retain the undefined mzGoNative callback.'
}
foreach ($name in @('js_static', 'jsrust', 'aistudio_mozjs_shim')) {
    $directives = & dumpbin.exe /directives (Join-Path $out "lib/$name.lib")
    if ($LASTEXITCODE -ne 0) { throw "Invalid MSVC archive: $name" }
    if ($directives -match '(?i)DEFAULTLIB:.*\b(LIBCMTD?|MSVCRTD|MSVCPRTD)\b') {
        throw "Static or debug CRT detected: $name"
    }
    [IO.File]::WriteAllLines((Join-Path $root "$name-directives.txt"), $directives, [Text.UTF8Encoding]::new($false))
}
$smokeObject = Join-Path $root 'smoke.obj'
& cl.exe /nologo /TC /std:c17 /O2 /MD "/I$include" /c (Join-Path $repo 'tests/smoke.c') "/Fo$smokeObject"
if ($LASTEXITCODE -ne 0) { throw 'C smoke compilation failed.' }
$libraries = @('aistudio_mozjs_shim', 'js_static', 'jsrust')
$args = @('/NOLOGO', '/MACHINE:X64', '/STACK:2097152', '/VERBOSE:LIB',
    "/OUT:$(Join-Path $root 'smoke.exe')", "/LIBPATH:$(Join-Path $out 'lib')", $smokeObject)
$args += @($libraries + $lock.systemLibraries | ForEach-Object { "$_.lib" })
& $env:SM_MSVC_LINK @args > (Join-Path $root 'link.log') 2>&1
if ($LASTEXITCODE -ne 0) {
    Get-Content -LiteralPath (Join-Path $root 'link.log') -Tail 100
    throw 'Microsoft link.exe smoke link failed.'
}
$smokeOutput = & (Join-Path $root 'smoke.exe') 2>&1
if ($LASTEXITCODE -ne 0) { throw "Smoke test failed: $smokeOutput" }
$smokeOutput | Write-Host
$compilerVersion = & $clang --version
$rustVersion = & rustup run 1.90.0 rustc -Vv
$linkVersion = & $env:SM_MSVC_LINK /? 2>&1 | Select-Object -First 2
$receipt = [ordered]@{
    schemaVersion = 1
    version = $lock.version
    source = $lock.source
    patch = $lock.patch
    buildPatch = $lock.buildPatch
    shim = $lock.shim
    target = $lock.target
    crt = $lock.crt
    configuration = 'release'
    configure = @(Get-Content -LiteralPath (Join-Path $repo 'config/mozconfig') |
        Where-Object { $_ -match '^ac_add_options ' } | ForEach-Object { $_.Substring(15) })
    environment = @{ CFLAGS = '-MD'; CXXFLAGS = '-MD'; RUSTFLAGS = '-C target-feature=-crt-static' }
    tools = @{ mozillaBuild = $lock.mozillaBuild; clang = $compilerVersion; rust = $rustVersion;
        msvcLink = $linkVersion; vcToolsVersion = $env:VCToolsVersion; windowsSdk = $env:WindowsSDKVersion }
    libraries = $libraries
    systemLibraries = $lock.systemLibraries
    smoke = @{ passed = $true; output = "$smokeOutput"; compiler = 'cl.exe /TC /MD';
        linker = 'Microsoft link.exe'; expression = '1+1'; expected = 2 }
    workflow = @{ repository = $env:GITHUB_REPOSITORY; commit = $env:GITHUB_SHA; runId = $env:GITHUB_RUN_ID }
    files = @(Get-ChildItem -LiteralPath $out -Recurse -File | ForEach-Object {
        @{ path = [IO.Path]::GetRelativePath($out, $_.FullName).Replace('\', '/');
           sha256 = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant() }
    })
}
[IO.File]::WriteAllText((Join-Path $out 'build-receipt.json'), ($receipt | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
$dist = Join-Path $repo 'dist'
New-Item -ItemType Directory -Path $dist -Force | Out-Null
$zip = Join-Path $dist "spidermonkey-$($lock.version)-$($lock.target).zip"
Compress-Archive -Path (Join-Path $out '*') -DestinationPath $zip -CompressionLevel Optimal
$sha = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
[IO.File]::WriteAllText((Join-Path $dist 'SHA256SUMS'), "$sha  $([IO.Path]::GetFileName($zip))`n", [Text.UTF8Encoding]::new($false))
