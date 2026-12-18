@echo off
chcp 65001 >nul
cd /d "%~dp0"
set "LNK=%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup\AI进程监控台.lnk"
powershell -NoProfile -Command "$s=(New-Object -ComObject WScript.Shell); $l=$s.CreateShortcut($env:LNK); $l.TargetPath='%CD%\AI-Monitor.exe'; $l.WorkingDirectory='%CD%'; $l.WindowStyle=7; $l.Description='AI 进程监控台（登录后自动启动）'; $l.Save()"
echo 已设置开机自启：%LNK%
pause