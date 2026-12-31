@echo off
rem Starts the pinned-sync command with the PowerShell that is part of Windows.
rem Example:  pinned-sync add
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0pinned-sync.ps1" %*
exit /b %ERRORLEVEL%
