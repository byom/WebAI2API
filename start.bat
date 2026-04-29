@echo off
REM ============================================================================
REM  WebAI2API - One-click install & run (Windows)
REM ----------------------------------------------------------------------------
REM  Usage:
REM    start.bat                 standard start
REM    start.bat -login          login mode (disables headless temporarily)
REM    start.bat -reinit         force re-download Camoufox
REM    start.bat -reinstall      wipe node_modules and re-install
REM    start.bat -killold        auto-stop a previous instance occupying the port
REM  Notes:
REM    - Node.js scopes dependencies to ./node_modules automatically, so no
REM      separate virtual environment is needed here; this script simply
REM      guarantees pnpm + node_modules + camoufox exist before launching.
REM ============================================================================

chcp 65001 >nul
setlocal EnableDelayedExpansion
pushd "%~dp0"

set "FORWARD_ARGS="
set "FLAG_REINIT=0"
set "FLAG_REINSTALL=0"
set "FLAG_KILLOLD=0"

:parse_args
if "%~1"=="" goto args_done
if /I "%~1"=="-reinit" (
    set "FLAG_REINIT=1"
) else if /I "%~1"=="-reinstall" (
    set "FLAG_REINSTALL=1"
) else if /I "%~1"=="-killold" (
    set "FLAG_KILLOLD=1"
) else (
    set "FORWARD_ARGS=!FORWARD_ARGS! %~1"
)
shift
goto parse_args
:args_done

echo.
echo ============================================================
echo   WebAI2API  -  install ^& run
echo ============================================================

REM ---------------------------------------------------------------------------
REM [1/5] Node.js
REM ---------------------------------------------------------------------------
echo.
echo [1/5] Checking Node.js ...
where node >nul 2>&1
if errorlevel 1 (
    echo   [X] Node.js is not installed or not in PATH.
    echo       Please install Node.js v20+ from https://nodejs.org/
    goto fail
)
for /f "tokens=*" %%V in ('node --version') do set "NODE_VER=%%V"
echo   [OK] Node.js !NODE_VER!

REM ---------------------------------------------------------------------------
REM [2/5] pnpm
REM ---------------------------------------------------------------------------
echo.
echo [2/5] Checking pnpm ...
where pnpm >nul 2>&1
if errorlevel 1 (
    echo   [..] pnpm not found, installing globally via npm ...
    call npm install -g pnpm
    if errorlevel 1 (
        echo   [X] Failed to install pnpm.
        goto fail
    )
)
for /f "tokens=*" %%V in ('pnpm --version 2^>nul') do set "PNPM_VER=%%V"
echo   [OK] pnpm !PNPM_VER!

REM ---------------------------------------------------------------------------
REM [3/5] Node dependencies (equivalent to a Python venv here)
REM ---------------------------------------------------------------------------
echo.
echo [3/5] Installing Node dependencies ...
if "!FLAG_REINSTALL!"=="1" (
    echo   [..] -reinstall specified, removing node_modules ...
    if exist "node_modules" rmdir /S /Q "node_modules"
)
if not exist "node_modules" (
    call pnpm install
    if errorlevel 1 (
        echo   [X] pnpm install failed.
        goto fail
    )
    echo   [OK] node_modules ready.
) else (
    echo   [OK] node_modules already present, skipped.
    echo        Tip: pass -reinstall to rebuild from scratch.
)

REM ---------------------------------------------------------------------------
REM [4/5] Camoufox runtime + GeoLite2 integrity check
REM ---------------------------------------------------------------------------
echo.
echo [4/5] Checking Camoufox runtime ...
if "!FLAG_REINIT!"=="1" (
    echo   [..] -reinit specified, removing camoufox folder ...
    if exist "camoufox" rmdir /S /Q "camoufox"
)

set "MMDB=camoufox\GeoLite2-City.mmdb"
set "NEED_INIT=0"

if not exist "camoufox" (
    set "NEED_INIT=1"
) else (
    if not exist "!MMDB!" (
        echo   [!] GeoLite2-City.mmdb missing -- will redownload.
        set "NEED_INIT=1"
    ) else (
        REM Truncated download protection: real file is ~62 MB; anything <40 MB is bad.
        for %%S in ("!MMDB!") do set "MMDB_SIZE=%%~zS"
        if !MMDB_SIZE! LSS 41943040 (
            echo   [!] GeoLite2-City.mmdb looks truncated ^(!MMDB_SIZE! bytes, expected ~65 MB^).
            echo       Removing and redownloading...
            del /Q "!MMDB!"
            set "NEED_INIT=1"
        )
    )
)

