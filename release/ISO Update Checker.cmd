@echo off
rem ISO Update Checker - double-click to start it.
rem Each time, this makes (or refreshes) the ISO Update Checker shortcut in this folder and in the Start menu,
rem then starts ISO Update Checker from it. After the first run you can use the shortcut, the Start menu or
rem a pinned taskbar button instead: they start ISO Update Checker without a console window.
rem The execution-policy bypass applies to ISO Update Checker's own run only; no Windows settings are changed.
rem If ISO Update Checker doesn't open, run   "ISO Update Checker.cmd" debug   to start it in this window and see any errors.
setlocal
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if /i "%~1"=="debug" (
    "%PS%" -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0ISO-Update-Checker.ps1"
    pause
    exit /b
)
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0New-ISOUpdateCheckerShortcut.ps1" -Launch
if errorlevel 1 pause
