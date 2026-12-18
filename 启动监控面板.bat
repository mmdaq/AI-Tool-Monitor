@echo off
chcp 65001 >nul
cd /d "%~dp0"
if exist "AI-Monitor.exe" (
  start "" "AI-Monitor.exe" -Port 8765
) else (
  powershell -NoProfile -ExecutionPolicy Bypass -File "AI-Monitor.ps1" -Serve -Port 8765
)
exit