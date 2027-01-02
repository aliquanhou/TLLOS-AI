@echo off
REM ============================================================
REM TLL OS - Build Native Launcher (Windows)
REM Usage: scripts\build.bat
REM ============================================================
REM P2-01-B.6 Build & Source Convergence:
REM   Bytecode VM now uses Shared TLL Runtime Core (runtime/) instead of
REM   the old host/c/value.c. Bytecode and Native targets share the exact
REM   same value semantics, reference counting, and arithmetic implementations.
REM
REM Compiler selection (2026-12-29):
REM   This repository ships SOURCES ONLY. .gitignore excludes *.exe and
REM   host/c/tcc.zip, so a fresh clone contains neither a compiler nor
REM   tllvm.exe. This script therefore probes, in order:
REM     1. host\c\tcc\tcc\tcc.exe  (bundled tcc, only if someone extracted it)
REM     2. tcc on PATH
REM     3. gcc on PATH            (MSYS2 MinGW-w64 / TDM-GCC)
REM   If none is found it prints concrete install hints instead of
REM   the old dead-end "tcc.zip not found".
setlocal enabledelayedexpansion

set "REPO_ROOT=%~dp0.."
set "HOST_C=%REPO_ROOT%\host\c"
set "RUNTIME_CORE=%REPO_ROOT%\runtime"
set "TCC_EXE=%HOST_C%\tcc\tcc\tcc.exe"
set "TLLVM_EXE=%HOST_C%\tllvm.exe"
set "CC="
set "CCTYPE="

echo === TLL OS Build (Windows) ===
echo Shared Runtime Core: %RUNTIME_CORE%
echo.

REM ---------------- Step 1: pick a C compiler ----------------
if exist "%TCC_EXE%" (
    set "CC=%TCC_EXE%"
    set "CCTYPE=tcc"
    goto :have_cc
)
where tcc >nul 2>nul
if not errorlevel 1 (
    set "CC=tcc"
    set "CCTYPE=tcc"
    goto :have_cc
)
where gcc >nul 2>nul
if not errorlevel 1 (
    set "CC=gcc"
    set "CCTYPE=gcc"
    goto :have_cc
)
echo ERROR: no C compiler found on this machine.
echo.
echo   Install ONE of the following, then re-run this script:
echo     gcc (MSYS2 MinGW-w64) : https://www.msys2.org/
echo                             pacman -S mingw-w64-ucrt-x86_64-gcc
echo                             then add C:\msys64\ucrt64\bin to PATH
echo     tcc                   : https://bellard.org/tcc/
echo                             put tcc.exe on PATH
echo.
echo   Verify with: gcc -v   or   tcc -v
exit /b 1

:have_cc
echo [1/3] Compiler: %CC%  (type=%CCTYPE%)

REM ---------------- Step 2: build tllvm.exe ----------------
REM Shared Runtime Core replaces old host/c/value.c:
REM   runtime/value.c      - value creation, refcount, truthy, equals, Array/Map
REM   runtime/arithmetic.c - arithmetic and comparison operations
REM   runtime/io.c         - basic IO and runtime lifecycle
REM sqlite3.c must be listed explicitly: the Makefile omits it and a bare
REM "make" then fails with missing symbols.
echo [2/3] Building tllvm.exe (with Shared Runtime Core)...
cd /d "%HOST_C%"
if "%CCTYPE%"=="tcc" (
    "%CC%" -O2 -std=c99 -D_WIN32 -I..\..\runtime "-Wl,-stack=0x4000000" -o tllvm.exe main.c debugger.c vm.c http_server.c ..\..\runtime\value.c ..\..\runtime\arithmetic.c ..\..\runtime\io.c json.c builtin.c ffi_builtin.c bytes_builtin.c sqlite_builtin.c crypto_builtin.c password_builtin.c hmac_builtin.c http_client_builtin.c sqlite3.c "%SystemRoot%\System32\winhttp.dll" "%SystemRoot%\System32\ws2_32.dll" "%SystemRoot%\System32\bcrypt.dll"
) else (
    REM sqlite3.c is a 9 MB amalgamation. Compiling it in the same gcc invocation
    REM peaks past 1.5 GB of compiler memory and dies on 8 GB machines with
    REM "cc1.exe: out of memory allocating ...". Compile it once at -O1, then link.
    "%CC%" -O1 -std=c99 -D_WIN32 -c sqlite3.c -o sqlite3.o
    if errorlevel 1 (
        echo ERROR: Failed to compile sqlite3.c
        exit /b 1
    )
    "%CC%" -O2 -fwrapv -std=c99 -D_WIN32 -I..\..\runtime "-Wl,--stack,67108864" -o tllvm.exe main.c debugger.c vm.c http_server.c ..\..\runtime\value.c ..\..\runtime\arithmetic.c ..\..\runtime\io.c json.c builtin.c ffi_builtin.c bytes_builtin.c sqlite_builtin.c crypto_builtin.c password_builtin.c hmac_builtin.c http_client_builtin.c sqlite3.o -lm -lbcrypt -lwinhttp -lws2_32 -lpthread
)
if errorlevel 1 (
    echo ERROR: Build failed. If the linker complains about -lpthread or -lbcrypt,
    echo        your gcc is not a MinGW-w64 build. Use MSYS2 MinGW-w64 or tcc.
    exit /b 1
)

REM ---------------- Step 3: verify ----------------
echo [3/3] Verifying build...
if not exist "%TLLVM_EXE%" (
    echo ERROR: tllvm.exe not found after build
    exit /b 1
)
for %%A in ("%TLLVM_EXE%") do echo SUCCESS: tllvm.exe %%~zA bytes

echo.
echo === Build Complete ===
echo Native launcher: %TLLVM_EXE%
echo.
echo Next steps:
echo   scripts\bootstrap-tllc.bat    - Build tllc CLI tool
echo   scripts\compile-tests.bat     - Compile all test .tll files
echo   scripts\run-tests.bat         - Run all tests
endlocal
