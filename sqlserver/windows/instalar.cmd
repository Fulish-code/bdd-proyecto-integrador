@echo off
rem Ejecuta Instalar.ps1 como administrador. Ejemplos:
rem   instalar.cmd -Modo Simulacion
rem   instalar.cmd -Modo Sucursal -Sucursal A
rem   instalar.cmd -Modo Nodo1 -IpSucursalA 192.168.1.20 -IpSucursalB 192.168.1.30
net session >nul 2>&1
if %errorlevel% neq 0 (
  echo Se necesitan permisos de administrador: acepta la ventana que se abre.
  powershell -NoProfile -Command "Start-Process -Verb RunAs -FilePath '%~f0' -ArgumentList '%*'"
  exit /b
)
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Instalar.ps1" %*
pause
