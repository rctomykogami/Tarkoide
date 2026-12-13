#requires -Version 5.1
<#
.SYNOPSIS
    Asistente interactivo de escaneo OCR local para TARKOIDE (Caso 2: PC/jugador nuevo).
.DESCRIPTION
    Permite seleccionar 1 o mas capturas de la pantalla de Tasks de Escape from Tarkov
    (o pasar -Carpeta / -Imagen) y ejecuta Windows.Media.Ocr + cruce con catalogo
    json.tarkov.dev + inferencia de misiones completadas por arbol de prerequisitos.
    100% local y gratuito (sin IA paga ni lectura de memoria).
#>
[CmdletBinding()]
param(
    [string[]]$Imagen = @(),
    [string]$Carpeta = '',
    [ValidateSet('regular','pvp-season','pve')][string]$Modo = 'regular',
    [string]$Idioma = 'en',
    [string]$SalidaJson = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot

if (-not $Imagen -and [string]::IsNullOrWhiteSpace($Carpeta)) {
    Add-Type -AssemblyName System.Windows.Forms
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    try {
        $dialog.Title = 'TARKOIDE | Seleccionar capturas de tu pantalla de Tasks (PNG/JPG)'
        $dialog.Filter = 'Imagenes PNG/JPEG|*.png;*.jpg;*.jpeg'
        $dialog.Multiselect = $true
        $dialog.CheckFileExists = $true
        if ($dialog.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) {
            Write-Host 'Escaneo cancelado.' -ForegroundColor Yellow
            exit 0
        }
        $Imagen = @($dialog.FileNames)
    } finally {
        $dialog.Dispose()
    }
}

Push-Location $root
try {
    $pyArgs = @('-m', 'tarkoide_ai.cli', 'scan-tasks', '--game-mode', $Modo, '--lang', $Idioma)
    if ($Imagen) {
        foreach ($img in $Imagen) { $pyArgs += @('--image', $img) }
    } elseif ($Carpeta) {
        $pyArgs += @('--folder', $Carpeta)
    }
    if (-not [string]::IsNullOrWhiteSpace($SalidaJson)) {
        $pyArgs += @('--out', $SalidaJson)
    }
    & python @pyArgs
    exit $LASTEXITCODE
} finally {
    Pop-Location
}
