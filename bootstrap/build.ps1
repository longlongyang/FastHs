# Native x64 Windows build with LLVM clang, the MSVC libraries and the Windows SDK.
[CmdletBinding()]
param([switch]$Check, [switch]$Test)

$ErrorActionPreference = 'Stop'
$previousFastHsDir = $env:FASTHS_DIR
Push-Location (Join-Path $PSScriptRoot '..')
try {
    $clang = if ($env:CLANG) { $env:CLANG } else { 'clang' }
    $pool = if ($env:POOL) { $env:POOL } else { '4294967296' }
    $env:FASTHS_DIR = '.'
    New-Item -ItemType Directory -Force bin, build | Out-Null
    $seed = [IO.File]::OpenRead((Resolve-Path 'bootstrap/fhs.ll.gz'))
    try {
        $gzip = [IO.Compression.GZipStream]::new($seed, [IO.Compression.CompressionMode]::Decompress)
        $ir = [IO.File]::Create((Join-Path $PWD 'build/fhs0.ll'))
        try { $gzip.CopyTo($ir) } finally { $ir.Dispose(); $gzip.Dispose() }
    } finally { $seed.Dispose() }

    $flags = @('-O1', '-Wno-override-module', '-fno-stack-protector', '-fno-builtin',
               '-ffunction-sections', '-fdata-sections', '-fms-runtime-lib=dll',
               '-Wl,/nodefaultlib:libcmt', '-Xlinker', '/OPT:REF', '-Xlinker', '/STACK:268435456', "-DFAST_POOL_SIZE=$($pool)ULL")
    & $clang @flags build/fhs0.ll rt/fastrt.c -o bin/fhs0.exe
    if ($LASTEXITCODE -ne 0) { throw "Linking the seed exited with $LASTEXITCODE" }
    & ./bin/fhs0.exe -O1 "--pool=$pool" -isrc src/Main.hs -o bin/fhs.exe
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
        Write-Output ("Bootstrap fixpoint SHA-256 " + (Get-FileHash bin/fhs.ll).Hash.ToLowerInvariant())
    }
    if ($Test) {
        & python tests/run.py
        if ($LASTEXITCODE -ne 0) { throw "Test suite exited with $LASTEXITCODE" }
    }
} finally {
    $env:FASTHS_DIR = $previousFastHsDir
    Pop-Location
}
