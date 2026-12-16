@echo off
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0tools\hb.ps1" %*
exit /b %errorlevel%
