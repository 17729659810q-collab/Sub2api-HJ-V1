@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "PWSH=%ProgramFiles%\PowerShell\7\pwsh.exe"
if not exist "%PWSH%" for %%I in (pwsh.exe) do set "PWSH=%%~$PATH:I"
if not exist "%PWSH%" (
  echo PowerShell 7.4+ required.
  pause
  exit /b 1
)
"%PWSH%" -NoLogo -NoProfile -STA -File "%~dp0ShareTeamKeys.ps1"
set "rc=%ERRORLEVEL%"
if not "%rc%"=="0" pause
exit /b %rc%
