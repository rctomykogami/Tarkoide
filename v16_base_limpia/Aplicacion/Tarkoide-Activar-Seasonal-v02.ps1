# Tarkoide Core | Apertura Seasonal v0.2 | Windows PowerShell 5.1
# Sin parametros: diagnostico. Con fechas y huella: vista previa de apertura.
# Solo -ConfirmarApertura escribe ciclos-v1.json; requiere cierre previo y evidencia posterior.
# No modifica evidencia, logs, Agent, Sheets ni asigna estados actuales de misiones.
[CmdletBinding()]
param(
    [string]$Almacen = (Join-Path $env:LOCALAPPDATA 'TarkoideCorePreview\evidencia-v1.json'),
    [string]$Respaldos = (Join-Path $env:LOCALAPPDATA 'TarkoideBackups'),
    [string]$Huella = '',
    [string]$Cierre = '',
    [string]$Apertura = '',
    [switch]$ConfirmarApertura
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
function Leer([string]$p) { ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($p,[Text.Encoding]::UTF8)) }
function Json($o) { ConvertTo-Json -InputObject $o -Depth 12 -Compress }
function Instante([string]$s) {
    # Admite ISO con zona y el formato REAL de FechaLog de Exportar-Multiperfil.
    # No asigna una zona por defecto. No usa la hora del sistema para fechar eventos.
    $m = [regex]::Match($s,'^(?<d>\d{4}[-.]\d{2}[-.]\d{2})[T ](?<h>\d{2}:\d{2}:\d{2})(?:[.,](?<f>\d{1,7}))?\s*(?<z>Z|[+-]\d{2}:\d{2})$')
    if (!$m.Success) { throw 'Fecha sin zona explicita o formato no admitido.' }
    $z = $m.Groups['z'].Value
    if ($z -ceq 'Z') { $z = '+00:00' }
    $s2 = $m.Groups['d'].Value.Replace('.','-') + 'T' + $m.Groups['h'].Value + '.' + $m.Groups['f'].Value.PadRight(7,'0') + $z
    [datetimeoffset]::ParseExact($s2,"yyyy-MM-dd'T'HH:mm:ss.fffffffzzz",[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::None).ToUniversalTime()
}
function Indice($doc) {
    if ($doc.Esquema -ne 1 -or $doc.Tipo -cne 'Evidencia historica sin ciclo verificado') { throw 'Esquema de evidencia incompatible.' }
    $idx = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    $hs = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach ($p in @($doc.Perfiles)) {
        $h = [string]$p.HuellaPerfil
        if ($h -cnotmatch '^[0-9a-f]{64}$' -or $p.Modo -cnotin @('Regular','PvpSeason') -or !$hs.Add($h)) { throw 'Perfil invalido o repetido.' }
        foreach ($e in @($p.Eventos)) {
            $estado = switch ([string]$e.Tipo) { '10' {'Aceptada'} '11' {'Fallida'} '12' {'Completada'} default { throw 'Tipo invalido.' } }
            $k = '{0}|{1}|{2}|{3}|{4}|{5}' -f $h,$e.Sesion,$e.Archivo,$e.Orden,$e.Tipo,$e.MisionID
            if ($e.HuellaPerfil -cne $h -or $e.Modo -cne $p.Modo -or $e.Ciclo -cne 'Sin verificar' -or $e.ClaveOrigen -cne $k -or $e.MisionID -cnotmatch '^[0-9a-f]{24}$' -or $e.Estado -cne $estado -or [int]$e.Orden -lt 1) { throw 'Evento inconsistente.' }
            $idx.Add($k,$e)
        }
    }
    return ,$idx
}
# Prueba local del conversor, incluida para evitar el error de aceptar solo fechas ISO.
if ((Instante '2026.12.07 09:00:00.123 -03:00').ToString('o') -cne '2026-12-07T12:00:00.1230000+00:00') { throw 'Autoprueba de fecha de log fallida.' }
if ((Instante '2026-12-07T12:00:00Z').ToString('o') -cne '2026-12-07T12:00:00.0000000+00:00') { throw 'Autoprueba de fecha ISO fallida.' }
$sinZona = $false
try { $null = Instante '2026.12.07 09:00:00' } catch { $sinZona = $true }
if (!$sinZona) { throw 'Autoprueba de rechazo de fecha sin zona fallida.' }
$Almacen = [IO.Path]::GetFullPath($Almacen)
$root = Split-Path -Path $Almacen -Parent
$ruta = Join-Path $root 'ciclos-v1.json'
if (!(Test-Path -LiteralPath $ruta -PathType Leaf)) { throw 'Falta registro de ciclos.' }
$lock = [IO.File]::Open((Join-Path $root 'almacen.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
$tmp = $null
try {
    $reg = Leer $ruta
    if ($reg.Esquema -ne 1 -or $reg.Tipo -cne 'Registro provisional de ciclos') { throw 'Registro incompatible.' }
    $b = @($reg.Ciclos | Where-Object { $_.Modo -ceq 'PvpSeason' -and $_.Nombre -ceq 'Seasonal - base anterior' })
    $n = @($reg.Ciclos | Where-Object { $_.Modo -ceq 'PvpSeason' -and $_.Nombre -ceq 'Seasonal - siguiente' })
    if ($b.Count -ne 1 -or $n.Count -ne 1 -or @($reg.Ciclos).Count -ne 3) { throw 'Esta version requiere la estructura original de tres ciclos.' }
    $old = $b[0]; $next = $n[0]
    $regular = @($reg.Ciclos | Where-Object { $_.Modo -ceq 'Regular' })
    if ($regular.Count -ne 1 -or $old.HuellaPerfil -cnotmatch '^[0-9a-f]{64}$' -or $old.HuellaPerfil -cne $next.PerfilAnterior -or $old.Habilitado -ne $false -or $regular[0].Habilitado -ne $false -or $old.Estado -cnotin @('Base provisional','Archivado provisional')) { throw 'Ciclos base inconsistentes.' }
    if (@($reg.Ciclos | Select-Object -ExpandProperty CicloID -Unique).Count -ne 3) { throw 'IDs de ciclo duplicados.' }
    if ($reg.Respaldo -cnotmatch '^prewipe-[0-9]{8}-[0-9]{6}-[0-9a-f]{32}$') { throw 'Nombre de respaldo invalido.' }
    $backup = Join-Path $Respaldos $reg.Respaldo
    $snapshot = Join-Path $backup 'evidencia-v1.json'
    $manifest = Leer (Join-Path $backup 'manifest.json')
    $hash = (Get-FileHash -LiteralPath $snapshot -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($manifest.Esquema -ne 1 -or $manifest.Tipo -cne 'Snapshot de evidencia historica' -or $manifest.Archivo -cne 'evidencia-v1.json' -or $hash -cne $manifest.SHA256 -or $hash -cne $reg.SHA256Base) { throw 'Respaldo invalido.' }
    $original = Indice (Leer $snapshot)
    $doc = Leer $Almacen
    $actual = Indice $doc
    $keys = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach ($c in @($regular[0],$old)) {
        if (@($c.ClavesBase).Count -ne $c.EventosBase) { throw 'Cantidad de base incorrecta.' }
        foreach ($k in @($c.ClavesBase)) {
            if (!$keys.Add([string]$k) -or !$original.ContainsKey($k) -or !$actual.ContainsKey($k)) { throw 'Clave base perdida o repetida.' }
            $e = $original[$k]
            if ($e.Modo -cne $c.Modo -or $e.HuellaPerfil -cne $c.HuellaPerfil -or (Json $e) -cne (Json $actual[$k])) { throw 'Evidencia base modificada o fuera de perfil.' }
        }
    }
    if ($keys.Count -ne $original.Count -or $keys.Count -ne $manifest.TotalEventos -or $keys.Count -ne $reg.TotalBase) { throw 'Base historica incompleta.' }
    $extra = @($actual.Values | Where-Object { !$keys.Contains([string]$_.ClaveOrigen) })
    Write-Host 'TARKOIDE | Apertura Seasonal v0.2' -ForegroundColor Cyan
    Write-Host 'Autopruebas de fechas: 3/3 correctas.' -ForegroundColor Green
    Write-Host ('Base historica verificada: ' + $keys.Count) -ForegroundColor Green
    Write-Host ('Eventos adicionales fuera de la base: ' + $extra.Count)
    $reg.Ciclos | Select-Object Modo,Nombre,Estado,EventosBase,Habilitado | Format-Table -AutoSize
    if ($next.Estado -ceq 'Activo confirmado' -and $next.Habilitado -eq $true) {
        if ($ConfirmarApertura -or $Huella -or $Cierre -or $Apertura) { throw 'Ciclo ya activo; no se permite otra apertura.' }
        Write-Host 'Ciclo ya activo. Registro sin cambios.' -ForegroundColor Green
        return
    }
    if ($next.Estado -cne 'Pendiente de apertura' -or $next.Habilitado -ne $false -or $next.EventosBase -ne 0 -or @($next.ClavesBase).Count -ne 0 -or $null -ne $next.HuellaPerfil -or $null -ne $next.InicioUTC -or $null -ne $next.FinUTC -or $null -ne $old.FinUTC) { throw 'Ciclo siguiente inconsistente.' }
    if (!$Huella -and !$Cierre -and !$Apertura -and !$ConfirmarApertura) {
        $doc.Perfiles | Where-Object Modo -ceq 'PvpSeason' | Select-Object Modo,@{N='Huella';E={$_.HuellaPerfil.Substring(0,12)}},@{N='Eventos';E={@($_.Eventos).Count}} | Format-Table -AutoSize
        Write-Host 'VISTA PREVIA: registro sin cambios.' -ForegroundColor Yellow
        if ($old.Estado -cne 'Archivado provisional') { Write-Host 'Apertura bloqueada: cierre anterior pendiente.' }
        else { Write-Host 'Apertura bloqueada hasta confirmar fechas e identidad Seasonal.' }
        return
    }
    if ($old.Estado -cne 'Archivado provisional') { throw 'El cierre anterior debe estar confirmado primero.' }
    if (!$Huella -or !$Cierre -or !$Apertura -or $Huella -cnotmatch '^[0-9a-f]{12,64}$') { throw 'Indicar huella, cierre y apertura reales (con zona). Se admite prefijo unico de 12 o mas caracteres.' }
    $f = Instante $Cierre; $i = Instante $Apertura
    $now = [datetimeoffset]::UtcNow
    if ($i -lt $f -or $i -gt $now -or $f -gt $now) { throw 'Limites invertidos o futuros.' }
    if ((Instante ([string]$old.CierreConfirmadoPorUsuarioUTC)) -lt $f) { throw 'El cierre se confirmo antes del limite indicado.' }
    $candidatos = @($doc.Perfiles | Where-Object { $_.HuellaPerfil.StartsWith($Huella,[StringComparison]::Ordinal) })
    if ($candidatos.Count -ne 1 -or $candidatos[0].Modo -cne 'PvpSeason') { throw 'Huella inexistente, ambigua o de otro modo.' }
    $h = [string]$candidatos[0].HuellaPerfil
    $nuevos = 0; $pendientes = 0; $anteriores = 0
    foreach ($e in $extra) {
        # Revisar ambas identidades, aun si el juego cambio la huella tras el wipe.
        if ($e.Modo -cne 'PvpSeason' -or ($e.HuellaPerfil -cne $h -and $e.HuellaPerfil -cne $old.HuellaPerfil)) { $pendientes++; continue }
        try { $t = Instante ([string]$e.FechaLog) } catch { $pendientes++; continue }
        if ($t -lt $f) { $anteriores++; $pendientes++; continue }
        if ($e.HuellaPerfil -ceq $h -and $t -ge $i -and $t -le $now) { $nuevos++ }
        else { $pendientes++ }
    }
    if ($nuevos -eq 0) { throw 'No hay evidencia nueva con zona explicita posterior a la apertura para esta identidad.' }
    if ($anteriores -gt 0) { throw 'Hay evidencia anterior al cierre sin resolver para la identidad anterior o la elegida. Revisar antes de abrir.' }
    # Una base provisional nunca debe contener un evento conocido posterior al cierre declarado.
    foreach ($k in @($old.ClavesBase)) {
        try { $t = Instante ([string]$original[$k].FechaLog) } catch { continue }
        if ($t -ge $f) { throw 'Hay evidencia base con fecha igual o posterior al cierre indicado.' }
    }
    Write-Host ('Identidad: ' + $h.Substring(0,12))
    Write-Host ('Cierre UTC: ' + $f.ToString('o'))
    Write-Host ('Apertura UTC: ' + $i.ToString('o'))
    Write-Host ('Eventos candidatos al ciclo nuevo: ' + $nuevos)
    Write-Host ('Otros eventos sin asignar: ' + $pendientes)
    if (!$ConfirmarApertura) { Write-Host 'VISTA PREVIA: registro sin cambios.' -ForegroundColor Yellow; return }
    # El usuario confirma que se trata del mismo jugador y la temporada realmente abierta.
    $old.FinUTC = $f.ToString('o')
    $next.HuellaPerfil = $h
    $next.InicioUTC = $i.ToString('o')
    $next.Estado = 'Activo confirmado'
    $next.Habilitado = $true
    $next | Add-Member -NotePropertyName AperturaConfirmadaPorUsuarioUTC -NotePropertyValue $now.ToString('o')
    $next | Add-Member -NotePropertyName NotaApertura -NotePropertyValue 'Identidad y limites declarados por usuario. Eventos nuevos solo candidatos; evidencia sin modificar.'
    $tmp = Join-Path $root ('ciclos-apertura-' + [guid]::NewGuid().ToString('N') + '.tmp')
    [IO.File]::WriteAllText($tmp,(ConvertTo-Json -InputObject $reg -Depth 12),(New-Object Text.UTF8Encoding($false)))
    if ((Json (Leer $tmp)) -cne (Json $reg)) { throw 'Error de serializacion.' }
    $bak = Join-Path $root ('ciclos-antes-apertura-' + [guid]::NewGuid().ToString('N') + '.json')
    [IO.File]::Replace($tmp,$ruta,$bak)
    Write-Host 'Ciclo nuevo habilitado en registro local.' -ForegroundColor Green
    Write-Host ('Copia del registro anterior: ' + $bak)
    Write-Host 'Evidencia, Agent y Sheets sin cambios. No se asignaron eventos ni se enviaron datos.' -ForegroundColor Cyan
} finally {
    if ($tmp -and (Test-Path -LiteralPath $tmp)) { Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue }
    $lock.Dispose()
}
