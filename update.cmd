@echo off
setlocal
set "ROOT=%~dp0"
if "%ROOT:~-1%"=="\" set "ROOT=%ROOT:~0,-1%"
fltmc >nul 2>&1
if errorlevel 1 (
  echo ERROR: Run this command from an elevated Command Prompt.
  exit /b 1
)
if not exist "%ROOT%\tools\Update-WdsImageHealth.ps1" (
  echo ERROR: Missing "%ROOT%\tools\Update-WdsImageHealth.ps1".
  exit /b 1
)
set "TMP_PS=%TEMP%\wds-update-%RANDOM%-%RANDOM%.ps1"
copy /y "%ROOT%\tools\Update-WdsImageHealth.ps1" "%TMP_PS%" >nul
if errorlevel 1 (
  echo ERROR: Could not stage the update helper in "%TEMP%".
  exit /b 1
)
set "CHANNEL=Main"
if /i "%~1"=="release" set "CHANNEL=Release"
if /i "%~1"=="main" set "CHANNEL=Main"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%TMP_PS%" -TargetPath "%ROOT%" -Channel %CHANNEL%
set "RC=%ERRORLEVEL%"
del /q "%TMP_PS%" >nul 2>&1
exit /b %RC%
