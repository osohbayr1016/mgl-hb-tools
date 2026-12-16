@echo off
setlocal
call "%~dp0hb.cmd" setup %*
set "rc=%errorlevel%"
if not "%rc%"=="0" pause
exit /b %rc%
