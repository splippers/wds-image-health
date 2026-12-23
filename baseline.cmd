@echo off
setlocal
set "ROOT=%~dp0"
if "%ROOT:~-1%"=="\" set "ROOT=%ROOT:~0,-1%"
if not defined WDS_HEALTH_STORE set "WDS_HEALTH_STORE=C:\WdsImageHealth"
if "%WDS_HEALTH_STORE:~-1%"=="\" set "WDS_HEALTH_STORE=%WDS_HEALTH_STORE:~0,-1%"
if "%WDS_HEALTH_STORE:~-1%"==":" set "WDS_HEALTH_STORE=%WDS_HEALTH_STORE%\."
fltmc >nul 2>&1
if errorlevel 1 (
  echo ERROR: Run this command from an elevated Command Prompt.
  exit /b 1
)
set "LABEL=%~1"
if not defined LABEL set "LABEL=baseline"
set "FORCE="
if /i "%~2"=="force" set "FORCE=-Force"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%ROOT%\New-WdsImageBaseline.ps1" -Online -Label "%LABEL%" -StorePath "%WDS_HEALTH_STORE%" -Deep %FORCE%
set "RC=%ERRORLEVEL%"
exit /b %RC%
