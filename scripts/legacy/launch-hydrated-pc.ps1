[CmdletBinding()]
param(
    [string]$SyncDir = '',
    [string]$TargetRoot = (Join-Path $env:LOCALAPPDATA 'TarkoideHydratedPreview'),
    [switch]$NoWindow
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$agentScript = Join-Path $root 'v16_base_limpia\Aplicacion\Tarkoide-Agent2-Preview-v16.ps1'

$coreDir = Join-Path $TargetRoot 'Core'
$backupsDir = Join-Path $TargetRoot 'Backups'
$logsDir = Join-Path $TargetRoot 'Logs'
New-Item -ItemType Directory -Force -Path $coreDir, $backupsDir, $logsDir | Out-Null

# 1. Hydrate local Core from verified TarkoideSync snapshot (strictly read-only on Drive!)
Push-Location $root
try {
    $pyArgs = @('-m', 'tarkoide_ai.cli')
    if (-not [string]::IsNullOrWhiteSpace($SyncDir)) {
        $pyArgs += @('--sync-dir', $SyncDir)
    }
    $pyArgs += @('hydrate', '--core-dir', $coreDir, '--backups-dir', $backupsDir)
    $hydOut = & python @pyArgs
    if ($LASTEXITCODE -ne 0) {
        throw "Fallo la hidratacion del Core local desde TarkoideSync."
    }
    Write-Host "=== CORE HIDRATADO DESDE TARKOIDESYNC ===" -ForegroundColor Green
    $hydOut | Write-Host
} finally {
    Pop-Location
}

if (-not $NoWindow) {
    # IMPORTANT: Launch WITHOUT -CarpetaSync pointing to production Drive
    # (prevents v16 from re-hashing hydrated keys and duplicating events in Sheets).
    $argsList = @(
        '-NoProfile',
        '-STA',
        '-ExecutionPolicy', 'Bypass',
        '-File', ('"' + $agentScript + '"'),
        '-Logs', ('"' + $logsDir + '"'),
        '-Core', ('"' + $coreDir + '"'),
        '-Respaldos', ('"' + $backupsDir + '"'),
        '-Intervalo', '60'
    )
    $proc = Start-Process -FilePath 'powershell.exe' -ArgumentList $argsList -PassThru
    Write-Host "AGENT2_HIDRATADO_ABIERTO_PID=$($proc.Id)" -ForegroundColor Cyan
    Write-Host "Modo seguro local (sin escritura en Google Drive/Sheets)." -ForegroundColor Yellow
}
