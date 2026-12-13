# Tarkoide | Almacen local de evidencia v0.1 | Windows PowerShell 5.1
# Importa exportaciones completas de la vista previa; no modifica Agent, Sheets ni el juego.
param(
    [string]$Origen = (Join-Path $env:LOCALAPPDATA 'TarkoidePreview'),
    [string]$Destino = (Join-Path $env:LOCALAPPDATA 'TarkoideCorePreview'),
    [string]$Exportacion = ''
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

function Convertir-Evento($fila, [string]$huella, [string]$modo) {
    $campos = @('ClaveOrigen','HuellaPerfil','Modo','Ciclo','MisionID','Tipo','Estado','FechaLog','Sesion','Archivo','Orden')
    foreach ($campo in $campos) {
        if ($null -eq $fila.PSObject.Properties[$campo]) { throw "Falta campo de evento: $campo" }
    }
    if ([string]$fila.HuellaPerfil -cne $huella -or [string]$fila.Modo -cne $modo -or [string]$fila.Ciclo -cne 'Sin verificar') { throw 'Evento de identidad, modo o ciclo incorrecto.' }
    if ([string]$fila.MisionID -cnotmatch '^[0-9a-f]{24}$') { throw 'ID de mision invalido.' }
    $tipo = [string]$fila.Tipo
    $estado = switch ($tipo) { '10' {'Aceptada'} '11' {'Fallida'} '12' {'Completada'} default { throw 'Tipo de evento invalido.' } }
    if ([string]$fila.Estado -cne $estado) { throw 'Estado incompatible con el tipo.' }
    $orden = 0
    if (-not [int]::TryParse([string]$fila.Orden, [ref]$orden) -or $orden -lt 1) { throw 'Orden invalido.' }
    $sesion = [string]$fila.Sesion; $archivo = [string]$fila.Archivo
    if ($sesion -notmatch '^log_[^|/\\]+$' -or $archivo -notmatch '^[^|/\\]*push-notifications[^|/\\]*\.log$') { throw 'Origen de evento invalido.' }
    if ([string]$fila.FechaLog -notmatch '^\d{4}[-.]\d{2}[-.]\d{2}\s+\d{2}:\d{2}:\d{2}') { throw 'Fecha de evento invalida.' }
    $clave = '{0}|{1}|{2}|{3}|{4}|{5}' -f $huella,$sesion,$archivo,$orden,$tipo,$fila.MisionID
    if ([string]$fila.ClaveOrigen -cne $clave) { throw 'Clave de origen inconsistente.' }
    return [pscustomobject][ordered]@{
        ClaveOrigen=$clave; HuellaPerfil=$huella; Modo=$modo; Ciclo='Sin verificar'; MisionID=[string]$fila.MisionID
        Tipo=[int]$tipo; Estado=$estado; FechaLog=[string]$fila.FechaLog; Sesion=$sesion; Archivo=$archivo; Orden=$orden
    }
}
function Validar-Perfil([string]$huella,[string]$modo) {
    if ($huella -cnotmatch '^[0-9a-f]{64}$' -or $modo -cnotin @('Regular','PvpSeason')) { throw 'Identidad no admitida.' }
}
function Agregar-Evento($indice, $evento) {
    $k = $evento.ClaveOrigen
    if ($indice.ContainsKey($k)) {
        $antes = ConvertTo-Json -InputObject $indice[$k] -Depth 5 -Compress
        $ahora = ConvertTo-Json -InputObject $evento -Depth 5 -Compress
        if ($antes -cne $ahora) { throw 'Conflicto: misma clave de origen con contenido diferente. Almacen sin cambios.' }
        return $false
    }
    $indice.Add($k,$evento)
    return $true
}

if (!$Exportacion) {
    if (!(Test-Path -LiteralPath $Origen -PathType Container)) { throw 'No existe la carpeta de exportaciones.' }
    $ultima = Get-ChildItem -LiteralPath $Origen -Directory -Filter 'exportacion-*' | Where-Object {
        Test-Path -LiteralPath (Join-Path $_.FullName 'EXPORTACION-COMPLETA.txt') -PathType Leaf
    } | Sort-Object Name -Descending | Select-Object -First 1
    if (!$ultima) { throw 'No hay exportaciones completas.' }
    $Exportacion = $ultima.FullName
}
$Exportacion = [IO.Path]::GetFullPath($Exportacion)
if (!(Test-Path -LiteralPath (Join-Path $Exportacion 'EXPORTACION-COMPLETA.txt') -PathType Leaf)) { throw 'La exportacion no tiene marcador de finalizacion.' }
$manifest = @(Import-Csv -LiteralPath (Join-Path $Exportacion 'manifest.csv'))
if ($manifest.Count -eq 0) { throw 'Manifest vacio.' }
$entrada = @{}
foreach ($m in $manifest) {
    $h = [string]$m.HuellaPerfil; $modo = [string]$m.Modo
    Validar-Perfil $h $modo
    if ($entrada.ContainsKey($h) -or $m.Ciclo -cne 'Sin verificar') { throw 'Manifest con identidad duplicada o ciclo no admitido.' }
    $cantidad = 0
    if (-not [int]::TryParse([string]$m.Eventos,[ref]$cantidad) -or $cantidad -lt 0) { throw 'Cantidad de eventos invalida.' }
    $filas = @()
    if ($cantidad -gt 0) {
        $nombre = '{0}-{1}.csv' -f $modo,$h
        if ($m.Archivo -cne $nombre) { throw 'Nombre de archivo no corresponde a la identidad.' }
        $filas = @(Import-Csv -LiteralPath (Join-Path $Exportacion $nombre))
    } elseif ($m.Archivo -ne '') { throw 'Manifest de perfil vacio inconsistente.' }
    if ($filas.Count -ne $cantidad) { throw 'Cantidad de filas distinta del manifest.' }
    $idx = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    foreach ($f in $filas) {
        $e = Convertir-Evento $f $h $modo
        if (!(Agregar-Evento $idx $e)) { throw 'Evento duplicado en exportacion de entrada.' }
    }
    $entrada.Add($h,[pscustomobject]@{Modo=$modo; Indice=$idx})
}

$root = [IO.Path]::GetFullPath($Destino)
[void][IO.Directory]::CreateDirectory($root)
$ruta = Join-Path $root 'evidencia-v1.json'
# Bloqueo entre procesos durante toda la transaccion. El archivo de bloqueo puede permanecer vacio.
$lock = [IO.File]::Open((Join-Path $root 'almacen.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
$tmp = $null
try {
    $almacen = @{}
    $existia = Test-Path -LiteralPath $ruta -PathType Leaf
    if ($existia) {
        $doc = Get-Content -LiteralPath $ruta -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($doc.Esquema -ne 1 -or $doc.Tipo -cne 'Evidencia historica sin ciclo verificado') { throw 'Esquema local no compatible.' }
        foreach ($p in @($doc.Perfiles)) {
            $h = [string]$p.HuellaPerfil; $modo = [string]$p.Modo
            Validar-Perfil $h $modo
            if ($almacen.ContainsKey($h)) { throw 'Perfil duplicado en almacen.' }
            $idx = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
            foreach ($f in @($p.Eventos)) {
                $e = Convertir-Evento $f $h $modo
                if (!(Agregar-Evento $idx $e)) { throw 'Evento duplicado en almacen.' }
            }
            $almacen.Add($h,[pscustomobject]@{Modo=$modo; Indice=$idx})
        }
    }
    $nuevos = 0; $repetidos = 0; $perfilesNuevos = 0
    $resumen = @(foreach ($h in ($entrada.Keys | Sort-Object)) {
        $p = $entrada[$h]
        if (!$almacen.ContainsKey($h)) {
            $idx = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
            $almacen.Add($h,[pscustomobject]@{Modo=$p.Modo; Indice=$idx})
            $perfilesNuevos++
        }
        $a = $almacen[$h]
        if ($a.Modo -cne $p.Modo) { throw 'Conflicto de modo en almacen.' }
        $n=0; $r=0
        foreach ($e in $p.Indice.Values) { if (Agregar-Evento $a.Indice $e) { $n++ } else { $r++ } }
        $nuevos += $n; $repetidos += $r
        [pscustomobject]@{Modo=$a.Modo; Huella=$h.Substring(0,12); Nuevos=$n; Repetidos=$r; TotalPerfil=$a.Indice.Count}
    })
    $perfiles = @(foreach ($h in ($almacen.Keys | Sort-Object)) {
        [pscustomobject][ordered]@{HuellaPerfil=$h; Modo=$almacen[$h].Modo; Eventos=@($almacen[$h].Indice.Values | Sort-Object ClaveOrigen)}
    })
    $total = 0; foreach ($p in $perfiles) { $total += @($p.Eventos).Count }
    if (!$existia -or $nuevos -gt 0 -or $perfilesNuevos -gt 0) {
        $doc = [pscustomobject][ordered]@{Esquema=1; Tipo='Evidencia historica sin ciclo verificado'; Perfiles=$perfiles}
        $tmp = Join-Path $root ('evidencia-' + [guid]::NewGuid().ToString('N') + '.tmp')
        $json = ConvertTo-Json -InputObject $doc -Depth 8
        [IO.File]::WriteAllText($tmp,$json,(New-Object Text.UTF8Encoding($false)))
        # Comprobar la serializacion antes de sustituir el archivo anterior.
        $check = Get-Content -LiteralPath $tmp -Raw -Encoding UTF8 | ConvertFrom-Json
        $esperado = ConvertTo-Json -InputObject $doc -Depth 8 -Compress
        $obtenido = ConvertTo-Json -InputObject $check -Depth 8 -Compress
        if ($esperado -cne $obtenido) { throw 'Validacion de serializacion fallida.' }
        if ($existia) {
            $bak = Join-Path $root ('evidencia-respaldo-' + [guid]::NewGuid().ToString('N') + '.json')
            [IO.File]::Replace($tmp,$ruta,$bak)
        } else { [IO.File]::Move($tmp,$ruta) }
        Write-Host 'Almacen local actualizado.' -ForegroundColor Green
    } else { Write-Host 'Sin cambios: todos los eventos ya estaban registrados.' -ForegroundColor Green }
    Write-Host ('Exportacion: ' + (Split-Path -Path $Exportacion -Leaf))
    $resumen | Sort-Object Modo,Huella | Format-Table -AutoSize
    Write-Host ('Eventos nuevos: ' + $nuevos)
    Write-Host ('Eventos repetidos: ' + $repetidos)
    Write-Host ('Total almacenado: ' + $total)
    Write-Host ('Perfiles almacenados: ' + $perfiles.Count)
    Write-Host ('Archivo: ' + $ruta)
    Write-Host 'Ciclos sin verificar. No se enviaron datos ni se modifico el Agent.' -ForegroundColor Cyan
} finally {
    if ($tmp -and (Test-Path -LiteralPath $tmp)) { Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue }
    $lock.Dispose()
}
