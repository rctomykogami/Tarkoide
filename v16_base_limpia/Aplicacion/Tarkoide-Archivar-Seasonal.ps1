# Tarkoide Core | Archivado provisional de Seasonal v0.1 | Windows PowerShell 5.1
# Sin parametros: vista previa. Solo -ConfirmarCierre modifica el registro de ciclos.
# Ejecutar la confirmacion unicamente despues de verificar el cierre real en el juego.
[CmdletBinding()]
param(
    [string]$Almacen = (Join-Path $env:LOCALAPPDATA 'TarkoideCorePreview\evidencia-v1.json'),
    [string]$Respaldos = (Join-Path $env:LOCALAPPDATA 'TarkoideBackups'),
    [switch]$ConfirmarCierre
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
function Leer-Json([string]$path) {
    ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($path,[Text.Encoding]::UTF8))
}
function Json-Compacto($obj) { ConvertTo-Json -InputObject $obj -Depth 12 -Compress }
function Indice-Eventos($doc) {
    if ($doc.Esquema -ne 1 -or $doc.Tipo -cne 'Evidencia historica sin ciclo verificado') { throw 'Esquema de evidencia incompatible.' }
    $idx = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    $perfiles = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach ($p in @($doc.Perfiles)) {
        $h = [string]$p.HuellaPerfil
        if ($h -cnotmatch '^[0-9a-f]{64}$' -or $p.Modo -cnotin @('Regular','PvpSeason') -or !$perfiles.Add($h)) { throw 'Perfil invalido o duplicado.' }
        foreach ($e in @($p.Eventos)) {
            $k = '{0}|{1}|{2}|{3}|{4}|{5}' -f $h,$e.Sesion,$e.Archivo,$e.Orden,$e.Tipo,$e.MisionID
            $estado = switch ([string]$e.Tipo) { '10' {'Aceptada'} '11' {'Fallida'} '12' {'Completada'} default { throw 'Tipo invalido.' } }
            if ($e.ClaveOrigen -cne $k -or $e.HuellaPerfil -cne $h -or $e.Modo -cne $p.Modo -or $e.Ciclo -cne 'Sin verificar' -or $e.MisionID -cnotmatch '^[0-9a-f]{24}$' -or $e.Estado -cne $estado) { throw 'Evento inconsistente.' }
            $idx.Add($k,$e)
        }
    }
    return ,$idx
}
$Almacen = [IO.Path]::GetFullPath($Almacen)
$root = Split-Path -Path $Almacen -Parent
$ruta = Join-Path $root 'ciclos-v1.json'
if (!(Test-Path -LiteralPath $ruta -PathType Leaf)) { throw 'Falta ciclos-v1.json.' }
$lock = [IO.File]::Open((Join-Path $root 'almacen.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
$tmp = $null
try {
    $reg = Leer-Json $ruta
    if ($reg.Esquema -ne 1 -or $reg.Tipo -cne 'Registro provisional de ciclos') { throw 'Registro de ciclos incompatible.' }
    $bases = @($reg.Ciclos | Where-Object { $_.Modo -ceq 'PvpSeason' -and $_.Nombre -ceq 'Seasonal - base anterior' })
    $siguientes = @($reg.Ciclos | Where-Object { $_.Modo -ceq 'PvpSeason' -and $_.Nombre -ceq 'Seasonal - siguiente' })
    if ($bases.Count -ne 1 -or $siguientes.Count -ne 1) { throw 'Se requiere exactamente una pareja Seasonal; esta version no decide entre varias.' }
    $base = $bases[0]; $next = $siguientes[0]
    if ($base.HuellaPerfil -cnotmatch '^[0-9a-f]{64}$' -or $base.HuellaPerfil -cne $next.PerfilAnterior -or $base.CicloID -eq $next.CicloID -or $base.Habilitado -ne $false -or $next.Habilitado -ne $false -or $next.Estado -cne 'Pendiente de apertura' -or $next.EventosBase -ne 0 -or @($next.ClavesBase).Count -ne 0 -or $null -ne $next.HuellaPerfil -or $null -ne $next.InicioUTC -or $null -ne $next.FinUTC) { throw 'Pareja Seasonal inconsistente o ya habilitada.' }
    if ($base.Estado -cnotin @('Base provisional','Archivado provisional')) { throw 'Estado de base no admitido.' }
    if ($reg.Respaldo -cnotmatch '^prewipe-[0-9]{8}-[0-9]{6}-[0-9a-f]{32}$') { throw 'Nombre de respaldo invalido.' }
    $backup = Join-Path $Respaldos $reg.Respaldo
    $snapshot = Join-Path $backup 'evidencia-v1.json'
    $manifest = Leer-Json (Join-Path $backup 'manifest.json')
    $hash = (Get-FileHash -LiteralPath $snapshot -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($manifest.Esquema -ne 1 -or $manifest.Tipo -cne 'Snapshot de evidencia historica' -or $manifest.Archivo -cne 'evidencia-v1.json' -or $manifest.SHA256 -cne $hash -or $reg.SHA256Base -cne $hash) { throw 'Respaldo original no coincide.' }
    $original = Indice-Eventos (Leer-Json $snapshot)
    $actual = Indice-Eventos (Leer-Json $Almacen)
    if ($original.Count -ne $manifest.TotalEventos -or $original.Count -ne $reg.TotalBase) { throw 'Totales del respaldo inconsistentes.' }
    $keys = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach ($k in @($base.ClavesBase)) {
        if (!$keys.Add([string]$k) -or !$original.ContainsKey($k) -or !$actual.ContainsKey($k)) { throw 'Clave base ausente o duplicada.' }
        $e = $original[$k]
        if ($e.Modo -cne 'PvpSeason' -or $e.HuellaPerfil -cne $base.HuellaPerfil -or (Json-Compacto $e) -cne (Json-Compacto $actual[$k])) { throw 'Evento base ajeno o cambiado.' }
    }
    $originalSeason = @($original.Values | Where-Object { $_.Modo -ceq 'PvpSeason' -and $_.HuellaPerfil -ceq $base.HuellaPerfil })
    if ($keys.Count -ne $base.EventosBase -or $keys.Count -ne $originalSeason.Count -or $keys.Count -eq 0) { throw 'La base Seasonal no coincide con el respaldo.' }
    $extras = @($actual.Values | Where-Object { $_.Modo -ceq 'PvpSeason' -and $_.HuellaPerfil -ceq $base.HuellaPerfil -and !$keys.Contains([string]$_.ClaveOrigen) })
    Write-Host 'TARKOIDE | Archivado provisional Seasonal' -ForegroundColor Cyan
    Write-Host ('Respaldo SHA-256: correcto') -ForegroundColor Green
    Write-Host ('Eventos Seasonal de base verificados: ' + $keys.Count)
    Write-Host ('Eventos adicionales de la misma identidad sin asignar: ' + $extras.Count)
    $reg.Ciclos | Select-Object Modo,Nombre,Estado,EventosBase,Habilitado | Format-Table -AutoSize
    if ($base.Estado -ceq 'Archivado provisional') {
        Write-Host 'Base ya archivada: sin cambios. Los eventos adicionales siguen sin asignar.' -ForegroundColor Green
        return
    }
    if (!$ConfirmarCierre) {
        Write-Host 'VISTA PREVIA: registro sin cambios. No se ha confirmado el cierre.' -ForegroundColor Yellow
        return
    }
    if ($extras.Count -gt 0) { throw 'Hay evidencia adicional Seasonal. Revisarla antes de cerrar la base.' }
    # La hora de confirmacion no es la hora efectiva del wipe. No llenar FinUTC por inferencia.
    $base.Estado = 'Archivado provisional'
    $base | Add-Member -NotePropertyName CierreConfirmadoPorUsuarioUTC -NotePropertyValue ([datetimeoffset]::UtcNow.ToString('o'))
    $base | Add-Member -NotePropertyName NotaArchivo -NotePropertyValue 'Base historica congelada; cierre declarado por usuario. Limites efectivos y completitud no verificados.'
    $tmp = Join-Path $root ('ciclos-archivo-' + [guid]::NewGuid().ToString('N') + '.tmp')
    [IO.File]::WriteAllText($tmp,(ConvertTo-Json -InputObject $reg -Depth 12),(New-Object Text.UTF8Encoding($false)))
    if ((Json-Compacto (Leer-Json $tmp)) -cne (Json-Compacto $reg)) { throw 'Error de serializacion.' }
    $bak = Join-Path $root ('ciclos-antes-archivo-' + [guid]::NewGuid().ToString('N') + '.json')
    [IO.File]::Replace($tmp,$ruta,$bak)
    Write-Host 'Base Seasonal archivada provisionalmente.' -ForegroundColor Green
    Write-Host ('Copia del registro anterior: ' + $bak)
    $reg.Ciclos | Select-Object Modo,Nombre,Estado,EventosBase,Habilitado | Format-Table -AutoSize
    Write-Host 'Temporada siguiente bloqueada. Evidencia, Agent y Sheets sin cambios.' -ForegroundColor Cyan
} finally {
    if ($tmp -and (Test-Path -LiteralPath $tmp)) { Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue }
    $lock.Dispose()
}
