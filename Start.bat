@echo off
REM ==========================================================================
REM  DSOpt - Delta-log and State-Aware Windows Optimizer - launcher
REM  Double-click this file. Administrator rights are requested automatically.
REM ==========================================================================
setlocal
chcp 65001 >nul 2>&1
title DSOpt

cd /d "%~dp0"

if not exist "%~dp0Core\DSOpt.ps1" (
    echo.
    echo   ERROR: Core\DSOpt.ps1 was not found.
    echo   This .bat file must sit in the project root, next to the Core folder.
    echo.
    pause
    exit /b 1
)

if not exist "%~dp0Modules" (
    echo.
    echo   ERROR: the Modules folder was not found.
    echo.
    pause
    exit /b 1
)

REM Prefer PowerShell 7 when it is installed, otherwise Windows PowerShell 5.1
set "PSEXE=powershell.exe"
where pwsh.exe >nul 2>&1
if %errorlevel%==0 set "PSEXE=pwsh.exe"

REM -Command rather than -File: with -File, an array argument such as
REM   -Only Cleanup,Disk
REM is passed through as the single literal string "Cleanup,Disk" and fails
REM validation. -Command parses its argument as real PowerShell, so list
REM parameters work exactly as they do from a PowerShell prompt.
"%PSEXE%" -NoProfile -ExecutionPolicy Bypass -Command "& '%~dp0Core\DSOpt.ps1' %*"

set "RC=%errorlevel%"
if "%RC%"=="2" (
    echo.
    echo   Another instance is already running. Nothing was changed.
    echo.
    pause
)
if not "%RC%"=="0" if not "%RC%"=="2" (
    echo.
    echo   The script exited with code %RC%. See the Logs folder for details.
    echo.
    pause
)

endlocal
exit /b %RC%
