@echo off
REM ============================================================
REM TLL OS - Bootstrap tllc CLI Tool (Windows)
REM
REM Rebuilds tools/TLLC/tllc.tllbc from compiler/ source.
REM
REM Stage 0 is the committed tools/TLLC/tllc.tllbc itself: a file that
REM lives in the repository and that this script must reproduce byte for
REM byte. That makes the build a fixed-point check instead of a leap of
REM faith from an unverifiable binary seed.
REM
REM The retired seed compiler/compiler.tllbc is no longer used or shipped.
REM
REM Usage: scripts\bootstrap-tllc.bat
REM ============================================================
setlocal enabledelayedexpansion

set "REPO_ROOT=%~dp0.."
set "HOST_C=%REPO_ROOT%\host\c"
set "TLLVM_EXE=%HOST_C%\tllvm.exe"
set "COMPILER_DIR=%REPO_ROOT%\compiler"
set "BOOTSTRAP_TLL=%COMPILER_DIR%\bootstrap_tllc.tll"
set "TLLC_BC=%REPO_ROOT%\tools\TLLC\tllc.tllbc"
set "WORKDIR=%REPO_ROOT%\.tmp"
set "STAGE1=%WORKDIR%\stage1.tllbc"
set "PREV=%WORKDIR%\tllc.before-rebuild.tllbc"
set "SELF1=%WORKDIR%\self1.tllbc"
set "SELF2=%WORKDIR%\self2.tllbc"
set "SELFBC=%COMPILER_DIR%\compiler_self_compiled.tllbc"
set "ERRLEV=0"

echo === TLL OS Bootstrap tllc (Windows) ===
echo.

REM Step 1: Ensure tllvm exists
if not exist "%TLLVM_EXE%" (
    echo [1/6] Building tllvm.exe first...
    call "%~dp0build.bat"
    if errorlevel 1 exit /b 1
) else (
    echo [1/6] tllvm.exe already available
)

REM Step 2: Stage 0 must be present in the repository
if not exist "%TLLC_BC%" (
    echo ERROR: stage 0 not found: %TLLC_BC%
    echo        This file is committed on purpose; restore it from git.
    exit /b 1
)
if not exist "%WORKDIR%" mkdir "%WORKDIR%" >nul 2>&1
copy /Y "%TLLC_BC%" "%PREV%" >nul
echo [2/6] Stage 0 = committed tllc.tllbc ^(snapshot saved^)

REM Step 3: Stage 1 - stage 0 compiles the bootstrap entry
echo [3/6] Stage 1: stage 0 compiles compiler\bootstrap_tllc.tll...
cd /d "%COMPILER_DIR%"
"%TLLVM_EXE%" "%TLLC_BC%" compile bootstrap_tllc.tll -o "%STAGE1%"
if errorlevel 1 (
    echo ERROR: Stage 1 failed
    set "ERRLEV=1"
    goto cleanup
)
if not exist "%STAGE1%" (
    echo ERROR: Stage 1 output not found
    set "ERRLEV=1"
    goto cleanup
)

REM Step 4: Stage 2 - stage 1 compiles tools/TLLC/main.tll
echo [4/6] Stage 2: stage 1 compiles tools/TLLC/main.tll...
"%TLLVM_EXE%" "%STAGE1%"
if errorlevel 1 (
    echo ERROR: Stage 2 failed
    set "ERRLEV=1"
    goto cleanup
)

REM Step 5: Fixed point - rebuild must equal the committed artifact
echo [5/6] Verifying fixed point...
set "PREVHASH="
set "PREVHASH="
set "NEWHASH="
REM Judgement is a byte comparison (fc /b); certutil output is printed for the
REM record only. Parsing certutil text is locale dependent - do not gate on it.
certutil -hashfile "%PREV%" SHA256
certutil -hashfile "%TLLC_BC%" SHA256
fc /b "%PREV%" "%TLLC_BC%" >nul 2>&1
if errorlevel 1 (
    echo ERROR: rebuild is not byte-identical to the committed tllc.tllbc
    echo        the build is NOT reproducible; committed artifact restored
    copy /Y "%PREV%" "%TLLC_BC%" >nul
    set "ERRLEV=1"
    goto cleanup
)
echo SUCCESS: fixed point reached - source rebuild reproduces tllc.tllbc exactly

REM Step 6: Self-compile - the compiler must be able to compile its own source
REM and reproduce itself from that source. This is a separate claim from step 5:
REM step 5 proves the CLI rebuilds itself, step 6 proves compiler.tll (the whole
REM lexer/parser/typechecker/codegen/linker driver) closes on itself too.
echo [6/6] Self-compile: tllc compiles compiler.tll, the result must reproduce itself...
"%TLLVM_EXE%" "%TLLC_BC%" compile compiler.tll -o "%SELF1%"
if errorlevel 1 (
    echo ERROR: self-compile stage 1 failed - tllc cannot compile its own source
    set "ERRLEV=1"
    goto cleanup
)
if not exist "%SELF1%" (
    echo ERROR: self-compile produced no bytecode
    set "ERRLEV=1"
    goto cleanup
)
"%TLLVM_EXE%" "%SELF1%"
if errorlevel 1 (
    echo ERROR: the compiler built from source could not run
    set "ERRLEV=1"
    goto cleanup
)
if not exist "%SELFBC%" (
    echo ERROR: the compiler built from source produced no output bytecode
    set "ERRLEV=1"
    goto cleanup
)
fc /b "%SELF1%" "%SELFBC%" >nul 2>&1
if errorlevel 1 (
    echo ERROR: the compiler built from source does not reproduce itself
    set "ERRLEV=1"
    goto cleanup
)
copy /Y "%SELFBC%" "%SELF2%" >nul
"%TLLVM_EXE%" "%SELFBC%"
if errorlevel 1 (
    echo ERROR: second self-compile round could not run
    set "ERRLEV=1"
    goto cleanup
)
fc /b "%SELF2%" "%SELFBC%" >nul 2>&1
if errorlevel 1 (
    echo ERROR: second self-compile round is not byte-identical
    set "ERRLEV=1"
    goto cleanup
)
certutil -hashfile "%SELFBC%" SHA256
echo SUCCESS: self-compile fixed point - compiler.tll compiles to a compiler that reproduces itself

:cleanup
del "%STAGE1%" >nul 2>&1
del "%PREV%" >nul 2>&1
del "%SELF1%" >nul 2>&1
del "%SELF2%" >nul 2>&1
del "%SELFBC%" >nul 2>&1

echo.
if "%ERRLEV%"=="0" (
    echo === Bootstrap Complete ===
) else (
    echo === Bootstrap FAILED ===
)
echo Usage: tllvm.exe tools\TLLC\tllc.tllbc ^<command^> [options]
echo   help      Show help
echo   compile   Compile .tll to .tllbc
echo   check     Compile check (no output)
echo   info      Inspect .tllbc bytecode
endlocal & exit /b %ERRLEV%
