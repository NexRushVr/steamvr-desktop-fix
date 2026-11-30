@echo off
rem Double-click: shows the state, then asks. Arguments go straight to fix-steamvr-gpu.ps1.
setlocal
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
set "SCRIPT=%~dp0fix-steamvr-gpu.ps1"
if not exist "%SCRIPT%" goto missing
if not "%~1"=="" goto direct

"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" status
:ask
echo.
set "ANSWER="
set /p "ANSWER=Type apply or undo and press Enter (just Enter = close): "
if /i "%ANSWER%"=="apply" goto run
if /i "%ANSWER%"=="undo" goto run
exit /b 0
:run
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" %ANSWER%
goto ask

:direct
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" %*
exit /b %ERRORLEVEL%

:missing
echo fix-steamvr-gpu.ps1 is not next to this file. Unpack the whole zip first, then run this again.
pause
exit /b 1
