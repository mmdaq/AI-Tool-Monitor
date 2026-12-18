@echo off
chcp 65001 >nul
set "LNK=%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup\AI进程监控台.lnk"
if exist "%LNK%" (
  del "%LNK%"
  echo 已取消开机自启
) else (
  echo 本来就没有开机自启
)
pause