if "!NEED_INIT!"=="1" (
    echo   [..] Running: npm run init
    echo        ^(Downloads browser/MMDB from GitHub; use a proxy if blocked.^)
    call npm run init
    if errorlevel 1 (
        echo   [X] npm run init failed.
        echo       Hint: with a proxy: npm run init -- -proxy=http://127.0.0.1:7890
        goto fail
    )
) else (
    echo   [OK] Camoufox + GeoLite2 already installed, skipped.
)

REM ---------------------------------------------------------------------------
REM [5/5] Port occupancy check
REM ---------------------------------------------------------------------------
echo.
echo [5/5] Checking port availability ...

REM Resolve the configured port: data\config.yaml > config.example.yaml > 3000
REM Notes:
REM   - With delayed expansion enabled, the `^` in `findstr /R /C:"^..."` is
REM     consumed as a cmd escape; using `/B` (begin-of-line) sidesteps that.
REM   - Trailing-space in `delims=: ` is fragile inside nested parens, so we
REM     keep this FOR at top level via a `goto` skip.
set "CFG_PORT=3000"
set "CFG_FILE="
if exist "data\config.yaml" set "CFG_FILE=data\config.yaml"
if "!CFG_FILE!"=="" if exist "config.example.yaml" set "CFG_FILE=config.example.yaml"
if "!CFG_FILE!"=="" goto :port_resolved
for /f "tokens=2 delims=: " %%P in ('findstr /B /C:"  port:" "!CFG_FILE!"') do (
    if "!CFG_PORT!"=="3000" set "CFG_PORT=%%P"
)
:port_resolved
echo   [..] Configured port: !CFG_PORT!

REM Find any LISTENING process on that port (TCPv4 + TCPv6).
set "PORT_PID="
for /f "tokens=5" %%P in ('netstat -ano -p TCP ^| findstr /R /C:"[: ]!CFG_PORT! .*LISTENING"') do (
    if "!PORT_PID!"=="" set "PORT_PID=%%P"
)

if not "!PORT_PID!"=="" (
    set "PORT_PROC="
    for /f "tokens=1 delims=," %%N in ('tasklist /FI "PID eq !PORT_PID!" /FO CSV /NH 2^>nul') do (
        if "!PORT_PROC!"=="" set "PORT_PROC=%%~N"
    )
    REM Notes for the line below:
    REM   1) Do NOT wrap !PORT_PROC! in literal `(...)` here -- cmd's parser
    REM      gets confused matching block-parens when a delayed-expansion var
    REM      sits between `(` and `)`, producing ". was unexpected at this time."
    REM   2) Avoid a stray lone `!` (e.g. `[!]`) on the same line as `!var!`
    REM      tokens; the unpaired `!` makes delayed expansion eat surrounding
    REM      text and breaks variable substitution.
    echo   [X] Port !CFG_PORT! is already in use by PID !PORT_PID! [proc: !PORT_PROC!].
    if "!FLAG_KILLOLD!"=="1" (
        echo       -killold specified, stopping PID !PORT_PID! ...
        taskkill /PID !PORT_PID! /T /F >nul 2>&1
        if errorlevel 1 (
            echo   [X] Failed to stop PID !PORT_PID!. Try running as Administrator.
            goto fail
        )
        REM Give Windows a moment to release the socket / named pipe.
        ping -n 2 127.0.0.1 >nul
        echo   [OK] Old instance stopped.
    ) else (
        echo.
        echo       Another WebAI2API instance is likely already running.
        echo       Options:
        echo         1^) Re-run:     start.bat -killold     ^(auto-stop the old one^)
        echo         2^) Manually:   taskkill /PID !PORT_PID! /T /F
        echo         3^) Or change server.port in data\config.yaml
        goto fail
    )
) else (
    echo   [OK] Port !CFG_PORT! is free.
)

REM ---------------------------------------------------------------------------
REM Launch server
REM ---------------------------------------------------------------------------
echo.
echo Starting server ...
if not "!FORWARD_ARGS!"=="" (
    echo   Args: !FORWARD_ARGS!
    call npm start --!FORWARD_ARGS!
) else (
    call npm start
)
set "EXITCODE=!ERRORLEVEL!"

echo.
echo Server exited with code !EXITCODE!.
popd
endlocal
exit /b %EXITCODE%

:fail
echo.
echo Installation aborted.
popd
endlocal
pause
exit /b 1
