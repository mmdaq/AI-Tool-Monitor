@echo off
chcp 65001 >nul
cd /d "%~dp0"
if not exist "AI-Monitor.exe" (
  echo 没找到 AI-Monitor.exe，请把整个文件夹放一起。
  pause
  exit /b 1
)
"AI-Monitor.exe" -CleanIdle -IdleMinutes 15
echo.
pause
