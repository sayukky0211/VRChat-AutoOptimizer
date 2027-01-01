@echo off
setlocal
cd /d "%~dp0"
title VRChat Auto Optimizer - scan only
if not exist "%~dp0src\VRChatOptimizer.ps1" (
  echo [ERROR] src\VRChatOptimizer.ps1 was not found.
  echo Please extract the whole ZIP file first, then run this file again.
  echo.
  pause
  exit /b 1
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0src\VRChatOptimizer.ps1" -ScanOnly %*
echo.
pause
