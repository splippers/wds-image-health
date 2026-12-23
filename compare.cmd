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
set "CURRENT=%~1"
set "PREVIOUS=%~2"
if not defined CURRENT goto run_latest
if not defined PREVIOUS goto run_current
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%ROOT%\tools\Compare-WdsLatestSnapshot.ps1" -Current "%CURRENT%" -Previous "%PREVIOUS%" -StorePath "%WDS_HEALTH_STORE%"
goto done
:run_current
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%ROOT%\tools\Compare-WdsLatestSnapshot.ps1" -Current "%CURRENT%" -StorePath "%WDS_HEALTH_STORE%"
goto done
:run_latest
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%ROOT%\tools\Compare-WdsLatestSnapshot.ps1" -StorePath "%WDS_HEALTH_STORE%"
:done
set "RC=%ERRORLEVEL%"
exit /b %RC%
