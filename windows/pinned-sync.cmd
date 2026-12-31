@echo off
rem Starts the pinned-sync command with the PowerShell that is part of Windows.
rem Example:  pinned-sync add
setlocal
rem Started from a PowerShell 7 window, this would inherit a module search path that the
rem PowerShell that is part of Windows cannot use. Without one, it works out its own.
set "PSModulePath="
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0pinned-sync.ps1" %*
exit /b %ERRORLEVEL%
