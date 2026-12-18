@echo off
chcp 65001 >nul
cd /d "%~dp0"
if not exist "AI-Monitor.exe" (
  echo 没找到 AI-Monitor.exe，请把整个文件夹放一起。
  pause
  exit /b 1
)
set "LNK=%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup\AI进程监控台.lnk"
powershell -NoProfile -Command "$s=(New-Object -ComObject WScript.Shell); $l=$s.CreateShortcut($env:LNK); $l.TargetPath='%CD%\AI-Monitor.exe'; $l.WorkingDirectory='%CD%'; $l.WindowStyle=7; $l.Description='AI 进程监控台（登录后自动启动）'; $l.Save()"
if exist "%LNK%" (
  echo 已设置开机自启：%LNK%
) else (
  echo 设置失败，可以改用托盘菜单里的「开机自启」勾选。
)
pause
