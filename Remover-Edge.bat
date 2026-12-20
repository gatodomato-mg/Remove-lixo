@echo off
setlocal
cd /d "%~dp0"

net session >nul 2>&1
if errorlevel 1 (
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b 0
)

echo.
echo ============================================
echo   Remove Microsoft Edge
echo ============================================
echo  This will remove Edge and its leftovers.
echo  A backup folder and a log will be created.
echo  The Edge profile is kept by default.
echo  Another browser must be set as default.
echo.
set /p CONFIRM=Type REMOVER to continue (ENTER cancels): 
if /i not "%CONFIRM%"=="REMOVER" (
    echo Canceled.
    pause
    exit /b 0
)

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Remover-Edge.ps1" -Execute

echo.
echo Finished. See the log and backup folder in this directory.
pause
