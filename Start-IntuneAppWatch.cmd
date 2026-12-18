@echo off
rem Opens the window of Intune App Log Analyzer+AI as administrator. Windows asks for permission once.
rem Optional: Start-IntuneAppWatch.cmd "7-Zip"
rem First time on this computer: run Setup-IntuneAppWatch.cmd once.
title Intune App Log Analyzer+AI
rem A PowerShell 7 window passes on its own module path, which breaks Windows PowerShell. Empty = Windows default.
set "PSModulePath="
set "IAW_PS1=%~dp0app\Watch-IntuneApp.ps1"
set "IAW_ARGS=%*"
echo.
echo   Opening Intune App Log Analyzer+AI...
rem The console of the tool stays hidden. This window waits a moment to see if the start works.
powershell.exe -NoProfile -Command "$p = Start-Process powershell.exe -Verb RunAs -WindowStyle Hidden -PassThru -ArgumentList ('-NoProfile -ExecutionPolicy RemoteSigned -File \"' + $env:IAW_PS1 + '\" -View Window ' + $env:IAW_ARGS); if ($p.WaitForExit(4000) -and $p.ExitCode) { exit 1 }"
if errorlevel 1 echo   The tool did not start. Run Setup-IntuneAppWatch.cmd once, then try again. & pause
