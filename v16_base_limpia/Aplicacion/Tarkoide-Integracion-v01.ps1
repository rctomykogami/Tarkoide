# Tarkoide Agent 2.0 | Integracion local v0.1 (manual, con el juego cerrado)
# Reutiliza los tres modulos probados. No activa ciclos ni modifica el Agent instalado.
[CmdletBinding()]
param(
    [string]$Modulos = '',
    [string]$Logs = 'D:\Jueguitos\steamapps\common\Escape from Tarkov\build\Logs'
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
function Juego-Cerrado {
    if (Get-Process -Name 'EscapeFromTarkov' -ErrorAction SilentlyContinue) {
        throw 'Cierra Escape from Tarkov para esta prueba de integracion.'
    }
}
function Ejecutar-Modulo([string]$archivo, [string[]]$argumentos) {
    Write-Host ('MODULO: ' + (Split-Path -Leaf $archivo)) -ForegroundColor Cyan
    & $script:exe -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File $archivo @argumentos | Out-Host
    if ($LASTEXITCODE -ne 0) { throw ('Modulo fallido (codigo ' + $LASTEXITCODE + '): ' + (Split-Path -Leaf $archivo)) }
}
function Hash-Archivo([string]$ruta) { (Get-FileHash -LiteralPath $ruta -Algorithm SHA256).Hash }
$etapa = 'Preparacion'
$lock = $null
$run = $null
$importacionTerminada = $false
$importacionIniciada = $false
try {
    Write-Host 'TARKOIDE | Integracion local v0.1' -ForegroundColor Cyan
    Juego-Cerrado
    if (!$Modulos) { $Modulos = $PSScriptRoot }
    if (!$Modulos) { throw 'Indicar la carpeta de modulos con -Modulos.' }
    $Modulos = (Get-Item -LiteralPath $Modulos).FullName
    $Logs = (Get-Item -LiteralPath $Logs).FullName
    if (!(Test-Path -LiteralPath $Logs -PathType Container)) { throw 'La ruta Logs debe ser una carpeta.' }
    $exportar = Join-Path $Modulos 'Tarkoide-Exportar-Multiperfil.ps1'
    $importar = Join-Path $Modulos 'Tarkoide-Almacen-Local.ps1'
    $enrutar = Join-Path $Modulos 'Tarkoide-Enrutamiento-v01.ps1'
    $script:exe = Join-Path $PSHOME 'powershell.exe'
    $core = Join-Path $env:LOCALAPPDATA 'TarkoideCorePreview'
    $evidencia = Join-Path $core 'evidencia-v1.json'
    $ciclos = Join-Path $core 'ciclos-v1.json'
    foreach ($p in @($exportar,$importar,$enrutar,$script:exe,$evidencia,$ciclos,(Join-Path $core 'almacen.lock'))) {
        if (!(Test-Path -LiteralPath $p -PathType Leaf)) { throw ('Falta archivo: ' + $p) }
    }
    $raiz = Join-Path $env:LOCALAPPDATA 'TarkoideIntegracionPreview'
    [void][IO.Directory]::CreateDirectory($raiz)
    # Bloquea otras ejecuciones de este integrador, no sustituye el bloqueo del Core.
    $lock = [IO.File]::Open((Join-Path $raiz 'integracion.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    $hashCiclos = Hash-Archivo $ciclos
    $hashEvidencia = Hash-Archivo $evidencia

    $etapa = 'Validacion previa del Core'
    Write-Host "`n[1/4] Validar almacenamiento y ciclos existentes" -ForegroundColor Green
    Ejecutar-Modulo $enrutar @()
    if ((Hash-Archivo $ciclos) -cne $hashCiclos -or (Hash-Archivo $evidencia) -cne $hashEvidencia) { throw 'Core modificado por otro proceso durante la validacion.' }

    $etapa = 'Exportacion multiperfil'
    Write-Host "`n[2/4] Leer logs y crear exportacion aislada" -ForegroundColor Green
    Juego-Cerrado
    $run = Join-Path $raiz ('lectura-' + [guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($run)
    Ejecutar-Modulo $exportar @('-Logs',$Logs,'-Destino',$run)
    $dirs = @(Get-ChildItem -LiteralPath $run -Directory -Filter 'exportacion-*')
    if ($dirs.Count -ne 1) { throw 'Se esperaba exactamente una exportacion de esta lectura.' }
    $exp = $dirs[0].FullName
    if (!(Test-Path -LiteralPath (Join-Path $exp 'EXPORTACION-COMPLETA.txt') -PathType Leaf)) { throw 'Exportacion incompleta.' }

    $etapa = 'Importacion de evidencia'
    Write-Host "`n[3/4] Incorporar evidencia sin duplicados" -ForegroundColor Green
    Juego-Cerrado
    if ((Hash-Archivo $ciclos) -cne $hashCiclos -or (Hash-Archivo $evidencia) -cne $hashEvidencia) { throw 'Core modificado por otro proceso. Repetir con los demas modulos cerrados.' }
    $importacionIniciada = $true
    Ejecutar-Modulo $importar @('-Exportacion',$exp,'-Destino',$core)
    $importacionTerminada = $true

    $etapa = 'Enrutamiento posterior'
    Write-Host "`n[4/4] Clasificar eventos por ciclo (solo lectura)" -ForegroundColor Green
    Ejecutar-Modulo $enrutar @()
    if ((Hash-Archivo $ciclos) -cne $hashCiclos) { throw 'El registro de ciclos cambio durante la integracion.' }
    $cambio = (Hash-Archivo $evidencia) -cne $hashEvidencia
    Write-Host "`nRESULTADO: 4/4 etapas completadas" -ForegroundColor Green
    Write-Host ('Evidencia actualizada: ' + $cambio)
    Write-Host 'Registro de ciclos intacto: SHA-256 correcto.' -ForegroundColor Green
    Write-Host ('Exportacion conservada: ' + $exp)
    Write-Host 'No se activaron ciclos, ni se asignaron estados actuales, ni se enviaron datos.' -ForegroundColor Cyan
} catch {
    Write-Host ('ERROR | ' + $etapa + ': ' + $_.Exception.Message) -ForegroundColor Red
    if ($importacionTerminada) { Write-Host 'La importacion ya termino; no se revierte la evidencia. Repetir es seguro por clave de origen si no hay conflictos.' -ForegroundColor Yellow }
    elseif ($importacionIniciada) { Write-Host 'La importacion se inicio pero no confirmo su final. Revisar el almacen antes de continuar.' -ForegroundColor Yellow }
    else { Write-Host 'Este integrador no inicio la importacion de evidencia.' -ForegroundColor Yellow }
    if ($run) { Write-Host ('Carpeta de lectura conservada: ' + $run) }
    exit 1
} finally {
    if ($null -ne $lock) { $lock.Dispose() }
}
