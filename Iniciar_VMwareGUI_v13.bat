@echo off
title Lanzador Consola VMware vSphere v13
setlocal

set "SCRIPT_DIR=%~dp0"
set "PS_SCRIPT=%SCRIPT_DIR%Invoke-VMwareGUI-v13.ps1"

if not exist "%PS_SCRIPT%" (
    echo [ERROR] No se encuentra el archivo: "%PS_SCRIPT%"
    pause
    exit /b 1
)

powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Get-ChildItem -Path '%SCRIPT_DIR%' -Recurse | Unblock-File -ErrorAction SilentlyContinue"

start "" /B powershell.exe -WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%"

exit /b 0
