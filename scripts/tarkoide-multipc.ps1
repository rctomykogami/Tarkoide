#requires -Version 5.1
<#
.SYNOPSIS
    Agente liviano Multi-PC para TARKOIDE (Fase 6).
.DESCRIPTION
    Autodetecta Escape from Tarkov y TarkoideSync en cualquier PC Windows,
    verifica eventos nuevos sin duplicados, actualiza exportes universales para IA
    y opcionalmente publica snapshots validados con Sync2 v16 en modo continuo (-Watch).
#>
[CmdletBinding()]
param(
    [switch]$Watch,
    [switch]$Publish,
    [int]$Intervalo = 60,
    [string]$LogsDir = '',
    [string]$SyncDir = '',
    [switch]$HidratarLocal
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot

Push-Location $root
try {
    $pyArgs = @('-m', 'tarkoide_ai.cli')
    if (-not [string]::IsNullOrWhiteSpace($SyncDir)) {
        $pyArgs += @('--sync-dir', $SyncDir)
    }
    $pyArgs += @('multi-pc')
    if (-not [string]::IsNullOrWhiteSpace($LogsDir)) {
        $pyArgs += @('--logs-dir', $LogsDir)
    }
    if ($Publish) { $pyArgs += '--publish' }
    if ($HidratarLocal) { $pyArgs += '--hydrate' }
    $pyArgs += '--export-ai'
    if ($Watch) {
        $pyArgs += @('--watch', '--interval', [string]$Intervalo)
    }

    & python @pyArgs
    exit $LASTEXITCODE
} finally {
    Pop-Location
}
