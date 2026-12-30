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
set "ERRLEV=0"

echo === TLL OS Bootstrap tllc (Windows) ===
echo.

REM Step 1: Ensure tllvm exists
if not exist "%TLLVM_EXE%" (
    echo [1/5] Building tllvm.exe first...
    call "%~dp0build.bat"
    if errorlevel 1 exit /b 1
) else (
    echo [1/5] tllvm.exe already available
)

REM Step 2: Stage 0 must be present in the repository
if not exist "%TLLC_BC%" (
    echo ERROR: stage 0 not found: %TLLC_BC%
    echo        This file is committed on purpose; restore it from git.
    exit /b 1
)
if not exist "%WORKDIR%" mkdir "%WORKDIR%" >nul 2>&1
copy /Y "%TLLC_BC%" "%PREV%" >nul
echo [2/5] Stage 0 = committed tllc.tllbc ^(snapshot saved^)

REM Step 3: Stage 1 - stage 0 compiles the bootstrap entry
echo [3/5] Stage 1: stage 0 compiles compiler\bootstrap_tllc.tll...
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
echo [4/5] Stage 2: stage 1 compiles tools/TLLC/main.tll...
"%TLLVM_EXE%" "%STAGE1%"
if errorlevel 1 (
    echo ERROR: Stage 2 failed
    set "ERRLEV=1"
    goto cleanup
)

REM Step 5: Fixed point - rebuild must equal the committed artifact
echo [5/5] Verifying fixed point...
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

:cleanup
del "%STAGE1%" >nul 2>&1
del "%PREV%" >nul 2>&1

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
