@echo off
REM ============================================================
REM TLL OS - Compile All Tests (Windows)
REM Compiles all .tll test files to .tllbc using tllc.
REM Usage: scripts\compile-tests.bat
REM
REM Exit code is a gate, not decoration: any file that fails to compile
REM exits 1. Before this the script printed FAIL lines and still exited 0,
REM so a test that stopped compiling kept passing on its old .tllbc.
REM ============================================================
setlocal enabledelayedexpansion

set "REPO_ROOT=%~dp0.."
set "TLLVM_EXE=%REPO_ROOT%\host\c\tllvm.exe"
set "TLLC_BC=%REPO_ROOT%\tools\TLLC\tllc.tllbc"
set "ACCEPTANCE_DIR=%REPO_ROOT%\tests\acceptance"
set "REGRESSION_DIR=%REPO_ROOT%\tests\regression"
set "STDLIB_DIR=%REPO_ROOT%\stdlib"

echo === TLL OS Compile Tests (Windows) ===
echo.

REM Ensure tllc exists
if not exist "%TLLC_BC%" (
    echo tllc.tllbc not found. Running bootstrap first...
    call "%~dp0bootstrap-tllc.bat"
    if errorlevel 1 exit /b 1
) else (
    echo [1/5] tllc already available
)

REM Compile acceptance tests
echo [2/5] Compiling acceptance tests...
set "ACC_COUNT=0"
set "ACC_FAIL=0"
for %%F in ("%ACCEPTANCE_DIR%\*.tll") do (
    if /i "%%~xF"==".tll" (
        set /a ACC_COUNT+=1
        "%TLLVM_EXE%" "%TLLC_BC%" compile "%%F" -o "%%~dpnF.tllbc" >nul 2>&1
        if errorlevel 1 (
            echo   FAIL: %%~nxF
            set /a ACC_FAIL+=1
        ) else (
            echo   OK:   %%~nxF
        )
    )
)
echo   Acceptance: !ACC_COUNT! files, !ACC_FAIL! failures

REM Compile regression tests (single .tll files)
echo [3/5] Compiling regression tests (single files)...
set "REG_COUNT=0"
set "REG_FAIL=0"
for %%F in ("%REGRESSION_DIR%\*.tll") do (
    if /i "%%~xF"==".tll" (
        set /a REG_COUNT+=1
        "%TLLVM_EXE%" "%TLLC_BC%" compile "%%F" -o "%%~dpnF.tllbc" >nul 2>&1
        if errorlevel 1 (
            echo   FAIL: %%~nxF
            set /a REG_FAIL+=1
        ) else (
            echo   OK:   %%~nxF
        )
    )
)
echo   Regression: !REG_COUNT! files, !REG_FAIL! failures

REM Compile regression test directories (each has main.tll)
echo [4/5] Compiling regression test directories...
set "DIR_COUNT=0"
set "DIR_FAIL=0"
for /d %%D in ("%REGRESSION_DIR%\*") do (
    if exist "%%D\main.tll" (
        set /a DIR_COUNT+=1
        "%TLLVM_EXE%" "%TLLC_BC%" compile "%%D\main.tll" -o "%%D\main.tllbc" >nul 2>&1
        if errorlevel 1 (
            echo   FAIL: %%~nxD\main.tll
            set /a DIR_FAIL+=1
        ) else (
            echo   OK:   %%~nxD\main.tll
        )
    )
)
echo   Directories: !DIR_COUNT! dirs, !DIR_FAIL! failures

REM Compile every stdlib module.
REM A module nobody imports is dead code: nothing compiled stdlib\*.tll before
REM this phase existed, and two of them were broken by that invisibility
REM (string.tll used the reserved keyword "match"; events.tll carried a BOM).
echo [5/5] Compiling stdlib modules...
set "STDLIB_COUNT=0"
set "STDLIB_FAIL=0"
for %%F in ("%STDLIB_DIR%\*.tll") do (
    REM The extension guard is load-bearing: "*.tll" also matches "*.tllbc"
    REM through 8.3 short names, which would compile stale bytecode as source.
    if /i "%%~xF"==".tll" (
        REM No skips any more: tool.tll used to be skipped because it imported
        REM stdlib/capability.tll, which did not exist. That file now exists
        REM (STD-006), so every module is compiled and an unimported module can no
        REM longer rot unnoticed.
        set /a STDLIB_COUNT+=1
        "%TLLVM_EXE%" "%TLLC_BC%" compile "%%F" -o "%TEMP%\stdlib_%%~nF.tllbc" >nul 2>&1
        if errorlevel 1 (
            echo   FAIL: stdlib\%%~nxF
            set /a STDLIB_FAIL+=1
        ) else (
            echo   OK:   stdlib\%%~nxF
        )
    )
)
echo   Stdlib: !STDLIB_COUNT! modules, !STDLIB_FAIL! failures

set /a TOTAL_COMPILE_FAIL=ACC_FAIL+REG_FAIL+DIR_FAIL+STDLIB_FAIL
echo.
echo === Test Compilation Complete ===
echo   Compile failures across all suites: !TOTAL_COMPILE_FAIL!
if not "!TOTAL_COMPILE_FAIL!"=="0" (
    echo COMPILE GATE FAILED
    endlocal & exit /b 1
)
echo.
echo To run tests: scripts\run-tests.bat
endlocal
