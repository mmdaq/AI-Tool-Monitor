@echo off
chcp 65001 >nul
cd /d "%~dp0"
if exist "AI-Monitor.exe" (
  "AI-Monitor.exe" -CleanIdle -IdleMinutes 15
) else (
  powershell -NoProfile -ExecutionPolicy Bypass -File "AI-Monitor.ps1" -CleanIdle -IdleMinutes 15
)
echo.
pause