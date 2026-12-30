# Build a heap-forensics copy of the VM (WEB-033).
# Compiles every host/runtime translation unit with malloc/free/strdup renamed to
# the tracker in docs/study/probes/heap_probe, then links it into host/c/tllvm_hp.exe.
# Usage: pwsh -NoProfile -File docs/study/probes/build-hp-probe.ps1
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
if (-not (Test-Path "$root\host\c")) { $root = 'F:\TLLOS-AI-study' }
$gcc = "$root\toolchain\mingw64\bin\gcc.exe"
$hostc = "$root\host\c"
$rt = "$root\runtime"
$hpdir = "$PSScriptRoot\heap_probe"
$obj = "$hostc\hpobj"
New-Item -ItemType Directory -Force -Path $obj | Out-Null

$defs = @('-Dmalloc=hp_malloc', '-Dcalloc=hp_calloc', '-Drealloc=hp_realloc',
          '-Dfree=hp_free', '-Dstrdup=hp_strdup')
$common = @('-O1', '-g', '-std=c99', '-D_WIN32', "-I$rt", '-Wno-unused-variable')

$units = @('main.c','vm.c','http_server.c','json.c','builtin.c','ffi_builtin.c',
           'sqlite_builtin.c','crypto_builtin.c','password_builtin.c','hmac_builtin.c',
           'http_client_builtin.c')
Push-Location $hostc
try {
    foreach ($u in $units) {
        & $gcc @common @defs -c $u -o "$obj\$($u -replace '\.c$','.o')"
        if ($LASTEXITCODE -ne 0) { throw "compile failed: $u" }
    }
    foreach ($u in @("$rt\value.c", "$rt\arithmetic.c", "$rt\io.c")) {
        $name = [System.IO.Path]::GetFileName($u) -replace '\.c$','.o'
        & $gcc @common @defs -c $u -o "$obj\rt_$name"
        if ($LASTEXITCODE -ne 0) { throw "compile failed: $u" }
    }
    & $gcc -O1 -g -std=c99 -c "$hpdir\heap_probe.c" -o "$obj\heap_probe.o"
    if ($LASTEXITCODE -ne 0) { throw "compile failed: heap_probe.c" }
    if (-not (Test-Path "$obj\sqlite3.o")) {
        & $gcc -O1 -std=c99 -D_WIN32 -c sqlite3.c -o "$obj\sqlite3.o"
        if ($LASTEXITCODE -ne 0) { throw "compile failed: sqlite3.c" }
    }
    $objs = Get-ChildItem $obj -Filter *.o | ForEach-Object { $_.FullName }
    & $gcc '-Wl,--stack,67108864' -o "$hostc\tllvm_hp.exe" @objs -lm -lbcrypt -lwinhttp -lws2_32 -lpthread
    if ($LASTEXITCODE -ne 0) { throw 'link failed' }
    $sz = (Get-Item "$hostc\tllvm_hp.exe").Length
    "BUILD OK: tllvm_hp.exe $sz bytes"
}
finally { Pop-Location }
