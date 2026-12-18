@echo off
chcp 65001 >nul
cd /d "%~dp0"
if exist "AI-Monitor.exe" (
  "AI-Monitor.exe" -Report -IdleMinutes 10
) else (
  powershell -NoProfile -ExecutionPolicy Bypass -File "AI-Monitor.ps1" -Report -IdleMinutes 10
)
echo.
pause