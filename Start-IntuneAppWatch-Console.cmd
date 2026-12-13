@echo off
rem The version without a window: everything as text in the console.
rem Optional: Start-IntuneAppWatch-Console.cmd "7-Zip". For administrator rights: right-click, Run as administrator.
rem First time on this computer: run Setup-IntuneAppWatch.cmd once.
title Jaishree - Intune App Watch
rem A PowerShell 7 window passes on its own module path, which breaks Windows PowerShell. Empty = Windows default.
set "PSModulePath="
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "%~dp0app\Watch-IntuneApp.ps1" -OpenReport %*
if errorlevel 1 echo   The tool did not start? Run Setup-IntuneAppWatch.cmd once.
pause
