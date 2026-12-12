# Native x64 Windows build with LLVM clang, the MSVC libraries and the Windows SDK.
# Zero MSYS2 required: auto-discovers LLVM clang and Visual Studio / Windows SDK.
[CmdletBinding()]
param([switch]$Check, [switch]$Test, [switch]$EnvironmentOnly)

$ErrorActionPreference = 'Stop'
$previousFastHsDir = $env:FASTHS_DIR
$previousClang = $env:CLANG

function Find-VsVars64 {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (Test-Path $vswhere) {
        $inst = & $vswhere -latest -prerelease -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>$null
        if ($inst) {
            $bat = Join-Path $inst 'VC\Auxiliary\Build\vcvars64.bat'
            if (Test-Path $bat) { return $bat }
        }
    }
    foreach ($root in @($env:ProgramFiles, ${env:ProgramFiles(x86)})) {
        if (-not $root) { continue }
        $vsBase = Join-Path $root 'Microsoft Visual Studio'
        if (Test-Path $vsBase) {
            $found = Get-ChildItem -Path $vsBase -Filter 'vcvars64.bat' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($found) { return $found.FullName }
        }
    }
    return $null
}

function Import-VcVarsIfNeeded {
    if ($env:INCLUDE -and $env:LIB) { return }
    $bat = Find-VsVars64
    if (-not $bat) { return }
    $lines = cmd.exe /c "`"$bat`" >nul 2>&1 && set"
    foreach ($line in $lines) {
        $idx = $line.IndexOf('=')
        if ($idx -gt 0) {
            [Environment]::SetEnvironmentVariable($line.Substring(0, $idx), $line.Substring($idx + 1), 'Process')
        }
    }
}

function Find-Clang {
    if ($env:CLANG -and (Test-Path $env:CLANG)) { return $env:CLANG }
    $cmd = Get-Command clang -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    foreach ($cand in @(
        (Join-Path $env:ProgramFiles 'LLVM\bin\clang.exe'),
        (Join-Path ${env:ProgramFiles(x86)} 'LLVM\bin\clang.exe')
    )) {
        if ($cand -and (Test-Path $cand)) { return $cand }
    }
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (Test-Path $vswhere) {
        $inst = & $vswhere -latest -prerelease -products * -property installationPath 2>$null
        if ($inst) {
            $vsClang = Join-Path $inst 'VC\Tools\Llvm\x64\bin\clang.exe'
            if (Test-Path $vsClang) { return $vsClang }
        }
    }
    return 'clang'
}

function Get-Sha256Hex([string]$Path) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $fs = [IO.File]::OpenRead((Resolve-Path $Path))
        try {
            $bytes = $sha.ComputeHash($fs)
            return ([BitConverter]::ToString($bytes).Replace('-', '').ToLowerInvariant())
        } finally { $fs.Dispose() }
    } finally { $sha.Dispose() }
}

Push-Location (Join-Path $PSScriptRoot '..')
try {
    Import-VcVarsIfNeeded
    if ($EnvironmentOnly) {
        if (-not ($env:INCLUDE -and $env:LIB)) { throw "MSVC and Windows SDK not found" }
        return
    }
    $clang = Find-Clang
    $env:CLANG = $clang
    $pool = if ($env:POOL) { $env:POOL } else { '4294967296' }
    $env:FASTHS_DIR = '.'
    New-Item -ItemType Directory -Force bin, build | Out-Null
    $seed = [IO.File]::OpenRead((Resolve-Path 'bootstrap/fhs.ll.gz'))
    try {
        $gzip = [IO.Compression.GZipStream]::new($seed, [IO.Compression.CompressionMode]::Decompress)
        $ir = [IO.File]::Create((Join-Path $PWD 'build/fhs0.ll'))
        try { $gzip.CopyTo($ir) } finally { $ir.Dispose(); $gzip.Dispose() }
    } finally { $seed.Dispose() }

    # Precompile rt/fastrt.o once so every subsequent fhs/fhsi build skips recompiling C runtime (~4x faster).
    & $clang -O2 -fno-stack-protector -fno-builtin -ffunction-sections -fdata-sections -fms-runtime-lib=dll -Irt -c rt/fastrt.c -o rt/fastrt.o
    if ($LASTEXITCODE -ne 0) { throw "Compiling rt/fastrt.o exited with $LASTEXITCODE" }

    & $clang -O2 -fno-stack-protector -fno-builtin -ffunction-sections -fdata-sections -fms-runtime-lib=dll -Irt -c rt/parallel.c -o rt/parallel.o
    if ($LASTEXITCODE -ne 0) { throw "Compiling rt/parallel.o exited with $LASTEXITCODE" }

    $flags = @('-O1', '-Wno-override-module', '-fno-stack-protector', '-fno-builtin',
               '-ffunction-sections', '-fdata-sections', '-fms-runtime-lib=dll',
               '-Wl,/nodefaultlib:libcmt', '-Xlinker', '/OPT:REF', '-Xlinker', '/STACK:268435456', "-DFAST_POOL_SIZE=$($pool)ULL")
    & $clang @flags build/fhs0.ll rt/fastrt.c rt/fhs_winenv.c -o bin/fhs0.exe
    if ($LASTEXITCODE -ne 0) { throw "Linking the seed exited with $LASTEXITCODE" }
    & ./bin/fhs0.exe -O1 "--pool=$pool" -isrc src/Main.hs rt/fhs_winenv.c -o bin/fhs.exe
    if ($LASTEXITCODE -ne 0) { throw "Self-compilation exited with $LASTEXITCODE" }
    & ./bin/fhs.exe -O2 -isrc src/Fhsi.hs rt/fhsi_term.c -o bin/fhsi.exe
    if ($LASTEXITCODE -ne 0) { throw "Building fhsi exited with $LASTEXITCODE" }
    & ./bin/fhs.exe -O2 -isrc src/Fhsfmt.hs rt/fhsfmt_fs.c -o bin/fhsfmt.exe
    if ($LASTEXITCODE -ne 0) { throw "Building fhsfmt exited with $LASTEXITCODE" }
    & ./bin/fhs.exe -O2 -isrc src/Fhsls.hs rt/fhsls_io.c rt/fhsfmt_fs.c -o bin/fhsls.exe
    if ($LASTEXITCODE -ne 0) { throw "Building fhsls exited with $LASTEXITCODE" }

    if ($Check) {
        & ./bin/fhs.exe -O1 -S "--pool=$pool" -isrc src/Main.hs -o build/fhs-stage3.ll
        if ($LASTEXITCODE -ne 0) { throw "Stage 3 exited with $LASTEXITCODE" }
        foreach ($file in 'build\fhs0.ll', 'build\fhs-stage3.ll') {
            & fc.exe /b bin\fhs.ll $file > $null
            if ($LASTEXITCODE -ne 0) { throw "Bootstrap mismatch between bin/fhs.ll and $file" }
        }
        Write-Output ("Bootstrap fixpoint SHA-256 " + (Get-Sha256Hex 'bin/fhs.ll'))
    }
    if ($Test) {
        & python tests/run.py
        if ($LASTEXITCODE -ne 0) { throw "Test suite exited with $LASTEXITCODE" }
    }
} finally {
    $env:FASTHS_DIR = $previousFastHsDir
    $env:CLANG = $previousClang
    Pop-Location
}
