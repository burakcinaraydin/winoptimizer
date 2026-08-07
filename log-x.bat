@echo off
REM ==========================================================================
REM  DSOPT - log-x
REM
REM  Copies the diagnostic file (Logs\DSOPT-diagnostic.log) to the Desktop
REM  under a name that identifies this machine, ready to be sent on.
REM
REM  Double-click this file, or run it as:   log-x           (as-is)
REM                                          log-x -Redact   (anonymised)
REM
REM  No administrator rights are needed: it only reads a file this tool wrote.
REM ==========================================================================
setlocal
chcp 65001 >nul 2>&1
title DSOPT - diagnostic file

cd /d "%~dp0"

if not exist "%~dp0Core\DSOpt.ps1" (
    echo.
    echo   ERROR: Core\DSOpt.ps1 was not found.
    echo   This .bat file must sit in the project root, next to the Core folder.
    echo.
    pause
    exit /b 1
)

set "PSEXE=powershell.exe"
where pwsh.exe >nul 2>&1
if %errorlevel%==0 set "PSEXE=pwsh.exe"

"%PSEXE%" -NoProfile -ExecutionPolicy Bypass -Command "& '%~dp0Core\DSOpt.ps1' -LogX %*"

set "RC=%errorlevel%"
if not "%RC%"=="0" (
    echo.
    echo   No diagnostic file could be produced. Run a maintenance pass first.
    echo.
    pause
)

endlocal
exit /b %RC%
