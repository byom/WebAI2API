@echo off
REM ============================================================================
REM  WebAI2API - smoke test runner (Windows)
REM ----------------------------------------------------------------------------
REM  - Creates a Python virtual environment in .\.venv (only the first time).
REM  - Installs requests + pyyaml into that venv.
REM  - Runs test_api.py which reads prompt.txt and calls /v1/chat/completions.
REM
REM  Usage:
REM    test.bat                          auto mode (use prompt.txt + defaults)
REM    test.bat --model gemini-3-pro     pass args through to test_api.py
REM    test.bat --base-url http://127.0.0.1:3000 --api-key sk-xxx
REM    test.bat --no-stream              disable SSE streaming
REM    test.bat -rebuild                 wipe .venv and recreate it
REM ============================================================================

chcp 65001 >nul
setlocal EnableDelayedExpansion
pushd "%~dp0"

set "REBUILD=0"
set "PYARGS="

:parse
if "%~1"=="" goto parsed
if /I "%~1"=="-rebuild" (
    set "REBUILD=1"
) else (
    set "PYARGS=!PYARGS! %~1"
)
shift
goto parse
:parsed

echo.
echo ============================================================
echo   WebAI2API  -  API smoke test
echo ============================================================

REM ---------------------------------------------------------------------------
REM [1/3] Locate a Python interpreter
REM ---------------------------------------------------------------------------
echo.
echo [1/3] Looking for Python ...
set "PYEXE="

where py >nul 2>&1
if not errorlevel 1 (
    for /f "delims=" %%P in ('py -3 -c "import sys;print(sys.executable)" 2^>nul') do set "PYEXE=%%P"
)

if "!PYEXE!"=="" (
    where python >nul 2>&1
    if not errorlevel 1 (
        for /f "delims=" %%P in ('python -c "import sys;print(sys.executable)" 2^>nul') do set "PYEXE=%%P"
    )
)

if "!PYEXE!"=="" (
    echo   [X] Python not found. Install Python 3.9+ from https://www.python.org/
    goto fail
)
echo   [OK] Using Python: !PYEXE!

REM ---------------------------------------------------------------------------
REM [2/3] Virtual environment
REM ---------------------------------------------------------------------------
echo.
echo [2/3] Preparing virtual environment (.\.venv) ...
if "!REBUILD!"=="1" (
    if exist ".venv" (
        echo   [..] -rebuild specified, removing .venv ...
        rmdir /S /Q ".venv"
    )
)

if not exist ".venv\Scripts\python.exe" (
    "!PYEXE!" -m venv ".venv"
    if errorlevel 1 (
        echo   [X] Failed to create virtual environment.
        goto fail
    )
    echo   [OK] venv created.
) else (
    echo   [OK] venv already exists.
)

set "VENV_PY=%CD%\.venv\Scripts\python.exe"

REM Upgrade pip quietly (ignore failure, e.g. no network).
"!VENV_PY!" -m pip install --upgrade pip --quiet --disable-pip-version-check >nul 2>&1

echo   [..] Installing dependencies (requests, pyyaml) ...
"!VENV_PY!" -m pip install --quiet --disable-pip-version-check requests pyyaml
if errorlevel 1 (
    echo   [X] Failed to install dependencies into the venv.
    goto fail
)
echo   [OK] Dependencies ready.

REM ---------------------------------------------------------------------------
REM [3/3] Run the test
REM ---------------------------------------------------------------------------
echo.
echo [3/3] Running test_api.py !PYARGS!
echo ------------------------------------------------------------
"!VENV_PY!" "%CD%\test_api.py" !PYARGS!
set "RC=!ERRORLEVEL!"
echo ------------------------------------------------------------

popd
endlocal & exit /b %RC%

:fail
popd
endlocal
pause
exit /b 1
