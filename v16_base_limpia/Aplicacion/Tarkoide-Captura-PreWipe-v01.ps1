# Tarkoide | Captura local pre-wipe | Windows PowerShell 5.1
# Copia logs originales y los dos JSON del Core. No activa ciclos ni envia datos.
[CmdletBinding()]
param([string]$Logs = 'D:\Jueguitos\steamapps\common\Escape from Tarkov\build\Logs')
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
function Juego-Cerrado {
    if (Get-Process -Name 'EscapeFromTarkov' -ErrorAction SilentlyContinue) { throw 'Cierra Tarkov antes de capturar los logs.' }
}
function Inventario([string]$ruta) {
    $base = (Get-Item -LiteralPath $ruta).FullName.TrimEnd('\') + '\'
    foreach ($f in @(Get-ChildItem -LiteralPath $base -Recurse -File -Force | Sort-Object FullName)) {
        [pscustomobject]@{ Ruta = $f.FullName.Substring($base.Length); Bytes = $f.Length; SHA256 = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash }
    }
}
$lock = $null
$tmp = ''
try {
    Juego-Cerrado
    $Logs = (Get-Item -LiteralPath $Logs).FullName
    if (!(Test-Path -LiteralPath $Logs -PathType Container)) { throw 'Ruta Logs no valida.' }
    $core = Join-Path $env:LOCALAPPDATA 'TarkoideCorePreview'
    $root = Join-Path $env:LOCALAPPDATA 'TarkoideBackups'
    $lock = [IO.File]::Open((Join-Path $core 'almacen.lock'), [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    $files = @('evidencia-v1.json','ciclos-v1.json')
    $coreHashes = @{}
    foreach ($name in $files) { $coreHashes[$name] = (Get-FileHash -LiteralPath (Join-Path $core $name) -Algorithm SHA256).Hash }
    $doc = Get-Content -LiteralPath (Join-Path $core 'evidencia-v1.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $counts = @(foreach ($p in @($doc.Perfiles)) { [pscustomobject]@{ Modo=$p.Modo; Eventos=@($p.Eventos).Count } })
    $total = ($counts | Measure-Object Eventos -Sum).Sum
    [void][IO.Directory]::CreateDirectory($root)
    $label = 'Captura-PreWipe-' + [datetimeoffset]::UtcNow.ToString('yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N')
    $tmp = Join-Path $root ('.incompleto-' + $label)
    $final = Join-Path $root $label
    [void][IO.Directory]::CreateDirectory($tmp)
    $copyLogs = Join-Path $tmp 'Logs'
    $copyCore = Join-Path $tmp 'Core'
    [void][IO.Directory]::CreateDirectory($copyLogs)
    [void][IO.Directory]::CreateDirectory($copyCore)
    Write-Host 'TARKOIDE | Captura local pre-wipe' -ForegroundColor Cyan
    Write-Host 'Calculando hashes de los logs originales...'
    $before = @(Inventario $Logs)
    if ($before.Count -eq 0) { throw 'No hay archivos de log para respaldar.' }
    & robocopy.exe $Logs $copyLogs /E /XJ /R:1 /W:1 /NFL /NDL /NP | Out-Host
    $rc = $LASTEXITCODE
    if ($rc -ge 8) { throw "Robocopy fallo (codigo $rc)." }
    foreach ($name in $files) {
        $source = Join-Path $core $name
        $dest = Join-Path $copyCore $name
        [IO.File]::Copy($source,$dest,$false)
        if ((Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash -cne $coreHashes[$name]) { throw "Copia Core inconsistente: $name" }
    }
    Write-Host 'Verificando origen y copia de cada archivo...'
    $after = @(Inventario $Logs)
    $copied = @(Inventario $copyLogs)
    if ($before.Count -ne $after.Count -or $before.Count -ne $copied.Count) { throw 'Cambio el inventario de logs o la copia esta incompleta.' }
    if (@(Compare-Object -ReferenceObject $before -DifferenceObject $after -Property Ruta,Bytes,SHA256 -CaseSensitive).Count -ne 0) { throw 'Los logs originales cambiaron durante la captura.' }
    if (@(Compare-Object -ReferenceObject $before -DifferenceObject $copied -Property Ruta,Bytes,SHA256 -CaseSensitive).Count -ne 0) { throw 'La copia de logs no coincide con el origen.' }
    foreach ($name in $files) {
        if ((Get-FileHash -LiteralPath (Join-Path $core $name) -Algorithm SHA256).Hash -cne $coreHashes[$name]) { throw 'El Core cambio durante la captura.' }
    }
    Juego-Cerrado
    $manifest = [pscustomobject][ordered]@{ Esquema=1; CapturadoUTC=[datetimeoffset]::UtcNow.ToString('o'); ZonaWindows=[TimeZoneInfo]::Local.Id; TotalEventos=$total; Perfiles=$counts; ArchivosLogs=$before.Count; CoreSHA256=$coreHashes; Logs=$before; Nota='Copia local de evidencia y logs; no prueba fecha de wipe ni asigna ciclos.' }
    [IO.File]::WriteAllText((Join-Path $tmp 'manifest.json'),(ConvertTo-Json -InputObject $manifest -Depth 8),(New-Object Text.UTF8Encoding($false)))
    [IO.Directory]::Move($tmp,$final)
    $tmp = ''
    $counts | Format-Table -AutoSize | Out-Host
    Write-Host ('Eventos respaldados: ' + $total)
    Write-Host ('Archivos de logs verificados: ' + $before.Count)
    Write-Host 'SHA-256 de logs y Core: correcto.' -ForegroundColor Green
    Write-Host 'RESULTADO: captura pre-wipe verificada.' -ForegroundColor Green
    Write-Host ('Carpeta: ' + $final)
    Write-Host 'No se modifico el Core ni el juego. No se enviaron datos.' -ForegroundColor Cyan
} catch {
    Write-Host ('ERROR: ' + $_.Exception.Message) -ForegroundColor Red
    if ($tmp) { Write-Host ('Copia incompleta, no validada: ' + $tmp) -ForegroundColor Yellow }
    exit 1
} finally {
    if ($null -ne $lock) { $lock.Dispose() }
}
