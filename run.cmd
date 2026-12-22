@echo off
setlocal
cd /d "%~dp0"

powershell.exe -NoProfile -ExecutionPolicy Bypass -File "tools\build.ps1"
if errorlevel 1 exit /b %errorlevel%

powershell.exe -NoProfile -ExecutionPolicy Bypass -File "tools\check.ps1"
if errorlevel 1 exit /b %errorlevel%

echo.
echo Done. Run this script in your Roblox executor: %~dp0AOTR.lua
endlocal
