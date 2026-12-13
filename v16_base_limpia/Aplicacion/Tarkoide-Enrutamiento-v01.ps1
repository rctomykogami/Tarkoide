# Tarkoide Core | Vista de enrutamiento v0.1 | Windows PowerShell 5.1
# Solo lectura: clasifica evidencia en memoria. No modifica datos ni activa ciclos.
# -Laboratorio permite comprobar los dos casos del laboratorio de apertura v0.3.
[CmdletBinding()]
param([string]$Laboratorio = '')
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

function Resolver-Evento($e, $base, $old, $next, $regular, $inicio, $fin, $ahora) {
    $k = [string]$e.ClaveOrigen
    if ($base.ContainsKey($k)) { return $base[$k] }
    if ($e.Modo -ceq 'Regular') {
        if ($e.HuellaPerfil -ceq $regular.HuellaPerfil) { return 'Pendiente Regular' }
        return 'Identidad ajena'
    }
    $esAnterior = $e.HuellaPerfil -ceq $old.HuellaPerfil
    $esNueva = $next.Habilitado -eq $true -and $e.HuellaPerfil -ceq $next.HuellaPerfil
    if (!$esAnterior -and !$esNueva) { return 'Identidad ajena' }
    if ($next.Habilitado -ne $true) { return 'Apertura pendiente' }
    try { $t = Instante ([string]$e.FechaLog) } catch { return 'Fecha no verificable' }
    if ($t -gt $ahora) { return 'Fecha futura' }
    if ($t -lt $fin) { return 'Evidencia anterior pendiente' }
    if ($t -lt $inicio) { return 'Intervalo cerrado' }
    if (!$esNueva) { return 'Identidad anterior fuera de ciclo' }
    return 'Seasonal nuevo candidato'
}
function Ver-Rutas([string]$Almacen,[string]$Respaldos) {
    $Almacen = [IO.Path]::GetFullPath($Almacen)
    $root = Split-Path -Path $Almacen -Parent
    $ruta = Join-Path $root 'ciclos-v1.json'
    # Abrir el bloqueo existente sin crear archivos. Los modulos anteriores lo crean.
    $lock = [IO.File]::Open((Join-Path $root 'almacen.lock'),[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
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

    $base = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    foreach ($k in @($regular[0].ClavesBase)) { $base.Add([string]$k,'Regular base provisional') }
    foreach ($k in @($old.ClavesBase)) { $base.Add([string]$k,'Seasonal base provisional') }
    $ahora = [datetimeoffset]::UtcNow
    $inicio = $null; $fin = $null
    if ($next.EventosBase -ne 0 -or @($next.ClavesBase).Count -ne 0 -or $null -ne $next.FinUTC) { throw 'El ciclo siguiente tiene una estructura no admitida por esta vista.' }
    if ($next.Habilitado -eq $true -and $next.Estado -ceq 'Activo confirmado') {
        if ($old.Estado -cne 'Archivado provisional' -or $next.HuellaPerfil -cnotmatch '^[0-9a-f]{64}$') { throw 'Apertura inconsistente.' }
        $inicio = Instante ([string]$next.InicioUTC)
        $fin = Instante ([string]$old.FinUTC)
        if ($inicio -lt $fin -or $inicio -gt $ahora) { throw 'Limites inconsistentes.' }
        $seleccionado = @($doc.Perfiles | Where-Object { $_.Modo -ceq 'PvpSeason' -and $_.HuellaPerfil -ceq $next.HuellaPerfil })
        if ($seleccionado.Count -ne 1) { throw 'Identidad activa no encontrada en evidencia.' }
        foreach ($k in @($old.ClavesBase)) {
            try { $t = Instante ([string]$original[$k].FechaLog) } catch { continue }
            if ($t -ge $fin) { throw 'Evidencia base posterior al cierre.' }
        }
    } elseif ($next.Habilitado -eq $false -and $next.Estado -ceq 'Pendiente de apertura') {
        if ($null -ne $next.InicioUTC -or $null -ne $old.FinUTC -or $null -ne $next.HuellaPerfil) { throw 'Ciclo pendiente inconsistente.' }
    } else { throw 'Estado de apertura no admitido.' }
    $filas = @(foreach ($e in $actual.Values) {
        $categoria = Resolver-Evento $e $base $old $next $regular[0] $inicio $fin $ahora
        [pscustomobject]@{ClaveOrigen=$e.ClaveOrigen; Modo=$e.Modo; Categoria=$categoria}
    })
    $conteos = @{}
    foreach ($r in $filas) {
        if (!$conteos.ContainsKey($r.Categoria)) { $conteos[$r.Categoria] = 0 }
        $conteos[$r.Categoria]++
    }
    if ($filas.Count -ne $actual.Count) { throw 'Recuento de eventos inconsistente.' }
    return [pscustomobject]@{Filas=$filas; Conteos=$conteos; Total=$actual.Count; Activo=$next.Habilitado}
    } finally { $lock.Dispose() }
}
function Cantidad($r,[string]$c) { if ($r.Conteos.ContainsKey($c)) { return [int]$r.Conteos[$c] }; return 0 }
function Mostrar($r) {
    $r.Filas | Group-Object Categoria | Sort-Object Name | Select-Object @{N='Categoria';E={$_.Name}},Count | Format-Table -AutoSize | Out-Host
    Write-Host ('Total evidencia: ' + $r.Total)
    Write-Host ('Candidatos al ciclo nuevo: ' + (Cantidad $r 'Seasonal nuevo candidato'))
    Write-Host ('Ciclo nuevo habilitado: ' + $r.Activo)
}
Write-Host 'TARKOIDE | Enrutamiento de eventos v0.1 (solo lectura)' -ForegroundColor Cyan
if ($Laboratorio) {
    $lab = (Get-Item -LiteralPath $Laboratorio).FullName
    if ((Split-Path -Leaf $lab) -cnotmatch '^Tarkoide-Lab-Apertura-[0-9a-f]{32}$') { throw 'Indicar la carpeta de laboratorio de apertura, no el almacen real.' }
    $pruebas = 0
    foreach ($caso in @('Misma-identidad','Nueva-identidad')) {
        $dir = Join-Path $lab $caso
        $almacenLab = Join-Path $dir 'evidencia-v1.json'
        $registroLab = Join-Path $dir 'ciclos-v1.json'
        $hashE = (Get-FileHash -LiteralPath $almacenLab).Hash
        $hashR = (Get-FileHash -LiteralPath $registroLab).Hash
        $r = Ver-Rutas $almacenLab (Join-Path $dir 'respaldos')
        Write-Host ('LABORATORIO: ' + $caso) -ForegroundColor Cyan
        Mostrar $r
        foreach ($cat in @('Regular base provisional','Seasonal base provisional','Seasonal nuevo candidato','Pendiente Regular','Fecha no verificable','Identidad ajena')) {
            if ((Cantidad $r $cat) -ne 1) { throw ('Laboratorio: recuento incorrecto: ' + $cat) }
            $pruebas++
        }
        if ($r.Total -ne 6 -or !$r.Activo) { throw 'Laboratorio: total o estado incorrecto.' }; $pruebas++
        # Confirmar que el evento en el limite de apertura es precisamente el de orden 3.
        $candidato = @($r.Filas | Where-Object Categoria -ceq 'Seasonal nuevo candidato')[0]
        $huellaEsperada = if ($caso -ceq 'Misma-identidad') { 'b' * 64 } else { 'c' * 64 }
        $claveEsperada = '{0}|log_simulacion|simulacion push-notifications_000.log|3|12|1234567890abcdef12345678' -f $huellaEsperada
        if ($candidato.ClaveOrigen -cne $claveEsperada) { throw 'Laboratorio: candidato incorrecto.' }; $pruebas++
        if ((Get-FileHash -LiteralPath $almacenLab).Hash -cne $hashE -or (Get-FileHash -LiteralPath $registroLab).Hash -cne $hashR) { throw 'Laboratorio: archivos cambiaron.' }; $pruebas++
        Write-Host 'OK | Rutas verificadas, archivos intactos.' -ForegroundColor Green
    }
    Write-Host ('RESULTADO LABORATORIO: ' + $pruebas + '/18 comprobaciones correctas') -ForegroundColor Green
}
Write-Host 'ALMACEN REAL (vista previa)' -ForegroundColor Cyan
$r = Ver-Rutas (Join-Path $env:LOCALAPPDATA 'TarkoideCorePreview\evidencia-v1.json') (Join-Path $env:LOCALAPPDATA 'TarkoideBackups')
Mostrar $r
Write-Host 'No se persistieron asignaciones ni estados de misiones. No se modificaron datos ni se enviaron datos.' -ForegroundColor Cyan
