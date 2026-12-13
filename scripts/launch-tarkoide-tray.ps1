#requires -Version 5.1
<#
.SYNOPSIS
    Inicia TARKOIDE Desktop 2.0 en la bandeja del sistema (System Tray) usando el runtime firmado de Python (.venv_build).
    Cierra automaticamente cualquier instancia anterior de tarkoide_ai antes de arrancar para evitar conflictos de puerto.
#>
[CmdletBinding()]
param(
    [switch]$Minimized,
    [int]$Puerto = 8742
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$pyw = Join-Path $root '.venv_build\Scripts\pythonw.exe'
if (-not (Test-Path -LiteralPath $pyw)) {
    throw "No se encontro $pyw. Ejecuta primero la configuracion de .venv_build."
}

# Cleanly stop any stale previous TARKOIDE Python server/tray instances
$stale = Get-CimInstance Win32_Process | Where-Object {
    ($_.Name -in @('python.exe', 'pythonw.exe')) -and ($_.CommandLine -match 'tarkoide_ai\.(cli|desktop_app)')
}
foreach ($p in $stale) {
    Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
}
if ($stale) { Start-Sleep -Milliseconds 300 }

$env:PYTHONPATH = $root
$env:PYTHONUTF8 = '1'
$argsList = @('-m', 'tarkoide_ai.desktop_app', '--port', [string]$Puerto)
if ($Minimized) { $argsList += '--minimized' }

$proc = Start-Process -FilePath $pyw -ArgumentList $argsList -WorkingDirectory $root -PassThru
Write-Host "TARKOIDE Desktop 2.0 iniciado en Bandeja del sistema (PID=$($proc.Id))." -ForegroundColor Green
Write-Host "Busca el icono tactico 'T' en la bandeja de Windows (esquina inferior derecha)." -ForegroundColor Cyan
