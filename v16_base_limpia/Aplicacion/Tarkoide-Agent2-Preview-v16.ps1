# Tarkoide Agent 2.0 Preview 16 | Windows PowerShell 5.1
# Continuidad local opt-in, recuperacion de sesiones y exportacion local de evidencia.
# Sync opt-in via carpeta privada de Google Drive. Catalogos publicos por modo; sin cambios de ciclos.
[CmdletBinding()]
param(
    [string]$Logs = '',
    [ValidateRange(15,600)][int]$Intervalo = 60,
    [string]$Desde = '',
    [string]$Core = (Join-Path $env:LOCALAPPDATA 'TarkoideCorePreview'),
    [string]$Respaldos = (Join-Path $env:LOCALAPPDATA 'TarkoideBackups'),
    [switch]$HabilitarCierreReal,
    [switch]$ConfirmarHorasCapturas,
    [switch]$SoloAutopruebas,
    [switch]$IncorporarEventos,
    [switch]$Autonomo,
    [switch]$AuditarHistorico,
    [switch]$RevisarBasePreWipe,
    [switch]$ConfirmarBasePreWipe,
    [string]$CarpetaSync = '',
    [switch]$SinCatalogoAutomatico
)
$ErrorActionPreference = 'Stop'
if ($AuditarHistorico -and ($Autonomo -or $IncorporarEventos -or $HabilitarCierreReal -or $RevisarBasePreWipe -or $ConfirmarBasePreWipe -or $SoloAutopruebas)) { throw 'Auditoria historica aislada: no combinar con otros modos.' }
if ($CarpetaSync -and (!$Autonomo -or $SoloAutopruebas)) { throw 'CarpetaSync requiere -Autonomo y no se usa en autopruebas.' }
if ($Autonomo) { $IncorporarEventos=$true }
if (($RevisarBasePreWipe -or $ConfirmarBasePreWipe) -and ($IncorporarEventos -or $HabilitarCierreReal -or $SoloAutopruebas -or ($RevisarBasePreWipe -and $ConfirmarBasePreWipe))) { throw 'Elegir un solo modo de revision o confirmacion pre-wipe.' }
if ($IncorporarEventos -and $HabilitarCierreReal) { throw 'No combinar incorporacion y cierre real.' }
# Resolve only real log folders; never search the whole disk or inspect game memory.
function Find-LogRoot([string]$explicit) {
    if ($explicit) {
        if (!(Test-Path -LiteralPath $explicit -PathType Container)) { throw 'La carpeta -Logs no existe.' }
        return (Get-Item -LiteralPath $explicit).FullName
    }
    $live=@(Get-Process -Name 'EscapeFromTarkov' -ErrorAction SilentlyContinue)
    if ($live.Count -eq 1) {
        try {
            $exe=$live[0].Path
            if ($exe) {
                $candidate=Join-Path (Split-Path -Parent $exe) 'Logs'
                if (Test-Path -LiteralPath $candidate -PathType Container) { return (Get-Item -LiteralPath $candidate).FullName }
            }
        } catch { }
    }
    $libraries=@{}
    foreach ($reg in @('HKCU:\Software\Valve\Steam','HKLM:\SOFTWARE\WOW6432Node\Valve\Steam','HKLM:\SOFTWARE\Valve\Steam')) {
        try {
            $v=Get-ItemProperty -LiteralPath $reg -ErrorAction Stop
            foreach ($root in @($v.SteamPath,$v.InstallPath)) {
                if ($root -and (Test-Path -LiteralPath $root -PathType Container)) { $libraries[(Get-Item -LiteralPath $root).FullName]=$true }
            }
        } catch { }
    }
    foreach ($root in @($libraries.Keys)) {
        $vdf=Join-Path $root 'steamapps\libraryfolders.vdf'
        if (Test-Path -LiteralPath $vdf -PathType Leaf) {
            try {
                foreach ($m in [regex]::Matches([IO.File]::ReadAllText($vdf),'(?m)^\s*"path"\s+"([^"\r\n]+)"')) {
                    $lib=$m.Groups[1].Value.Replace('\\','\')
                    if (Test-Path -LiteralPath $lib -PathType Container) { $libraries[(Get-Item -LiteralPath $lib).FullName]=$true }
                }
            } catch { }
        }
    }
    $found=@{}
    foreach ($root in $libraries.Keys) {
        foreach ($relative in @('steamapps\common\Escape from Tarkov\build\Logs','steamapps\common\Escape from Tarkov\Logs')) {
            $candidate=Join-Path $root $relative
            if (Test-Path -LiteralPath $candidate -PathType Container) { $found[(Get-Item -LiteralPath $candidate).FullName]=$true }
        }
    }
    if ($found.Count -eq 1) { return [string](@($found.Keys)[0]) }
    if ($found.Count -gt 1) { throw 'Varias carpetas Logs detectadas. Indica la correcta mediante -Logs.' }
    throw 'No se detecto la carpeta Logs. Abre Tarkov o indica -Logs con su ruta completa.'
}
$archiveWorker = {
# Tarkoide Core | Archivado provisional de Seasonal v0.1 | Windows PowerShell 5.1
# Sin parametros: vista previa. Solo -ConfirmarCierre modifica el registro de ciclos.
# Ejecutar la confirmacion unicamente despues de verificar el cierre real en el juego.
[CmdletBinding()]
param(
    [string]$Almacen = (Join-Path $env:LOCALAPPDATA 'TarkoideCorePreview\evidencia-v1.json'),
    [string]$Respaldos = (Join-Path $env:LOCALAPPDATA 'TarkoideBackups'),
    [switch]$ConfirmarCierre,
    [string]$HashEvidenciaEsperado = '',
    [string]$HashRegistroEsperado = ''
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
    # For both lab and real confirmation, require the exact validated inputs under the exclusive lock.
    if ($ConfirmarCierre) {
        if ($HashEvidenciaEsperado -cnotmatch '^[0-9a-f]{64}$' -or $HashRegistroEsperado -cnotmatch '^[0-9a-f]{64}$') { throw 'Faltan hashes esperados para confirmar.' }
        if (@(Get-Process -Name 'EscapeFromTarkov' -ErrorAction SilentlyContinue).Count -ne 0) { throw 'Tarkov abierto; cierre cancelado.' }
        if ((Get-FileHash -LiteralPath $Almacen -Algorithm SHA256).Hash.ToLowerInvariant() -cne $HashEvidenciaEsperado -or (Get-FileHash -LiteralPath $ruta -Algorithm SHA256).Hash.ToLowerInvariant() -cne $HashRegistroEsperado) { throw 'Core o registro cambio desde la validacion.' }
    }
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
    if (@(Get-Process -Name 'EscapeFromTarkov' -ErrorAction SilentlyContinue).Count -ne 0) { throw 'Tarkov abierto; cierre cancelado antes de escribir.' }
    if ((Get-FileHash -LiteralPath $Almacen -Algorithm SHA256).Hash.ToLowerInvariant() -cne $HashEvidenciaEsperado -or (Get-FileHash -LiteralPath $ruta -Algorithm SHA256).Hash.ToLowerInvariant() -cne $HashRegistroEsperado) { throw 'Core o registro cambio antes de escribir.' }
    [IO.File]::Replace($tmp,$ruta,$bak)
    Write-Host 'Base Seasonal archivada provisionalmente.' -ForegroundColor Green
    Write-Host ('Copia del registro anterior: ' + $bak)
    $reg.Ciclos | Select-Object Modo,Nombre,Estado,EventosBase,Habilitado | Format-Table -AutoSize
    Write-Host 'Temporada siguiente bloqueada. Evidencia, Agent y Sheets sin cambios.' -ForegroundColor Cyan
} finally {
    if ($tmp -and (Test-Path -LiteralPath $tmp)) { Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue }
    $lock.Dispose()
}

}
$worker = {
param([string]$Logs,[string]$Destino,[bool]$Manual,[string]$Desde,[string]$CoreFolder,[string]$BackupFolder,[bool]$SoloPruebas=$false,[bool]$Importar=$false,[string]$PreWipeAction='',[bool]$Autonomia=$false,[bool]$Auditoria=$false,[string]$SyncFolder='')
$ErrorActionPreference = 'Stop'
function Get-Snapshot([string]$path) {
    $files = @(Get-ChildItem -LiteralPath $path -File | Where-Object { $_.Name -like '*application*.log' -or $_.Name -like '*push-notifications*.log' } | Sort-Object Name)
    if (@($files | Where-Object Name -like '*application*.log').Count -eq 0) { throw 'El log de aplicacion todavia no existe.' }
    if (@($files | Where-Object Name -like '*push-notifications*.log').Count -eq 0) { throw 'El log de notificaciones todavia no existe.' }
    foreach ($f in $files) {
        # Same decoding as the verified historical exporter; no raw content is printed or copied to disk.
        $before = Get-Item -LiteralPath $f.FullName
        $length = $before.Length; $stamp = $before.LastWriteTimeUtc.Ticks
        $body = [string](Get-Content -LiteralPath $f.FullName -Raw)
        $after = Get-Item -LiteralPath $f.FullName
        if ($length -ne $after.Length -or $stamp -ne $after.LastWriteTimeUtc.Ticks) { throw 'Un log cambio durante la lectura; reintentar.' }
        [pscustomobject]@{ Nombre=$f.Name; Longitud=$length; Marca=$stamp; Texto=$body }
    }
}
function Same-Snapshot($a,$b) {
    if ($a.Count -ne $b.Count) { return $false }
    for ($i=0; $i -lt $a.Count; $i++) {
        if ($a[$i].Nombre -cne $b[$i].Nombre -or $a[$i].Longitud -ne $b[$i].Longitud -or $a[$i].Marca -ne $b[$i].Marca -or $a[$i].Texto -cne $b[$i].Texto) { return $false }
    }
    return $true
}
function Get-Huella([string]$modo, [string]$perfil, [string]$cuenta) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes(('tarkoide-profile-v1|{0}|{1}|{2}' -f $modo.ToLowerInvariant(), $cuenta, $perfil.ToLowerInvariant()))
        return [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '').ToLowerInvariant()
    } finally { $sha.Dispose() }
}

# A candidate is temporal evidence only, not proof of the notification recipient.
$prefix = '(?m)(?=^\d{4}[-.]\d{2}[-.]\d{2}\s+\d{2}:\d{2}:\d{2})'
function Get-Time([string]$block) {
    $m = [regex]::Match($block,'^(?<day>\d{4}[-.]\d{2}[-.]\d{2})\s+(?<clock>\d{2}:\d{2}:\d{2})(?<frac>[.,]\d{1,7})?(?<zone>\s*(?:[+-]\d{2}:\d{2}|Z))?(?=\s|\||$)')
    if (!$m.Success) { throw 'Fecha no interpretable en marcador o notificacion.' }
    $s = $m.Groups['day'].Value.Replace('.','-') + ' ' + $m.Groups['clock'].Value + $m.Groups['frac'].Value.Replace(',','.')
    $fmt = 'yyyy-MM-dd HH:mm:ss'
    if ($m.Groups['frac'].Success) { $fmt += '.' + ('f' * ($m.Groups['frac'].Value.Length - 1)) }
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $zone = $m.Groups['zone'].Value.Trim()
    if ($zone) {
        if ($zone -eq 'Z') { $zone = '+00:00' }
        $d = [datetimeoffset]::MinValue
        if (![datetimeoffset]::TryParseExact($s+$zone,$fmt+'zzz',$culture,[Globalization.DateTimeStyles]::None,[ref]$d)) { throw 'Fecha con zona invalida.' }
        return [pscustomobject]@{ Tick=$d.UtcDateTime.Ticks; Zona='UTC'; Texto=$s+$zone }
    }
    $d = [datetime]::MinValue
    if (![datetime]::TryParseExact($s,$fmt,$culture,[Globalization.DateTimeStyles]::None,[ref]$d)) { throw 'Fecha local invalida.' }
    return [pscustomobject]@{ Tick=$d.Ticks; Zona='Local sin zona'; Texto=$s }
}
function Get-Markers([string]$body) {
    $last = [long]-1; $zone = ''; $order = 0
    foreach ($block in [regex]::Split($body,$prefix)) {
        $order++
        $markers = [regex]::Matches($block,'Session mode:\s*(?<mode>[^\s|]+)|ProfileId:\s*(?<profile>\w+)\s+AccountId:\s*(?<account>\d+)')
        if (!$markers.Count) { continue }
        $t = Get-Time $block
        if ($t.Tick -lt $last -or ($zone -and $zone -cne $t.Zona)) { throw 'Cronologia o zonas inconsistentes en application.' }
        $last = $t.Tick; $zone = $t.Zona
        foreach ($m in $markers) {
            if ($m.Groups['mode'].Success) {
                [pscustomobject]@{ Tipo='Modo'; Valor=$m.Groups['mode'].Value; Regular=''; Seasonal=''; Tiempo=$t; Orden=$order }
            } else {
                $p = $m.Groups['profile'].Value; $a = $m.Groups['account'].Value
                [pscustomobject]@{ Tipo='Identidad'; Valor=''; Regular=(Get-Huella 'Regular' $p $a); Seasonal=(Get-Huella 'PvpSeason' $p $a); Tiempo=$t; Orden=$order }
            }
        }
    }
}
function Get-Notifications([string]$body) {
    $last = [long]-1; $zone = ''; $order = 0
    foreach ($block in [regex]::Split($body,$prefix)) {
        $order++
        if ($block -notmatch 'Got notification\s*\|\s*ChatMessageReceived') { continue }
        $start = $block.IndexOf('{'); $end = $block.LastIndexOf('}')
        if ($start -lt 0 -or $end -lt $start) { throw 'Notificacion incompleta.' }
        $data = $block.Substring($start,$end-$start+1) | ConvertFrom-Json -ErrorAction Stop
        if ($null -eq $data.message.type) { throw 'Notificacion sin tipo.' }
        $type = [int]$data.message.type
        if ($type -notin 10,11,12) { continue }
        $quest = ([string]$data.message.templateId -split '\s+')[0]
        if ($quest -notmatch '^[a-fA-F0-9]{24}$') { throw 'Notificacion de mision sin ID valido.' }
        $t = Get-Time $block
        if ($t.Tick -lt $last -or ($zone -and $zone -cne $t.Zona)) { throw 'Cronologia o zonas inconsistentes en notificaciones.' }
        $last = $t.Tick; $zone = $t.Zona
        $state = switch ($type) { 10 {'Aceptada'} 11 {'Fallida'} 12 {'Completada'} }
        [pscustomobject]@{ Tiempo=$t; Orden=$order; Mision=$quest.ToLowerInvariant(); Estado=$state; Tipo=$type; FechaOriginal=[regex]::Match($block, '^\d{4}[-.]\d{2}[-.]\d{2}\s+\d{2}:\d{2}:\d{2}(?:[.,]\d+)?(?:\s*[+-]\d{2}:\d{2})?').Value }
    }
}
function Get-Segments($markers) {
    $segments = New-Object 'System.Collections.Generic.List[object]'
    $mode = ''; $fp = ''; $current = $null; $blocked = $false
    foreach ($m in $markers) {
        if ($m.Tipo -eq 'Modo') {
            if ($null -ne $current) { $current.Fin = $m.Tiempo.Tick; $current.FinTexto = $m.Tiempo.Texto }
            $current = $null; $fp = ''; $blocked = $false; $mode = $m.Valor
            continue
        }
        if ($blocked -or $mode -cnotin @('Regular','PvpSeason')) { continue }
        $id = if ($mode -ceq 'Regular') { $m.Regular } else { $m.Seasonal }
        if ($fp -and $fp -cne $id) {
            # An unexpected identity change is not evidence of a new valid pair.
            if ($null -ne $current) { $current.Fin = $m.Tiempo.Tick; $current.FinTexto = $m.Tiempo.Texto }
            $current = $null; $blocked = $true; continue
        }
        if (!$fp) {
            $fp = $id
            $current = [pscustomobject]@{ Modo=$mode; Huella=$fp; Inicio=$m.Tiempo.Tick; InicioTexto=$m.Tiempo.Texto; Fin=[long]::MaxValue; FinTexto='Sin limite observado' }
            $segments.Add($current)
        }
    }
    return $segments.ToArray()
}
function Resolve-Events($events,$segments,[int]$guard) {
    $margin = [long]$guard * [timespan]::TicksPerSecond
    foreach ($e in $events) {
        $t = $e.Tiempo.Tick
        $matches = @($segments | Where-Object { $t -gt ($_.Inicio + $margin) -and ($_.Fin -eq [long]::MaxValue -or $t -lt ($_.Fin - $margin)) })
        $mode = '-'; $fp = '-'; $full = ''; $status = 'Pendiente: transicion o identidad no verificable'
        if ($matches.Count -eq 1) { $mode = $matches[0].Modo; $full = $matches[0].Huella; $fp = $full.Substring(0,12); $status = 'Candidato temporal' }
        [pscustomobject]@{ Fecha=$e.Tiempo.Texto; Bloque=$e.Orden; Mision=$e.Mision; Estado=$e.Estado; Modo=$mode; Huella=$fp; HuellaCompleta=$full; Tipo=$e.Tipo; FechaOriginal=$e.FechaOriginal; Resultado=$status }
    }
}
# Rotated parts are only accepted when numbering and time boundaries agree.
# Block numbering stays local to each original push file for compatibility with Core.
function Get-OrderedParts($files,[string]$kind) {
    $parts=@($files | Sort-Object Nombre)
    if (!$parts.Count) { throw ('Falta log '+$kind) }
    if ($parts.Count -eq 1) {
        # Reject a lone nonzero part: earlier files could contain identity changes.
        if ($parts[0].Nombre -match '_(\d+)\.log$' -and [int]$Matches[1] -ne 0) { throw ('Falta parte inicial de '+$kind) }
        return $parts
    }
    $stem=''; $prev=$null
    for ($i=0; $i -lt $parts.Count; $i++) {
        $pattern='^(?<stem>.*'+[regex]::Escape($kind)+')_(?<num>\d{3})\.log$'
        $m=[regex]::Match([string]$parts[$i].Nombre,$pattern)
        if (!$m.Success -or [int]$m.Groups['num'].Value -ne $i) { throw ('Rotacion incompleta o numeracion desconocida: '+$kind) }
        if ($i -eq 0) { $stem=$m.Groups['stem'].Value }
        elseif ($stem -cne $m.Groups['stem'].Value) { throw ('Origen de partes inconsistente: '+$kind) }
        $min=[long]::MaxValue; $max=[long]::MinValue; $zone=''
        foreach ($block in [regex]::Split([string]$parts[$i].Texto,$prefix)) {
            if ($block -notmatch '^\d{4}[-.]\d{2}[-.]\d{2}\s+\d{2}:\d{2}:\d{2}') { continue }
            $t=Get-Time $block
            if ($zone -and $zone -cne $t.Zona) { throw ('Zonas mezcladas en parte de '+$kind) }
            $zone=$t.Zona
            if ($t.Tick -lt $min) { $min=$t.Tick }; if ($t.Tick -gt $max) { $max=$t.Tick }
        }
        if (!$zone) { throw ('Parte sin fechas verificables: '+$kind) }
        if ($null -ne $prev -and ($prev.Zona -cne $zone -or $min -le $prev.Max)) { throw ('Partes solapadas o fuera de orden: '+$kind) }
        $prev=[pscustomobject]@{Zona=$zone;Max=$max}
    }
    return $parts
}
function Invoke-Analysis($snapshot,[int]$guard) {
    $app = @(Get-OrderedParts @($snapshot | Where-Object Nombre -like '*application*.log') 'application')
    $push = @(Get-OrderedParts @($snapshot | Where-Object Nombre -like '*push-notifications*.log') 'push-notifications')
    $markers = @(foreach ($part in $app) { Get-Markers $part.Texto })
    $byFile = @(foreach ($part in $push) {
        [pscustomobject]@{Nombre=$part.Nombre; Eventos=@(Get-Notifications $part.Texto)}
    })
    $events = @(foreach ($part in $byFile) { $part.Eventos })
    $zones = @(@($markers | ForEach-Object {$_.Tiempo.Zona}) + @($events | ForEach-Object {$_.Tiempo.Zona}) | Sort-Object -Unique)
    if ($zones.Count -gt 1) { throw 'Los dos logs no usan una base temporal comparable.' }
    $segments = @(Get-Segments $markers)
    $groups = @(foreach ($part in $byFile) {
        [pscustomobject]@{Nombre=$part.Nombre;Filas=@(Resolve-Events $part.Eventos $segments $guard)}
    })
    $rows = @(foreach ($part in $groups) { $part.Filas })
    return [pscustomobject]@{ Segmentos=$segments; Filas=$rows; Zonas=($zones -join ', '); Archivos=$groups; Aplicaciones=($app.Nombre -join '; '); Rupturas=(Get-IdentityBreakCount $markers) }
}
function Test-Rules {
    $app = @'
2026-01-01 10:00:00.000 | Session mode: Regular
2026-01-01 10:00:05.000 | ProfileId: aaaa AccountId: 123
2026-01-01 10:01:00.000 | Session mode: PvpSeason
2026-01-01 10:01:05.000 | ProfileId: bbbb AccountId: 123
2026-01-01 10:01:06.000 | ProfileId: bbbb AccountId: 123
2026-01-01 10:02:00.000 | Session mode: Regular
2026-01-01 10:02:05.000 | ProfileId: aaaa AccountId: 123
2026-01-01 10:03:00.000 | ProfileId: cccc AccountId: 123
'@
    $times = @('10:00:04','10:00:10','10:00:30','10:00:55','10:01:02','10:01:30','10:02:30','10:03:30')
    $push = @(foreach ($t in $times) { '2026-01-01 '+$t+'.000 | Got notification | ChatMessageReceived {"message":{"type":10,"templateId":"aaaaaaaaaaaaaaaaaaaaaaaa"}}' }) -join "`n"
    $snap = @([pscustomobject]@{Nombre='application_000.log';Texto=$app},[pscustomobject]@{Nombre='push-notifications_000.log';Texto=$push})
    $r = Invoke-Analysis $snap 10
    $actual = @($r.Filas | ForEach-Object {$_.Modo}) -join ','
    if ($actual -cne '-,-,Regular,-,-,PvpSeason,Regular,-') { throw 'Autoprueba de segmentos fallida.' }
    if ($r.Segmentos.Count -ne 3 -or $r.Filas[2].Huella -cne $r.Filas[6].Huella -or $r.Filas[2].Huella -ceq $r.Filas[5].Huella) { throw 'Autoprueba de identidad fallida.' }

}

function Test-RotationRules {
    $a='application_000.log'; $b='application_001.log'; $p='push-notifications_000.log'; $q='push-notifications_001.log'
    $notification=' | Got notification | ChatMessageReceived {"message":{"type":10,"templateId":"aaaaaaaaaaaaaaaaaaaaaaaa"}}'
    $snapshot=@(
        [pscustomobject]@{Nombre=$a;Texto="2026-01-01 10:00:00.000 | Session mode: Regular`n2026-01-01 10:00:05.000 | ProfileId: aaaa AccountId: 123"},
        [pscustomobject]@{Nombre=$b;Texto="2026-01-01 10:01:00.000 | Session mode: PvpSeason`n2026-01-01 10:01:05.000 | ProfileId: bbbb AccountId: 123"},
        [pscustomobject]@{Nombre=$p;Texto=('2026-01-01 10:00:30.000'+$notification)},
        [pscustomobject]@{Nombre=$q;Texto=('2026-01-01 10:01:30.000'+$notification)}
    )
    $r=Invoke-Analysis $snapshot 10
    if ($r.Segmentos.Count -ne 2 -or $r.Archivos.Count -ne 2 -or $r.Filas.Count -ne 2 -or ($r.Filas.Modo -join ',') -cne 'Regular,PvpSeason') { throw 'Autoprueba rotacion: segmentos.' }
    if ($r.Archivos[0].Nombre -cne $p -or $r.Archivos[1].Nombre -cne $q -or $r.Filas[0].Bloque -ne $r.Filas[1].Bloque) { throw 'Autoprueba rotacion: origen local.' }
    $idx=@{}
    foreach ($part in $r.Archivos) {
        $doc=[pscustomobject]@{Esquema=2;Tipo='Observacion provisional Agent 2.0 Preview 02';Sesion='log_test';ArchivoNotificaciones=$part.Nombre;Eventos=@($part.Filas)}
        Add-ObservationToIndex $doc $idx; Add-ObservationToIndex $doc $idx
    }
    if ($idx.Count -ne 2 -or @($idx.Values | Where-Object {$_.Variantes.Count -ne 1}).Count -ne 0) { throw 'Autoprueba rotacion: deduplicacion.' }
    $snapshot[3].Nombre='push-notifications_002.log'; $rejected=$false
    try { $null=Invoke-Analysis $snapshot 10 } catch { $rejected=$_.Exception.Message -like 'Rotacion incompleta*' }
    if (!$rejected) { throw 'Autoprueba rotacion: parte faltante.' }
    $snapshot[3].Nombre=$q; $snapshot[3].Texto=$snapshot[2].Texto; $rejected=$false
    try { $null=Invoke-Analysis $snapshot 10 } catch { $rejected=$_.Exception.Message -like 'Partes solapadas*' }
    if (!$rejected) { throw 'Autoprueba rotacion: solapamiento.' }
    $rejected=$false
    try { $null=Get-OrderedParts @($snapshot[3]) 'push-notifications' } catch { $rejected=$_.Exception.Message -like 'Falta parte inicial*' }
    if (!$rejected) { throw 'Autoprueba rotacion: parte inicial ausente.' }
}

function Get-Sessions([string]$root) {
    $sessions = @(foreach ($d in (Get-ChildItem -LiteralPath $root -Directory)) {
        if ($d.Name -notmatch '^log_(\d{4}\.\d{2}\.\d{2}_\d{1,2}-\d{2}-\d{2})_') { continue }
        $date = [datetime]::MinValue
        if ([datetime]::TryParseExact($Matches[1],[string[]]@('yyyy.MM.dd_H-mm-ss','yyyy.MM.dd_HH-mm-ss'),[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::None,[ref]$date)) {
            [pscustomobject]@{Nombre=$d.Name; Ruta=$d.FullName; Fecha=$date}
        }
    })
    return @($sessions | Sort-Object Fecha,Nombre)
}
function Session-Day([string]$name) {
    if ($name -notmatch '^log_(\d{4}\.\d{2}\.\d{2})_') { return $null }
    $d=[datetime]::MinValue
    if (![datetime]::TryParseExact($Matches[1],'yyyy.MM.dd',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::None,[ref]$d)) { return $null }
    return $d
}
function Get-ContinuityStart($index,$ci) {
    # The earliest retained observation keeps the range open across restarts.
    # If there are none, start at the last Core session, including that whole day.
    $first=$null; $latest=$null
    foreach ($entry in $index.Values) {
        $d=Session-Day ([string]$entry.Sesion)
        if ($null -ne $d -and ($null -eq $first -or $d -lt $first)) { $first=$d }
    }
    if ($ci -and $ci.Disponible) {
        foreach ($e in $ci.Bloques.Values) {
            $d=Session-Day ([string]$e.Sesion)
            if ($null -ne $d -and ($null -eq $latest -or $d -gt $latest)) { $latest=$d }
        }
    }
    if ($null -eq $first -or ($null -ne $latest -and $latest -lt $first)) { $first=$latest }
    if ($null -eq $first) { return '1900-01-01' }
    return $first.ToString('yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture)
}
function Game-State {
    $p = @(Get-Process -Name 'EscapeFromTarkov' -ErrorAction SilentlyContinue)
    if ($p.Count -gt 1) { throw 'Multiples procesos.' }
    if (!$p.Count) { return [pscustomobject]@{Abierto=$false; Id=0; Inicio=[datetime]::MinValue} }
    return [pscustomobject]@{Abierto=$true; Id=$p[0].Id; Inicio=$p[0].StartTime}
}
function Digest([byte[]]$bytes) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','').ToLowerInvariant() }
    finally { $sha.Dispose() }
}
function Save-Observation($doc,[string]$folder) {
    $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes((ConvertTo-Json -InputObject $doc -Depth 12))
    $hash = Digest $bytes
    [void][IO.Directory]::CreateDirectory($folder)
    $path = Join-Path $folder ('observacion-'+$hash+'.json')
    if (Test-Path -LiteralPath $path) {
        if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() -cne $hash) { throw 'Observacion existente alterada.' }
        return 'Sin cambios en observacion; copia ya conservada.'
    }
    $tmp = Join-Path $folder ('pendiente-'+[guid]::NewGuid().ToString('N')+'.tmp')
    try {
        [IO.File]::WriteAllBytes($tmp,$bytes)
        if ((Get-FileHash -LiteralPath $tmp -Algorithm SHA256).Hash.ToLowerInvariant() -cne $hash) { throw 'Copia invalida.' }
        [IO.File]::Move($tmp,$path)
        return 'Nueva observacion conservada localmente.'
    } finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue } }
}
# Inventory is reconstructed from immutable observations, by source block (not by mission).
function Get-BlockKey([string]$session,[string]$file,[int]$order) {
    if ($session -notmatch '^log_[^|/\\]+$' -or $file -notmatch '^[^|/\\]*push-notifications[^|/\\]*\.log$' -or $order -lt 1) { throw 'Origen invalido.' }
    return ('{0}|{1}|{2}' -f $session,$file,$order)
}
function Add-ObservationToIndex($doc,$index) {
    if ($doc.Esquema -ne 2 -or $doc.Tipo -cne 'Observacion provisional Agent 2.0 Preview 02') { throw 'Esquema de observacion invalido.' }
    $seen = @{}
    foreach ($row in @($doc.Eventos)) {
        $key = Get-BlockKey $doc.Sesion $doc.ArchivoNotificaciones $row.Bloque
        if ($seen.ContainsKey($key)) { throw 'Bloque duplicado en observacion.' }; $seen[$key]=$true
        if ($row.Mision -cnotmatch '^[0-9a-f]{24}$' -or [int]$row.Tipo -notin @(10,11,12) -or !$row.FechaOriginal) { throw 'Evento invalido.' }
        if ($row.Resultado -ceq 'Candidato temporal') {
            if ($row.Modo -cnotin @('Regular','PvpSeason') -or $row.HuellaCompleta -cnotmatch '^[0-9a-f]{64}$') { throw 'Identidad invalida.' }
        } elseif ($row.Resultado -cne 'Pendiente: transicion o identidad no verificable') { throw 'Resultado invalido.' }
        $signature = ConvertTo-Json -Compress -InputObject @([string]$row.FechaOriginal,[int]$row.Tipo,[string]$row.Mision,[string]$row.Estado,[string]$row.Modo,[string]$row.HuellaCompleta,[string]$row.Resultado)
        if (!$index.ContainsKey($key)) { $index[$key]=[pscustomobject]@{ Variantes=@{}; Sesion=$doc.Sesion; Archivo=$doc.ArchivoNotificaciones } }
        $index[$key].Variantes[$signature]=$row
    }
}
function Read-Inventory([string]$folder) {
    $index=@{}
    if (Test-Path -LiteralPath $folder -PathType Container) {
        foreach ($f in @(Get-ChildItem -LiteralPath $folder -File -Filter 'observacion-*.json')) {
            if ($f.Name -cnotmatch '^observacion-([0-9a-f]{64})\.json$') { throw 'Nombre de observacion invalido.' }
            $expected=$Matches[1]; $bytes=[IO.File]::ReadAllBytes($f.FullName)
            if ((Digest $bytes) -cne $expected) { throw 'Observacion alterada.' }
            $doc=[Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json -ErrorAction Stop
            Add-ObservationToIndex $doc $index
        }
    }
    return $index
}
function Read-CoreIndex([string]$folder) {
    $path=Join-Path $folder 'evidencia-v1.json'; $blocks=@{}; $profiles=@{}
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) { return [pscustomobject]@{ Disponible=$false; Bloques=$blocks; Perfiles=$profiles } }
    $bytes=[IO.File]::ReadAllBytes($path)
    $doc=[Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF) | ConvertFrom-Json -ErrorAction Stop
    if ($doc.Esquema -ne 1 -or $doc.Tipo -cne 'Evidencia historica sin ciclo verificado') { throw 'Core: esquema no admitido.' }
    foreach ($p in @($doc.Perfiles)) {
        if ($p.HuellaPerfil -cnotmatch '^[0-9a-f]{64}$' -or $p.Modo -cnotin @('Regular','PvpSeason') -or $profiles.ContainsKey($p.HuellaPerfil)) { throw 'Core: perfil invalido.' }
        $profiles[$p.HuellaPerfil]=$p.Modo
        foreach ($e in @($p.Eventos)) {
            $key=Get-BlockKey $e.Sesion $e.Archivo $e.Orden
            if ($blocks.ContainsKey($key) -or $e.HuellaPerfil -cne $p.HuellaPerfil -or $e.Modo -cne $p.Modo -or $e.ClaveOrigen -cne ('{0}|{1}|{2}|{3}' -f $p.HuellaPerfil,$key,$e.Tipo,$e.MisionID)) { throw 'Core: origen ambiguo.' }
            $blocks[$key]=$e
        }
    }
    if ((Digest $bytes) -cne (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()) { throw 'Core cambio durante la lectura.' }
    return [pscustomobject]@{Disponible=$true; Bloques=$blocks; Perfiles=$profiles; Hash=(Digest $bytes)}
}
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
# Historical projection only: each cycle uses exactly its validated base keys.
# Never turns a log acceptance into a verified current active mission.
function Historical-Time([string]$text) {
    $m=[regex]::Match($text,'^(?<d>\d{4}[-.]\d{2}[-.]\d{2})[T ](?<h>\d{2}:\d{2}:\d{2})(?:[.,](?<f>\d{1,7}))?\s*(?<z>Z|[+-]\d{2}:\d{2})?$')
    if (!$m.Success) { throw 'Fecha de evidencia no admitida.' }
    $base=$m.Groups['d'].Value.Replace('.','-')+'T'+$m.Groups['h'].Value+'.'+$m.Groups['f'].Value.PadRight(7,'0')
    $fmt="yyyy-MM-dd'T'HH:mm:ss.fffffff"; $culture=[Globalization.CultureInfo]::InvariantCulture
    $z=$m.Groups['z'].Value
    if ($z) {
        if ($z -ceq 'Z') {$z='+00:00'}
        $dto=[datetimeoffset]::ParseExact(($base+$z),($fmt+'zzz'),$culture,[Globalization.DateTimeStyles]::None)
        return [pscustomobject]@{Ticks=$dto.UtcDateTime.Ticks;Tipo='UTC'}
    }
    $dt=[datetime]::ParseExact($base,$fmt,$culture,[Globalization.DateTimeStyles]::None)
    return [pscustomobject]@{Ticks=$dt.Ticks;Tipo='Local'}
}
function Build-HistoricalCycle($cycle,$eventsByKey) {
    $groups=@{}; $unique=@{}
    foreach ($key in @($cycle.ClavesBase)) {
        if ($unique.ContainsKey([string]$key) -or !$eventsByKey.ContainsKey([string]$key)) { throw 'Base de progreso ausente o duplicada.' }
        $unique[[string]$key]=$true; $ev=$eventsByKey[[string]$key]
        if ($ev.Modo -cne $cycle.Modo -or $ev.HuellaPerfil -cne $cycle.HuellaPerfil) { throw 'Evidencia de progreso fuera de perfil.' }
        $id=[string]$ev.MisionID
        if (!$groups.ContainsKey($id)) { $groups[$id]=New-Object 'System.Collections.Generic.List[object]' }
        $groups[$id].Add($ev)
    }
    if ($unique.Count -ne $cycle.EventosBase) { throw 'Conteo de progreso distinto de base.' }
    $rows=@(foreach ($id in @($groups.Keys | Sort-Object)) {
        $events=@($groups[$id].ToArray()); $timed=@(); $bad=0
        foreach ($ev in $events) {
            try { $t=Historical-Time ([string]$ev.FechaLog); $timed+=@([pscustomobject]@{E=$ev;Ticks=$t.Ticks;Tipo=$t.Tipo}) } catch { $bad++ }
        }
        $basis='Orden no verificable'; $lastState='Orden no verificable'; $lastDate='-'
        $types=@($timed | Select-Object -ExpandProperty Tipo -Unique)
        if ($bad -eq 0 -and $types.Count -eq 1) {
            $basis=if ($types[0] -ceq 'UTC') {'UTC'} else {'Reloj local provisional'}
            $sorted=@($timed | Sort-Object Ticks -Descending); $lastTicks=$sorted[0].Ticks
            $ties=@($sorted | Where-Object {$_.Ticks -eq $lastTicks})
            $sources=@($ties | ForEach-Object {$_.E.Sesion+'|'+$_.E.Archivo} | Sort-Object -Unique)
            if ($sources.Count -eq 1) { $ties=@($ties | Sort-Object -Property @{Expression={[int]$_.E.Orden};Descending=$true} | Select-Object -First 1) }
            $states=@($ties | ForEach-Object {$_.E.Estado} | Sort-Object -Unique)
            if ($states.Count -eq 1) { $lastState=[string]$states[0]; $lastDate=[string]$ties[0].E.FechaLog } else { $lastState='Orden ambiguo' }
        }
        $accepted=@($events | Where-Object {$_.Estado -ceq 'Aceptada'}).Count
        $failed=@($events | Where-Object {$_.Estado -ceq 'Fallida'}).Count
        $completed=@($events | Where-Object {$_.Estado -ceq 'Completada'}).Count
        $repeatIds=@('61604635c725987e815b1a46','616052ea3054fc0e2c24ce6e','616041eb031af660100c9967')
        $classification=if ($id -cin $repeatIds) {'Repetible probable'} elseif ($completed -gt 1) {'Finalizaciones multiples; revisar'} else {'Sin clasificar'}
        [pscustomobject]@{Id=$id;Ultimo=$lastState;Fecha=$lastDate;OrdenTemporal=$basis;Aceptadas=$accepted;Fallidas=$failed;Completadas=$completed;Total=$events.Count;Categoria=$classification;Eventos=$events}
    })
    return [pscustomobject]@{Id=[string]$cycle.CicloID;Nombre=[string]$cycle.Nombre;Modo=[string]$cycle.Modo;Estado=[string]$cycle.Estado;HuellaPerfil=[string]$cycle.HuellaPerfil;Total=$unique.Count;Misiones=$rows}
}
# The projected keys are never persisted to the registry; each read recomputes them.
function Build-CycleProjection($cycle,$next,$routes,$events) {
    $project=$cycle
    if ($cycle.CicloID -ceq $next.CicloID -and $next.Habilitado -eq $true -and $next.Estado -ceq 'Activo confirmado') {
        $project=ConvertFrom-Json -InputObject (Json $cycle)
        $project.ClavesBase=@($routes | Where-Object {$_.Categoria -ceq 'Seasonal nuevo candidato'} | ForEach-Object {$_.ClaveOrigen} | Sort-Object)
        $project.EventosBase=@($project.ClavesBase).Count
    }
    Build-HistoricalCycle $project $events
}
function Build-UnassignedHistory($routes,$events) {
    $groups=@{}
    foreach ($r in @($routes)) {
        if ($r.Categoria -cin @('Regular base provisional','Seasonal base provisional')) { continue }
        $e=$events[[string]$r.ClaveOrigen]
        if (!$e) { throw 'Ruta sin evidencia.' }
        $h=[string]$e.HuellaPerfil
        if (!$groups.ContainsKey($h)) { $groups[$h]=New-Object 'System.Collections.Generic.List[object]' }
        $groups[$h].Add($e)
    }
    foreach ($h in @($groups.Keys | Sort-Object)) {
        $list=$groups[$h].ToArray(); $mode=[string]$list[0].Modo
        $label=if($mode -ceq 'Regular'){'Permanente'}else{'Seasonal'}
        $fake=[pscustomobject]@{CicloID=('sin-ciclo-'+$h);Nombre=($label+' - evidencia sin ciclo '+$h.Substring(0,12));Modo=$mode;Estado='Sin ciclo verificado';HuellaPerfil=$h;ClavesBase=@($list | ForEach-Object {$_.ClaveOrigen});EventosBase=$list.Count}
        Build-HistoricalCycle $fake $events
    }
}
function Test-CycleProjection {
    $h='b'*64; $other='a'*64; $m='c'*24
    $reg=[pscustomobject]@{CicloID='r';Nombre='Regular';Modo='Regular';Estado='Base provisional';HuellaPerfil=$other;EventosBase=0;ClavesBase=@()}
    $old=[pscustomobject]@{CicloID='o';Nombre='Anterior';Modo='PvpSeason';Estado='Archivado provisional';HuellaPerfil=$h;EventosBase=1;ClavesBase=@('old')}
    $next=[pscustomobject]@{CicloID='n';Nombre='Nuevo';Modo='PvpSeason';Estado='Activo confirmado';Habilitado=$true;HuellaPerfil=$h;EventosBase=0;ClavesBase=@()}
    $events=@{}
    foreach ($item in @(@('old','2020-01-01T10:00:00Z','Completada'),@('new','2020-01-03T10:00:00Z','Aceptada'),@('gap','2020-01-02T10:30:00Z','Aceptada'),@('local','2020-01-03 11:00:00','Aceptada'))) {
        $events[$item[0]]=[pscustomobject]@{ClaveOrigen=$item[0];Modo='PvpSeason';HuellaPerfil=$h;MisionID=$m;Estado=$item[2];FechaLog=$item[1];Sesion='s';Archivo='f';Orden=1}
    }
    $base=@{old='Seasonal base provisional'}; $fin=Instante '2020-01-02T10:00:00Z'; $start=Instante '2020-01-03T10:00:00Z'; $now=Instante '2020-01-04T10:00:00Z'
    $routes=@(foreach ($ev in $events.Values) { [pscustomobject]@{ClaveOrigen=$ev.ClaveOrigen;Categoria=(Resolver-Evento $ev $base $old $next $reg $start $fin $now)} })
    $before=Json $next; $p=Build-CycleProjection $next $next $routes $events; $o=Build-CycleProjection $old $next $routes $events
    if ($p.Total -ne 1 -or $p.Misiones[0].Ultimo -cne 'Aceptada' -or $o.Total -ne 1 -or $o.Misiones[0].Ultimo -cne 'Completada' -or (Json $next) -cne $before) { throw 'Autoprueba proyeccion de ciclo abierto: aislamiento.' }
    $next.Habilitado=$false; $next.Estado='Pendiente de apertura'; $p=Build-CycleProjection $next $next $routes $events
    if ($p.Total -ne 0) { throw 'Autoprueba proyeccion de ciclo pendiente.' }
}
function Test-HistoricalProjection {
    $id='a'*24; $repeat='61604635c725987e815b1a46'; $a='a'*64; $b='b'*64
    $data=@{}
    $data['r1']=[pscustomobject]@{Modo='Regular';HuellaPerfil=$a;MisionID=$id;Estado='Aceptada';FechaLog='2026-12-01 10:00:00';Sesion='s';Archivo='f';Orden=1}
    $data['r2']=[pscustomobject]@{Modo='Regular';HuellaPerfil=$a;MisionID=$id;Estado='Completada';FechaLog='2026-12-01 10:00:00';Sesion='s';Archivo='f';Orden=2}
    $data['s1']=[pscustomobject]@{Modo='PvpSeason';HuellaPerfil=$b;MisionID=$id;Estado='Fallida';FechaLog='2026-12-01 11:00:00+00:00';Sesion='x';Archivo='f';Orden=1}
    $data['s2']=[pscustomobject]@{Modo='PvpSeason';HuellaPerfil=$b;MisionID=$repeat;Estado='Completada';FechaLog='2026-12-01 12:00:00+00:00';Sesion='x';Archivo='f';Orden=2}
    $reg=[pscustomobject]@{Modo='Regular';HuellaPerfil=$a;CicloID='regular';Nombre='regular';Estado='Base provisional';EventosBase=2;ClavesBase=@('r1','r2')}
    $sea=[pscustomobject]@{Modo='PvpSeason';HuellaPerfil=$b;CicloID='season-old';Nombre='season-old';Estado='Base provisional';EventosBase=2;ClavesBase=@('s1','s2')}
    $next=[pscustomobject]@{Modo='PvpSeason';HuellaPerfil=$b;CicloID='season-next';Nombre='season-next';Estado='Pendiente de apertura';EventosBase=0;ClavesBase=@()}
    $r=Build-HistoricalCycle $reg $data; $s=Build-HistoricalCycle $sea $data; $n=Build-HistoricalCycle $next $data
    if ($r.Total -ne 2 -or $r.Misiones.Count -ne 1 -or $r.Misiones[0].Ultimo -cne 'Completada' -or $r.Misiones[0].OrdenTemporal -cne 'Reloj local provisional') { throw 'Autoprueba progreso: orden local.' }
    $sm=@($s.Misiones | Where-Object {$_.Id -ceq $id})[0]; $sr=@($s.Misiones | Where-Object {$_.Id -ceq $repeat})[0]
    if ($s.Total -ne 2 -or $sm.Ultimo -cne 'Fallida' -or $sm.Completadas -ne 0 -or $sr.Categoria -cne 'Repetible probable' -or $n.Total -ne 0 -or $n.Misiones.Count -ne 0) { throw 'Autoprueba progreso: aislamiento.' }
    $data['r2'].FechaLog='2026-12-01 10:00:00+00:00'; $r=Build-HistoricalCycle $reg $data
    if ($r.Misiones[0].Ultimo -cne 'Orden no verificable') { throw 'Autoprueba progreso: fechas mixtas.' }
    $data['r2'].FechaLog='2026-12-01 10:00:00'; $data['r2'].Archivo='otro'; $r=Build-HistoricalCycle $reg $data
    if ($r.Misiones[0].Ultimo -cne 'Orden ambiguo') { throw 'Autoprueba progreso: empate entre archivos.' }
    $data['r2'].FechaLog='fecha invalida'; $r=Build-HistoricalCycle $reg $data
    if ($r.Misiones[0].Ultimo -cne 'Orden no verificable' -or $r.Misiones[0].Total -ne 2) { throw 'Autoprueba progreso: fecha invalida.' }
    $reg.ClavesBase=@('r1','s1'); $rejected=$false; try { $null=Build-HistoricalCycle $reg $data } catch {$rejected=$true}
    if (!$rejected) { throw 'Autoprueba progreso: rechazo de perfil ajeno.' }
}

function Read-CycleView([string]$Almacen,[string]$Respaldos,[string]$ExpectedCoreHash) {
    $Almacen = [IO.Path]::GetFullPath($Almacen)
    $root = Split-Path -Path $Almacen -Parent
    $ruta = Join-Path $root 'ciclos-v1.json'
    # Abrir el bloqueo existente sin crear archivos. Los modulos anteriores lo crean.
    $lock = [IO.File]::Open((Join-Path $root 'almacen.lock'),[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    try {
    if ((Get-FileHash -LiteralPath $Almacen -Algorithm SHA256).Hash.ToLowerInvariant() -cne $ExpectedCoreHash) { throw 'Core cambio; reintentar.' }
    $registryHash = (Get-FileHash -LiteralPath $ruta -Algorithm SHA256).Hash.ToLowerInvariant()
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
    $rows = @(foreach ($c in @($regular[0],$old,$next)) {
        $short = if ($c.HuellaPerfil) { ([string]$c.HuellaPerfil).Substring(0,12) } else { '-' }
        [pscustomobject]@{Nombre=$c.Nombre;Modo=$c.Modo;Estado=$c.Estado;Huella=$short;Base=$c.EventosBase;Habilitado=[bool]$c.Habilitado;Inicio=[string]$c.InicioUTC;Fin=[string]$c.FinUTC;Id=$c.CicloID}
    })
    $history=@(foreach ($c in @($regular[0],$old,$next)) { Build-CycleProjection $c $next $filas $actual })
    $stage = if ($next.Habilitado) {'Activo confirmado en registro'} elseif ($old.Estado -ceq 'Archivado provisional') {'Bloqueado: falta confirmar apertura e identidad'} else {'Bloqueado: cierre anterior pendiente'}
    if ((Get-FileHash -LiteralPath $Almacen -Algorithm SHA256).Hash.ToLowerInvariant() -cne $ExpectedCoreHash) { throw 'Core cambio durante la validacion.' }
    if ((Get-FileHash -LiteralPath $ruta -Algorithm SHA256).Hash.ToLowerInvariant() -cne $registryHash) { throw 'Registro cambio durante la validacion.' }
    return [pscustomobject]@{Disponible=$true;HashEvidencia=$ExpectedCoreHash;HashRegistro=$registryHash;Filas=$rows;Conteos=$conteos;Total=$actual.Count;TotalBase=$keys.Count;Activo=[bool]$next.Habilitado;Etapa=$stage;Respaldo=$backup;Hash=$hash;Capturado=[string]$manifest.CapturadoUTC;Historial=$history;FueraDeCiclo=@(Build-UnassignedHistory $filas $actual);Rutas=@($filas)}
    } finally { $lock.Dispose() }
}

function Get-InventoryStatus($entry,[string]$key,$core) {
    if ($entry.Variantes.Count -ne 1) { return 'Conflicto entre observaciones' }
    $row=@($entry.Variantes.Values)[0]
    if ($core.Disponible -and $core.Bloques.ContainsKey($key)) {
        $e=$core.Bloques[$key]
        if ($row.Resultado -cne 'Candidato temporal' -or $e.MisionID -cne $row.Mision -or [int]$e.Tipo -ne [int]$row.Tipo -or $e.Estado -cne $row.Estado -or $e.FechaLog -cne $row.FechaOriginal -or $e.HuellaPerfil -cne $row.HuellaCompleta -or $e.Modo -cne $row.Modo) { return 'Conflicto con Core' }
        return 'Ya en Core'
    }
    if ($row.Resultado -cne 'Candidato temporal') { return 'Pendiente temporal' }
    if (!$core.Disponible) { return 'Candidato; Core no disponible' }
    if (!$core.Perfiles.ContainsKey($row.HuellaCompleta) -or $core.Perfiles[$row.HuellaCompleta] -cne $row.Modo) { return 'Identidad nueva; pendiente' }
    return 'Candidato fuera del Core'
}
function Test-InventoryRules {
    $idx=@{}; $empty=[pscustomobject]@{Disponible=$true;Bloques=@{};Perfiles=@{}}
    $row=[pscustomobject]@{Bloque=4;Mision=('a'*24);Tipo=10;Estado='Aceptada';FechaOriginal='2026-12-06 10:00:00';Modo='Regular';HuellaCompleta=('b'*64);Resultado='Candidato temporal'}
    $doc=[pscustomobject]@{Esquema=2;Tipo='Observacion provisional Agent 2.0 Preview 02';Sesion='log_test1';ArchivoNotificaciones='push-notifications_000.log';Eventos=@($row)}
    Add-ObservationToIndex $doc $idx; Add-ObservationToIndex $doc $idx
    $first=@($idx.Values)[0]
    if ($idx.Count -ne 1 -or $first.Variantes.Count -ne 1) { throw 'Autoprueba: repeticion.' }
    $firstKey=Get-BlockKey $doc.Sesion $doc.ArchivoNotificaciones 4
    $testCore=[pscustomobject]@{Disponible=$true;Bloques=@{};Perfiles=@{}}
    $testCore.Perfiles[$row.HuellaCompleta]=$row.Modo
    $testCore.Bloques[$firstKey]=[pscustomobject]@{MisionID=$row.Mision;Tipo=$row.Tipo;Estado=$row.Estado;FechaLog=$row.FechaOriginal;HuellaPerfil=$row.HuellaCompleta;Modo=$row.Modo}
    if ((Get-InventoryStatus $first $firstKey $testCore) -cne 'Ya en Core') { throw 'Autoprueba: coincidencia Core.' }
    $testCore.Bloques[$firstKey].Tipo=12
    if ((Get-InventoryStatus $first $firstKey $testCore) -cne 'Conflicto con Core') { throw 'Autoprueba: conflicto Core.' }
    $doc.Sesion='log_test2'; Add-ObservationToIndex $doc $idx
    if ($idx.Count -ne 2) { throw 'Autoprueba: sesiones independientes.' }
    $key=Get-BlockKey $doc.Sesion $doc.ArchivoNotificaciones 4
    $row.Modo='PvpSeason'; $row.HuellaCompleta=('c'*64); Add-ObservationToIndex $doc $idx
    if ((Get-InventoryStatus $idx[$key] $key $empty) -cne 'Conflicto entre observaciones') { throw 'Autoprueba: conflicto.' }
}
# UI projection only. No writes or cycle assignments here.
function New-Dashboard($coreIndex,$index) {
    $profiles=@{}; $activity=New-Object 'System.Collections.Generic.List[object]'
    if ($coreIndex.Disponible) {
        foreach ($id in $coreIndex.Perfiles.Keys) {
            $profiles[$id]=[pscustomobject]@{Id=$id;Modo=$coreIndex.Perfiles[$id];Core=0;Bandeja=0;Coinciden=0;Otros=0;Conocido=$true}
        }
        foreach ($ev in $coreIndex.Bloques.Values) { $profiles[$ev.HuellaPerfil].Core++ }
    }
    $unassigned=0; $conflicts=0; $outside=0; $matched=0
    foreach ($key in $index.Keys) {
        $entry=$index[$key]; $classification=Get-InventoryStatus $entry $key $coreIndex
        $row=@($entry.Variantes.Values | Sort-Object Fecha)[0]
        $id=''; $mode='Sin atribuir'; $short='-'
        # A conflict must never be projected to a single profile.
        if ($classification -like 'Conflicto*') { $conflicts++ }
        if ($entry.Variantes.Count -eq 1 -and $classification -notlike 'Conflicto*' -and $row.Resultado -ceq 'Candidato temporal') {
            $id=[string]$row.HuellaCompleta; $mode=[string]$row.Modo; $short=$id.Substring(0,12)
            if (!$profiles.ContainsKey($id)) {
                $profiles[$id]=[pscustomobject]@{Id=$id;Modo=$mode;Core=0;Bandeja=0;Coinciden=0;Otros=0;Conocido=$false}
            }
            $profiles[$id].Bandeja++
            if ($classification -ceq 'Ya en Core') { $profiles[$id].Coinciden++; $matched++ }
            else { $profiles[$id].Otros++ }
            if ($classification -ceq 'Candidato fuera del Core' -or $classification -ceq 'Identidad nueva; pendiente') { $outside++ }
        } else { $unassigned++ }
        $mission=if ($entry.Variantes.Count -eq 1) {[string]$row.Mision} else {'Variantes en conflicto'}
        $eventState=if ($entry.Variantes.Count -eq 1) {[string]$row.Estado} else {'Conflicto'}
        $activity.Add([pscustomobject]@{Id=$id;Fecha=[string]$row.Fecha;Modo=$mode;Huella=$short;Mision=$mission;Evento=$eventState;Clasificacion=$classification;Origen=$key;Variantes=$entry.Variantes.Count})
    }
    return [pscustomobject]@{CoreDisponible=[bool]$coreIndex.Disponible;TotalCore=$coreIndex.Bloques.Count;TotalBandeja=$index.Count;Coinciden=$matched;FueraCore=$outside;SinAtribuir=$unassigned;Conflictos=$conflicts;Perfiles=@($profiles.Values | Sort-Object Modo,Id);Actividad=@($activity.ToArray() | Sort-Object Fecha,Origen -Descending)}
}
function Test-DashboardRules {
    $ci=[pscustomobject]@{Disponible=$true;Bloques=@{};Perfiles=@{}}
    $a='a'*64; $b='b'*64; $ci.Perfiles[$a]='Regular'; $ci.Perfiles[$b]='PvpSeason'
    $k='log_test|push-notifications_000.log|1'; $m='c'*24
    $ci.Bloques[$k]=[pscustomobject]@{HuellaPerfil=$a;Modo='Regular';MisionID=$m;Tipo=10;Estado='Aceptada';FechaLog='2026-12-06 10:00:00'}
    $r=[pscustomobject]@{HuellaCompleta=$a;Modo='Regular';Mision=$m;Tipo=10;Estado='Aceptada';FechaOriginal='2026-12-06 10:00:00';Fecha='2026-12-06 10:00:00';Resultado='Candidato temporal'}
    $idx=@{}; $idx[$k]=[pscustomobject]@{Variantes=@{one=$r}}
    $d=New-Dashboard $ci $idx
    if ($d.Perfiles.Count -ne 2 -or $d.TotalCore -ne 1 -or $d.Coinciden -ne 1 -or $d.Actividad[0].Id -cne $a) { throw 'Autoprueba dashboard: coincidencia.' }
    $idx[$k].Variantes['two']=$r
    $d=New-Dashboard $ci $idx
    if ($d.SinAtribuir -ne 1 -or $d.Conflictos -ne 1 -or $d.Coinciden -ne 0 -or $d.Actividad[0].Id -ne '') { throw 'Autoprueba dashboard: conflicto.' }
    $ci.Disponible=$false; $ci.Bloques=@{}; $ci.Perfiles=@{}; $idx[$k].Variantes.Remove('two')
    $d=New-Dashboard $ci $idx
    if ($d.CoreDisponible -or $d.Perfiles[0].Conocido -or $d.Coinciden -ne 0) { throw 'Autoprueba dashboard: Core no disponible.' }
}
# Import only fresh, unambiguous observations from known profiles. Registry is read-only.
function Get-AutonomousBatch($index,$fresh,$safeSessions,$ci) {
    # Quarantine the entire conflicting source session, not unrelated sessions.
    # No relaxed identity, temporal or freshness criteria for the writer.
    $blocked=@{}; $eligible=@{}; $batchFresh=@{}
    foreach ($key in $index.Keys) {
        $entry=$index[$key]
        if ((Get-InventoryStatus $entry $key $ci) -like 'Conflicto*') { $blocked[[string]$entry.Sesion]=$true }
    }
    foreach ($key in $fresh.Keys) {
        if (!$index.ContainsKey($key)) { throw 'Origen fresco sin observacion.' }
        $entry=$index[$key]; $session=[string]$entry.Sesion
        if (!$safeSessions.ContainsKey($session) -or $blocked.ContainsKey($session)) { continue }
        $eligible[$key]=$entry; $batchFresh[$key]=$true
    }
    return [pscustomobject]@{Indice=$eligible;Frescos=$batchFresh;SesionesConflicto=$blocked.Count;OrigenesExcluidos=($fresh.Count-$batchFresh.Count)}
}
function New-EvidencePlan($doc,$ci,$index,$fresh) {
    $old=Indice $doc
    if ($old.Count -ne $ci.Bloques.Count) { throw 'Core: recuento inconsistente.' }
    foreach ($e in $old.Values) {
        $k=Get-BlockKey $e.Sesion $e.Archivo $e.Orden
        if (!$ci.Bloques.ContainsKey($k) -or (Json $e) -cne (Json $ci.Bloques[$k])) { throw 'Core: contenido inconsistente.' }
    }
    $add=@{}; $pending=0
    foreach ($key in @($index.Keys | Sort-Object)) {
        $entry=$index[$key]; $state=Get-InventoryStatus $entry $key $ci
        if ($state -like 'Conflicto*') { throw 'Conflicto en bandeja: lote bloqueado.' }
        if ($state -ceq 'Ya en Core') { continue }
        if ($state -cne 'Candidato fuera del Core' -or !$fresh.ContainsKey($key)) { $pending++; continue }
        $row=@($entry.Variantes.Values)[0]
        $origin=Get-BlockKey $entry.Sesion $entry.Archivo $row.Bloque
        if ($origin -cne $key) { throw 'Origen candidato inconsistente.' }
        $h=[string]$row.HuellaCompleta; $mode=[string]$row.Modo
        $type=[int]$row.Tipo
        $stateName=switch ($type) { 10 {'Aceptada'} 11 {'Fallida'} 12 {'Completada'} default { throw 'Tipo candidato invalido.' } }
        if ($row.Estado -cne $stateName -or $row.Mision -cnotmatch '^[0-9a-f]{24}$') { throw 'Candidato invalido.' }
        $t=Historical-Time ([string]$row.FechaOriginal)
        $limit=if ($t.Tipo -ceq 'UTC') { [datetime]::UtcNow.Ticks } else { [datetime]::Now.Ticks }
        if ($t.Ticks -gt $limit) { $pending++; continue }
        $newKey='{0}|{1}|{2}|{3}' -f $h,$key,$type,$row.Mision
        if ($old.ContainsKey($newKey)) { throw 'Clave candidata duplicada.' }
        $e=[pscustomobject][ordered]@{ClaveOrigen=$newKey;HuellaPerfil=$h;Modo=$mode;Ciclo='Sin verificar';MisionID=[string]$row.Mision;Tipo=$type;Estado=$stateName;FechaLog=[string]$row.FechaOriginal;Sesion=[string]$entry.Sesion;Archivo=[string]$entry.Archivo;Orden=[int]$row.Bloque}
        if (!$add.ContainsKey($h)) { $add[$h]=New-Object 'System.Collections.Generic.List[object]' }
        $add[$h].Add($e)
    }
    $n=0
    foreach ($p in @($doc.Perfiles)) {
        if ($add.ContainsKey([string]$p.HuellaPerfil)) {
            $extra=$add[[string]$p.HuellaPerfil].ToArray(); $n+=$extra.Count
            $p.Eventos=@($p.Eventos)+@($extra)
        }
    }
    $merged=Indice $doc
    if ($merged.Count -ne ($old.Count+$n)) { throw 'Recuento de incorporacion incorrecto.' }
    foreach ($k in $old.Keys) { if (!$merged.ContainsKey($k) -or (Json $old[$k]) -cne (Json $merged[$k])) { throw 'Evidencia historica alterada.' } }
    return [pscustomobject]@{Doc=$doc;Nuevos=$n;Pendientes=$pending;Total=$merged.Count}
}
function Write-CoreEvidence([string]$folder,[string]$expected,[string]$registryHash,$index,$fresh) {
    $path=Join-Path $folder 'evidencia-v1.json'; $regPath=Join-Path $folder 'ciclos-v1.json'
    $lock=[IO.File]::Open((Join-Path $folder 'almacen.lock'),[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    $tmp=$null
    try {
        $ci=Read-CoreIndex $folder
        if (!$ci.Disponible -or $ci.Hash -cne $expected -or (Get-FileHash -LiteralPath $regPath -Algorithm SHA256).Hash.ToLowerInvariant() -cne $registryHash) { throw 'Core o ciclos cambiaron; reintentar.' }
        $doc=Leer $path
        $plan=New-EvidencePlan $doc $ci $index $fresh
        if ($plan.Nuevos -eq 0) { return [pscustomobject]@{Nuevos=0;Pendientes=$plan.Pendientes;Respaldo='';Hash=$expected} }
        $tmp=Join-Path $folder ('evidencia-v10-'+[guid]::NewGuid().ToString('N')+'.tmp')
        [IO.File]::WriteAllText($tmp,(ConvertTo-Json -InputObject $plan.Doc -Depth 20),(New-Object Text.UTF8Encoding($false)))
        $check=Leer $tmp
        if ((Json $check) -cne (Json $plan.Doc)) { throw 'Serializacion no verificable.' }
        $verified=Indice $check
        if ($verified.Count -ne $plan.Total) { throw 'Recuento serializado incorrecto.' }
        $newHash=(Get-FileHash -LiteralPath $tmp -Algorithm SHA256).Hash.ToLowerInvariant()
        $bak=Join-Path $folder ('evidencia-respaldo-v10-'+[guid]::NewGuid().ToString('N')+'.json')
        if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() -cne $expected -or (Get-FileHash -LiteralPath $regPath -Algorithm SHA256).Hash.ToLowerInvariant() -cne $registryHash) { throw 'Core o ciclos cambiaron antes de escribir.' }
        [IO.File]::Replace($tmp,$path,$bak)
        if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() -cne $newHash -or (Get-FileHash -LiteralPath $bak -Algorithm SHA256).Hash.ToLowerInvariant() -cne $expected -or (Get-FileHash -LiteralPath $regPath -Algorithm SHA256).Hash.ToLowerInvariant() -cne $registryHash) { throw 'Escritura no verificada; revisar respaldo antes de continuar.' }
        return [pscustomobject]@{Nuevos=$plan.Nuevos;Pendientes=$plan.Pendientes;Respaldo=$bak;Hash=$newHash}
    } finally {
        if ($tmp -and (Test-Path -LiteralPath $tmp)) { Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue }
        $lock.Dispose()
    }
}

# Pre-wipe maintenance: only an explicit declaration before the actual reset.
# Existing history must match its verified snapshot; additions must match a fresh log read.
# Stable, local-only contract for future sync. No raw logs, account IDs, credentials or paths.
function New-LocalExport($ci,$view) {
    if (!$ci.Disponible -or !$view.Disponible -or $ci.Hash -cne $view.HashEvidencia -or $ci.Bloques.Count -ne $view.Total) { throw 'Exportacion sin Core y ciclos verificados.' }
    $routes=@{}; $baseIds=@{}
    foreach ($r in @($view.Rutas)) {
        if ($routes.ContainsKey([string]$r.ClaveOrigen)) { throw 'Ruta duplicada.' }
        $routes[[string]$r.ClaveOrigen]=[string]$r.Categoria
    }
    foreach ($c in @($view.Historial)) {
        if ($c.Estado -cnotin @('Base provisional','Archivado provisional')) { continue }
        foreach ($m in @($c.Misiones)) { foreach ($e in @($m.Eventos)) {
            if ($baseIds.ContainsKey([string]$e.ClaveOrigen)) { throw 'Base duplicada en exportacion.' }
            $baseIds[[string]$e.ClaveOrigen]=[string]$c.Id
        } }
    }
    $rows=@(foreach ($e in @($ci.Bloques.Values | Sort-Object ClaveOrigen)) {
        $k=[string]$e.ClaveOrigen
        if (!$routes.ContainsKey($k)) { throw 'Evento sin ruta.' }
        $time='No verificable'
        try { $time=(Historical-Time ([string]$e.FechaLog)).Tipo } catch { }
        $baseId=$null; if ($baseIds.ContainsKey($k)) { $baseId=$baseIds[$k] }
        [pscustomobject][ordered]@{EventoID=(Digest ([Text.Encoding]::UTF8.GetBytes($k)));Perfil=[string]$e.HuellaPerfil;Modo=[string]$e.Modo;MisionID=[string]$e.MisionID;Tipo=[int]$e.Tipo;Evento=[string]$e.Estado;FechaLog=[string]$e.FechaLog;BaseTemporal=$time;CicloVerificado=$null;BaseProvisionalID=$baseId;CategoriaRuta=$routes[$k]}
    })
    if ($rows.Count -ne $ci.Bloques.Count -or $routes.Count -ne $rows.Count -or @($rows.EventoID | Sort-Object -Unique).Count -ne $rows.Count) { throw 'Conteo de exportacion invalido.' }
    $cycles=@(foreach ($c in @($view.Filas)) {
        [pscustomobject][ordered]@{Id=[string]$c.Id;Modo=[string]$c.Modo;Nombre=[string]$c.Nombre;Estado=[string]$c.Estado;EventosBase=[int]$c.Base;Habilitado=[bool]$c.Habilitado}
    })
    return [pscustomobject][ordered]@{Esquema=1;Tipo='Tarkoide evidencia local para sincronizacion futura';CoreSHA256=[string]$ci.Hash;RegistroSHA256=[string]$view.HashRegistro;TotalEventos=$rows.Count;Ciclos=$cycles;Eventos=$rows;Nota='Eventos historicos, no estados actuales. Sin datos de objetivos parciales ni capturas. No se envian datos.'}
}
function Save-LocalExport($doc,[string]$folder,[string]$coreFolder) {
    $ep=Join-Path $coreFolder 'evidencia-v1.json'; $rp=Join-Path $coreFolder 'ciclos-v1.json'
    $lock=[IO.File]::Open((Join-Path $coreFolder 'almacen.lock'),[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    $tmp=$null
    try {
        if ((Get-FileHash -LiteralPath $ep -Algorithm SHA256).Hash.ToLowerInvariant() -cne $doc.CoreSHA256 -or (Get-FileHash -LiteralPath $rp -Algorithm SHA256).Hash.ToLowerInvariant() -cne $doc.RegistroSHA256) { throw 'Core o ciclos cambiaron antes de exportar.' }
        $bytes=(New-Object Text.UTF8Encoding($false)).GetBytes((ConvertTo-Json -InputObject $doc -Depth 12 -Compress))
        $sha=Digest $bytes
        [void][IO.Directory]::CreateDirectory($folder)
        $path=Join-Path $folder ('seguimiento-'+$sha+'.json')
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() -cne $sha) { throw 'Exportacion existente alterada.' }
            return [pscustomobject]@{Ruta=$path;Nuevo=$false;Hash=$sha}
        }
        $tmp=Join-Path $folder ('pendiente-'+[guid]::NewGuid().ToString('N')+'.tmp')
        [IO.File]::WriteAllBytes($tmp,$bytes)
        if ((Get-FileHash -LiteralPath $tmp -Algorithm SHA256).Hash.ToLowerInvariant() -cne $sha) { throw 'Exportacion no verificable.' }
        [IO.File]::Move($tmp,$path)
        return [pscustomobject]@{Ruta=$path;Nuevo=$true;Hash=$sha}
    } finally { if ($tmp -and (Test-Path -LiteralPath $tmp)) { Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue }; $lock.Dispose() }
}

# Copy only the verified, sanitized local export. Drive Desktop handles transport.
# Never create the configured Drive root; if unavailable, retry at next valid reading.
function Publish-Sync14($exportResult,[string]$folder) {
    if (!(Test-Path -LiteralPath $folder -PathType Container)) { throw 'Carpeta Sync no disponible.' }
    $sha=[string]$exportResult.Hash
    if ($sha -cnotmatch '^[0-9a-f]{64}$' -or [IO.Path]::GetFileName($exportResult.Ruta) -cne ('seguimiento-'+$sha+'.json')) { throw 'Origen de exportacion invalido.' }
    $bytes=[IO.File]::ReadAllBytes($exportResult.Ruta)
    if ((Digest $bytes) -cne $sha) { throw 'Exportacion local alterada.' }
    $path=Join-Path $folder ('tarkoide2-seguimiento-'+$sha+'.json')
    if (Test-Path -LiteralPath $path) {
        if (!(Test-Path -LiteralPath $path -PathType Leaf) -or (Digest ([IO.File]::ReadAllBytes($path))) -cne $sha) { throw 'Copia Sync existente alterada.' }
        return $false
    }
    $tmp=Join-Path $folder ('tarkoide2-pendiente-'+[guid]::NewGuid().ToString('N')+'.tmp')
    try {
        [IO.File]::WriteAllBytes($tmp,$bytes)
        if ((Digest ([IO.File]::ReadAllBytes($tmp))) -cne $sha) { throw 'Copia temporal invalida.' }
        [IO.File]::Move($tmp,$path)
        if ((Digest ([IO.File]::ReadAllBytes($path))) -cne $sha) { throw 'Copia final invalida.' }
        return $true
    } finally { if (Test-Path -LiteralPath $tmp -PathType Leaf) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue } }
}

# Sync16: independent public name catalog and receipt, never modifies evidence or cycles.
function Publish-Names16([string]$catalogRoot,[string]$folder) {
    if (!(Test-Path -LiteralPath $folder -PathType Container)) { throw 'Carpeta Sync no disponible.' }
    $available=0
    foreach ($mode in @('regular','pvp-season','pve')) {
        $path=Join-Path $catalogRoot ($mode+'.json')
        if (!(Test-Path -LiteralPath $path -PathType Leaf)) {continue}
        $doc=Leer $path
        if ($doc.Esquema -ne 1 -or $doc.Modo -cne $mode -or $doc.Fuente -cne 'https://json.tarkov.dev') {throw 'Catalogo incompatible.'}
        $stamp=[datetimeoffset]::Parse([string]$doc.CapturadoUTC,[Globalization.CultureInfo]::InvariantCulture)
        $date=$stamp.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ss.fffZ',[Globalization.CultureInfo]::InvariantCulture)
        $tag=$stamp.UtcDateTime.ToString('yyyyMMddTHHmmssfffZ',[Globalization.CultureInfo]::InvariantCulture)
        $seen=@{}
        $rows=@(foreach ($m in @($doc.Misiones | Sort-Object Id)) {
            $id=[string]$m.Id; $name=[string]$m.Nombre
            if ($id -cnotmatch '^[0-9a-f]{24}$' -or $seen.ContainsKey($id)) {throw 'ID de catalogo invalido o duplicado.'}
            $seen[$id]=$true
            if ([string]::IsNullOrWhiteSpace($name) -or $name -like 'Sin nombre:*') {continue}
            if ($name.Length -gt 500 -or $name -match '[\x00-\x1f]') {throw 'Nombre de catalogo invalido.'}
            [pscustomobject][ordered]@{Id=$id;Nombre=$name}
        })
        if ($rows.Count -lt 1 -or $rows.Count -gt 10000) {throw 'Conteo de catalogo invalido.'}
        $payload=[ordered]@{Esquema=1;Modo=$mode;Fuente='https://json.tarkov.dev';CapturadoUTC=$date;Misiones=$rows}
        $bytes=[Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $payload -Depth 5 -Compress)); $hash=Digest $bytes
        $target=Join-Path $folder ('tarkoide2-nombres-'+$mode+'-'+$tag+'-'+$hash+'.json')
        if (Test-Path -LiteralPath $target) {
            if ((Digest ([IO.File]::ReadAllBytes($target))) -cne $hash) {throw 'Catalogo publicado alterado.'}
        } else {
            $temp=Join-Path $folder ('tarkoide2-nombres-'+[guid]::NewGuid().ToString('N')+'.tmp')
            try {
                [IO.File]::WriteAllBytes($temp,$bytes)
                if ((Digest ([IO.File]::ReadAllBytes($temp))) -cne $hash) {throw 'Copia no verificable.'}
                [IO.File]::Move($temp,$target)
            } finally {if (Test-Path -LiteralPath $temp) {Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue}}
        }
        $available++
    }
    return $available
}
function Read-Receipt16($export,$result,[string]$folder) {
    $path=Join-Path $folder ('tarkoide2-recibo-'+$result.Hash+'.json')
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) {return 'Pendiente de recibo para esta exportacion.'}
    try {
        if ((Get-Item -LiteralPath $path).Length -gt 4096) {throw 'Recibo grande.'}
        $r=Leer $path
        if ($r.Esquema -ne 1 -or $r.Tipo -cne 'Tarkoide recibo Sheets' -or $r.SnapshotSHA256 -cne $result.Hash -or $r.CoreSHA256 -cne $export.CoreSHA256 -or $r.RegistroSHA256 -cne $export.RegistroSHA256 -or $r.TotalEventos -ne $export.TotalEventos -or $r.ImportadoUTC -cnotmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$') {throw 'Recibo incompatible.'}
        $null=[datetimeoffset]::Parse([string]$r.ImportadoUTC,[Globalization.CultureInfo]::InvariantCulture)
        return ('Recibo Sheets coincidente | '+$r.TotalEventos+' eventos | UTC '+$r.ImportadoUTC)
    } catch {return 'Recibo invalido; recepcion no confirmada.'}
}
function Test-Sync16 {
    $root=Join-Path ([IO.Path]::GetTempPath()) ('Tarkoide-Sync16-'+[guid]::NewGuid().ToString('N'))
    $cat=Join-Path $root 'cat'; $drive=Join-Path $root 'drive'
    [void][IO.Directory]::CreateDirectory($cat); [void][IO.Directory]::CreateDirectory($drive)
    try {
        $d=[ordered]@{Esquema=1;Modo='regular';Fuente='https://json.tarkov.dev';CapturadoUTC='2026-12-06T12:00:00.000Z';Misiones=@([ordered]@{Id=('a'*24);Nombre='Test mission';Objetivos=@('not exported')})}
        [IO.File]::WriteAllText((Join-Path $cat 'regular.json'),(ConvertTo-Json $d -Depth 6))
        if ((Publish-Names16 $cat $drive) -ne 1 -or (Publish-Names16 $cat $drive) -ne 1) {throw 'Sync16 catalogo.'}
        $files=@(Get-ChildItem -LiteralPath $drive -File); if ($files.Count -ne 1) {throw 'Sync16 duplicado.'}
        $publishedDoc=Leer $files[0].FullName
        if (@($publishedDoc.Misiones[0].PSObject.Properties.Name) -contains 'Objetivos') {throw 'Sync16 datos extra.'}
        $e=[pscustomobject]@{CoreSHA256=('b'*64);RegistroSHA256=('c'*64);TotalEventos=1};$x=[pscustomobject]@{Hash=('d'*64)}
        if ((Read-Receipt16 $e $x $drive) -notlike 'Pendiente*') {throw 'Sync16 ausencia.'}
        $r=[ordered]@{Esquema=1;Tipo='Tarkoide recibo Sheets';SnapshotSHA256=$x.Hash;CoreSHA256=$e.CoreSHA256;RegistroSHA256=$e.RegistroSHA256;TotalEventos=1;ImportadoUTC='2026-12-06T12:00:00.000Z'}
        $rp=Join-Path $drive ('tarkoide2-recibo-'+$x.Hash+'.json');[IO.File]::WriteAllText($rp,(ConvertTo-Json $r))
        if ((Read-Receipt16 $e $x $drive) -notlike 'Recibo Sheets coincidente*') {throw 'Sync16 recibo.'}
        $r.TotalEventos=2;[IO.File]::WriteAllText($rp,(ConvertTo-Json $r))
        if ((Read-Receipt16 $e $x $drive) -notlike 'Recibo invalido*') {throw 'Sync16 recibo falso.'}
    } finally {Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue}
    return 'Autopruebas Sync 16: catalogo minimo, repeticion, recibo ausente, coincidente e invalido correctos (ficticios).'
}

function Test-Sync14 {
    $root=Join-Path ([IO.Path]::GetTempPath()) ('Tarkoide-SyncLab-'+[guid]::NewGuid().ToString('N'))
    $local=Join-Path $root 'local'; $drive=Join-Path $root 'drive'
    [void][IO.Directory]::CreateDirectory($local); [void][IO.Directory]::CreateDirectory($drive)
    try {
        $bytes=[Text.Encoding]::UTF8.GetBytes('{"fixture":true}')
        $sha=Digest $bytes; $p=Join-Path $local ('seguimiento-'+$sha+'.json'); [IO.File]::WriteAllBytes($p,$bytes)
        $r=[pscustomobject]@{Ruta=$p;Hash=$sha}
        if (!(Publish-Sync14 $r $drive)) { throw 'Sync: primera copia.' }
        if (Publish-Sync14 $r $drive) { throw 'Sync: repeticion.' }
        $missing=Join-Path $root 'missing'; $rejected=$false
        try { $null=Publish-Sync14 $r $missing } catch { $rejected=$true }
        if (!$rejected -or (Test-Path -LiteralPath $missing)) { throw 'Sync: carpeta ausente.' }
        $dest=Join-Path $drive ('tarkoide2-seguimiento-'+$sha+'.json'); [IO.File]::WriteAllText($dest,'alterado'); $rejected=$false
        try { $null=Publish-Sync14 $r $drive } catch { $rejected=$true }
        if (!$rejected -or [IO.File]::ReadAllText($dest) -cne 'alterado') { throw 'Sync: no sobrescribir.' }
        [IO.File]::WriteAllText($p,'alterado'); $rejected=$false
        try { $null=Publish-Sync14 $r $drive } catch { $rejected=$true }
        if (!$rejected) { throw 'Sync: origen alterado.' }
    } finally { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
    return 'Autopruebas Sync 14: 5/5 correctas (copias ficticias, sin Google).'
}

function Test-Autonomy13 {
    $h='a'*64; $m='b'*24; $other='c'*64
    $s1='log_2025.02.01_10-00-00_test'; $s2='log_2025.02.02_10-00-00_test'; $f='push-notifications_000.log'
    $ci=[pscustomobject]@{Disponible=$true;Bloques=@{};Perfiles=@{};Hash=('d'*64)}; $ci.Perfiles[$h]='Regular'
    $idx=@{}; $fresh=@{}; $safe=@{}; $safe[$s1]=$true; $safe[$s2]=$true
    $row=[pscustomobject]@{Bloque=1;Mision=$m;Tipo=10;Estado='Aceptada';FechaOriginal='2025-02-01 10:01:00';Fecha='2025-02-01 10:01:00';Modo='Regular';HuellaCompleta=$h;Resultado='Candidato temporal'}
    foreach ($session in @($s1,$s2)) {
        $doc=[pscustomobject]@{Esquema=2;Tipo='Observacion provisional Agent 2.0 Preview 02';Sesion=$session;ArchivoNotificaciones=$f;Eventos=@($row)}
        Add-ObservationToIndex $doc $idx; $fresh[(Get-BlockKey $session $f 1)]=$true
    }
    $k1=Get-BlockKey $s1 $f 1; $k2=Get-BlockKey $s2 $f 1
    if ((Get-ContinuityStart $idx $ci) -cne '2025-02-01') { throw 'Autonomia: inicio por bandeja.' }
    if ((Get-ContinuityStart @{} $ci) -cne '1900-01-01') { throw 'Autonomia: inicio sin datos.' }
    $b=Get-AutonomousBatch $idx $fresh $safe $ci
    if ($b.Indice.Count -ne 2 -or $b.OrigenesExcluidos -ne 0) { throw 'Autonomia: lote limpio.' }
    $idx[$k1].Variantes['conflicto']=$row
    $b=Get-AutonomousBatch $idx $fresh $safe $ci
    if ($b.Indice.Count -ne 1 -or !$b.Indice.ContainsKey($k2) -or $b.SesionesConflicto -ne 1) { throw 'Autonomia: aislar conflicto.' }
    $emptyDoc=[pscustomobject]@{Esquema=1;Tipo='Evidencia historica sin ciclo verificado';Perfiles=@([pscustomobject]@{HuellaPerfil=$h;Modo='Regular';Eventos=@()})}
    $plan=New-EvidencePlan $emptyDoc $ci $b.Indice $b.Frescos
    if ($plan.Nuevos -ne 1 -or $plan.Doc.Perfiles[0].Eventos[0].Sesion -cne $s2 -or $plan.Doc.Perfiles[0].Eventos[0].Ciclo -cne 'Sin verificar') { throw 'Autonomia: incorporacion aislada.' }
    $safe.Remove($s2)
    $b=Get-AutonomousBatch $idx $fresh $safe $ci
    if ($b.Indice.Count -ne 0) { throw 'Autonomia: sesion insegura.' }
    $e=[pscustomobject]@{ClaveOrigen=($h+'|'+$k2+'|10|'+$m);HuellaPerfil=$h;Modo='Regular';Ciclo='Sin verificar';MisionID=$m;Tipo=10;Estado='Aceptada';FechaLog='2025-02-02 10:01:00';Sesion=$s2;Archivo=$f;Orden=1}
    $ci.Bloques[$k2]=$e
    if ((Get-ContinuityStart @{} $ci) -cne '2025-02-02' -or (Get-ContinuityStart $idx $ci) -cne '2025-02-01') { throw 'Autonomia: continuidad por Core.' }
    $routes=@([pscustomobject]@{ClaveOrigen=$e.ClaveOrigen;Modo='Regular';Categoria='Pendiente Regular'})
    $ev=@{}; $ev[$e.ClaveOrigen]=$e
    $u=@(Build-UnassignedHistory $routes $ev)
    if ($u.Count -ne 1 -or $u[0].Total -ne 1 -or $u[0].Estado -cne 'Sin ciclo verificado' -or $e.Ciclo -cne 'Sin verificar') { throw 'Autonomia: historial sin ciclo.' }
    $view=[pscustomobject]@{Disponible=$true;HashEvidencia=$ci.Hash;HashRegistro=('e'*64);Total=1;Rutas=$routes;Historial=@();Filas=@()}
    $x=New-LocalExport $ci $view; $y=New-LocalExport $ci $view
    if ($x.TotalEventos -ne 1 -or $x.Eventos[0].CicloVerificado -ne $null -or $null -ne $x.Eventos[0].BaseProvisionalID -or $x.Eventos[0].EventoID -cnotmatch '^[0-9a-f]{64}$' -or (Json $x) -cne (Json $y)) { throw 'Autonomia: contrato estable.' }
    if ((Json $x) -match 'push-notifications|log_2025|ClaveOrigen') { throw 'Autonomia: origen crudo en exportacion.' }
    $root=Join-Path ([IO.Path]::GetTempPath()) ('Tarkoide-Lab-Autonomia-'+[guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($root)
    try {
        $ep=Join-Path $root 'evidencia-v1.json'; $rp=Join-Path $root 'ciclos-v1.json'; $out=Join-Path $root 'export'
        $tray=Join-Path $root 'observaciones'
        $null=Save-Observation $doc $tray; $null=Save-Observation $doc $tray
        $reloaded=Read-Inventory $tray
        if ($reloaded.Count -ne 1 -or !$reloaded.ContainsKey($k2) -or @(Get-ChildItem -LiteralPath $tray -File).Count -ne 1) { throw 'Autonomia: recuperacion de bandeja y repeticion.' }
        [IO.File]::WriteAllText($ep,'{}'); [IO.File]::WriteAllText($rp,'{}'); [IO.File]::WriteAllText((Join-Path $root 'almacen.lock'),'')
        $x.CoreSHA256=(Get-FileHash -LiteralPath $ep -Algorithm SHA256).Hash.ToLowerInvariant(); $x.RegistroSHA256=(Get-FileHash -LiteralPath $rp -Algorithm SHA256).Hash.ToLowerInvariant()
        $a=Save-LocalExport $x $out $root; $b=Save-LocalExport $x $out $root
        if (!$a.Nuevo -or $b.Nuevo -or $a.Ruta -cne $b.Ruta -or @(Get-ChildItem -LiteralPath $out -File).Count -ne 1) { throw 'Autonomia: exportacion idempotente.' }
        $rejected=$false; [IO.File]::WriteAllText($rp,'{"cambio":true}')
        try { $null=Save-LocalExport $x $out $root } catch { $rejected=$true }
        if (!$rejected) { throw 'Autonomia: exportacion obsoleta.' }
    } finally { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
    return 'Autopruebas autonomia 13: continuidad, aislamiento, historial sin ciclo y exportacion correctas (datos ficticios).'
}
function New-PreWipePlan($reg,$doc,$ci,$index,$fresh) {
    $actual=Indice $doc
    $cycles=@($reg.Ciclos)
    $regular=@($cycles | Where-Object {$_.Modo -ceq 'Regular' -and $_.Nombre -ceq 'Permanente - base historica'})
    $season=@($cycles | Where-Object {$_.Modo -ceq 'PvpSeason' -and $_.Nombre -ceq 'Seasonal - base anterior'})
    $next=@($cycles | Where-Object {$_.Modo -ceq 'PvpSeason' -and $_.Nombre -ceq 'Seasonal - siguiente'})
    if ($cycles.Count -ne 3 -or $regular.Count -ne 1 -or $season.Count -ne 1 -or $next.Count -ne 1) { throw 'Estructura de ciclos no admitida.' }
    $r=$regular[0]; $o=$season[0]; $n=$next[0]
    if ($r.Estado -cne 'Base provisional' -or $o.Estado -cne 'Base provisional' -or $n.Estado -cne 'Pendiente de apertura' -or $r.Habilitado -or $o.Habilitado -or $n.Habilitado -or $r.InicioUTC -or $r.FinUTC -or $o.InicioUTC -or $o.FinUTC -or $n.InicioUTC -or $n.FinUTC -or $n.HuellaPerfil -or $n.EventosBase -ne 0 -or @($n.ClavesBase).Count -ne 0 -or $n.PerfilAnterior -cne $o.HuellaPerfil) { throw 'Solo se admite ampliar bases provisionales antes del wipe.' }
    if ($ci.Perfiles.Count -ne 2 -or !$ci.Perfiles.ContainsKey([string]$r.HuellaPerfil) -or !$ci.Perfiles.ContainsKey([string]$o.HuellaPerfil) -or $ci.Perfiles[[string]$r.HuellaPerfil] -cne 'Regular' -or $ci.Perfiles[[string]$o.HuellaPerfil] -cne 'PvpSeason') { throw 'Identidades distintas de las dos bases; no ampliar.' }
    $keys=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach ($c in @($r,$o)) {
        if (@($c.ClavesBase).Count -ne $c.EventosBase) { throw 'Conteo de base inconsistente.' }
        foreach ($k in @($c.ClavesBase)) {
            if (!$keys.Add([string]$k) -or !$actual.ContainsKey([string]$k) -or $actual[[string]$k].Modo -cne $c.Modo -or $actual[[string]$k].HuellaPerfil -cne $c.HuellaPerfil) { throw 'Base inconsistente.' }
        }
    }
    if ($keys.Count -ne $reg.TotalBase -or $actual.Count -ne $ci.Bloques.Count) { throw 'Total inconsistente.' }
    $addR=New-Object 'System.Collections.Generic.List[string]'; $addS=New-Object 'System.Collections.Generic.List[string]'
    foreach ($key in @($index.Keys)) {
        if ((Get-InventoryStatus $index[$key] $key $ci) -cne 'Ya en Core') { throw 'Bandeja con eventos pendientes o conflictos; no ampliar.' }
    }
    foreach ($e in @($actual.Values | Sort-Object ClaveOrigen)) {
        if ($keys.Contains([string]$e.ClaveOrigen)) { continue }
        $origin=Get-BlockKey $e.Sesion $e.Archivo $e.Orden
        if (!$fresh.ContainsKey($origin) -or !$index.ContainsKey($origin) -or (Get-InventoryStatus $index[$origin] $origin $ci) -cne 'Ya en Core') { throw 'Evento fuera de base sin relectura fresca coincidente.' }
        $t=Historical-Time ([string]$e.FechaLog)
        $limit=if ($t.Tipo -ceq 'UTC') {[datetime]::UtcNow.Ticks}else{[datetime]::Now.Ticks}
        if ($t.Ticks -gt $limit) { throw 'Fecha futura en evidencia adicional.' }
        if ($e.Modo -ceq 'Regular' -and $e.HuellaPerfil -ceq $r.HuellaPerfil) { $addR.Add([string]$e.ClaveOrigen) }
        elseif ($e.Modo -ceq 'PvpSeason' -and $e.HuellaPerfil -ceq $o.HuellaPerfil) { $addS.Add([string]$e.ClaveOrigen) }
        else { throw 'Evento fuera de identidad de base.' }
    }
    $r.ClavesBase=@($r.ClavesBase)+@($addR.ToArray()); $r.EventosBase=@($r.ClavesBase).Count
    $o.ClavesBase=@($o.ClavesBase)+@($addS.ToArray()); $o.EventosBase=@($o.ClavesBase).Count
    $reg.TotalBase=$r.EventosBase+$o.EventosBase
    if ($reg.TotalBase -ne $actual.Count) { throw 'No se cubre toda la evidencia.' }
    return [pscustomobject]@{Registro=$reg;Regular=$r.EventosBase;Seasonal=$o.EventosBase;NuevosRegular=$addR.Count;NuevosSeasonal=$addS.Count;Total=$actual.Count}
}
function Update-PreWipeBase([string]$folder,[string]$backups,$view,$index,$fresh,[bool]$confirm) {
    $path=Join-Path $folder 'evidencia-v1.json'; $rp=Join-Path $folder 'ciclos-v1.json'
    if ((Game-State).Abierto) { throw 'Cerrar Tarkov antes de revisar o ampliar la base.' }
    if (!$view.Disponible -or $view.Etapa -cne 'Bloqueado: cierre anterior pendiente' -or $view.Activo) { throw 'Base cerrada o no verificable.' }
    $lock=[IO.File]::Open((Join-Path $folder 'almacen.lock'),[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    $tmp=$null
    try {
        $ci=Read-CoreIndex $folder
        if (!$ci.Disponible -or $ci.Hash -cne $view.HashEvidencia -or (Get-FileHash -LiteralPath $rp -Algorithm SHA256).Hash.ToLowerInvariant() -cne $view.HashRegistro) { throw 'Core o ciclos cambiaron; reintentar.' }
        $bytes=[IO.File]::ReadAllBytes($path)
        if ((Digest $bytes) -cne $ci.Hash) { throw 'Core cambio al leer bytes.' }
        $doc=Leer $path; $reg=Leer $rp
        $plan=New-PreWipePlan $reg $doc $ci $index $fresh
        $plan | Add-Member -NotePropertyName Aplicado -NotePropertyValue $false
        $plan | Add-Member -NotePropertyName Respaldo -NotePropertyValue ([string]$view.Respaldo)
        $plan | Add-Member -NotePropertyName CopiaRegistro -NotePropertyValue ''
        if (!$confirm -or ($plan.NuevosRegular+$plan.NuevosSeasonal) -eq 0) { return $plan }
        $stamp=[datetimeoffset]::UtcNow
        $name='prewipe-'+$stamp.ToString('yyyyMMdd-HHmmss')+'-'+[guid]::NewGuid().ToString('N')
        $stage=Join-Path $backups ('.incompleto-'+$name); $final=Join-Path $backups $name
        [void][IO.Directory]::CreateDirectory($stage)
        $snap=Join-Path $stage 'evidencia-v1.json'; [IO.File]::WriteAllBytes($snap,$bytes)
        if ((Get-FileHash -LiteralPath $snap -Algorithm SHA256).Hash.ToLowerInvariant() -cne $ci.Hash) { throw 'Copia de evidencia no verificable.' }
        $profiles=@(foreach ($p in @($doc.Perfiles)) { [pscustomobject][ordered]@{Modo=$p.Modo;HuellaPerfil=$p.HuellaPerfil;Eventos=@($p.Eventos).Count;Ciclo='Sin verificar'} })
        $manifest=[pscustomobject][ordered]@{Esquema=1;Tipo='Snapshot de evidencia historica';Etiqueta='Base ampliada pre-wipe declarada';CapturadoUTC=$stamp.ToString('o');SHA256=$ci.Hash;Archivo='evidencia-v1.json';TotalEventos=$plan.Total;Perfiles=$profiles;CiclosConfirmados=$false;Nota='Base provisional anterior al reset declarado; no es una copia del personaje.'}
        $encoding=New-Object Text.UTF8Encoding($false)
        $mp=Join-Path $stage 'manifest.json'; [IO.File]::WriteAllText($mp,(Json $manifest),$encoding)
        if ((Json (Leer $mp)) -cne (Json $manifest)) { throw 'Manifest no verificable.' }
        [IO.Directory]::Move($stage,$final)
        $reg.Respaldo=$name; $reg.SHA256Base=$ci.Hash; $reg.CapturadoUTC=$manifest.CapturadoUTC
        $tmp=Join-Path $folder ('ciclos-prewipe-v11-'+[guid]::NewGuid().ToString('N')+'.tmp')
        [IO.File]::WriteAllText($tmp,(Json $reg),$encoding)
        if ((Json (Leer $tmp)) -cne (Json $reg)) { throw 'Registro nuevo no verificable.' }
        $newHash=(Get-FileHash -LiteralPath $tmp -Algorithm SHA256).Hash.ToLowerInvariant()
        $bak=Join-Path $folder ('ciclos-antes-prewipe-v11-'+[guid]::NewGuid().ToString('N')+'.json')
        if ((Game-State).Abierto -or (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() -cne $ci.Hash -or (Get-FileHash -LiteralPath $rp -Algorithm SHA256).Hash.ToLowerInvariant() -cne $view.HashRegistro) { throw 'Juego, Core o ciclos cambiaron antes de aplicar.' }
        [IO.File]::Replace($tmp,$rp,$bak)
        if ((Get-FileHash -LiteralPath $rp -Algorithm SHA256).Hash.ToLowerInvariant() -cne $newHash -or (Get-FileHash -LiteralPath $bak -Algorithm SHA256).Hash.ToLowerInvariant() -cne $view.HashRegistro -or (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() -cne $ci.Hash) { throw 'Escritura no verificada; revisar respaldos, no repetir automaticamente.' }
        $plan.Aplicado=$true; $plan.Respaldo=$final; $plan.CopiaRegistro=$bak
        return $plan
    } finally { if ($tmp -and (Test-Path -LiteralPath $tmp)) { Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue }; $lock.Dispose() }
}
function Test-PreWipePlan {
    $a='a'*64; $b='b'*64; $m='c'*24
    $e=[pscustomobject][ordered]@{ClaveOrigen=($a+'|log_s|push-notifications_000.log|1|10|'+$m);HuellaPerfil=$a;Modo='Regular';Ciclo='Sin verificar';MisionID=$m;Tipo=10;Estado='Aceptada';FechaLog='2020-01-01 10:00:00';Sesion='log_s';Archivo='push-notifications_000.log';Orden=1}
    $e2=ConvertFrom-Json -InputObject (Json $e); $e2.Orden=2; $e2.ClaveOrigen=$a+'|log_s|push-notifications_000.log|2|10|'+$m
    $sea=ConvertFrom-Json -InputObject (Json $e); $sea.HuellaPerfil=$b; $sea.Modo='PvpSeason'; $sea.Sesion='log_t'; $sea.ClaveOrigen=$b+'|log_t|push-notifications_000.log|1|10|'+$m
    $doc=[pscustomobject]@{Esquema=1;Tipo='Evidencia historica sin ciclo verificado';Perfiles=@([pscustomobject]@{HuellaPerfil=$a;Modo='Regular';Eventos=@($e,$e2)},[pscustomobject]@{HuellaPerfil=$b;Modo='PvpSeason';Eventos=@($sea)})}
    $reg=[pscustomobject]@{TotalBase=2;Ciclos=@(
        [pscustomobject]@{Nombre='Permanente - base historica';Modo='Regular';CicloID='r';Estado='Base provisional';HuellaPerfil=$a;ClavesBase=@($e.ClaveOrigen);EventosBase=1;Habilitado=$false;InicioUTC=$null;FinUTC=$null},
        [pscustomobject]@{Nombre='Seasonal - base anterior';Modo='PvpSeason';CicloID='s';Estado='Base provisional';HuellaPerfil=$b;ClavesBase=@($sea.ClaveOrigen);EventosBase=1;Habilitado=$false;InicioUTC=$null;FinUTC=$null},
        [pscustomobject]@{Nombre='Seasonal - siguiente';Modo='PvpSeason';CicloID='n';Estado='Pendiente de apertura';HuellaPerfil=$null;PerfilAnterior=$b;ClavesBase=@();EventosBase=0;Habilitado=$false;InicioUTC=$null;FinUTC=$null})}
    $ci=[pscustomobject]@{Disponible=$true;Perfiles=@{};Bloques=@{}}; $ci.Perfiles[$a]='Regular'; $ci.Perfiles[$b]='PvpSeason'
    foreach ($event in @($e,$e2,$sea)) { $ci.Bloques[(Get-BlockKey $event.Sesion $event.Archivo $event.Orden)]=$event }
    $row=[pscustomobject]@{Bloque=2;Mision=$m;Tipo=10;Estado='Aceptada';FechaOriginal=$e2.FechaLog;Modo='Regular';HuellaCompleta=$a;Resultado='Candidato temporal'}
    $idx=@{}; Add-ObservationToIndex ([pscustomobject]@{Esquema=2;Tipo='Observacion provisional Agent 2.0 Preview 02';Sesion='log_s';ArchivoNotificaciones='push-notifications_000.log';Eventos=@($row)}) $idx
    $fresh=@{}; $key=Get-BlockKey 'log_s' 'push-notifications_000.log' 2; $fresh[$key]=$true
    $original=Json $reg; $p=New-PreWipePlan $reg $doc $ci $idx $fresh
    if ($p.Total -ne 3 -or $p.Regular -ne 2 -or $p.Seasonal -ne 1 -or $p.NuevosRegular -ne 1 -or $p.NuevosSeasonal -ne 0 -or $reg.Ciclos[2].CicloID -cne 'n' -or $reg.Ciclos[2].Habilitado) { throw 'Autoprueba pre-wipe: ampliacion y aislamiento.' }
    $p=New-PreWipePlan $reg $doc $ci $idx $fresh
    if ($p.NuevosRegular -ne 0 -or $p.NuevosSeasonal -ne 0) { throw 'Autoprueba pre-wipe: idempotencia.' }
    $rejected=$false; try { $null=New-PreWipePlan (ConvertFrom-Json -InputObject $original) $doc $ci $idx @{} } catch {$rejected=$_.Exception.Message -like 'Evento fuera de base*'}
    if (!$rejected) { throw 'Autoprueba pre-wipe: falta de lectura fresca.' }
    $reg=ConvertFrom-Json -InputObject $original; $reg.Ciclos[1].Estado='Archivado provisional'
    $rejected=$false; try { $null=New-PreWipePlan $reg $doc $ci $idx $fresh } catch {$rejected=$_.Exception.Message -like 'Solo se admite*'}
    if (!$rejected) { throw 'Autoprueba pre-wipe: rechazo tras cierre.' }
}

function Test-EvidenceImport {
    $root=Join-Path ([IO.Path]::GetTempPath()) ('Tarkoide-Lab-Import-v10-'+[guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($root)
    $path=Join-Path $root 'evidencia-v1.json'; $reg=Join-Path $root 'ciclos-v1.json'
    $h='a'*64; $m='b'*24
    $old=[pscustomobject][ordered]@{ClaveOrigen=($h+'|log_test|push-notifications_000.log|1|10|'+$m);HuellaPerfil=$h;Modo='Regular';Ciclo='Sin verificar';MisionID=$m;Tipo=10;Estado='Aceptada';FechaLog='2020-01-01 10:00:00';Sesion='log_test';Archivo='push-notifications_000.log';Orden=1}
    $doc=[pscustomobject]@{Esquema=1;Tipo='Evidencia historica sin ciclo verificado';Perfiles=@([pscustomobject]@{HuellaPerfil=$h;Modo='Regular';Eventos=@($old)})}
    try {
        [IO.File]::WriteAllText($path,(Json $doc)); [IO.File]::WriteAllText($reg,'{"ficticio":true}'); [IO.File]::WriteAllText((Join-Path $root 'almacen.lock'),'')
        $rh=(Get-FileHash -LiteralPath $reg -Algorithm SHA256).Hash.ToLowerInvariant(); $ci=Read-CoreIndex $root; $eh=$ci.Hash
        $row=[pscustomobject]@{Bloque=2;Mision=$m;Tipo=12;Estado='Completada';FechaOriginal='2020-01-01 11:00:00';Modo='Regular';HuellaCompleta=$h;Resultado='Candidato temporal'}
        $obs=[pscustomobject]@{Esquema=2;Tipo='Observacion provisional Agent 2.0 Preview 02';Sesion='log_test';ArchivoNotificaciones='push-notifications_000.log';Eventos=@($row)}
        $idx=@{}; Add-ObservationToIndex $obs $idx; $key=Get-BlockKey $obs.Sesion $obs.ArchivoNotificaciones 2; $fresh=@{}; $fresh[$key]=$true
        $r=Write-CoreEvidence $root $eh $rh $idx @{}
        if ($r.Nuevos -ne 0 -or $r.Hash -cne $eh -or $r.Pendientes -ne 1) { throw 'Autoprueba import: sin lectura fresca.' }
        $r=Write-CoreEvidence $root $eh $rh $idx $fresh
        if ($r.Nuevos -ne 1 -or !$r.Respaldo -or (Get-FileHash -LiteralPath $r.Respaldo -Algorithm SHA256).Hash.ToLowerInvariant() -cne $eh) { throw 'Autoprueba import: escritura/respaldo.' }
        $ci=Read-CoreIndex $root; $after=$ci.Hash
        if ($ci.Bloques.Count -ne 2 -or $ci.Bloques[$key].Ciclo -cne 'Sin verificar' -or (Json $ci.Bloques['log_test|push-notifications_000.log|1']) -cne (Json $old)) { throw 'Autoprueba import: preservacion.' }
        $r=Write-CoreEvidence $root $after $rh $idx $fresh
        if ($r.Nuevos -ne 0 -or $r.Hash -cne $after -or $r.Respaldo) { throw 'Autoprueba import: idempotencia.' }
        $row.Bloque=3; $row.HuellaCompleta='c'*64; $idx=@{}; Add-ObservationToIndex $obs $idx; $fresh=@{}; $fresh[(Get-BlockKey $obs.Sesion $obs.ArchivoNotificaciones 3)]=$true
        $r=Write-CoreEvidence $root $after $rh $idx $fresh
        if ($r.Nuevos -ne 0 -or $r.Pendientes -ne 1 -or $r.Hash -cne $after) { throw 'Autoprueba import: identidad nueva.' }
        $row.Mision='d'*24; Add-ObservationToIndex $obs $idx
        $rejected=$false; try { $null=Write-CoreEvidence $root $after $rh $idx $fresh } catch { $rejected=$_.Exception.Message -like 'Conflicto en bandeja*' }
        if (!$rejected) { throw 'Autoprueba import: conflicto no rechazado.' }
        $rejected=$false; try { $null=Write-CoreEvidence $root $eh $rh @{} @{} } catch { $rejected=$_.Exception.Message -like 'Core o ciclos cambiaron*' }
        if (!$rejected -or (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() -cne $after -or (Get-FileHash -LiteralPath $reg -Algorithm SHA256).Hash.ToLowerInvariant() -cne $rh) { throw 'Autoprueba import: hashes y rechazo de lectura obsoleta.' }
    } finally { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
}

# Preview 12: a reset is a boundary between cycles, not a change of account hash.
# All transition construction and routing below is synthetic-only; never called on real evidence.
function New-LabCycle([string]$id,[string]$line,[string]$mode,[string]$finger,[string]$start) {
    if (!$id -or !$line -or $mode -cnotin @('Regular','PvpSeason') -or $finger -cnotmatch '^[0-9a-f]{64}$') { throw 'Ciclo ficticio invalido.' }
    [pscustomobject]@{Id=$id;Linea=$line;Modo=$mode;Huella=$finger;Inicio=(Instante $start);Fin=$null;Motivo='Inicial'}
}
function New-LabReset($cycles,[string]$previous,[string]$newId,[string]$finger,[string]$reason,[string]$closeAt,[string]$openAt,[bool]$declared) {
    $old=@($cycles | Where-Object Id -ceq $previous)
    if (!$declared -or $old.Count -ne 1 -or $null -ne $old[0].Fin -or @($cycles | Where-Object Id -ceq $newId).Count -ne 0) { throw 'Transicion ficticia no autorizada o duplicada.' }
    $source=$old[0]
    if (($source.Modo -ceq 'Regular' -and $reason -cnotin @('Prestigio','Reset declarado')) -or ($source.Modo -ceq 'PvpSeason' -and $reason -cnotin @('Wipe Seasonal','Reset declarado'))) { throw 'Motivo incompatible con modo.' }
    $end=Instante $closeAt
    $new=New-LabCycle $newId $source.Linea $source.Modo $finger $openAt
    if ($end -le $source.Inicio -or $new.Inicio -lt $end) { throw 'Limites ficticios incompatibles.' }
    # Clone the one changed row, preserving history and independent lineages.
    $new.Motivo=$reason
    foreach ($c in @($cycles)) {
        if ($c.Id -ceq $previous) {
            [pscustomobject]@{Id=$c.Id;Linea=$c.Linea;Modo=$c.Modo;Huella=$c.Huella;Inicio=$c.Inicio;Fin=$end;Motivo=$c.Motivo}
        } else { $c }
    }
    $new
}
function Resolve-LabResetEvent($cycles,[string]$mode,[string]$finger,$lo,$hi) {
    if ($null -eq $lo -or $null -eq $hi -or $lo -isnot [datetimeoffset] -or $hi -isnot [datetimeoffset] -or $lo -gt $hi) { return 'Pendiente temporal' }
    # Entire uncertainty window must be inside one cycle; endpoints are deliberately excluded.
    $hits=@($cycles | Where-Object { $_.Modo -ceq $mode -and $_.Huella -ceq $finger -and $lo -gt $_.Inicio -and ($null -eq $_.Fin -or $hi -lt $_.Fin) })
    if ($hits.Count -ne 1) { return 'Pendiente de ciclo' }
    return [string]$hits[0].Id
}
function Get-IdentityBreakCount($markers) {
    $mode=''; $seen=''; $blocked=$false; $n=0
    foreach ($marker in @($markers)) {
        if ($marker.Tipo -ceq 'Modo') { $mode=$marker.Valor; $seen=''; $blocked=$false; continue }
        if ($blocked -or $mode -cnotin @('Regular','PvpSeason')) { continue }
        $id=if ($mode -ceq 'Regular') { $marker.Regular } else { $marker.Seasonal }
        if ($seen -and $seen -cne $id) { $n++; $blocked=$true; continue }
        $seen=$id
    }
    return $n
}
function Get-ResetSignals($coreIndex,$observed,[int]$breaks,[int]$deferred) {
    $known=0; $unknown=0; $rows=New-Object 'System.Collections.Generic.List[object]'
    foreach ($mode in @('Regular','PvpSeason')) {
        $ids=@($observed | Where-Object Modo -ceq $mode | Select-Object -ExpandProperty Huella -Unique | Sort-Object)
        $newCount=0; $knownCount=0
        if ($coreIndex.Disponible) {
            foreach ($id in $ids) {
                if ($coreIndex.Perfiles.ContainsKey($id) -and $coreIndex.Perfiles[$id] -ceq $mode) { $knownCount++ } else { $newCount++ }
            }
            $known+=$knownCount; $unknown+=$newCount
        }
        $rows.Add([pscustomobject]@{Modo=$mode;Identidades=$ids.Count;Conocidas=$knownCount;Nuevas=$newCount;Huellas=@($ids | ForEach-Object { ([string]$_).Substring(0,12) })})
    }
    $state=if (!$coreIndex.Disponible -or $deferred -gt 0 -or $breaks -gt 0) {'Revision incompleta o identidad ambigua'} elseif ($unknown -gt 0) {'Identidad nueva; posible cambio de personaje, no confirma reset'} elseif ($known -eq 0) {'Sin identidad observada'} else {'Sin identidad nueva observada; no descarta reset con misma huella'}
    [pscustomobject]@{Estado=$state;CoreDisponible=[bool]$coreIndex.Disponible;Conocidas=$known;Nuevas=$unknown;Rupturas=$breaks;Aplazadas=$deferred;PorModo=$rows.ToArray()}
}
function Test-Reset12 {
    $a='a'*64; $b='b'*64; $c='c'*64; $d='d'*64; $n=0
    $cycles=@((New-LabCycle 'r0' 'line-r' 'Regular' $a '2020-01-01T00:00:00Z'),(New-LabCycle 's0' 'line-s' 'PvpSeason' $b '2020-01-01T00:00:00Z'))
    $original=Json $cycles
    $cycles2=@(New-LabReset $cycles 's0' 's1' $b 'Wipe Seasonal' '2020-01-02T00:00:00Z' '2020-01-03T00:00:00Z' $true)
    if ((Json $cycles) -cne $original -or $cycles2.Count -ne 3 -or $null -ne $cycles2[0].Fin) { throw 'Reset12: aislamiento.' }; $n++
    $cycles3=@(New-LabReset $cycles2 'r0' 'r1' $c 'Prestigio' '2020-01-04T00:00:00Z' '2020-01-04T00:00:00Z' $true)
    $cycles4=@(New-LabReset $cycles3 'r1' 'r2' $c 'Prestigio' '2020-01-06T00:00:00Z' '2020-01-06T00:00:00Z' $true)
    $cycles4=@(New-LabReset $cycles4 's1' 's2' $d 'Wipe Seasonal' '2020-01-07T00:00:00Z' '2020-01-08T00:00:00Z' $true)
    if ($cycles4.Count -ne 6 -or @($cycles4 | Where-Object {$null -eq $_.Fin}).Count -ne 2) { throw 'Reset12: multiples ciclos.' }; $n++
    $cases=@(
        @('PvpSeason',$b,'2020-01-01T12:00:00Z','2020-01-01T12:01:00Z','s0'),
        @('PvpSeason',$b,'2020-01-03T12:00:00Z','2020-01-03T12:01:00Z','s1'),
        @('PvpSeason',$b,'2020-01-02T12:00:00Z','2020-01-02T12:01:00Z','Pendiente de ciclo'),
        @('PvpSeason',$b,'2020-01-01T23:59:00Z','2020-01-02T00:00:00Z','Pendiente de ciclo'),
        @('Regular',$a,'2020-01-03T12:00:00Z','2020-01-03T12:01:00Z','r0'),
        @('Regular',$c,'2020-01-05T12:00:00Z','2020-01-05T12:01:00Z','r1'),
        @('Regular',$c,'2020-01-07T12:00:00Z','2020-01-07T12:01:00Z','r2'),
        @('Regular',$a,'2020-01-07T12:00:00Z','2020-01-07T12:01:00Z','Pendiente de ciclo'),
        @('Regular',$b,'2020-01-03T12:00:00Z','2020-01-03T12:01:00Z','Pendiente de ciclo'),
        @('PvpSeason',$d,'2020-01-08T12:00:00Z','2020-01-08T12:01:00Z','s2'),
        @('PvpSeason',$b,'2020-01-08T12:00:00Z','2020-01-08T12:01:00Z','Pendiente de ciclo')
    )
    foreach ($case in $cases) {
        $got=Resolve-LabResetEvent $cycles4 $case[0] $case[1] (Instante $case[2]) (Instante $case[3])
        if ($got -cne $case[4]) { throw ('Reset12: ruta '+$case[4]) }; $n++
    }
    if ((Resolve-LabResetEvent $cycles4 'Regular' $a $null $null) -cne 'Pendiente temporal') { throw 'Reset12: falta tiempo.' }; $n++
    $duplicate=@($cycles4)+@((New-LabCycle 'amb' 'other' 'Regular' $c '2020-01-06T00:00:00Z'))
    if ((Resolve-LabResetEvent $duplicate 'Regular' $c (Instante '2020-01-07T12:00:00Z') (Instante '2020-01-07T12:01:00Z')) -cne 'Pendiente de ciclo') { throw 'Reset12: solapamiento.' }; $n++
    foreach ($bad in @(@('r2','new','Prestigio',$false),@('r0','new','Prestigio',$true),@('r2','s2','Prestigio',$true),@('r2','new','Wipe Seasonal',$true))) {
        $rejected=$false; try { $null=New-LabReset $cycles4 $bad[0] $bad[1] $a $bad[2] '2020-01-09T00:00:00Z' '2020-01-10T00:00:00Z' $bad[3] } catch { $rejected=$true }
        if (!$rejected) { throw 'Reset12: rechazo esperado.' }; $n++
    }
    $ci=[pscustomobject]@{Disponible=$true;Perfiles=@{}}; $ci.Perfiles[$a]='Regular'; $ci.Perfiles[$b]='PvpSeason'
    $obs=@([pscustomobject]@{Modo='Regular';Huella=$a},[pscustomobject]@{Modo='PvpSeason';Huella=$b},[pscustomobject]@{Modo='Regular';Huella=$a})
    $r=Get-ResetSignals $ci $obs 0 0
    if ($r.Nuevas -ne 0 -or $r.Conocidas -ne 2 -or $r.Estado -notlike '*no descarta*') { throw 'Reset12: cambio normal de modo.' }; $n++
    $obs+=@([pscustomobject]@{Modo='Regular';Huella=$c}); $r=Get-ResetSignals $ci $obs 0 0
    if ($r.Nuevas -ne 1 -or $r.Estado -notlike '*no confirma reset*') { throw 'Reset12: identidad nueva sin evento.' }; $n++
    $r=Get-ResetSignals $ci $obs 1 0
    if ($r.Rupturas -ne 1 -or $r.Estado -notlike '*ambigua*') { throw 'Reset12: ruptura.' }; $n++
    $r=Get-ResetSignals $ci @() 0 0
    if ($r.Nuevas -ne 0 -or $r.Estado -cne 'Sin identidad observada') { throw 'Reset12: sin observaciones.' }; $n++
    $r=Get-ResetSignals $ci $obs 0 1
    if ($r.Aplazadas -ne 1 -or $r.Estado -notlike '*incompleta*') { throw 'Reset12: sesion aplazada.' }; $n++
    $rejected=$false; try { $null=New-LabReset $cycles4 'r2' 'r3' $a 'Prestigio' '2020-01-10T00:00:00Z' '2020-01-09T00:00:00Z' $true } catch { $rejected=$true }
    if (!$rejected) { throw 'Reset12: apertura anterior al cierre.' }; $n++
    $ci.Disponible=$false; $r=Get-ResetSignals $ci $obs 0 0
    if ($r.CoreDisponible -or $r.Estado -notlike '*incompleta*') { throw 'Reset12: Core no disponible.' }; $n++
    $markers=@([pscustomobject]@{Tipo='Modo';Valor='Regular'},[pscustomobject]@{Tipo='Identidad';Regular=$a},[pscustomobject]@{Tipo='Identidad';Regular=$c},[pscustomobject]@{Tipo='Identidad';Regular=$c},[pscustomobject]@{Tipo='Modo';Valor='PvpSeason'},[pscustomobject]@{Tipo='Identidad';Seasonal=$b})
    if ((Get-IdentityBreakCount $markers) -ne 1) { throw 'Reset12: marcadores.' }; $n++
    return ('Autopruebas resets y prestigio: '+$n+'/'+$n+' correctas (solo datos ficticios).')
}

# Temporal policy from the validated 11b preflight. Derived in memory only.
function Invoke-TemporalPreview([string]$LogRoot,[string]$CoreRoot,[string]$CoreHash,[string]$RegistryHash,[bool]$OnlyTests=$false,[string]$Boundary='') {
    & {
param([string]$Logs,[string]$Core,[string]$ExpectedCoreHash,[string]$ExpectedRegistryHash,[bool]$SoloAutopruebas,[string]$LimiteUTC)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$prefix = '(?m)(?=^\d{4}[-.]\d{2}[-.]\d{2}\s+\d{2}:\d{2}:\d{2})'
$rawPattern = '^(?<base>\d{4}[-.]\d{2}[-.]\d{2}[ \t]+\d{2}:\d{2}:\d{2}(?:[.,]\d+)?)(?<zone>[ \t]*(?:Z|[+-]\d{2}:?\d{2}))?(?=[ \t\r\n|]|$)'
$oldPattern = '^\d{4}[-.]\d{2}[-.]\d{2}\s+\d{2}:\d{2}:\d{2}(?:[.,]\d+)?(?:\s*[+-]\d{2}:\d{2})?'
function Get-RawDate([string]$block) {
    $m = [regex]::Match($block,$rawPattern)
    if (!$m.Success) { return $null }
    [pscustomobject]@{ Texto=$m.Value; Zona=$m.Groups['zone'].Value.Trim() }
}
if ((Get-RawDate '2026.12.06 15:17:07.326Z | test').Zona -cne 'Z' -or
    (Get-RawDate '2026.12.06 15:17:07.326 -03:00 | test').Zona -cne '-03:00' -or
    (Get-RawDate '2026.12.06 15:17:07.326 | test').Zona -cne '') { throw 'Autoprueba de formato fallida.' }
# A candidate timestamp is not proof of the meaning of message.dt.
function Get-DtCandidate($value) {
    $result = [ordered]@{ Formato='No interpretable'; Utc=$null }
    if ($null -eq $value) { $result.Formato='Nulo'; return [pscustomobject]$result }
    if ($value -isnot [string] -and $value -isnot [ValueType]) { $result.Formato='No escalar'; return [pscustomobject]$result }
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $s = [Convert]::ToString($value,$culture)
    $utc = $null
    if ($s -cmatch '^\d{10}$') {
        $result.Formato='Unix segundos (candidato)'
        $utc = ([datetime]'1970-01-01T00:00:00').AddSeconds([double]$s)
    } elseif ($s -cmatch '^\d{13}$') {
        $result.Formato='Unix milisegundos (candidato)'
        $utc = ([datetime]'1970-01-01T00:00:00').AddMilliseconds([double]$s)
    } elseif ($s -cmatch '^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(?:\.\d{1,7})?(?:Z|[+-]\d{2}:\d{2})$') {
        $dto = [DateTimeOffset]::MinValue
        if ([DateTimeOffset]::TryParse($s,$culture,[Globalization.DateTimeStyles]::None,[ref]$dto)) {
            $result.Formato='Fecha con zona explicita'; $utc=$dto.UtcDateTime
        }
    } elseif ($s -match '^\d{4}[-.]\d{2}[-.]\d{2}[T ]\d{2}:\d{2}:\d{2}(?:[.,]\d+)?$') {
        $result.Formato='Fecha sin zona'
    } elseif ($s -match '^\d+$') { $result.Formato='Otro entero' }
    if ($null -ne $utc) {
        if ($utc.Year -lt 2000 -or $utc.Year -ge 2100) { $result.Formato='Fecha fuera de rango' }
        else { $result.Utc=[datetime]::SpecifyKind($utc,[DateTimeKind]::Utc) }
    }
    return [pscustomobject]$result
}
function Get-LogLocal([string]$value) {
    if ($value -notmatch '^(?<d>\d{4}[-.]\d{2}[-.]\d{2})[ \t]+(?<t>\d{2}:\d{2}:\d{2}(?:[.,]\d{1,7})?)$') { return $null }
    $s = $Matches.d.Replace('.','-') + ' ' + $Matches.t.Replace(',','.')
    $date = [datetime]::MinValue
    $formats = [string[]]@('yyyy-MM-dd HH:mm:ss','yyyy-MM-dd HH:mm:ss.FFFFFFF')
    if (![datetime]::TryParseExact($s,$formats,[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::None,[ref]$date)) { return $null }
    return [datetime]::SpecifyKind($date,[DateTimeKind]::Unspecified)
}
function Get-DtComparison($value,[string]$log,[TimeZoneInfo]$zone) {
    $dt = Get-DtCandidate $value
    $local = Get-LogLocal $log
    $row = [ordered]@{ Formato=$dt.Formato; Utc=$null; Local=$local; DiferenciaBrutaSeg=$null; DiferenciaHipotesisSeg=$null; Comparacion='Sin par comparable' }
    if ($null -ne $dt.Utc) { $row.Utc=$dt.Utc }
    if ($null -ne $local -and $null -ne $dt.Utc) {
        # Ticks intentionally compare clock displays without a zone conversion.
        $row.DiferenciaBrutaSeg=[math]::Round(($local.Ticks-$dt.Utc.Ticks)/10000000.0,3)
        if ($zone.IsInvalidTime($local) -or $zone.IsAmbiguousTime($local)) { $row.Comparacion='Hora local invalida o ambigua' }
        else {
            $hyp = [TimeZoneInfo]::ConvertTimeToUtc($local,$zone)
            $diff = [math]::Round(($hyp.Ticks-$dt.Utc.Ticks)/10000000.0,3)
            $row.DiferenciaHipotesisSeg=$diff
            $abs=[math]::Abs($diff)
            if ($abs -le 5) { $row.Comparacion='Diferencia <= 5 s' }
            elseif ($abs -le 60) { $row.Comparacion='Diferencia > 5 s y <= 60 s' }
            elseif ($abs -le 300) { $row.Comparacion='Diferencia > 60 s y <= 300 s' }
            else { $row.Comparacion='Diferencia > 300 s' }
        }
    }
    return [pscustomobject]$row
}
function Test-DtDiagnostic {
    $z = [TimeZoneInfo]::CreateCustomTimeZone('Prueba UTC-3',[TimeSpan]::FromHours(-3),'Prueba','Prueba')
    $a = Get-DtComparison 1796569200 '2026-12-06 12:00:00.123' $z
    # Compare seconds and milliseconds against an independent ISO instant.
    $b = Get-DtComparison '2026-12-06T15:00:00Z' '2026-12-06 12:00:00.123' $z
    $c = Get-DtCandidate '1796569200000'
    $d = Get-DtCandidate '2026-12-06 15:00:00'
    $e = Get-DtCandidate '7200'
    $f = Get-DtComparison '2026-12-06T12:00:00-03:00' '2026.12.06 12:00:00,123' $z
    if ($a.Formato -ne 'Unix segundos (candidato)' -or $null -eq $a.Utc -or
        $c.Formato -ne 'Unix milisegundos (candidato)' -or $c.Utc.Ticks -ne $a.Utc.Ticks -or $a.Utc.Ticks -ne $b.Utc.Ticks -or
        $b.DiferenciaBrutaSeg -ne -10799.877 -or $b.DiferenciaHipotesisSeg -ne 0.123 -or
        $f.DiferenciaHipotesisSeg -ne 0.123 -or $null -ne $d.Utc -or $null -ne $e.Utc) { throw 'Autoprueba dt fallida.' }
}
Test-DtDiagnostic

# The following policy is deliberately provisional. A Unix value does not certify
# when the action happened. Local and notification clocks are not independent proof.
# No Windows timezone, fixed country offset, or now-derived offset in the policy.
function Get-OffsetCandidate($row) {
    if ($null -eq $row.Utc -or $null -eq $row.Local -or $null -eq $row.DiferenciaBrutaSeg) { return $null }
    if ($row.Formato -cne 'Unix segundos (candidato)' -and $row.Formato -cne 'Unix milisegundos (candidato)' -and $row.Formato -cne 'Fecha con zona explicita') { return $null }
    $raw = ($row.Local.Ticks-$row.Utc.Ticks)/10000000.0
    $offset = [int]([math]::Round($raw/900.0,[MidpointRounding]::AwayFromZero)*900)
    if ($offset -lt -43200 -or $offset -gt 50400) { return $null }
    $residual = $raw-$offset
    if ([math]::Abs($residual) -gt 60) { return $null }
    [pscustomobject]@{Offset=$offset;Residual=$residual}
}
function Get-SessionPolicy([object[]]$rows) {
    $pairs = @(foreach ($row in $rows) { $c = Get-OffsetCandidate $row; if ($null -ne $c) { $c } })
    $offsets = @($pairs | Select-Object -ExpandProperty Offset -Unique)
    $tight = @($pairs | Where-Object { [math]::Abs($_.Residual) -le 5 })
    $state = 'Coherente provisional'; $offset = $null
    if ($offsets.Count -gt 1) { $state = 'Offsets incompatibles' }
    elseif ($pairs.Count -ne $rows.Count) { $state = 'Pares incompletos o atipicos' }
    elseif ($tight.Count -lt 3) { $state = 'Menos de 3 anclas' }
    elseif ($offsets.Count -ne 1) { $state = 'Sin offset' }
    else { $offset = [int]$offsets[0] }
    [pscustomobject]@{Estado=$state;Offset=$offset;Anclas=$tight.Count;Pares=$pairs.Count}
}
function Get-ProvisionalWindow($row,$policy,[datetime]$now) {
    $result = [ordered]@{Estado='Pendiente: sesion no corroborada';Utc=$null;Desde=$null;Hasta=$null;Residual=$null}
    if ($policy.Estado -cne 'Coherente provisional') { return [pscustomobject]$result }
    $c = Get-OffsetCandidate $row
    if ($null -eq $c -or $c.Offset -ne $policy.Offset) { $result.Estado='Pendiente: par no corroborado'; return [pscustomobject]$result }
    $result.Residual = [math]::Round($c.Residual,3)
    if ([math]::Abs($c.Residual) -gt 5) { $result.Estado='Pendiente: diferencia > 5 s'; return [pscustomobject]$result }
    $localUtc = [datetime]::SpecifyKind($row.Local.AddSeconds(-$policy.Offset),[DateTimeKind]::Utc)
    if ($row.Utc -gt $now -or $localUtc -gt $now) { $result.Estado='Pendiente: fecha futura'; return [pscustomobject]$result }
    # 60 s is a conservative policy buffer, NOT a proven maximum notification delay.
    $lo = $row.Utc; $hi = $localUtc
    if ($localUtc -lt $row.Utc) { $lo = $localUtc; $hi = $row.Utc }
    $result.Estado = 'UTC candidato corroborado'
    $result.Utc = $row.Utc; $result.Desde=$lo.AddSeconds(-60); $result.Hasta=$hi.AddSeconds(60)
    [pscustomobject]$result
}
function Get-BoundaryClass($window,[datetime]$limit) {
    if ($null -eq $window.Desde -or $null -eq $window.Hasta) { return 'Pendiente temporal' }
    if ($window.Hasta -lt $limit) { return 'Anterior candidato' }
    if ($window.Desde -gt $limit) { return 'Posterior candidato' }
    return 'Pendiente: cerca del limite'
}
function Get-Limit([string]$value) {
    if ($value -cnotmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,7})?Z$') { throw 'LimiteUTC requiere ISO UTC explicito, terminado en Z.' }
    $d=[datetimeoffset]::Parse($value,[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::None)
    return $d.UtcDateTime
}
function New-TestPair([datetime]$utc,[int]$offset,[double]$residual) {
    $local=[datetime]::SpecifyKind($utc.AddSeconds($offset+$residual),[DateTimeKind]::Unspecified)
    [pscustomobject]@{Utc=$utc;Local=$local;Formato='Unix segundos (candidato)';DiferenciaBrutaSeg=($local.Ticks-$utc.Ticks)/10000000.0}
}
function Test-TemporalPolicy {
    $t=Get-Limit '2026-12-06T15:00:00Z'; $now=$t.AddHours(1)
    $tests=0
    foreach ($offset in @(-10800,0,20700,50400)) {
        $r=New-TestPair $t $offset 0.25
        $rows=@($r,(New-TestPair ($t.AddSeconds(20)) $offset -0.5),(New-TestPair ($t.AddSeconds(40)) $offset 1))
        $p=Get-SessionPolicy $rows
        if ($p.Estado -cne 'Coherente provisional' -or $p.Offset -ne $offset) { throw 'Autoprueba offset fallida.' }; $tests++
        $w=Get-ProvisionalWindow $r $p $now
        if ($w.Estado -cne 'UTC candidato corroborado' -or $w.Utc.Ticks -ne $t.Ticks) { throw 'Autoprueba candidato fallida.' }; $tests++
        if ((Get-BoundaryClass $w ($t.AddMinutes(2))) -cne 'Anterior candidato' -or (Get-BoundaryClass $w ($t.AddMinutes(-2))) -cne 'Posterior candidato' -or (Get-BoundaryClass $w $w.Desde) -cne 'Pendiente: cerca del limite' -or (Get-BoundaryClass $w $w.Hasta) -cne 'Pendiente: cerca del limite') { throw 'Autoprueba limites fallida.' }; $tests++
        if ((Get-SessionPolicy @($r)).Estado -cne 'Menos de 3 anclas') { throw 'Autoprueba sesion escasa fallida.' }; $tests++
        $outlier=New-TestPair ($t.AddSeconds(80)) $offset 12
        $p2=Get-SessionPolicy ($rows+@($outlier))
        if ($p2.Estado -cne 'Coherente provisional' -or (Get-ProvisionalWindow $outlier $p2 $now).Estado -cne 'Pendiente: diferencia > 5 s') { throw 'Autoprueba demora fallida.' }; $tests++
        $bad=New-TestPair ($t.AddSeconds(80)) ($offset-900) 0
        if ((Get-SessionPolicy ($rows+@($bad))).Estado -cne 'Offsets incompatibles') { throw 'Autoprueba cambio de reloj fallida.' }; $tests++
        $bad=New-TestPair ($t.AddSeconds(80)) $offset 100
        if ((Get-SessionPolicy ($rows+@($bad))).Estado -cne 'Pares incompletos o atipicos') { throw 'Autoprueba par atipico fallida.' }; $tests++
        if ((Get-ProvisionalWindow $r $p ($t.AddSeconds(-1))).Estado -cne 'Pendiente: fecha futura') { throw 'Autoprueba fecha futura fallida.' }; $tests++
    }
    $rejected=$false; try { $null=Get-Limit '2026-12-06T15:00:00' } catch { $rejected=$true }
    if (!$rejected) { throw 'Autoprueba limite sin zona fallida.' }; $tests++
    return $tests
}
$testCount=Test-TemporalPolicy
if ($SoloAutopruebas) { return $testCount }
$limit=$null
if ($LimiteUTC) { $limit=Get-Limit $LimiteUTC }

# In the Agent this is a read-only diagnostic, also allowed with the game open.
# A changing source file is pending, never used as an anchor.
$evidence = Join-Path $Core 'evidencia-v1.json'
$cycles = Join-Path $Core 'ciclos-v1.json'
$hashE = (Get-FileHash -LiteralPath $evidence -Algorithm SHA256).Hash
$hashC = (Get-FileHash -LiteralPath $cycles -Algorithm SHA256).Hash
if ($hashE.ToLowerInvariant() -cne $ExpectedCoreHash -or $hashC.ToLowerInvariant() -cne $ExpectedRegistryHash) { throw 'Core o ciclos cambiaron antes del diagnostico temporal.' }
$doc = Get-Content -LiteralPath $evidence -Raw | ConvertFrom-Json
$all = @(foreach ($p in @($doc.Perfiles)) { foreach ($e in @($p.Eventos)) { $e } })
$fields = @{}
$dtRows = New-Object 'System.Collections.Generic.List[object]'
$zone = [TimeZoneInfo]::Utc # Only for unused legacy comparison; policy uses raw ticks.
$report = New-Object 'System.Collections.Generic.List[object]'
foreach ($group in @($all | Group-Object -Property Sesion,Archivo)) {
    $first = $group.Group[0]
    $session = [string]$first.Sesion; $file = [string]$first.Archivo
    if ($session -notmatch '^log_[^/\\|:]+$' -or $file -notmatch '^[^/\\|:]*push-notifications[^/\\|:]*\.log$') { throw 'Origen invalido en Core.' }
    $path = Join-Path (Join-Path $Logs $session) $file
    $blocks = $null; $problem = ''
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) { $problem = 'Archivo ausente' }
    else {
        try {
            $before = Get-Item -LiteralPath $path
            $len = $before.Length; $stamp = $before.LastWriteTimeUtc.Ticks
            $body = [string](Get-Content -LiteralPath $path -Raw)
            $after = Get-Item -LiteralPath $path
            if ($len -ne $after.Length -or $stamp -ne $after.LastWriteTimeUtc.Ticks) { $problem = 'Archivo cambio' }
            else { $blocks = [regex]::Split($body,$prefix) }
        } catch { $problem = 'Error de lectura' }
    }
    foreach ($e in @($group.Group)) {
        $status = $problem; $sample = ''
        if (!$status) {
            try {
                $i = [int]$e.Orden - 1
                if ($i -lt 0 -or $i -ge $blocks.Length) { throw 'Bloque ausente' }
                $block = $blocks[$i]
                if ($block -notmatch 'Got notification\s*\|\s*ChatMessageReceived') { throw 'Notificacion distinta' }
                $start = $block.IndexOf('{'); $end = $block.LastIndexOf('}')
                if ($start -lt 0 -or $end -lt $start) { throw 'JSON incompleto' }
                $data = $block.Substring($start,$end-$start+1) | ConvertFrom-Json
                $quest = (([string]$data.message.templateId -split '\s+')[0]).ToLowerInvariant()
                if ($quest -cne [string]$e.MisionID -or [int]$data.message.type -ne [int]$e.Tipo) { throw 'Evento distinto' }
                $raw = Get-RawDate $block
                if ($null -eq $raw) { throw 'Fecha no interpretable' }
                $old = [regex]::Match($block,$oldPattern).Value
                $sample = $raw.Texto
                if ($old -cne [string]$e.FechaLog -and $raw.Texto -cne [string]$e.FechaLog) { $status = 'Fecha Core distinta' }
                elseif (!$raw.Zona) { $status = 'Origen sin zona' }
                elseif ($raw.Zona -cmatch '^(Z|[+-]\d{2}:\d{2})$') { $status = 'Origen con zona explicita' }
                else { $status = 'Origen con offset no estandar' }
                if ($status -eq 'Origen sin zona') {
                    $dtProp = $data.message.PSObject.Properties['dt']
                    $v = $null
                    if ($null -ne $dtProp) { $v = $dtProp.Value }
                    $r = Get-DtComparison $v $raw.Texto $zone
                    if ($null -eq $dtProp) { $r.Formato='Ausente' }
                    $dtRows.Add([pscustomobject]@{ClaveOrigen=[string]$e.ClaveOrigen;Sesion=$session;Modo=[string]$e.Modo;Formato=$r.Formato;Local=$r.Local;Utc=$r.Utc;DiferenciaBrutaSeg=$r.DiferenciaBrutaSeg;DiferenciaHipotesisSeg=$r.DiferenciaHipotesisSeg;Comparacion=$r.Comparacion})
                }
                # Show only names/counts of scalar fields potentially related to time.
                # No contents, account identifiers, tokens or full notification bodies.
                foreach ($node in @(@{Nombre='raiz';Obj=$data},@{Nombre='message';Obj=$data.message})) {
                    foreach ($prop in $node.Obj.PSObject.Properties) {
                        if ($prop.Name -notmatch '(?i)(date|time|stamp|^dt$|^utc$|^epoch$|^created|^updated|^sent)') { continue }
                        if ($null -eq $prop.Value -or ($prop.Value -isnot [string] -and $prop.Value -isnot [ValueType])) { continue }
                        $name = $node.Nombre + '.' + $prop.Name
                        if (!$fields.ContainsKey($name)) { $fields[$name] = 0 }
                        $fields[$name]++
                    }
                }
            } catch { $status = 'Origen no verificable'; $sample = '' }
        }
        $report.Add([pscustomobject]@{ClaveOrigen=[string]$e.ClaveOrigen;Sesion=$session;Modo=[string]$e.Modo;Estado=$status;FechaEjemplo=$sample})
    }
}
if ($hashE -cne (Get-FileHash -LiteralPath $evidence -Algorithm SHA256).Hash -or $hashC -cne (Get-FileHash -LiteralPath $cycles -Algorithm SHA256).Hash) { throw 'Core o ciclos cambiaron durante el diagnostico. Repetir con el Agent detenido.' }
$now=[datetime]::UtcNow
$windows=New-Object 'System.Collections.Generic.List[object]'
$summary=New-Object 'System.Collections.Generic.List[object]'
foreach ($g in @($report | Group-Object Sesion)) {
    $rows=@($dtRows | Where-Object { $_.Sesion -ceq $g.Name })
    $policy=Get-SessionPolicy $rows
    # Unreadable origins or other clock formats must not silently vanish from consensus.
    if ($rows.Count -ne $g.Count) { $policy.Estado='Origen no comparable en sesion'; $policy.Offset=$null }
    $sessionWindows=@(foreach ($r in $rows) {
        $w=Get-ProvisionalWindow $r $policy $now
        $side='Sin limite indicado'
        if ($null -ne $limit) { $side=Get-BoundaryClass $w $limit }
        [pscustomobject]@{ClaveOrigen=$r.ClaveOrigen;Sesion=$g.Name;Modo=$r.Modo;Estado=$w.Estado;UTC=$w.Utc;Desde=$w.Desde;Hasta=$w.Hasta;Residual=$w.Residual;Limite=$side}
    })
    foreach ($w in $sessionWindows) { $windows.Add($w) }
    foreach ($r in @($g.Group | Where-Object Estado -cne 'Origen sin zona')) {
        $windows.Add([pscustomobject]@{ClaveOrigen=$r.ClaveOrigen;Sesion=$g.Name;Modo=$r.Modo;Estado='Pendiente: origen no comparable';UTC=$null;Desde=$null;Hasta=$null;Residual=$null;Limite='Pendiente temporal'})
    }
    $ok=@($sessionWindows | Where-Object Estado -ceq 'UTC candidato corroborado').Count
    $offsetText='-'
    if ($null -ne $policy.Offset) { $offsetText=('{0:+0.00;-0.00;0.00} h' -f ($policy.Offset/3600.0)) }
    $summary.Add([pscustomobject]@{Sesion=$g.Name;Eventos=$g.Count;Anclas=$policy.Anclas;Offset=$offsetText;Candidatos=$ok;Pendientes=$g.Count-$ok;Estado=$policy.Estado})
}
if ($windows.Count -ne $report.Count) { throw 'Conteo temporal no coincide; no se emite resultado.' }
$okTotal=@($windows | Where-Object Estado -ceq 'UTC candidato corroborado').Count
if ($hashE -cne (Get-FileHash -LiteralPath $evidence -Algorithm SHA256).Hash -or $hashC -cne (Get-FileHash -LiteralPath $cycles -Algorithm SHA256).Hash) { throw 'Core o ciclos cambiaron durante el diagnostico temporal.' }
$byMode=@(foreach ($g in @($windows | Group-Object Modo)) {
    $ok=@($g.Group | Where-Object Estado -ceq 'UTC candidato corroborado').Count
    [pscustomobject]@{Modo=$g.Name;Total=$g.Count;Candidatos=$ok;Pendientes=$g.Count-$ok}
})
return [pscustomobject]@{Total=$windows.Count;Candidatos=$okTotal;Pendientes=$windows.Count-$okTotal;PorModo=$byMode;Sesiones=@($summary.ToArray());Eventos=@($windows.ToArray());Autopruebas=$testCount}
    } $LogRoot $CoreRoot $CoreHash $RegistryHash $OnlyTests $Boundary
}
function Test-TemporalIntegration {
    $checks=Invoke-TemporalPreview '' '' '' '' $true
    if ($checks -ne 33) { throw 'Autoprueba temporal: conteo inesperado.' }
    $root=Join-Path ([IO.Path]::GetTempPath()) ('Tarkoide-TemporalTest-'+[guid]::NewGuid().ToString('N'))
    try {
        $null=New-Item -ItemType Directory -Path $root
        $logs=Join-Path $root 'Logs'; $folder=Join-Path $root 'Core'
        $null=New-Item -ItemType Directory -Path $logs,$folder
        $session='log_2026.12.06_12-00-00_test'; $session2='log_2026.12.06_12-10-00_test'
        $file='test push-notifications_000.log'; $id='a'*24
        $null=New-Item -ItemType Directory -Path (Join-Path $logs $session),(Join-Path $logs $session2)
        $utc=[datetimeoffset]::Parse('2026-12-06T15:00:00Z',[Globalization.CultureInfo]::InvariantCulture)
        # Independent from today's clock; synthetic data lie in the past even on older PCs.
        $utc=$utc.AddYears(-10)
        $events=New-Object 'System.Collections.Generic.List[object]'
        foreach ($s in @($session,$session2)) {
            $n=if($s -ceq $session){3}else{1}; $blocks=New-Object 'System.Collections.Generic.List[string]'
            for ($i=0;$i -lt $n;$i++) {
                $t=$utc.AddSeconds(20*$i); $local=$t.ToOffset([TimeSpan]::FromHours(-3)).ToString('yyyy-MM-dd HH:mm:ss.fff',[Globalization.CultureInfo]::InvariantCulture)
                $payload=ConvertTo-Json -InputObject @{message=@{templateId=$id;type=10;dt=$t.ToUnixTimeSeconds()}} -Compress
                $blocks.Add($local+' | Got notification | ChatMessageReceived '+$payload)
                $events.Add([pscustomobject]@{Sesion=$s;Archivo=$file;Orden=$i+2;MisionID=$id;Tipo=10;FechaLog=$local;Modo='Regular';ClaveOrigen=($s+'|'+$i)})
            }
            [IO.File]::WriteAllText((Join-Path (Join-Path $logs $s) $file),($blocks -join "`r`n"))
        }
        $ep=Join-Path $folder 'evidencia-v1.json'; $cp=Join-Path $folder 'ciclos-v1.json'
        [IO.File]::WriteAllText($ep,(ConvertTo-Json -InputObject @{Perfiles=@(@{Eventos=@($events.ToArray())})} -Depth 8 -Compress))
        [IO.File]::WriteAllText($cp,'{}')
        $eh=(Get-FileHash -LiteralPath $ep -Algorithm SHA256).Hash.ToLowerInvariant(); $ch=(Get-FileHash -LiteralPath $cp -Algorithm SHA256).Hash.ToLowerInvariant()
        $boundary=$utc.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'",[Globalization.CultureInfo]::InvariantCulture)
        $r=Invoke-TemporalPreview $logs $folder $eh $ch $false $boundary
        if ($r.Total -ne 4 -or $r.Candidatos -ne 3 -or $r.Pendientes -ne 1 -or @($r.Eventos | Where-Object Limite -ceq 'Pendiente: cerca del limite').Count -ne 3) { throw 'Autoprueba temporal: integracion de origen, sesion corta o limite.' }; $checks++
        if (@($r.Eventos | Select-Object -ExpandProperty ClaveOrigen -Unique).Count -ne 4) { throw 'Autoprueba temporal: claves.' }; $checks++
        Remove-Item -LiteralPath (Join-Path (Join-Path $logs $session) $file)
        $r=Invoke-TemporalPreview $logs $folder $eh $ch
        if ($r.Total -ne 4 -or $r.Candidatos -ne 0 -or $r.Pendientes -ne 4) { throw 'Autoprueba temporal: origen ausente.' }; $checks++
        $rejected=$false; try { $null=Invoke-TemporalPreview $logs $folder ('0'*64) $ch } catch { $rejected=$true }
        if (!$rejected -or (Get-FileHash -LiteralPath $ep -Algorithm SHA256).Hash.ToLowerInvariant() -cne $eh -or (Get-FileHash -LiteralPath $cp -Algorithm SHA256).Hash.ToLowerInvariant() -cne $ch) { throw 'Autoprueba temporal: integridad.' }; $checks++
    } finally { if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force } }
    return ('Autopruebas temporales e integracion: '+$checks+'/'+$checks+' correctas (datos ficticios).')
}

try {
    Test-Rules; Test-InventoryRules; Test-DashboardRules; Test-RotationRules; Test-HistoricalProjection
    if ($SoloPruebas) { Test-EvidenceImport; Test-PreWipePlan; Test-CycleProjection; $temporalTest=Test-TemporalIntegration; $resetTest=Test-Reset12; $autonomyTest=Test-Autonomy13; $syncTest=(Test-Sync14)+"`r`n"+(Test-Sync16); return [pscustomobject]@{Correcto=$true;Detalle='Autoprueba pre-wipe: plan, aislamiento, repeticion y rechazos correctos (datos ficticios). Proyeccion de Seasonal abierto y bloqueo de pendiente correctos. Autoprueba incorporacion: correcta (Core ficticio, respaldo, repeticion y rechazos). Autopruebas: segmentos, inventario, dashboard y rotacion correctas. Proyeccion historica correcta. Sin acceso a datos reales.'+"`r`n"+$temporalTest+"`r`n"+$resetTest+"`r`n"+$autonomyTest+"`r`n"+$syncTest} }
    if ($PreWipeAction -and (Game-State).Abierto) { throw 'Cerrar Tarkov antes de la revision pre-wipe.' }
    $g=Game-State
    $index=Read-Inventory $Destino; $fresh=@{}; $prior=@{}; $safeSessions=@{}; foreach ($key in $index.Keys) { $prior[$key]=$true }
    if (!$Desde) {
        if ($Auditoria) { $Desde='1900-01-01' }
        else { $seed=$null; try { $seed=Read-CoreIndex $CoreFolder } catch { }; $Desde=Get-ContinuityStart $index $seed }
    }
    $from=[datetime]::ParseExact($Desde,'yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture)
    $sessions=@(Get-Sessions $Logs | Where-Object {$_.Fecha -ge $from})
    $lines=New-Object 'System.Collections.Generic.List[string]'
    $ok=0; $deferred=0; $saved=0; $lastSegments=@(); $observedSegments=New-Object 'System.Collections.Generic.List[object]'; $identityBreaks=0
    foreach ($session in $sessions) {
        try {
            $a=@(Get-Snapshot $session.Ruta); Start-Sleep -Milliseconds 750; $b=@(Get-Snapshot $session.Ruta)
            if (!(Same-Snapshot $a $b)) { throw 'Lectura inestable.' }
            $r=Invoke-Analysis $b 10
            # One observation per original push file; legacy single-file documents stay identical.
            $documents=@(foreach ($part in $r.Archivos) {
                [pscustomobject][ordered]@{Esquema=2;Tipo='Observacion provisional Agent 2.0 Preview 02';Sesion=$session.Nombre;ArchivoAplicacion=$r.Aplicaciones;ArchivoNotificaciones=$part.Nombre;BaseTemporal=$r.Zonas;MargenSegundos=10;Segmentos=@($r.Segmentos);Eventos=@($part.Filas)}
            })
            $scratch=@{}; foreach ($doc in $documents) { Add-ObservationToIndex $doc $scratch }
            foreach ($doc in $documents) {
                $result=Save-Observation $doc $Destino
                Add-ObservationToIndex $doc $index
                if ($result -like 'Nueva*') {$saved++}
            }
            foreach ($key in $scratch.Keys) { $fresh[$key]=$true }
            if ([int]$r.Rupturas -eq 0) { $safeSessions[$session.Nombre]=$true }
            $ok++; $lastSegments=@($r.Segmentos)
            foreach ($seg in $lastSegments) { $observedSegments.Add($seg) }; $identityBreaks+=[int]$r.Rupturas
            $lines.Add(('{0} | OK | segmentos {1} | eventos {2} | archivos push {3}' -f $session.Nombre,$r.Segmentos.Count,$r.Filas.Count,$r.Archivos.Count))
        } catch {
            $deferred++; $reason=$_.Exception.Message
            # Only known fixed diagnostics, never raw log contents or identities.
            if ($reason -notmatch '^(Rotacion incompleta|Origen de partes inconsistente|Zonas mezcladas en parte|Parte sin fechas verificables|Partes solapadas|Falta parte inicial)') { $reason=$_.Exception.GetType().Name }
            $lines.Add(('{0} | APLAZADA | {1}' -f $session.Nombre,$reason))
        }
    }
    # PowerShell variable names are case-insensitive. Do not assign an index
    # object to the typed string parameter that holds the Core folder.
    $coreError=$false; $coreDiagnostic=''
    try {
        $coreIndex=Read-CoreIndex $CoreFolder
        if ($coreIndex -is [string] -or $null -eq $coreIndex -or $null -eq $coreIndex.PSObject.Properties['Disponible']) { throw 'Respuesta Core invalida.' }
        if (!$coreIndex.Disponible) {
            $coreError=$true
            $coreDiagnostic='Archivo de evidencia no encontrado o inaccesible: '+(Join-Path $CoreFolder 'evidencia-v1.json')
        }
    } catch {
        $coreError=$true
        $coreDiagnostic='Error de lectura o validacion del Core | Tipo: '+$_.Exception.GetType().Name+' | linea: '+$_.InvocationInfo.ScriptLineNumber
        $coreIndex=[pscustomobject]@{Disponible=$false;Bloques=@{};Perfiles=@{}}
    }
    if ($PreWipeAction) {
        if ($g.Abierto -or (Game-State).Abierto -or $coreError -or $deferred -gt 0 -or $ok -eq 0 -or $ok -ne $sessions.Count) { throw 'Revision pre-wipe incompleta o juego abierto.' }
        $v=Read-CycleView (Join-Path $CoreFolder 'evidencia-v1.json') $BackupFolder $coreIndex.Hash
        $p=Update-PreWipeBase $CoreFolder $BackupFolder $v $index $fresh ($PreWipeAction -ceq 'Confirmar')
        if ($p.Aplicado) {
            $after=Read-CycleView (Join-Path $CoreFolder 'evidencia-v1.json') $BackupFolder $coreIndex.Hash
            if (!$after.Disponible -or $after.TotalBase -ne $p.Total -or $after.Activo -or $after.Etapa -cne 'Bloqueado: cierre anterior pendiente') { throw 'Validacion posterior fallida; revisar copia anterior.' }
        }
        return [pscustomobject]@{Correcto=$true;Plan=$p;Detalle='Revision pre-wipe terminada. Evidencia sin cambios; temporada siguiente bloqueada.'}
    }
    $importNote='Incorporacion deshabilitada; solo observaciones.' ; $importError=$false; $importCount=0
    if ($Importar) {
        if ($coreError -or (!$Autonomia -and $deferred -gt 0) -or $ok -eq 0) {
            $importNote='Incorporacion aplazada: lectura incompleta o Core no disponible.'; $importError=$true
        } else {
            try {
                $cv=Read-CycleView (Join-Path $CoreFolder 'evidencia-v1.json') $BackupFolder $coreIndex.Hash
                if (!$cv.Disponible) { throw 'Registro de ciclos no verificable.' }
                $batch=$null; $writeIndex=$index; $writeFresh=$fresh
                if ($Autonomia) { $batch=Get-AutonomousBatch $index $fresh $safeSessions $coreIndex; $writeIndex=$batch.Indice; $writeFresh=$batch.Frescos }
                $commit=Write-CoreEvidence $CoreFolder $coreIndex.Hash $cv.HashRegistro $writeIndex $writeFresh
                $importCount=$commit.Nuevos
                $importNote=('Incorporacion verificada: {0} nuevos; {1} pendientes. Sin asignar ciclos.' -f $commit.Nuevos,$commit.Pendientes)
                if ($batch) { $importNote+=(' | Aislamiento: {0} sesiones con conflicto; {1} origenes frescos excluidos.' -f $batch.SesionesConflicto,$batch.OrigenesExcluidos) }
                if ($commit.Respaldo) { $importNote+="`r`nRespaldo anterior: "+$commit.Respaldo }
                $coreIndex=Read-CoreIndex $CoreFolder
                if (!$coreIndex.Disponible -or $coreIndex.Hash -cne $commit.Hash) { throw 'Core cambio tras incorporacion.' }
            } catch {
                $importError=$true; $importNote='Incorporacion no confirmada: '+$_.Exception.Message+' | revisar Core y respaldos.'
                try { $coreIndex=Read-CoreIndex $CoreFolder } catch { $coreError=$true; $coreIndex=[pscustomobject]@{Disponible=$false;Bloques=@{};Perfiles=@{}} }
            }
        }
    }
    $counts=@{}; $new=0; $recent=New-Object 'System.Collections.Generic.List[object]'
    foreach ($key in $index.Keys) {
        if (!$prior.ContainsKey($key)) {$new++}
        $entry=$index[$key]; $state=Get-InventoryStatus $entry $key $coreIndex
        $counts[$state]=1+[int]$counts[$state]
        $row=@($entry.Variantes.Values | Sort-Object Fecha)[0]
        $recent.Add([pscustomobject]@{Fecha=$row.Fecha;Texto=('{0} | {1} | {2} | {3} | {4}' -f $row.Fecha,$row.Estado,$row.Mision,$row.Modo,$state)})
    }
    $report=New-Object 'System.Collections.Generic.List[string]'
    $report.Add(('Desde: {0} | Sesiones leidas: {1}/{2} | Aplazadas: {3}' -f $Desde,$ok,$sessions.Count,$deferred))
    $report.Add(('Origenes unicos en bandeja: {0} | Nuevos en esta lectura: {1}' -f $index.Count,$new))
    $report.Add(('Observaciones nuevas guardadas: {0} | Core: {1}' -f $saved,$(if($coreIndex.Disponible){$coreIndex.Bloques.Count}else{'no disponible / sin verificar'})))
    if ($coreError) {$report.Add('Comparacion Core aplazada: '+$coreDiagnostic); $report.Add('No se modifico el Core.')}
    foreach ($name in @($counts.Keys | Sort-Object)) {$report.Add(('{0}: {1}' -f $name,$counts[$name]))}
    $report.Add(''); $report.Add('ULTIMOS EVENTOS DE LA BANDEJA (no son estados de misiones)')
    foreach ($item in @($recent | Sort-Object Fecha -Descending | Select-Object -First 20)) {$report.Add($item.Texto)}
    $report.Add(''); $report.Add('SEGMENTOS DE LA ULTIMA SESION LEIDA')
    foreach ($seg in $lastSegments) { $report.Add(('{0} | {1} | {2} -> {3}' -f $seg.Modo,$seg.Huella.Substring(0,12),$seg.InicioTexto,$seg.FinTexto)) }
    $report.Add(''); $report.Add('SESIONES REVISADAS EN ESTA LECTURA'); foreach ($line in $lines) {$report.Add($line)}
    if (!$sessions.Count) {$report.Add('No hay carpetas de sesion en el rango indicado.')}
    $report.Add(''); $report.Add('Carpeta Logs: '+$Logs); $report.Add($importNote); $report.Add('Sin asignar ciclos. '+$(if($SyncFolder){'Sync mediante carpeta Drive; recibo de importacion en diagnostico.'}else{'Sin enviar datos.'}))
    $g2=Game-State
    $state=if ($g2.Abierto) {'Tarkov abierto; revision multiperfil'} else {'Tarkov cerrado; revision de sesiones'}
    $attention=($importError -or $sessions.Count -eq 0 -or $deferred -gt 0 -or $coreError -or [int]$counts['Candidato fuera del Core'] -gt 0 -or [int]$counts['Conflicto entre observaciones'] -gt 0 -or [int]$counts['Conflicto con Core'] -gt 0 -or [int]$counts['Pendiente temporal'] -gt 0 -or [int]$counts['Identidad nueva; pendiente'] -gt 0)
    if ($attention) {$state+=' (con pendientes)'}
    $dashboard=New-Dashboard $coreIndex $index
    $cycleView=[pscustomobject]@{Disponible=$false;Error='Core no disponible; ciclos no verificables.'}
    if ($coreIndex.Disponible) {
        try { $cycleView=Read-CycleView (Join-Path $CoreFolder 'evidencia-v1.json') $BackupFolder $coreIndex.Hash }
        catch { $cycleView=[pscustomobject]@{Disponible=$false;Error=('Validacion de ciclos aplazada: '+$_.Exception.Message)} }
    }
    if (!$cycleView.Disponible) { $attention=$true; $state+=' | ciclos sin verificar' }
    if ($Autonomia) {
        try {
            $export=New-LocalExport $coreIndex $cycleView
            $exportResult=Save-LocalExport $export (Join-Path (Split-Path -Parent $Destino) 'Exportacion') $CoreFolder
            $report.Add('EXPORTACION LOCAL V1: '+$export.TotalEventos+' eventos | '+$(if($exportResult.Nuevo){'nueva copia'}else{'sin cambios'}))
            $report.Add('Archivo: '+$exportResult.Ruta)
            if ($SyncFolder) {
                try {
                    $published=Publish-Sync14 $exportResult $SyncFolder
                    $report.Add('SYNC 2.0: '+$(if($published){'copia nueva en carpeta Drive'}else{'copia ya presente'})+' | '+$export.TotalEventos+' eventos')
                    $report.Add('RECIBO 16: '+(Read-Receipt16 $export $exportResult $SyncFolder))
                    try { $ncat=Publish-Names16 (Join-Path $env:LOCALAPPDATA 'TarkoideCatalogPreview') $SyncFolder; $report.Add('NOMBRES 16: '+$ncat+' catalogos disponibles en carpeta Drive; recepcion de nombres por separado.') }
                    catch { $report.Add('NOMBRES 16: copia pendiente; evidencia y recibo independientes.') }
                } catch { $report.Add('SYNC 2.0 pendiente: carpeta o copia no verificable; se reintentara. Core local conservado.'); $attention=$true; $state+=' | sync pendiente' }
            }
        } catch { $report.Add('Exportacion aplazada: Core/registro o archivo no verificable. No se enviaron datos.'); $attention=$true; $state+=' | exportacion pendiente' }
    }
    if ($Auditoria) { $report.Add('AUDITORIA AISLADA: bandeja separada; no se importa ni exporta.') }
    $report.Add('Rango de continuidad: '+$Desde+' (sesiones disponibles; no garantiza logs eliminados).')
    $temporalLines=New-Object 'System.Collections.Generic.List[string]'
    $temporalLines.Add('TIEMPO | Diagnostico provisional (sin asignar ciclos)')
    if ($cycleView.Disponible -and $coreIndex.Disponible) {
        try {
            $tv=Invoke-TemporalPreview $Logs $CoreFolder $coreIndex.Hash $cycleView.HashRegistro
            if ($tv.Total -ne $cycleView.Total) { throw 'Conteos incompatibles.' }
            $temporalLines.Add(('Core revisado: {0} | UTC candidatos corroborados: {1} | Pendientes: {2}' -f $tv.Total,$tv.Candidatos,$tv.Pendientes))
            foreach ($m in $tv.PorModo) { $temporalLines.Add(('{0}: {1} total | {2} candidatos | {3} pendientes' -f $m.Modo,$m.Total,$m.Candidatos,$m.Pendientes)) }
            foreach ($g in @($tv.Eventos | Where-Object Estado -cne 'UTC candidato corroborado' | Group-Object Estado)) { $temporalLines.Add(('{0}: {1}' -f $g.Name,$g.Count)) }
        } catch { $temporalLines.Add('Diagnostico aplazado: origen o Core no verificable; se reintentara en la siguiente lectura.') }
    } else { $temporalLines.Add('Diagnostico no disponible: Core o ciclos sin verificar.') }
    $temporalLines.Add('3 anclas por sesion; residual <=5 s; margen de prueba 60 s. Sin certificar semantica ni demora maxima.')
    $temporalLines.Add('Las dudas temporales no impiden registrar evidencia. No se normalizan fechas ni se abren ciclos.')
    $temporalLines.Add('')
    $reset=Get-ResetSignals $coreIndex ($observedSegments.ToArray()) $identityBreaks $deferred
    $resetLines=New-Object 'System.Collections.Generic.List[string]'
    $resetLines.Add('RESETS | Diagnostico de identidades (sin modificar ciclos)')
    $resetLines.Add($reset.Estado)
    foreach ($row in $reset.PorModo) {
        $comparison=if ($reset.CoreDisponible) { ' | conocidas: '+$row.Conocidas+' | nuevas: '+$row.Nuevas } else { ' | comparacion no disponible' }
        $resetLines.Add(($row.Modo+': identidades observadas: '+$row.Identidades+$comparison))
        if ($row.Identidades -gt 0) { $resetLines.Add(('  Huellas observadas: '+($row.Huellas -join ', '))) }
    }
    $resetLines.Add(('Rupturas ambiguas: {0} | Sesiones aplazadas: {1}' -f $reset.Rupturas,$reset.Aplazadas))
    $resetLines.Add('Wipe o prestigio con misma huella requiere evidencia adicional. No se abre ni se archiva por inferencia.')
    $resetLines.Add('Modelo de multiples ciclos: solo autopruebas ficticias; registro real conserva formato anterior.')
    $resetLines.Add('')
    $reportText=($resetLines.ToArray() -join "`r`n")+"`r`n"+($temporalLines.ToArray() -join "`r`n")+"`r`n"+($report -join "`r`n")
    return [pscustomobject]@{Estado=$state;Correcto=(!$attention);Leido=($ok -gt 0);Detalle=$reportText;Panel=$dashboard;Ciclos=$cycleView;SesionesOK=$ok;SesionesTotal=$sessions.Count;Aplazadas=$deferred;Nuevos=$new;Importados=$importCount;Importacion=$importNote;Resets=$reset}
} catch {
    if ($PreWipeAction) { return [pscustomobject]@{Correcto=$false;Detalle=('Pre-wipe no confirmado: '+$_.Exception.Message+' | linea '+$_.InvocationInfo.ScriptLineNumber)} }
    return [pscustomobject]@{Estado='Lectura aplazada; revisar configuracion o bandeja';Correcto=$false;Leido=$false;Detalle=('No se confirma la lectura. Tipo: '+$_.Exception.GetType().Name+' | linea: '+$_.InvocationInfo.ScriptLineNumber+'. Revisar Core y respaldos si se habilito incorporacion.')}
}
}

# Public reference data only; never receives paths to game logs or player data.
$catalogWorker = {
param([string]$Action,[string]$Mode,[string]$Folder)
$ErrorActionPreference='Stop'
function Collection($doc,[string]$key) {
    foreach ($candidate in @($doc.data.$key,$doc.$key,$doc.data,$doc)) {
        if ($null -eq $candidate) { continue }
        $rows=if($candidate -is [array]) { @($candidate) } else { @($candidate.PSObject.Properties | ForEach-Object {$_.Value}) }
        $rows=@($rows)
        if ($rows.Count -gt 0 -and @($rows | Where-Object { $null -eq $_ -or $_.id -isnot [string] -or [string]::IsNullOrWhiteSpace($_.id) }).Count -eq 0) { return $rows }
    }
    throw ('Coleccion no reconocida: '+$key)
}
function Dictionary($doc) {
    foreach ($candidate in @($doc.data,$doc.translations,$doc.data.translations,$doc)) {
        if ($null -eq $candidate -or $candidate -is [array]) { continue }
        $result=@{}
        foreach ($prop in $candidate.PSObject.Properties) { if ($prop.Value -is [string]) { $result[$prop.Name]=$prop.Value } }
        if ($result.Count -gt 0) { return $result }
    }
    throw 'Diccionario de traducciones no reconocido.'
}
function Text-Name($raw,[string]$id,$dict,[string]$fallback) {
    $key=[string]$raw
    if ($key -and $dict.ContainsKey($key) -and $dict[$key]) { return [string]$dict[$key] }
    foreach ($k in @(($id+' name'),$id)) { if ($dict.ContainsKey($k) -and $dict[$k]) { return [string]$dict[$k] } }
    if ($key -and $key -notmatch '^[a-f0-9]{24}(\s.*)?$' -and $key -ne $id) { return $key }
    if ($fallback) { return $fallback }
    return ('Sin nombre: '+$id)
}
function Ref-Id($v) { if ($v -is [string]) { return $v }; if ($v -and $v.id) { return [string]$v.id }; return '' }
function Build-Catalog($taskDoc,$taskLang,$traderDoc,$traderLang,$mapDoc,$mapLang,[string]$mode) {
    $td=Dictionary $taskLang; $trd=Dictionary $traderLang; $md=Dictionary $mapLang
    $traders=@{}; $maps=@{}; $seen=@{}; $rows=New-Object 'System.Collections.Generic.List[object]'
    foreach ($t in @(Collection $traderDoc 'traders')) { $traders[$t.id]=Text-Name $t.name $t.id $trd ([string]$t.normalizedName) }
    foreach ($m in @(Collection $mapDoc 'maps')) { $maps[$m.id]=Text-Name $m.name $m.id $md ([string]$m.normalizedName) }
    $total=0; $missing=0
    foreach ($t in @(Collection $taskDoc 'tasks')) {
        if ($t.id -notmatch '^[a-f0-9]{24}$' -or $seen.ContainsKey($t.id) -or $t.objectives -isnot [array]) { throw ('Mision duplicada o sin lista de objetivos: '+$t.id) }
        $seen[$t.id]=$true
        $tr=Ref-Id $t.trader; $map=Ref-Id $t.map
        $trName=if(!$tr){'Sin comerciante identificado'}elseif($traders.ContainsKey($tr)){$traders[$tr]}else{$tr}
        $mapName=if(!$map){'Sin mapa unico'}elseif($maps.ContainsKey($map)){$maps[$map]}else{$map}
        $name=Text-Name $t.name $t.id $td ([string]$t.normalizedName)
        $objs=New-Object 'System.Collections.Generic.List[object]'; $objSeen=@{}
        foreach ($o in $t.objectives) {
            if (!$o.id -or $objSeen.ContainsKey([string]$o.id)) { throw ('Objetivo sin ID o duplicado: '+$t.id) }; $objSeen[[string]$o.id]=$true
            $description=Text-Name $o.description ([string]$o.id) $td ''
            if ($description -like 'Sin nombre:*') { $missing++ }
            $locations=@(foreach ($ref in @($o.maps)+@($o.zones | ForEach-Object {$_.map})+@($o.possibleLocations | ForEach-Object {$_.map})) {
                $mid=Ref-Id $ref; if ($mid) { if($maps.ContainsKey($mid)){$maps[$mid]}else{$mid} }
            }) | Sort-Object -Unique
            $objs.Add([pscustomobject]@{Id=[string]$o.id;Descripcion=$description;Tipo=[string]$o.type;Cantidad=$o.count;Opcional=$o.optional;FIR=$o.foundInRaid;Mapas=@($locations)})
            $total++
        }
        $rows.Add([pscustomobject]@{Id=[string]$t.id;Nombre=$name;Comerciante=[string]$trName;Mapa=[string]$mapName;Objetivos=@($objs.ToArray());Nivel=$t.minPlayerLevel})
    }
    if ($rows.Count -lt 1 -or $total -lt 1) { throw 'Catalogo vacio o sin objetivos.' }
    return [pscustomobject]@{Esquema=1;Modo=$mode;Fuente='https://json.tarkov.dev';CapturadoUTC=[datetime]::UtcNow.ToString('o');Misiones=@($rows.ToArray());Objetivos=$total;DescripcionesPendientes=$missing}
}
function Assert-Catalog15($doc,[string]$mode) {
    if (!$doc -or $doc.Esquema -ne 1 -or $doc.Modo -cne $mode -or $doc.Fuente -cne 'https://json.tarkov.dev' -or @($doc.Misiones).Count -lt 1) { throw 'Cache incompatible.' }
    $seen=@{}; $total=0
    foreach($m in @($doc.Misiones)) {
        if (!$m -or $m.Id -cnotmatch '^[a-f0-9]{24}$' -or $seen.ContainsKey([string]$m.Id) -or [string]::IsNullOrWhiteSpace([string]$m.Nombre) -or $m.Objetivos -isnot [array]) { throw 'Cache: mision invalida o duplicada.' }
        $seen[[string]$m.Id]=$true; $total+=@($m.Objetivos).Count
    }
    if ($total -lt 1 -or $total -ne $doc.Objetivos) { throw 'Cache: total de objetivos incompatible.' }
    $date=[datetimeoffset]::MinValue
    if (![datetimeoffset]::TryParse([string]$doc.CapturadoUTC,[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::None,[ref]$date)) { throw 'Cache: fecha invalida.' }
}
function Save-CatalogVersion15($doc,[string]$folder) {
    Assert-Catalog15 $doc ([string]$doc.Modo)
    # Content identity excludes download time. Keep each distinct normalized catalog once.
    $body=ConvertTo-Json -InputObject ([ordered]@{Esquema=$doc.Esquema;Modo=$doc.Modo;Fuente=$doc.Fuente;Misiones=@($doc.Misiones | Sort-Object Id);Objetivos=$doc.Objetivos;DescripcionesPendientes=$doc.DescripcionesPendientes}) -Depth 12 -Compress
    $sha=[Security.Cryptography.SHA256]::Create()
    try { $hash=([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($body)))).Replace('-','').ToLowerInvariant() } finally {$sha.Dispose()}
    $versions=Join-Path (Join-Path $folder 'Versiones') $doc.Modo
    [void][IO.Directory]::CreateDirectory($versions)
    $target=Join-Path $versions ($hash+'.json')
    if ([IO.File]::Exists($target)) { return }
    $temp=Join-Path $versions ([guid]::NewGuid().ToString('N')+'.tmp')
    try {
        [IO.File]::WriteAllText($temp,(ConvertTo-Json -InputObject $doc -Depth 12 -Compress),(New-Object Text.UTF8Encoding($false)))
        [IO.File]::Move($temp,$target)
    } finally { if ([IO.File]::Exists($temp)) {[IO.File]::Delete($temp)} }
}
if ($Action -eq 'Test') {
    $a='a'*24; $b='b'*24; $c='c'*24; $d='d'*24
    $t=[pscustomobject]@{id=$a;name=$a+' name';trader=$b;map=$c;objectives=@([pscustomobject]@{id=$d;description=$d+' description';count=0;foundInRaid=$false;optional=$false;maps=@($c)})}
    $tr=[pscustomobject]@{id=$b;name=$b+' name'}; $m=[pscustomobject]@{id=$c;name=$c+' name'}
    $lang=@{}; $lang[$a+' name']='Mission A'; $lang[$d+' description']='Objective A'; $tl=@{}; $tl[$b+' name']='Trader B'; $ml=@{}; $ml[$c+' name']='Map C'
    $r=Build-Catalog ([pscustomobject]@{data=[pscustomobject]@{tasks=@($t)}}) ([pscustomobject]@{data=[pscustomobject]$lang}) ([pscustomobject]@{data=[pscustomobject]@{traders=@($tr)}}) ([pscustomobject]@{data=[pscustomobject]$tl}) ([pscustomobject]@{data=[pscustomobject]@{maps=@($m)}}) ([pscustomobject]@{data=[pscustomobject]$ml}) 'regular'
    if ($r.Misiones.Count -ne 1 -or $r.Objetivos -ne 1 -or $r.Misiones[0].Nombre -ne 'Mission A' -or $r.Misiones[0].Comerciante -ne 'Trader B' -or $r.Misiones[0].Mapa -ne 'Map C' -or $r.Misiones[0].Objetivos[0].Descripcion -ne 'Objective A' -or $r.Misiones[0].Objetivos[0].Mapas[0] -ne 'Map C' -or $r.Misiones[0].Objetivos[0].Cantidad -ne 0 -or $r.Misiones[0].Objetivos[0].FIR -ne $false) { throw 'Autoprueba catalogo fallida.' }
    $dir=Join-Path ([IO.Path]::GetTempPath()) ('TarkoideCatalogTest-'+[guid]::NewGuid().ToString('N'))
    try {
        Save-CatalogVersion15 $r $dir
        $r.CapturadoUTC=[datetime]::UtcNow.AddMinutes(-1).ToString('o'); Save-CatalogVersion15 $r $dir
        $versions=Join-Path (Join-Path $dir 'Versiones') 'regular'
        if (@(Get-ChildItem -LiteralPath $versions -Filter '*.json' -File).Count -ne 1) {throw 'Catalogo: version duplicada.'}
        $r.Misiones[0].Nombre='Changed'; Save-CatalogVersion15 $r $dir
        if (@(Get-ChildItem -LiteralPath $versions -Filter '*.json' -File).Count -ne 2) {throw 'Catalogo: cambio no archivado.'}
        $r.Misiones=@($r.Misiones[0],$r.Misiones[0]); $bad=$false; try {Assert-Catalog15 $r 'regular'} catch {$bad=$true}
        if (!$bad) {throw 'Catalogo: duplicado no rechazado.'}
    } finally {if(Test-Path -LiteralPath $dir){Remove-Item -LiteralPath $dir -Recurse -Force}}
    return 'Autopruebas catalogo: construccion, versiones sin duplicados y rechazo correctos (datos ficticios).' 
}
if ($Mode -cnotin @('regular','pvp-season','pve')) { throw 'Modo de catalogo invalido.' }
$path=Join-Path $Folder ($Mode+'.json')
if ($Action -eq 'Load') {
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) { return }
    $r=ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($path,[Text.Encoding]::UTF8))
    Assert-Catalog15 $r $Mode
    return $r
}
if ($Action -ne 'Fetch') { throw 'Accion no admitida.' }
[Net.ServicePointManager]::SecurityProtocol=[Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$data=@{}
foreach ($ep in @('tasks','tasks_en','traders','traders_en','maps','maps_en')) {
    try { $data[$ep]=Invoke-RestMethod -Uri ('https://json.tarkov.dev/'+$Mode+'/'+$ep) -Method Get -TimeoutSec 25 -ErrorAction Stop }
    catch { throw ('No se pudo descargar '+$Mode+'/'+$ep+': '+$_.Exception.Message) }
}
$r=Build-Catalog $data.tasks $data.tasks_en $data.traders $data.traders_en $data.maps $data.maps_en $Mode
Assert-Catalog15 $r $Mode
[void][IO.Directory]::CreateDirectory($Folder)
# Archive the previous valid cache before replacing it; never delete historic versions.
if ([IO.File]::Exists($path)) {
    $previous=$null
    try { $previous=ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($path,[Text.Encoding]::UTF8)); Assert-Catalog15 $previous $Mode } catch {$previous=$null}
    if ($previous) { Save-CatalogVersion15 $previous $Folder }
}
Save-CatalogVersion15 $r $Folder
$tmp=Join-Path $Folder ([guid]::NewGuid().ToString('N')+'.tmp')
try {
    [IO.File]::WriteAllText($tmp,(ConvertTo-Json -InputObject $r -Depth 12 -Compress),(New-Object Text.UTF8Encoding($false)))
    if ([IO.File]::Exists($path)) { [IO.File]::Replace($tmp,$path,($path+'.bak')) } else { [IO.File]::Move($tmp,$path) }
} finally { if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) } }
return $r
}

# Catalog lookup is display-only. Foreign-mode names never become mission definitions.
function Resolve-CatalogName15($catalogs,[string]$mode,[string]$id) {
    if ($mode -cnotin @('regular','pvp-season','pve') -or $id -cnotmatch '^[a-f0-9]{24}$') {return 'Sin atribuir / ID no verificable'}
    if ($catalogs.ContainsKey($mode)) {
        $matches=@($catalogs[$mode].Misiones | Where-Object {$_.Id -ceq $id})
        if ($matches.Count -eq 1 -and $matches[0].Nombre -notlike 'Sin nombre:*') {return [string]$matches[0].Nombre}
        if ($matches.Count -gt 1) {return 'ID ambiguo: '+$id}
    }
    $names=@(); $sources=@()
    foreach($other in @('regular','pvp-season','pve')) {
        if ($other -ceq $mode -or !$catalogs.ContainsKey($other)) {continue}
        $hits=@($catalogs[$other].Misiones | Where-Object {$_.Id -ceq $id})
        if ($hits.Count -gt 1) {return 'ID ambiguo: '+$id}
        if ($hits.Count -eq 1 -and $hits[0].Nombre -notlike 'Sin nombre:*' -and $hits[0].Nombre) {$names+=([string]$hits[0].Nombre);$sources+=$other}
    }
    if ($names.Count -gt 0) {
        foreach($name in $names) {if($name -cne $names[0]){return 'Nombres de otros modos en conflicto: '+$id}}
        return ('[Ref. '+($sources -join '/')+'] '+$names[0])
    }
    # Operational quests may be absent, but an unknown ID alone proves no category.
    return ('ID sin catalogo (tipo no verificado): '+$id)
}
function Test-CatalogNames15 {
    $id='a'*24; $other='b'*24
    $r=[pscustomobject]@{Misiones=@([pscustomobject]@{Id=$id;Nombre='Regular A'},[pscustomobject]@{Id=$other;Nombre='Shared B'})}
    $p=[pscustomobject]@{Misiones=@([pscustomobject]@{Id=$id;Nombre='Season A'})}
    $v=[pscustomobject]@{Misiones=@([pscustomobject]@{Id=$other;Nombre='Shared B'})}
    $c=@{'regular'=$r;'pvp-season'=$p;'pve'=$v}
    if ((Resolve-CatalogName15 $c 'pvp-season' $id) -cne 'Season A') {throw 'Nombres: modo propio.'}
    if ((Resolve-CatalogName15 $c 'pvp-season' $other) -cne '[Ref. regular/pve] Shared B') {throw 'Nombres: referencia por ID.'}
    $v.Misiones[0].Nombre='Different B'
    if ((Resolve-CatalogName15 $c 'pvp-season' $other) -notlike 'Nombres de otros modos en conflicto:*') {throw 'Nombres: conflicto.'}
    if ((Resolve-CatalogName15 $c 'pvp-season' ('c'*24)) -notlike 'ID sin catalogo*') {throw 'Nombres: desconocido.'}
    if ((Resolve-CatalogName15 $c '' $id) -notlike 'Sin atribuir*') {throw 'Nombres: sin identidad.'}
    if ((Resolve-CatalogName15 @{'regular'=$r} 'pvp-season' $id) -cne '[Ref. regular] Regular A') {throw 'Nombres: cache ausente.'}
    return 'Autopruebas nombres 15: 6/6 correctas (datos ficticios).'
}
function Test-CatalogDue15($doc,[datetimeoffset]$now) {
    if (!$doc) {return $true}
    $parsed=[datetimeoffset]::MinValue
    if (![datetimeoffset]::TryParse([string]$doc.CapturadoUTC,[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::None,[ref]$parsed)) {return $true}
    return ($parsed -gt $now -or ($now-$parsed).TotalHours -ge 24)
}
function Test-CatalogSchedule15 {
    $now=[datetimeoffset]::UtcNow
    if (!(Test-CatalogDue15 $null $now) -or !(Test-CatalogDue15 ([pscustomobject]@{CapturadoUTC=$now.AddHours(-25).ToString('o')}) $now) -or (Test-CatalogDue15 ([pscustomobject]@{CapturadoUTC=$now.AddHours(-2).ToString('o')}) $now) -or !(Test-CatalogDue15 ([pscustomobject]@{CapturadoUTC='bad'}) $now)) {throw 'Catalogo: programacion invalida.'}
    return 'Autopruebas renovacion 15: 4/4 correctas (sin red).'
}
# Manual snapshots are separate evidence, never log events or current-state assertions.
function Capture-Key([string]$s) {
    $s=$s.Normalize([Text.NormalizationForm]::FormKC)
    $s=[regex]::Replace($s,'[\u2010-\u2015\u2212]','-')
    $s=[regex]::Replace($s,'[\u2018\u2019]','''')
    $s=[regex]::Replace($s,'\s*-\s*',' - ')
    return ([regex]::Replace($s,'\s+',' ').Trim().ToLowerInvariant())
}
# A full visible objective list can disambiguate homonymous missions.
# No guessed mission ID, prestige level, or calculated percentage is used.
function Check-ObjectiveCapture($detail,[string]$date) {
    if (!$detail -or $detail.FechaLocal -cne $date -or !$detail.Fuente -or $detail.ListaCompleta -ne $true -or $detail.ListaCompleta -isnot [bool]) { throw 'Detalle de objetivos no verificable.' }
    $observed=@($detail.Objetivos)
    if ($observed.Count -lt 1 -or $observed.Count -gt 100) { throw 'Cantidad de objetivos observados invalida.' }
    $seen=@{}
    foreach ($o in $observed) {
        if ([string]::IsNullOrWhiteSpace([string]$o.Descripcion) -or $o.Estado -cnotin @('Marcado en captura','Sin marcar en captura')) { throw 'Objetivo observado invalido.' }
        $key=Capture-Key $o.Descripcion
        if ($seen.ContainsKey($key)) { throw 'Descripcion de objetivo observada duplicada.' }; $seen[$key]=$true
        if ($null -ne $o.Requerido -or $null -ne $o.Actual) {
            if ([string]$o.Requerido -notmatch '^[1-9][0-9]{0,8}$' -or [string]$o.Actual -notmatch '^[0-9]{1,9}$' -or [long]$o.Actual -gt [long]$o.Requerido) { throw 'Contador observado invalido.' }
        }
    }
}
function Compare-ObjectiveCapture($detail,$mission) {
    # Indeterminado never permits an automatic selection over this candidate.
    if ($null -eq $mission.Objetivos -or @($mission.Objetivos).Count -eq 0) { return 'Indeterminado' }
    $actual=@($mission.Objetivos); $observed=@($detail.Objetivos)
    if ($actual.Count -ne $observed.Count) { return 'Distinto' }
    $idx=@{}
    foreach ($o in $actual) {
        $desc=[string]$o.Descripcion
        if ([string]::IsNullOrWhiteSpace($desc) -or $desc -like 'Sin nombre:*') { return 'Indeterminado' }
        $key=Capture-Key $desc
        if ($idx.ContainsKey($key)) { return 'Indeterminado' }; $idx[$key]=$o
    }
    foreach ($o in $observed) {
        $key=Capture-Key $o.Descripcion
        if (!$idx.ContainsKey($key)) { return 'Distinto' }
    }
    $unknown=$false
    foreach ($o in $observed) {
        if ($null -eq $o.Requerido) { continue }
        $ref=$idx[(Capture-Key $o.Descripcion)]
        if ($null -eq $ref.Cantidad -or [string]$ref.Cantidad -notmatch '^[0-9]{1,9}$') { $unknown=$true; continue }
        if ([long]$ref.Cantidad -ne [long]$o.Requerido) { return 'Distinto' }
    }
    if ($unknown) { return 'Indeterminado' }
    return 'Coincide'
}
function Check-Capture($doc) {
    if ($doc.Esquema -ne 1 -or $doc.Tipo -cne 'Observaciones manuales Tarkoide' -or $doc.Modo -cne 'Regular' -or $doc.HuellaCorta -cnotmatch '^[0-9a-f]{12}$' -or $doc.FechaLocal -notmatch '^\d{4}-\d{2}-\d{2}$') { throw 'Formato de captura no admitido.' }
    $null=[datetime]::ParseExact([string]$doc.FechaLocal,'yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture)
    $seen=@{}; $stories=@{}
    if (@($doc.Misiones).Count -lt 1 -or @($doc.Misiones).Count -gt 2000 -or @($doc.Historia).Count -gt 2000) { throw 'Cantidad de observaciones invalida.' }
    foreach ($r in @($doc.Misiones)) {
        if (!$r.Nombre -or !$r.Comerciante -or !$r.Mapa -or !$r.Fuente -or $r.Estado -cne 'Activa observada' -or $null -eq $r.Porcentaje -or [string]$r.Porcentaje -notmatch '^(100|[0-9]{1,2})$') { throw 'Observacion SIDE invalida.' }
        $k=(Capture-Key $r.Nombre)+'|'+(Capture-Key $r.Comerciante)
        if ($seen.ContainsKey($k)) { throw 'Observacion SIDE repetida.' }; $seen[$k]=$true
        if ($null -ne $r.DetalleObjetivos) { Check-ObjectiveCapture $r.DetalleObjetivos ([string]$doc.FechaLocal) }
    }
    foreach ($r in @($doc.Historia)) {
        if (!$r.Capitulo -or !$r.Descripcion -or !$r.Fuente -or $r.Tipo -cnotin @('Principal','Opcional') -or $r.Estado -cne 'Sin marcar en captura') { throw 'Observacion STORY invalida.' }
        $k=(Capture-Key $r.Capitulo)+'|'+(Capture-Key $r.Descripcion)
        if ($stories.ContainsKey($k)) { throw 'Observacion STORY repetida.' }; $stories[$k]=$true
    }
}
function Resolve-Capture($doc,$cycle,$catalog) {
    Check-Capture $doc
    if (!$cycle -or $cycle.Modo -cne 'Regular' -or $cycle.Id -cnotmatch '^[0-9a-f]{32}$' -or $cycle.HuellaPerfil -cnotmatch '^[0-9a-f]{64}$' -or !$cycle.HuellaPerfil.StartsWith([string]$doc.HuellaCorta,[StringComparison]::Ordinal)) { throw 'No coincide el perfil Permanente verificado.' }
    if (!$catalog -or $catalog.Modo -cne 'regular') { throw 'Falta el catalogo Permanente.' }
    $idx=@{}; $evidence=@{}; $used=@{}
    foreach ($m in @($catalog.Misiones)) {
        $k=Capture-Key $m.Nombre
        if (!$idx.ContainsKey($k)) { $idx[$k]=@() }; $idx[$k]+= @($m)
    }
    foreach ($e in @($cycle.Misiones)) { $evidence[[string]$e.Id]=$e }
    $rows=@(foreach ($r in @($doc.Misiones)) {
        $k=Capture-Key $r.Nombre; $matches=@(); if ($idx.ContainsKey($k)) { $matches=@($idx[$k]) }
        $same=@($matches | Where-Object {(Capture-Key $_.Comerciante) -ceq (Capture-Key $r.Comerciante)})
        $m=$null; $state='Sin coincidencia exacta'
        if ($same.Count -gt 0 -and $null -ne $r.DetalleObjetivos) {
            $exact=@(); $unknown=0
            foreach ($candidate in $same) {
                $result=Compare-ObjectiveCapture $r.DetalleObjetivos $candidate
                if ($result -ceq 'Coincide') { $exact+=@($candidate) }
                elseif ($result -ceq 'Indeterminado') { $unknown++ }
            }
            if ($exact.Count -eq 1 -and $unknown -eq 0 -and $exact[0].Id -cmatch '^[0-9a-f]{24}$') { $m=$exact[0]; $state='Vinculada por objetivos observados' }
            elseif ($exact.Count -gt 1 -or $unknown -gt 0) { $state='Coincidencia ambigua; objetivos insuficientes' }
            else { $state='Objetivos distintos; revisar' }
        }
        elseif ($same.Count -eq 1 -and $same[0].Id -cmatch '^[0-9a-f]{24}$') { $m=$same[0]; $state='Vinculada por nombre y comerciante' }
        elseif ($same.Count -gt 1) { $state='Coincidencia ambigua' }
        elseif ($matches.Count -gt 0) { $state='Comerciante distinto; revisar' }
        $id=''; $last='Sin evidencia'; $date='-'
        if ($m) {
            $id=[string]$m.Id
            if ($used.ContainsKey($id)) { throw 'Dos observaciones apuntan al mismo ID.' }; $used[$id]=$true
            if ($evidence.ContainsKey($id)) { $last=[string]$evidence[$id].Ultimo; $date=[string]$evidence[$id].Fecha }
        }
        [pscustomobject]@{Nombre=$r.Nombre;Comerciante=$r.Comerciante;Mapa=$r.Mapa;Porcentaje=[int]$r.Porcentaje;Id=$id;Vinculo=$state;Ultimo=$last;FechaEvento=$date;Fuente=$r.Fuente;DetalleObjetivos=$r.DetalleObjetivos}
    })
    return [pscustomobject]@{CicloID=$cycle.Id;HuellaPerfil=$cycle.HuellaPerfil;FechaLocal=$doc.FechaLocal;Filas=$rows;Historia=@($doc.Historia);Vinculadas=$used.Count}
}
function Test-CaptureRules {
    $a='a'*64; $id='b'*24
    $r=[pscustomobject]@{Nombre='Test - Part 1';Comerciante='Skier';Mapa='Factory';Estado='Activa observada';Porcentaje=0;Fuente='test'}
    $d=[pscustomobject]@{Esquema=1;Tipo='Observaciones manuales Tarkoide';Modo='Regular';HuellaCorta=('a'*12);FechaLocal='2026-12-06';Misiones=@($r);Historia=@()}
    $c=[pscustomobject]@{Modo='Regular';Id=('d'*32);HuellaPerfil=$a;Misiones=@([pscustomobject]@{Id=$id;Ultimo='Completada';Fecha='2026-12-06 15:17:07'})}
    $m=[pscustomobject]@{Id=$id;Nombre=('Test '+[char]0x2013+' Part 1');Comerciante='Skier'}
    $cat=[pscustomobject]@{Modo='regular';Misiones=@($m)}
    $v=Resolve-Capture $d $c $cat
    if ($v.Vinculadas -ne 1 -or $v.Filas[0].Porcentaje -ne 0 -or $v.Filas[0].Ultimo -cne 'Completada') { throw 'Autoprueba capturas: vinculacion y evidencia separada.' }
    $m.Comerciante='Prapor'; $v=Resolve-Capture $d $c $cat; if ($v.Vinculadas -ne 0) { throw 'Autoprueba capturas: comerciante distinto.' }
    $m.Comerciante='Skier'; $cat.Misiones=@($m,$m); $v=Resolve-Capture $d $c $cat; if ($v.Vinculadas -ne 0) { throw 'Autoprueba capturas: ambiguedad.' }
    $c.Modo='PvpSeason'; $rejected=$false; try { $null=Resolve-Capture $d $c $cat } catch { $rejected=$true }; if (!$rejected) { throw 'Autoprueba capturas: rechazo Seasonal.' }
    $c.Modo='Regular'; $c.HuellaPerfil='c'*64; $rejected=$false; try { $null=Resolve-Capture $d $c $cat } catch { $rejected=$true }; if (!$rejected) { throw 'Autoprueba capturas: rechazo identidad ajena.' }
    $c.HuellaPerfil=$a
    $r | Add-Member -NotePropertyName DetalleObjetivos -NotePropertyValue ([pscustomobject]@{FechaLocal='2026-12-06';Fuente='test-detail';ListaCompleta=$true;Objetivos=@([pscustomobject]@{Descripcion='Objective A';Estado='Sin marcar en captura';Actual=15;Requerido=50},[pscustomobject]@{Descripcion='Objective B';Estado='Marcado en captura'})})
    $m | Add-Member -NotePropertyName Objetivos -NotePropertyValue @([pscustomobject]@{Descripcion='Objective B';Cantidad=1},[pscustomobject]@{Descripcion='Objective A';Cantidad=50})
    $other=[pscustomobject]@{Id=('c'*24);Nombre=$m.Nombre;Comerciante='Skier';Objetivos=@([pscustomobject]@{Descripcion='Objective A';Cantidad=40},[pscustomobject]@{Descripcion='Objective B';Cantidad=1})}
    $cat.Misiones=@($m,$other)
    $v=Resolve-Capture $d $c $cat
    if ($v.Vinculadas -ne 1 -or $v.Filas[0].Id -cne $id -or $v.Filas[0].Vinculo -cne 'Vinculada por objetivos observados' -or $v.Filas[0].DetalleObjetivos.Objetivos[0].Actual -ne 15) { throw 'Autoprueba objetivos: variante exacta y detalle conservado.' }
    $other.Objetivos[0].Cantidad=50; $v=Resolve-Capture $d $c $cat; if ($v.Vinculadas -ne 0) { throw 'Autoprueba objetivos: doble coincidencia.' }
    $other.Objetivos[0].Cantidad=$null; $v=Resolve-Capture $d $c $cat; if ($v.Vinculadas -ne 0) { throw 'Autoprueba objetivos: candidato indeterminado.' }
    $cat.Misiones=@($m); $m.Objetivos[1].Cantidad=40; $v=Resolve-Capture $d $c $cat; if ($v.Vinculadas -ne 0) { throw 'Autoprueba objetivos: contradiccion aun con nombre unico.' }
    $r.DetalleObjetivos.ListaCompleta=$false; $rejected=$false; try { $null=Resolve-Capture $d $c $cat } catch { $rejected=$true }; if (!$rejected) { throw 'Autoprueba objetivos: lista parcial rechazada.' }
    return 'Autopruebas capturas: 10/10 correctas (datos ficticios).'
}

# Derived read-only projection. Filename times are optional, declared by the player, never UTC.
# The saved capture is not rewritten. Only the list observation source is used, not objective detail.
function Capture-FilenameTime([string]$source,[string]$day,[bool]$confirmed) {
    if (!$confirmed) { return $null }
    $m=[regex]::Match($source,'\ACaptura de pantalla (?<d>[0-9]{4}-[0-9]{2}-[0-9]{2}) (?<h>[0-9]{6})\.(?:webp|png|jpg|jpeg)\z',[Text.RegularExpressions.RegexOptions]::CultureInvariant)
    if (!$m.Success -or $m.Groups['d'].Value -cne $day) { return $null }
    try {
        return [datetime]::ParseExact(($day+' '+$m.Groups['h'].Value),'yyyy-MM-dd HHmmss',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::None)
    } catch { return $null }
}
function Consolidation-Time([string]$text) {
    $m=[regex]::Match($text,'^(?<d>\d{4}[-.]\d{2}[-.]\d{2})[T ](?<h>\d{2}:\d{2}:\d{2})(?:[.,](?<f>\d{1,7}))?\s*(?<z>Z|[+-]\d{2}:\d{2})?$')
    if (!$m.Success) { return $null }
    $base=$m.Groups['d'].Value.Replace('.','-')+'T'+$m.Groups['h'].Value+'.'+$m.Groups['f'].Value.PadRight(7,'0')
    try {
        $d=[datetime]::ParseExact($base,"yyyy-MM-dd'T'HH:mm:ss.fffffff",[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::None)
        return [pscustomobject]@{Dia=$d.Date;Instante=$d;Local=(!$m.Groups['z'].Success)}
    } catch { return $null }
}
function Resolve-ConsolidatedState($e,$obs,[string]$captureDay,[bool]$confirmed=$false) {
    $captureTime=$null
    if ($obs) { $captureTime=Capture-FilenameTime ([string]$obs.Fuente) $captureDay $confirmed }
    $state='Desconocido'; $why='Sin registro en la base ni observacion vinculada.'; $source='Ninguna'
    if ($e -and $obs) {$source='Logs + captura'} elseif ($e) {$source='Logs'} elseif ($obs) {$source='Captura'}
    if ($e -and $e.Categoria -cne 'Sin clasificar') {
        $state='Revisar repetibilidad'; $why='Plantilla probable o finalizaciones multiples; no se infiere estado de una instancia.'
    } elseif ($e -and ($e.Ultimo -cnotin @('Aceptada','Completada','Fallida'))) {
        $state='Revisar orden'; $why='La secuencia de los logs no es verificable.'
    } elseif (!$e -and $obs) {
        $state='Activa observada'; $why='La mision estaba activa en la captura; no demuestra su estado actual.'
    } elseif ($e -and !$obs) {
        $state=switch -CaseSensitive ($e.Ultimo) {'Aceptada' {'Aceptada registrada'} 'Completada' {'Entregada registrada'} 'Fallida' {'Fallo registrado'}}
        $why='Ultimo evento de la base del ciclo. No es confirmacion del estado en vivo.'
    } elseif ($e -and $obs) {
        $t=Consolidation-Time ([string]$e.Fecha)
        $day=[datetime]::ParseExact($captureDay,'yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture)
        if (!$t -or !$t.Local -or $e.OrdenTemporal -cne 'Reloj local provisional') {
            if ($e.Ultimo -ceq 'Aceptada') { $state='Activa observada'; $why='Aceptacion y captura compatibles; fechas no comparables. Porcentaje solo de captura.' }
            else { $state='Revisar orden'; $why='No se puede comparar un dia local con la fecha del evento; falta zona u orden verificable.' }
        } elseif ($t.Dia -eq $day -and $null -ne $captureTime -and $t.Instante -ge $captureTime.AddSeconds(1)) {
            $state=switch -CaseSensitive ($e.Ultimo) {'Aceptada' {'Aceptada registrada'} 'Completada' {'Entregada registrada'} 'Fallida' {'Fallo registrado'}}
            $why='Evento posterior al segundo de captura; hora del nombre declarada por el jugador. Orden local provisional. Porcentaje historico.'
        } elseif ($t.Dia -eq $day -and $null -ne $captureTime -and $t.Instante -lt $captureTime) {
            if ($e.Ultimo -ceq 'Aceptada') { $state='Activa observada'; $why='Captura posterior a la aceptacion; hora del nombre declarada por el jugador. Orden local provisional.' }
            else { $state='Revisar continuidad'; $why='Captura activa posterior a evento terminal; posible repeticion, reset o evidencia faltante.' }
        } elseif ($t.Dia -eq $day) {
            if ($e.Ultimo -ceq 'Aceptada') { $state='Activa observada'; $why='Aceptacion y captura del mismo dia compatibles; orden intradia no verificado.' }
            else { $state='Revisar orden'; $why=if($null -ne $captureTime){'Evento terminal en el mismo segundo que la captura; orden no verificable.'}else{'Captura activa y evento terminal el mismo dia. Hora no declarada o no interpretable.'} }
        } elseif ($t.Dia -gt $day) {
            $state=switch -CaseSensitive ($e.Ultimo) {'Aceptada' {'Aceptada registrada'} 'Completada' {'Entregada registrada'} 'Fallida' {'Fallo registrado'}}
            $why='Evento en dia local posterior a la captura (orden provisional). El porcentaje observado es historico.'
        } elseif ($e.Ultimo -ceq 'Aceptada') {
            $state='Activa observada'; $why='Captura en dia local posterior a la aceptacion (orden provisional).'
        } else {
            $state='Revisar continuidad'; $why='Captura activa posterior a un evento terminal. Puede haber reinicio, repeticion u otra evidencia faltante.'
        }
    }
    $pct=if ($obs) {[string]$obs.Porcentaje+'%'}else{'-'}
    return [pscustomobject]@{Estado=$state;Motivo=$why;Fuente=$source;Porcentaje=$pct;HoraCaptura=$captureTime}
}
function Build-Consolidated($cycle,$catalog,$capture,[bool]$include,[bool]$confirmed=$false) {
    if (!$cycle -or $cycle.Modo -cnotin @('Regular','PvpSeason')) { throw 'Ciclo no admitido.' }
    if ($cycle.Estado -ceq 'Pendiente de apertura') { return [pscustomobject]@{Filas=@();SinVinculo=0} }
    $mode=if($cycle.Modo -ceq 'Regular'){'regular'}else{'pvp-season'}
    $missions=@{}; $history=@{}; $observed=@{}; $unlinked=0; $day=''
    if ($catalog) {
        if ($catalog.Modo -cne $mode) { throw 'Catalogo de otro modo.' }
        foreach ($m in @($catalog.Misiones)) {
            if ($m.Id -cnotmatch '^[0-9a-f]{24}$' -or $missions.ContainsKey([string]$m.Id)) { throw 'ID de catalogo invalido o duplicado.' }
            $missions[[string]$m.Id]=$m
        }
    }
    foreach ($e in @($cycle.Misiones)) {
        if ($e.Id -cnotmatch '^[0-9a-f]{24}$' -or $history.ContainsKey([string]$e.Id)) { throw 'ID historico invalido o duplicado.' }
        $history[[string]$e.Id]=$e
    }
    if ($capture) {
        if ($cycle.Modo -cne 'Regular' -or $capture.CicloID -cne $cycle.Id -or $capture.HuellaPerfil -cne $cycle.HuellaPerfil -or !$catalog) { throw 'Captura fuera del ciclo o perfil.' }
        $day=[string]$capture.FechaLocal
        $null=[datetime]::ParseExact($day,'yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture)
        foreach ($o in @($capture.Filas)) {
            if (!$o.Id) { $unlinked++; continue }
            if (!$missions.ContainsKey([string]$o.Id) -or $observed.ContainsKey([string]$o.Id)) { throw 'Vinculo de captura invalido o duplicado.' }
            $observed[[string]$o.Id]=$o
        }
    }
    $ids=@(@($history.Keys)+@($observed.Keys) | Sort-Object -Unique)
    if ($include) { $ids=@($ids+@($missions.Keys) | Sort-Object -Unique) }
    $rows=@(foreach ($id in $ids) {
        $e=$history[$id]; $o=$observed[$id]; $m=$missions[$id]
        $s=Resolve-ConsolidatedState $e $o $day $confirmed
        $name=if($m){[string]$m.Nombre}else{'Sin correspondencia: '+$id}
        $map=if($m){[string]$m.Mapa}else{'-'}; $trader=if($m){[string]$m.Comerciante}else{'-'}
        [pscustomobject]@{Id=$id;Nombre=$name;Mapa=$map;Comerciante=$trader;Estado=$s.Estado;Motivo=$s.Motivo;Fuente=$s.Fuente;Porcentaje=$s.Porcentaje;FechaCaptura=$day;HoraCaptura=$s.HoraCaptura;E=$e;O=$o;M=$m}
    })
    return [pscustomobject]@{Filas=$rows;SinVinculo=$unlinked}
}
function Test-ConsolidatedRules {
    $checks=0
    $o=[pscustomobject]@{Porcentaje=38}; $e=[pscustomobject]@{Categoria='Sin clasificar';Ultimo='Completada';Fecha='2026-12-06 15:17:00';OrdenTemporal='Reloj local provisional'}
    $r=Resolve-ConsolidatedState $null $o '2026-12-06'; if($r.Estado -cne 'Activa observada' -or $r.Porcentaje -cne '38%'){throw 'Consolidacion: captura sola.'}; $checks++
    $r=Resolve-ConsolidatedState $e $o '2026-12-06'; if($r.Estado -cne 'Revisar orden'){throw 'Consolidacion: mismo dia.'}; $checks++
    $r=Resolve-ConsolidatedState $e $o '2026-12-05'; if($r.Estado -cne 'Entregada registrada' -or $r.Porcentaje -cne '38%'){throw 'Consolidacion: entrega posterior, porcentaje historico.'}; $checks++
    $r=Resolve-ConsolidatedState $e $o '2026-12-07'; if($r.Estado -cne 'Revisar continuidad'){throw 'Consolidacion: captura posterior a entrega.'}; $checks++
    $r=Resolve-ConsolidatedState $e $null ''; if($r.Estado -cne 'Entregada registrada' -or $r.Porcentaje -cne '-'){throw 'Consolidacion: no inventar porcentaje.'}; $checks++
    $e.Fecha='2026-12-06 15:17:00+00:00'; $e.OrdenTemporal='UTC'; $r=Resolve-ConsolidatedState $e $o '2026-12-05'; if($r.Estado -cne 'Revisar orden'){throw 'Consolidacion: UTC frente a dia local.'}; $checks++
    $e.Categoria='Repetible probable'; $r=Resolve-ConsolidatedState $e $null ''; if($r.Estado -cne 'Revisar repetibilidad'){throw 'Consolidacion: repetibles.'}; $checks++
    $e.Categoria='Sin clasificar'; $e.Ultimo='Orden ambiguo'; $r=Resolve-ConsolidatedState $e $o '2026-12-06'; if($r.Estado -cne 'Revisar orden'){throw 'Consolidacion: empate.'}; $checks++
    $e.Ultimo='Aceptada'; $r=Resolve-ConsolidatedState $e $o '2026-12-06'; if($r.Estado -cne 'Activa observada'){throw 'Consolidacion: observacion compatible.'}; $checks++
    $r=Resolve-ConsolidatedState $null $null ''; if($r.Estado -cne 'Desconocido'){throw 'Consolidacion: ausencia no implica bloqueo.'}; $checks++
    $e.Ultimo='Fallida'; $e.Fecha='2026-12-07 12:00:00'; $e.OrdenTemporal='Reloj local provisional'; $r=Resolve-ConsolidatedState $e $o '2026-12-06'; if($r.Estado -cne 'Fallo registrado'){throw 'Consolidacion: fallo posterior.'}; $checks++
    $id='a'*24; $id2='b'*24; $hash='c'*64; $cid='d'*32
    $e | Add-Member -NotePropertyName Id -NotePropertyValue $id
    $o | Add-Member -NotePropertyName Id -NotePropertyValue $id2
    $c=[pscustomobject]@{Modo='Regular';Id=$cid;HuellaPerfil=$hash;Estado='Base provisional';Misiones=@($e)}
    $cat=[pscustomobject]@{Modo='regular';Misiones=@([pscustomobject]@{Id=$id;Nombre='A'},[pscustomobject]@{Id=$id2;Nombre='B'},[pscustomobject]@{Id=('f'*24);Nombre='C'})}
    $cap=[pscustomobject]@{CicloID=$cid;HuellaPerfil=$hash;FechaLocal='2026-12-06';Filas=@($o,[pscustomobject]@{Id=''})}
    $p=Build-Consolidated $c $cat $cap $false; if($p.Filas.Count -ne 2 -or $p.SinVinculo -ne 1 -or @($p.Filas|Where-Object {$_.Id -ceq $id2 -and $_.Estado -ceq 'Activa observada'}).Count -ne 1){throw 'Consolidacion: union.'}; $checks++
    $p=Build-Consolidated $c $cat $cap $true; if($p.Filas.Count -ne 3 -or @($p.Filas|Where-Object {$_.Estado -ceq 'Desconocido'}).Count -ne 1){throw 'Consolidacion: catalogo opcional.'}; $checks++
    $cap.HuellaPerfil='e'*64; $bad=$false; try{$null=Build-Consolidated $c $cat $cap $false}catch{$bad=$true}; if(!$bad){throw 'Consolidacion: identidad ajena.'}; $checks++
    $cap.HuellaPerfil=$hash; $cap.CicloID='e'*32; $bad=$false; try{$null=Build-Consolidated $c $cat $cap $false}catch{$bad=$true}; if(!$bad){throw 'Consolidacion: ciclo ajeno.'}; $checks++
    $cap.CicloID=$cid; $c.Modo='PvpSeason'; $bad=$false; try{$null=Build-Consolidated $c $cat $cap $false}catch{$bad=$true}; if(!$bad){throw 'Consolidacion: catalogo de otro modo.'}; $checks++
    $p=Build-Consolidated $c $null $null $false; if($p.Filas.Count -ne 1 -or $p.Filas[0].Fuente -cne 'Logs'){throw 'Consolidacion: Seasonal sin captura.'}; $checks++
    $c.Estado='Pendiente de apertura'; $c.Misiones=@(); $p=Build-Consolidated $c $null $null $true; if($p.Filas.Count -ne 0){throw 'Consolidacion: ciclo bloqueado.'}; $checks++
    $o2=[pscustomobject]@{Porcentaje=0;Fuente='Captura de pantalla 2026-12-06 120236.webp'}
    $e2=[pscustomobject]@{Categoria='Sin clasificar';Ultimo='Completada';Fecha='2026-12-06 15:17:07.326';OrdenTemporal='Reloj local provisional'}
    $r=Resolve-ConsolidatedState $e2 $o2 '2026-12-06' $false; if($r.Estado -cne 'Revisar orden' -or $null -ne $r.HoraCaptura){throw 'Horas: opt-in obligatorio.'}; $checks++
    $r=Resolve-ConsolidatedState $e2 $o2 '2026-12-06' $true; if($r.Estado -cne 'Entregada registrada' -or $r.HoraCaptura.Hour -ne 12 -or $r.Porcentaje -cne '0%'){throw 'Horas: entrega posterior.'}; $checks++
    $e2.Fecha='2026-12-06 12:02:36.999'; $r=Resolve-ConsolidatedState $e2 $o2 '2026-12-06' $true; if($r.Estado -cne 'Revisar orden'){throw 'Horas: mismo segundo.'}; $checks++
    $e2.Fecha='2026-12-06 12:02:37'; $r=Resolve-ConsolidatedState $e2 $o2 '2026-12-06' $true; if($r.Estado -cne 'Entregada registrada'){throw 'Horas: segundo siguiente.'}; $checks++
    $e2.Fecha='2026-12-06 12:02:35.999'; $r=Resolve-ConsolidatedState $e2 $o2 '2026-12-06' $true; if($r.Estado -cne 'Revisar continuidad'){throw 'Horas: terminal previo.'}; $checks++
    $e2.Fecha='2026-12-06 15:17:07Z'; $e2.OrdenTemporal='UTC'; $r=Resolve-ConsolidatedState $e2 $o2 '2026-12-06' $true; if($r.Estado -cne 'Revisar orden'){throw 'Horas: no mezclar UTC y local.'}; $checks++
    if($null -ne (Capture-FilenameTime 'Captura de pantalla 2026-12-06 250236.webp' '2026-12-06' $true)){throw 'Horas: hora invalida.'}; $checks++
    if($null -ne (Capture-FilenameTime 'Captura de pantalla 2026-12-05 120236.webp' '2026-12-06' $true)){throw 'Horas: dia distinto.'}; $checks++
    if($null -ne (Capture-FilenameTime 'Captura detalle 2026-12-06' '2026-12-06' $true)){throw 'Horas: fuente sin hora.'}; $checks++
    $e2.Categoria='Repetible probable'; $e2.Fecha='2026-12-06 15:17:07'; $e2.OrdenTemporal='Reloj local provisional'; $r=Resolve-ConsolidatedState $e2 $o2 '2026-12-06' $true; if($r.Estado -cne 'Revisar repetibilidad'){throw 'Horas: no resolver repetibles.'}; $checks++
    return ('Autopruebas consolidacion: '+$checks+'/'+$checks+' correctas (datos ficticios).')
}

if ($SoloAutopruebas) {
    $testResult=& $worker '' '' $false '' '' '' $true
    if (!$testResult.Correcto) { throw $testResult.Detalle }
    Write-Host $testResult.Detalle -ForegroundColor Green
    Write-Host (& $catalogWorker 'Test' '' '') -ForegroundColor Green
    Write-Host (Test-CatalogNames15) -ForegroundColor Green
    Write-Host (Test-CatalogSchedule15) -ForegroundColor Green
    Write-Host (Test-CaptureRules) -ForegroundColor Green
    Write-Host (Test-ConsolidatedRules) -ForegroundColor Green
    return
}

$Logs=Find-LogRoot $Logs
if ($Desde) { $null=[datetime]::ParseExact($Desde,'yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture) }
if ($RevisarBasePreWipe -or $ConfirmarBasePreWipe) {
    $action=if ($ConfirmarBasePreWipe) {'Confirmar'}else{'Revisar'}
    $mutex=New-Object Threading.Mutex($false,'Local\TarkoideAgent2Preview02'); $owned=$false
    try {
        try { $owned=$mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $owned=$true }
        if (!$owned) { throw 'Cerrar Tarkoide Agent 2.0 antes de este comando.' }
        if ($ConfirmarBasePreWipe) {
            $answer=Read-Host 'Solo ANTES del wipe y sin prestigio/reset desde la base anterior. Escribe PREWIPE CONFIRMADO'
            if ($answer -cne 'PREWIPE CONFIRMADO') { throw 'Declaracion no confirmada; sin cambios.' }
        }
        $dest=Join-Path $env:LOCALAPPDATA 'TarkoideAgent2Preview02\Observaciones'
        $r=& $worker $Logs $dest $true $Desde $Core $Respaldos $false $false $action
        if (!$r.Correcto) { throw $r.Detalle }
        $p=$r.Plan
        Write-Host 'TARKOIDE | Revision de base pre-wipe 13' -ForegroundColor Cyan
        Write-Host ('Regular: {0} (+{1}) | Seasonal: {2} (+{3}) | Total: {4}' -f $p.Regular,$p.NuevosRegular,$p.Seasonal,$p.NuevosSeasonal,$p.Total)
        if ($p.Aplicado) { Write-Host 'BASE AMPLIADA Y VERIFICADA' -ForegroundColor Green; Write-Host ('Copia anterior: '+$p.CopiaRegistro) }
        elseif ($ConfirmarBasePreWipe) { Write-Host 'BASE YA ACTUALIZADA: sin cambios.' -ForegroundColor Green }
        else { Write-Host 'VISTA PREVIA: registro y evidencia sin cambios.' -ForegroundColor Yellow }
        Write-Host ('Respaldo: '+$p.Respaldo)
        Write-Host 'Temporada siguiente bloqueada. No se archiva ni se abre un ciclo. Sin enviar datos.' -ForegroundColor Cyan
    } finally { if ($owned) {$mutex.ReleaseMutex()}; $mutex.Dispose() }
    return
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()
$mutex = New-Object Threading.Mutex($false,'Local\TarkoideAgent2Preview02')
$owned = $false
try { $owned = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $owned = $true }
if (!$owned) { [void][Windows.Forms.MessageBox]::Show('Tarkoide 2.0 Preview ya esta abierto.','Tarkoide'); $mutex.Dispose(); return }
$destino = if ($AuditarHistorico) { Join-Path $env:LOCALAPPDATA 'TarkoideAgent2Preview02\AuditoriaHistorica' } else { Join-Path $env:LOCALAPPDATA 'TarkoideAgent2Preview02\Observaciones' }
$script:job = $null; $script:async = $null; $script:closing = $false; $script:paused = $false; $script:next = [datetime]::Now
$form = New-Object Windows.Forms.Form
$form.Text = 'Tarkoide | Agent 2.0 Preview 16'
$form.StartPosition = 'CenterScreen'; $form.ClientSize = New-Object Drawing.Size(1040,720)
$form.MinimumSize = New-Object Drawing.Size(900,720)
$form.BackColor = [Drawing.Color]::FromArgb(29,33,31); $form.ForeColor = [Drawing.Color]::WhiteSmoke
$form.Font = New-Object Drawing.Font('Segoe UI',10)
$bg=[Drawing.Color]::FromArgb(29,33,31); $surface=[Drawing.Color]::FromArgb(39,45,41)
$dark=[Drawing.Color]::FromArgb(19,23,21); $muted=[Drawing.Color]::FromArgb(184,193,185)
$gold=[Drawing.Color]::FromArgb(205,192,144)
function Put($parent,$c,[int]$x,[int]$y,[int]$w,[int]$h) { $c.SetBounds($x,$y,$w,$h); $parent.Controls.Add($c) }
function Label($parent,[string]$text,[int]$x,[int]$y,[int]$w,[int]$h) {
    $l=New-Object Windows.Forms.Label; $l.Text=$text; Put $parent $l $x $y $w $h; return $l
}
function Button([string]$text,[int]$x,[int]$w) {
    $b=New-Object Windows.Forms.Button; $b.Text=$text; $b.FlatStyle='Flat'; $b.BackColor=$surface; Put $form $b $x 91 $w 32; return $b
}
$title=Label $form 'TARKOIDE / 2.0 PREVIEW 16' 20 10 510 38
$title.Font=New-Object Drawing.Font('Segoe UI',22,[Drawing.FontStyle]::Bold); $title.ForeColor=$gold
$status=Label $form 'Iniciando...' 22 51 500 27
$last=Label $form 'Ultimo intento: -' 690 15 320 24; $last.Anchor='Top, Right'; $last.ForeColor=$muted
$countdown=Label $form 'Proxima lectura: -' 690 45 320 24; $countdown.Anchor='Top, Right'
$read=Button 'Leer ahora' 22 130; $pause=Button 'Pausar' 160 130; $open=Button 'Observaciones' 298 145; $close=Button 'Cerrar' 451 105
$tabs=New-Object Windows.Forms.TabControl; $tabs.Anchor='Top, Bottom, Left, Right'; Put $form $tabs 20 139 1000 540
function New-Page([string]$name,$owner) {
    $page=New-Object Windows.Forms.TabPage; $page.Text=$name; $page.BackColor=$bg; $page.ForeColor=[Drawing.Color]::WhiteSmoke
    [void]$owner.TabPages.Add($page); return $page
}
function New-SubTabs($parent) {
    $control=New-Object Windows.Forms.TabControl; $control.Dock='Fill'
    $parent.Controls.Add($control); return $control
}
# The consolidated view is the default personal mission screen. Sources remain available as secondary views.
$homeRoot=New-Page 'Inicio' $tabs
$missionsRoot=New-Page 'Misiones' $tabs
$seasonPage=New-Page 'Personajes y ciclos' $tabs
$diag=New-Page 'Configuracion' $tabs
$homeTabs=New-SubTabs $homeRoot
$homePage=New-Page 'Resumen / perfiles' $homeTabs
$activityPage=New-Page 'Actividad reciente' $homeTabs
$missionTabs=New-SubTabs $missionsRoot
$consolidatedPage=New-Page 'Mis misiones' $missionTabs
$missionPage=New-Page 'Catalogo completo' $missionTabs
$progressPage=New-Page 'Historial de logs' $missionTabs
$capturePage=New-Page 'Capturas / STORY' $missionTabs
$homeTabs.SelectedTab=$homePage; $missionTabs.SelectedTab=$consolidatedPage; $tabs.SelectedTab=$homeRoot
function Get-VisiblePage {
    $main=$tabs.SelectedTab
    if ($main -eq $homeRoot) { return $homeTabs.SelectedTab }
    if ($main -eq $missionsRoot) { return $missionTabs.SelectedTab }
    return $main
}
$cards=New-Object Windows.Forms.TableLayoutPanel; $cards.ColumnCount=4; $cards.RowCount=1
$cards.Anchor='Top, Left, Right'; Put $homePage $cards 12 12 966 93
for ($i=0;$i -lt 4;$i++) { [void]$cards.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle([Windows.Forms.SizeType]::Percent,25))) }
[void]$cards.RowStyles.Add((New-Object Windows.Forms.RowStyle([Windows.Forms.SizeType]::Percent,100)))
function New-Card([int]$col,[string]$name) {
    $panel=New-Object Windows.Forms.Panel; $panel.Dock='Fill'; $panel.Margin=New-Object Windows.Forms.Padding(4); $panel.BackColor=$surface
    $cards.Controls.Add($panel,$col,0)
    $cap=Label $panel $name 12 9 180 22; $cap.ForeColor=$muted
    $value=Label $panel '-' 12 30 180 48; $value.Font=New-Object Drawing.Font('Segoe UI',24,[Drawing.FontStyle]::Bold); $value.ForeColor=$gold
    return $value
}
$coreCard=New-Card 0 'Eventos historicos'; $trayCard=New-Card 1 'Origenes en bandeja'; $matchCard=New-Card 2 'Ya en Core'; $pendingCard=New-Card 3 'Sin atribuir'
$summary=Label $homePage 'Esperando primera lectura...' 16 115 940 43; $summary.Anchor='Top, Left, Right'; $summary.ForeColor=$muted
$profileTitle=Label $homePage 'PERFILES DETECTADOS / EVIDENCIA HISTORICA' 16 163 850 24; $profileTitle.ForeColor=$gold
function New-List($parent,[int]$x,[int]$y,[int]$w,[int]$h,$columns) {
    $v=New-Object Windows.Forms.ListView; $v.View='Details'; $v.FullRowSelect=$true; $v.MultiSelect=$false; $v.HideSelection=$false
    $v.BackColor=$dark; $v.ForeColor=[Drawing.Color]::WhiteSmoke; $v.BorderStyle='FixedSingle'; $v.Anchor='Top, Bottom, Left, Right'
    foreach ($c in $columns) { [void]$v.Columns.Add([string]$c.Nombre,[int]$c.Ancho) }
    Put $parent $v $x $y $w $h; return $v
}
$profileList=New-List $homePage 16 193 960 218 @(@{Nombre='Modo';Ancho=145},@{Nombre='Huella';Ancho=145},@{Nombre='Core';Ancho=80},@{Nombre='Bandeja';Ancho=85},@{Nombre='Ya en Core';Ancho=100},@{Nombre='Otros';Ancho=75},@{Nombre='Identidad';Ancho=190})
$homeNote=Label $homePage 'Los conteos son eventos, no misiones completadas ni porcentaje de progreso. Doble clic en un perfil para filtrar actividad.' 16 420 960 44
$homeNote.Anchor='Bottom, Left, Right'; $homeNote.ForeColor=$muted
$null=Label $activityPage 'Filtrar por perfil:' 16 15 145 24
$filter=New-Object Windows.Forms.ComboBox; $filter.DropDownStyle='DropDownList'; $filter.BackColor=$surface; $filter.ForeColor=[Drawing.Color]::WhiteSmoke
Put $activityPage $filter 160 12 360 28
$activitySummary=Label $activityPage 'Esperando lectura...' 16 47 950 35; $activitySummary.Anchor='Top, Left, Right'; $activitySummary.ForeColor=$muted
$activityList=New-List $activityPage 16 88 960 325 @(@{Nombre='Fecha del log';Ancho=175},@{Nombre='Modo';Ancho=105},@{Nombre='Evento';Ancho=95},@{Nombre='Mision (catalogo actual)';Ancho=225},@{Nombre='ID mision';Ancho=205},@{Nombre='Comparacion / clasificacion';Ancho=235},@{Nombre='Huella';Ancho=120})
$activityNote=Label $activityPage 'Actividad de bandeja. [Ref.] = nombre provisional de otro modo. Catalogo actual, no verificado para ciclos pasados. Fechas sin normalizar.' 16 420 960 45
$activityNote.Anchor='Bottom, Left, Right'; $activityNote.ForeColor=$muted
$details=New-Object Windows.Forms.TextBox; $details.Multiline=$true; $details.ReadOnly=$true; $details.ScrollBars='Both'; $details.WordWrap=$false
$details.BackColor=$dark; $details.ForeColor=[Drawing.Color]::WhiteSmoke; $details.Font=New-Object Drawing.Font('Consolas',10)
$settingsTitle=Label $diag 'HERRAMIENTAS Y DIAGNOSTICO LOCAL' 16 12 950 25; $settingsTitle.ForeColor=$gold
function New-SettingsButton([string]$text,[int]$x,[int]$width) {
    $b=New-Object Windows.Forms.Button; $b.Text=$text; $b.FlatStyle='Flat'; $b.BackColor=$surface
    Put $diag $b $x 42 $width 32; return $b
}
$settingsCatalog=New-SettingsButton 'Catalogo / actualizar' 16 195
$settingsCapture=New-SettingsButton 'Importar capturas / STORY' 220 215
$settingsCycles=New-SettingsButton 'Respaldos / wipe' 444 175
$settingsHint=Label $diag $(if($CarpetaSync){'Diagnostico de resets, tiempo y copia a Drive. Recibo en diagnostico.'}else{'Accesos y diagnostico de resets y tiempo de la ultima lectura. No se envia progreso personal.'}) 16 84 950 45
$settingsHint.ForeColor=$muted
$details.Anchor='Top, Left'; Put $diag $details 16 135 960 325
$noteText=if ($CarpetaSync) {'Autonomia local | Copia a Drive habilitada; recibo en Configuracion. Ciclos sin asignar.'} elseif ($Autonomo) {'Autonomia local | Incorpora evidencia segura y exporta localmente; no asigna ciclos ni envia datos.'} elseif ($AuditarHistorico) {'Auditoria historica aislada | Sin importacion al Core ni exportacion.'} elseif ($IncorporarEventos) {'Importacion local habilitada | Ciclos sin asignar; sin enviar datos.'} elseif ($HabilitarCierreReal) {'Modo manual | Cierre real habilitable solo con confirmacion. Evidencia de solo lectura; sin enviar datos.'} else {'Modo manual | Minimizar mantiene la lectura; cerrar la detiene. Core y ciclos reales de solo lectura; sin enviar datos.'}
$note=Label $form $noteText 22 689 996 23
$note.Anchor='Bottom, Left, Right'; $note.ForeColor=$muted
$script:panelData=$null; $script:filterIds=@('*',''); $script:refreshing=$false
[void]$filter.Items.Add('Todos los perfiles'); [void]$filter.Items.Add('Sin atribuir / conflictos'); $filter.SelectedIndex=0
function Mode-Label([string]$mode) {
    switch -CaseSensitive ($mode) { 'Regular' { 'Permanente' } 'PvpSeason' { 'Seasonal' } default { 'Sin atribuir' } }
}
function Add-ListRow($view,[string[]]$values,[string]$tag) {
    $item=New-Object Windows.Forms.ListViewItem($values[0]); $item.Tag=$tag
    for ($j=1;$j -lt $values.Count;$j++) { [void]$item.SubItems.Add($values[$j]) }; [void]$view.Items.Add($item)
}
$seasonTitle=Label $seasonPage 'PERSONAJES Y CICLOS / REGISTRO LOCAL' 16 12 950 26; $seasonTitle.ForeColor=$gold
$seasonStatus=Label $seasonPage 'Esperando primera lectura...' 16 43 950 28
$seasonSummary=Label $seasonPage 'Base y respaldo sin verificar.' 16 75 950 48; $seasonSummary.ForeColor=$muted
$seasonList=New-List $seasonPage 16 128 960 128 @(@{Nombre='Ciclo';Ancho=245},@{Nombre='Estado';Ancho=185},@{Nombre='Huella';Ancho=115},@{Nombre='Base';Ancho=65},@{Nombre='Habilitado';Ancho=95})
$seasonDetail=New-Object Windows.Forms.TextBox; $seasonDetail.Multiline=$true; $seasonDetail.ReadOnly=$true; $seasonDetail.ScrollBars='Vertical'; $seasonDetail.BackColor=$dark; $seasonDetail.ForeColor=[Drawing.Color]::WhiteSmoke
Put $seasonPage $seasonDetail 16 264 960 130
$backupButton=New-Object Windows.Forms.Button; $backupButton.Text='Abrir respaldo verificado'; $backupButton.FlatStyle='Flat'; $backupButton.BackColor=$surface; $backupButton.Enabled=$false
Put $seasonPage $backupButton 16 402 230 32
$wipeButton=New-Object Windows.Forms.Button; $wipeButton.Text='Asistente de wipe'; $wipeButton.FlatStyle='Flat'; $wipeButton.BackColor=$surface; $wipeButton.Enabled=$false
Put $seasonPage $wipeButton 254 402 210 32
$seasonNote=Label $seasonPage 'Asistente: cierre real opt-in; apertura solo en laboratorio ficticio.' 16 440 950 40; $seasonNote.ForeColor=$muted
$script:cycleData=$null
function Clear-Seasons([string]$message) {
    $script:cycleData=$null; $seasonList.Items.Clear(); $backupButton.Enabled=$false; $wipeButton.Enabled=$false
    $seasonStatus.Text='Ciclos sin verificar'; $seasonStatus.ForeColor=[Drawing.Color]::Khaki
    $seasonSummary.Text=$message; $seasonDetail.Text='No se confirma el estado del registro en esta lectura.'
    Update-Progress
    Refresh-Consolidated
}
function Update-Seasons($result) {
    if ($null -eq $result.PSObject.Properties['Ciclos'] -or !$result.Ciclos.Disponible) {
        $msg=if ($null -ne $result.PSObject.Properties['Ciclos']) {[string]$result.Ciclos.Error} else {'Lectura no confirmada.'}
        Clear-Seasons $msg; return
    }
    $c=$result.Ciclos; $script:cycleData=$c
    $seasonStatus.Text=$c.Etapa; $seasonStatus.ForeColor=if ($c.Activo) {[Drawing.Color]::LightGreen} else {[Drawing.Color]::Khaki}
    $seasonSummary.Text=('Respaldo SHA-256 y claves base: correctos | Base: {0} | Core fuera de base: {1}' -f $c.TotalBase,($c.Total-$c.TotalBase))+"`r`n"+('Bandeja: {0} | Ya en Core: {1} | Fuera del Core: {2} | Sin atribuir: {3}' -f $result.Panel.TotalBandeja,$result.Panel.Coinciden,$result.Panel.FueraCore,$result.Panel.SinAtribuir)
    $seasonList.BeginUpdate()
    try {
        $seasonList.Items.Clear()
        foreach ($row in @($c.Filas)) {
            $enabled=if($row.Habilitado){'Si'}else{'No'}
            Add-ListRow $seasonList @($row.Nombre,$row.Estado,$row.Huella,[string]$row.Base,$enabled) $row.Id
        }
    } finally { $seasonList.EndUpdate() }
    $lines=@(('Respaldo: '+(Split-Path -Leaf $c.Respaldo)),('Capturado UTC: '+$c.Capturado),'','Enrutamiento provisional del Core:')
    foreach ($category in @($c.Conteos.Keys | Sort-Object)) { $lines+=@($category+': '+$c.Conteos[$category]) }
    foreach ($row in @($c.Filas)) {
        if ($row.Inicio) { $lines+=@($row.Nombre+' | Inicio UTC: '+$row.Inicio) }
        if ($row.Fin) { $lines+=@($row.Nombre+' | Fin UTC: '+$row.Fin) }
    }
    if ($result.Resets) { $lines=@('RESETS: '+$result.Resets.Estado,('Identidades nuevas observadas: '+$result.Resets.Nuevas+' | Rupturas ambiguas: '+$result.Resets.Rupturas),'')+@($lines) }
    $lines+=@('','No se confirma un wipe por la fecha del reloj. Los eventos de bandeja no se asignan automaticamente.')
    $seasonDetail.Text=$lines -join "`r`n"; $backupButton.Enabled=$true; $wipeButton.Enabled=(!$IncorporarEventos -and !$AuditarHistorico)
    Update-Progress
    Refresh-Consolidated
}
$backupButton.Add_Click({
    if ($script:cycleData -and (Test-Path -LiteralPath $script:cycleData.Respaldo -PathType Container)) { Start-Process explorer.exe -ArgumentList ('"'+$script:cycleData.Respaldo+'"') }
    else { [void][Windows.Forms.MessageBox]::Show('Respaldo no disponible. Volver a leer.','Tarkoide') }
})
# Catalog UI, independently cached per mode. Automatic public GETs only in autonomy.
$catalogFolder=Join-Path $env:LOCALAPPDATA 'TarkoideCatalogPreview'
$script:catalogs=@{}; $script:catalogJob=$null; $script:catalogAsync=$null; $script:catalogFetchMode=''; $script:catalogRows=@{}
$script:catalogAuto=[bool]($Autonomo -and !$SinCatalogoAutomatico)
$script:catalogAttempt=@{}; $script:catalogMessages=@{}; $script:renderedCatalogMode=''
$script:catalogModes=@('pvp-season','regular','pve')
$null=Label $missionPage 'Catalogo:' 16 13 75 26
$catalogMode=New-Object Windows.Forms.ComboBox; $catalogMode.DropDownStyle='DropDownList'; $catalogMode.BackColor=$surface; $catalogMode.ForeColor=[Drawing.Color]::WhiteSmoke
[void]$catalogMode.Items.Add('PvP Permanente'); [void]$catalogMode.Items.Add('PvP Seasonal (catalogo actual)'); [void]$catalogMode.Items.Add('PvE (solo catalogo)'); Put $missionPage $catalogMode 92 10 255 28
$catalogDownload=New-Object Windows.Forms.Button; $catalogDownload.Text='Descargar / actualizar'; $catalogDownload.FlatStyle='Flat'; $catalogDownload.BackColor=$surface; Put $missionPage $catalogDownload 359 8 195 32
$null=Label $missionPage 'Buscar:' 16 52 75 24
$catalogSearch=New-Object Windows.Forms.TextBox; $catalogSearch.BackColor=$dark; $catalogSearch.ForeColor=[Drawing.Color]::WhiteSmoke; Put $missionPage $catalogSearch 92 49 462 28
$catalogStatus=Label $missionPage 'Sin catalogo. Descarga manual desde Tarkov.dev.' 16 83 950 40; $catalogStatus.ForeColor=$muted
$missionList=New-List $missionPage 16 125 960 160 @(@{Nombre='Mision (EN)';Ancho=285},@{Nombre='Comerciante';Ancho=155},@{Nombre='Mapa';Ancho=155},@{Nombre='Objetivos';Ancho=80},@{Nombre='ID';Ancho=205})
$missionList.Anchor='Top, Left'
$objectiveTitle=Label $missionPage 'OBJETIVOS DEL CATALOGO / SIN ESTADO DE PROGRESO' 16 291 950 24; $objectiveTitle.ForeColor=$gold
$objectiveBox=New-Object Windows.Forms.TextBox; $objectiveBox.Multiline=$true; $objectiveBox.ReadOnly=$true; $objectiveBox.ScrollBars='Vertical'; $objectiveBox.BackColor=$dark; $objectiveBox.ForeColor=[Drawing.Color]::WhiteSmoke; Put $missionPage $objectiveBox 16 317 960 116
$catalogNote=Label $missionPage 'Datos publicos de Tarkov.dev. No representan misiones activas ni progreso personal. Seasonal actual no equivale a temporadas archivadas.' 16 440 950 42; $catalogNote.ForeColor=$muted
function Selected-CatalogMode { switch ($catalogMode.SelectedIndex) {1 {'pvp-season'} 2 {'pve'} default {'regular'}} }
function Render-Catalog {
    $mode=Selected-CatalogMode; $oldId=''; if ($missionList.SelectedItems.Count -eq 1 -and $script:renderedCatalogMode -ceq $mode) {$oldId=[string]$missionList.SelectedItems[0].Tag}; $script:renderedCatalogMode=$mode; $script:catalogRows=@{}; $objectiveBox.Clear(); $missionList.BeginUpdate()
    try {
        $missionList.Items.Clear()
        if (!$script:catalogs.ContainsKey($mode)) { $catalogStatus.Text='Sin catalogo local. '+[string]$script:catalogMessages[$mode]; return }
        $doc=$script:catalogs[$mode]; $q=$catalogSearch.Text.Trim(); $shown=0
        foreach ($m in @($doc.Misiones | Sort-Object Nombre)) {
            $searchable=('{0} {1} {2} {3}' -f $m.Nombre,$m.Comerciante,$m.Mapa,$m.Id)
            if ($q -and $searchable.IndexOf($q,[StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
            $script:catalogRows[$m.Id]=$m
            Add-ListRow $missionList @($m.Nombre,$m.Comerciante,$m.Mapa,[string]@($m.Objetivos).Count,$m.Id) $m.Id; $shown++
        }
        if ($oldId -and $script:catalogRows.ContainsKey($oldId)) {foreach($item in $missionList.Items){if($item.Tag -ceq $oldId){$item.Selected=$true; break}}}
        $catalogStatus.Text=('Misiones: {0}/{1} | Objetivos: {2} | Descripciones pendientes: {3}' -f $shown,@($doc.Misiones).Count,$doc.Objetivos,$doc.DescripcionesPendientes)+"`r`n"+('UTC: '+$doc.CapturadoUTC+' | '+[string]$script:catalogMessages[$mode])
    } finally { $missionList.EndUpdate() }
}
function Load-CatalogMode {
    $mode=Selected-CatalogMode
    if (!$script:catalogs.ContainsKey($mode)) {
        try { $doc=& $catalogWorker 'Load' $mode $catalogFolder; if($doc){$script:catalogs[$mode]=$doc} }
        catch { Render-Catalog; $catalogStatus.Text='Cache no disponible: '+$_.Exception.Message; return }
    }
    Render-Catalog
    if ($null -ne $progressCycle) { Render-Progress }
}
$catalogMode.Add_SelectedIndexChanged({ Load-CatalogMode })
$catalogSearch.Add_TextChanged({ Render-Catalog })
$missionList.Add_SelectedIndexChanged({
    $objectiveBox.Clear()
    if ($missionList.SelectedItems.Count -ne 1) { return }
    $m=$script:catalogRows[[string]$missionList.SelectedItems[0].Tag]; if (!$m) { return }
    $lines=@($m.Nombre,('Comerciante: '+$m.Comerciante+' | Mapa: '+$m.Mapa),'')
    foreach ($o in @($m.Objetivos)) {
        $flags=@(); if($null -ne $o.Cantidad){$flags+=('Cantidad: '+$o.Cantidad)}; if($o.Opcional -eq $true){$flags+='Opcional'}; if($o.FIR -eq $true){$flags+='Found in Raid'}; if(@($o.Mapas).Count -gt 0){$flags+=('Mapas: '+($o.Mapas -join ', '))}
        $lines+=@('- '+$o.Descripcion,('  '+$o.Tipo+' | '+($flags -join ' | ')),'')
    }
    $objectiveBox.Text=$lines -join "`r`n"
})
function Start-CatalogFetch15([string]$mode) {
    if ($script:catalogJob -or $script:closing) {return}
    $script:catalogAttempt[$mode]=[datetimeoffset]::UtcNow
    $script:catalogMessages[$mode]='Descargando...'
    try {
        $script:catalogJob=[PowerShell]::Create(); $script:catalogFetchMode=$mode
        [void]$script:catalogJob.AddScript($catalogWorker.ToString()).AddArgument('Fetch').AddArgument($mode).AddArgument($catalogFolder)
        $script:catalogAsync=$script:catalogJob.BeginInvoke(); $catalogDownload.Enabled=$false
        if ((Selected-CatalogMode) -ceq $mode) {Render-Catalog}
    } catch {
        if($script:catalogJob){$script:catalogJob.Dispose()}; $script:catalogJob=$null; $script:catalogAsync=$null
        $script:catalogMessages[$mode]='No se pudo iniciar: '+$_.Exception.Message; $catalogDownload.Enabled=$true
        Render-Catalog
    }
}
$catalogDownload.Add_Click({
    if ($script:catalogJob) { return }
    $mode=Selected-CatalogMode
    $answer=[Windows.Forms.MessageBox]::Show($form,('Descargar datos publicos del modo '+$mode+' desde json.tarkov.dev? No se envian logs, identidades ni progreso.'),'Catalogo de misiones',[Windows.Forms.MessageBoxButtons]::YesNo)
    if($answer -eq [Windows.Forms.DialogResult]::Yes){Start-CatalogFetch15 $mode}
})
function Get-CatalogDiagnostics15 {
    $lines=@(('CATALOGOS 15 | Auto: '+$(if($script:catalogAuto){'activo (24 h; reintento 15 min)'}else{'desactivado'})))
    foreach ($mode in $script:catalogModes) {
        $doc=$script:catalogs[$mode]
        $info=if($doc){'{0} misiones | UTC {1}' -f @($doc.Misiones).Count,$doc.CapturadoUTC}else{'sin cache'}
        $lines+=($mode+': '+$info+' | '+[string]$script:catalogMessages[$mode])
    }
    $lines+='Referencias de otros modos: solo nombres por ID; no prueban objetivos, estado ni ciclo.'
    return ($lines -join "`r`n")
}
$catalogTimer=New-Object Windows.Forms.Timer; $catalogTimer.Interval=1000
$catalogTimer.Add_Tick({
    if ($script:closing) {return}
    if ($script:catalogJob) {
        if (!$script:catalogAsync.IsCompleted) {return}
        $mode=$script:catalogFetchMode
        try {
            $output=@($script:catalogJob.EndInvoke($script:catalogAsync)); if($output.Count -ne 1 -or $script:catalogJob.HadErrors -or $output[0].Modo -cne $mode){throw 'Respuesta de catalogo no valida.'}
            $script:catalogs[$mode]=$output[0]; $script:catalogMessages[$mode]='Actualizado / version guardada'
        } catch { $script:catalogMessages[$mode]='Descarga no confirmada; cache anterior conservada si existe. '+$_.Exception.Message }
        finally { $script:catalogJob.Dispose(); $script:catalogJob=$null; $script:catalogAsync=$null; $catalogDownload.Enabled=$true; $script:catalogAttempt[$mode]=[datetimeoffset]::UtcNow }
        try { if ((Selected-CatalogMode) -ceq $mode) {Render-Catalog}; Update-Activity; Render-Progress; if($mode -ceq 'regular'){Refresh-Captures}; Refresh-Consolidated } catch { $script:catalogMessages[$mode]+=' | Vista pendiente de refresco' }
    }
    if (!$script:catalogAuto -or $script:paused -or $script:catalogJob) {return}
    $now=[datetimeoffset]::UtcNow
    foreach ($mode in $script:catalogModes) {
        if ($script:catalogAttempt.ContainsKey($mode) -and ($now-$script:catalogAttempt[$mode]).TotalMinutes -lt 15) {continue}
        if (Test-CatalogDue15 $script:catalogs[$mode] $now) {Start-CatalogFetch15 $mode; break}
    }
})
function Catalog-ActivityName([string]$mode,[string]$id) {
    $key=if($mode -ceq 'Regular'){'regular'}elseif($mode -ceq 'PvpSeason'){'pvp-season'}else{''}
    return (Resolve-CatalogName15 $script:catalogs $key $id)
}
foreach($mode in $script:catalogModes) {
    try { $doc=& $catalogWorker 'Load' $mode $catalogFolder; if($doc){$script:catalogs[$mode]=$doc; $script:catalogMessages[$mode]='Cache local'} }
    catch { $script:catalogMessages[$mode]='Cache no utilizable: '+$_.Exception.Message }
}
$catalogMode.SelectedIndex=0

# Progress view: read-only; foreign-mode labels are reference names only, not objectives.
$null=Label $progressPage 'Ciclo:' 16 13 75 26
$progressCycle=New-Object Windows.Forms.ComboBox; $progressCycle.DropDownStyle='DropDownList'; Put $progressPage $progressCycle 92 10 450 28
$null=Label $progressPage 'Buscar:' 16 52 75 24
$progressSearch=New-Object Windows.Forms.TextBox; $progressSearch.BackColor=$dark; $progressSearch.ForeColor=[Drawing.Color]::WhiteSmoke; Put $progressPage $progressSearch 92 49 300 28
$progressInclude=New-Object Windows.Forms.CheckBox; $progressInclude.Text='Incluir catalogo sin evidencia'; Put $progressPage $progressInclude 405 48 285 29
$progressSummary=Label $progressPage 'Esperando base historica verificada...' 16 83 950 48; $progressSummary.ForeColor=$muted
$progressList=New-List $progressPage 16 138 960 160 @(@{Nombre='Mision (catalogo actual)';Ancho=225},@{Nombre='Ultimo evento historico';Ancho=180},@{Nombre='Acept.';Ancho=55},@{Nombre='Fall.';Ancho=55},@{Nombre='Compl.';Ancho=60},@{Nombre='Categoria';Ancho=170},@{Nombre='Mapa';Ancho=110},@{Nombre='ID';Ancho=205})
$progressList.Anchor='Top, Left'
$progressTitle=Label $progressPage 'EVIDENCIA / OBJETIVOS DE REFERENCIA' 16 305 950 24; $progressTitle.ForeColor=$gold
$progressDetail=New-Object Windows.Forms.TextBox; $progressDetail.Multiline=$true; $progressDetail.ReadOnly=$true; $progressDetail.ScrollBars='Vertical'; $progressDetail.BackColor=$dark; $progressDetail.ForeColor=[Drawing.Color]::WhiteSmoke; Put $progressPage $progressDetail 16 331 960 100
$progressNote=Label $progressPage 'Vista historica provisional. [Ref.] = nombre de otro modo. Sin evidencia no implica pendiente. Catalogo actual no verificado para ciclos pasados.' 16 440 950 42; $progressNote.ForeColor=$muted
$script:progressCycles=@(); $script:progressRows=@{}; $script:progressBusy=$false; $script:progressSignature=''
function Render-Progress {
    if ($script:progressBusy) { return }
    $progressList.BeginUpdate()
    try {
        $selectedMission=''; if ($progressList.SelectedItems.Count -eq 1) { $selectedMission=[string]$progressList.SelectedItems[0].Tag }
        $progressList.Items.Clear(); $progressDetail.Clear(); $script:progressRows=@{}
        if ($progressCycle.SelectedIndex -lt 0 -or $progressCycle.SelectedIndex -ge $script:progressCycles.Count) { $progressSummary.Text='Sin base historica verificada. Consultar Temporadas.'; return }
        $c=$script:progressCycles[$progressCycle.SelectedIndex]; $mode=if($c.Modo -ceq 'Regular'){'regular'}else{'pvp-season'}
        $catalogIndex=@{}
        if ($script:catalogs.ContainsKey($mode)) {
            foreach ($m in @($script:catalogs[$mode].Misiones)) {
                if ($catalogIndex.ContainsKey([string]$m.Id)) { throw 'ID de catalogo duplicado.' }; $catalogIndex[[string]$m.Id]=$m
            }
        }
        $evidence=@{}; foreach ($row in @($c.Misiones)) { $evidence[[string]$row.Id]=$row }
        $ids=@($evidence.Keys); if ($progressInclude.Checked) { $ids=@($ids+@($catalogIndex.Keys) | Sort-Object -Unique) }
        $unknown=0; foreach ($id in $evidence.Keys) { if (!$catalogIndex.ContainsKey($id)) {$unknown++} }
        $q=$progressSearch.Text.Trim()
        $renderRows=@(foreach ($id in $ids) {
            $m=$catalogIndex[$id]; $e=$evidence[$id]; $name=if($m -and $m.Nombre -notlike 'Sin nombre:*'){[string]$m.Nombre}else{Resolve-CatalogName15 $script:catalogs $mode $id}; $map=if($m){[string]$m.Mapa}else{'-'}
            $trader=if($m){[string]$m.Comerciante}else{''}
            $state=if($e){[string]$e.Ultimo}else{'Sin evidencia'}
            $cat=if($e){[string]$e.Categoria}else{'Solo catalogo'}
            if ($q -and ("$name $map $trader $id $state $cat").IndexOf($q,[StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
            [pscustomobject]@{Id=$id;Nombre=$name;Mapa=$map;Ultimo=$state;Categoria=$cat;E=$e;M=$m}
        })
        foreach ($row in @($renderRows | Sort-Object Nombre)) {
            $script:progressRows[$row.Id]=$row
            $a=if($row.E){[string]$row.E.Aceptadas}else{'-'}; $f=if($row.E){[string]$row.E.Fallidas}else{'-'}; $co=if($row.E){[string]$row.E.Completadas}else{'-'}
            Add-ListRow $progressList @($row.Nombre,$row.Ultimo,$a,$f,$co,$row.Categoria,$row.Mapa,$row.Id) $row.Id
        }
        $catalogText=if($catalogIndex.Count){'Sin correspondencia: '+$unknown+' | Catalogo actual: '+$catalogIndex.Count}else{'Sin catalogo local de este modo; referencias por ID si existen.'}
        $progressSummary.Text=('Eventos en vista: {0} | IDs con evidencia: {1} | Mostrados: {2} | {3}' -f $c.Total,$evidence.Count,$renderRows.Count,$catalogText)+"`r`n"+('Estado del ciclo: '+$c.Estado+$(if($c.Estado -ceq 'Activo confirmado'){' | Candidatos del Core por identidad y fecha UTC; no persistidos.'}elseif($c.Estado -ceq 'Sin ciclo verificado'){' | Solo eventos fuera de base; puede abarcar resets. No es progreso actual.'}else{' | Solo claves de base; sin bandeja.'}))
        if ($selectedMission -and $script:progressRows.ContainsKey($selectedMission)) { foreach ($item in $progressList.Items) { if ($item.Tag -ceq $selectedMission) { $item.Selected=$true; break } } }
    } catch { $progressList.Items.Clear(); $progressDetail.Clear(); $script:progressRows=@{}; $progressSummary.Text='Vista de progreso no confirmada: '+$_.Exception.Message }
    finally { $progressList.EndUpdate() }
}
function Update-Progress {
    $signature=if ($script:cycleData -and $script:cycleData.Disponible) {$script:cycleData.HashEvidencia+'|'+$script:cycleData.HashRegistro}else{''}
    if ($signature -ceq $script:progressSignature -and $signature) { return }
    $script:progressSignature=$signature; $oldId=''
    if ($progressCycle.SelectedIndex -ge 0 -and $progressCycle.SelectedIndex -lt $script:progressCycles.Count) { $oldId=[string]$script:progressCycles[$progressCycle.SelectedIndex].Id }
    $script:progressBusy=$true
    try {
        $progressCycle.Items.Clear(); $script:progressCycles=@()
        if ($signature) { $script:progressCycles=@($script:cycleData.Historial)+@($script:cycleData.FueraDeCiclo) }
        $selected=0
        for($j=0;$j -lt $script:progressCycles.Count;$j++) {
            $c=$script:progressCycles[$j]; [void]$progressCycle.Items.Add($c.Nombre)
            if ($c.Id -ceq $oldId) {$selected=$j}
        }
        if ($script:progressCycles.Count) { $progressCycle.SelectedIndex=$selected }
    } finally { $script:progressBusy=$false }
    Render-Progress
    Refresh-Captures
}
$progressCycle.Add_SelectedIndexChanged({ Render-Progress })
$progressSearch.Add_TextChanged({ Render-Progress })
$progressInclude.Add_CheckedChanged({ Render-Progress })
$progressList.Add_SelectedIndexChanged({
    $progressDetail.Clear()
    if ($progressList.SelectedItems.Count -ne 1) { return }
    $row=$script:progressRows[[string]$progressList.SelectedItems[0].Tag]; if (!$row) { return }
    $lines=@($row.Nombre,('ID: '+$row.Id))
    if ($row.E) {
        $e=$row.E; $lines+=@(('Ultimo evento: '+$e.Ultimo+' | '+$e.Fecha),('Orden: '+$e.OrdenTemporal+' | '+$e.Categoria),'Eventos registrados (orden de almacenamiento; no necesariamente cronologico):')
        foreach ($ev in @($e.Eventos)) { $lines+=@(('  '+$ev.FechaLog+' | '+$ev.Estado)) }
    } else { $lines+=@('No hay evidencia en la base seleccionada.') }
    if ($row.M) { $lines+=@('','OBJETIVOS DEL CATALOGO ACTUAL (no se verifica su progreso):'); foreach ($o in @($row.M.Objetivos)) { $lines+=@('- '+$o.Descripcion) } }
    $progressDetail.Text=$lines -join "`r`n"
})

# Import an explicitly selected manual snapshot, bound only to the verified Regular cycle.
$captureFolder=Join-Path $env:LOCALAPPDATA 'TarkoideCapturasPreview'
$script:captureDoc=$null; $script:captureView=$null; $script:captureSaved=$false; $script:captureLoadedPath=''; $script:captureRows=@{}
$captureLoad=New-Object Windows.Forms.Button; $captureLoad.Text='Cargar JSON de capturas'; $captureLoad.FlatStyle='Flat'; $captureLoad.BackColor=$surface; Put $capturePage $captureLoad 16 10 210 32
$captureSave=New-Object Windows.Forms.Button; $captureSave.Text='Guardar observaciones'; $captureSave.FlatStyle='Flat'; $captureSave.BackColor=$surface; $captureSave.Enabled=$false; Put $capturePage $captureSave 235 10 205 32
$captureKind=New-Object Windows.Forms.ComboBox; $captureKind.DropDownStyle='DropDownList'; [void]$captureKind.Items.Add('SIDE'); [void]$captureKind.Items.Add('STORY'); Put $capturePage $captureKind 455 12 120 28; $captureKind.SelectedIndex=0
$captureSearch=New-Object Windows.Forms.TextBox; $captureSearch.BackColor=$dark; $captureSearch.ForeColor=[Drawing.Color]::WhiteSmoke; Put $capturePage $captureSearch 16 51 420 28
$null=Label $capturePage 'Buscar por nombre, comerciante, mapa o capitulo' 448 53 360 27
$captureSummary=Label $capturePage 'Selecciona el JSON de observaciones. Requiere catalogo y ciclo Permanente verificados.' 16 85 950 56; $captureSummary.ForeColor=$muted
$captureList=New-List $capturePage 16 145 960 180 @(); $captureList.Anchor='Top, Left'
$captureDetail=New-Object Windows.Forms.TextBox; $captureDetail.Multiline=$true; $captureDetail.ReadOnly=$true; $captureDetail.ScrollBars='Vertical'; $captureDetail.BackColor=$dark; $captureDetail.ForeColor=[Drawing.Color]::WhiteSmoke; Put $capturePage $captureDetail 16 333 960 90
$captureNote=Label $capturePage 'Evidencia manual fechada, no estado actual. STORY separado. Core y ciclos sin cambios; sin enviar datos.' 16 440 950 42; $captureNote.ForeColor=$muted
function Get-CaptureCycle {
    if (!$script:cycleData -or !$script:cycleData.Disponible) { throw 'Ciclo sin verificar.' }
    $cycles=@($script:cycleData.Historial | Where-Object {$_.Modo -ceq 'Regular'})
    if ($cycles.Count -ne 1 -or $cycles[0].Id -cnotmatch '^[0-9a-f]{32}$') { throw 'Ciclo Permanente no identificado.' }
    return $cycles[0]
}
function Capture-Path($cycle) { Join-Path $captureFolder ($cycle.Id+'-captura-v1.json') }
function Render-Captures {
    $captureList.BeginUpdate()
    try {
        $captureList.Items.Clear(); $captureList.Columns.Clear(); $captureDetail.Clear(); $script:captureRows=@{}; $captureSave.Enabled=$false
        if (!$script:captureView) { return }
        $v=$script:captureView; $q=$captureSearch.Text.Trim(); $i=0
        if ($captureKind.SelectedIndex -eq 1) {
            foreach ($col in @(@{N='Capitulo';W=150},@{N='Tipo';W=90},@{N='Objetivo observado';W=460},@{N='Estado';W=180})) { [void]$captureList.Columns.Add([string]$col.N,[int]$col.W) }
            foreach ($r in @($v.Historia)) {
                if ($q -and ("$($r.Capitulo) $($r.Descripcion) $($r.Detalle)").IndexOf($q,[StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
                $tag=[string]$i; $i++; $script:captureRows[$tag]=$r; Add-ListRow $captureList @($r.Capitulo,$r.Tipo,$r.Descripcion,$r.Estado) $tag
            }
        } else {
            foreach ($col in @(@{N='Mision observada';W=225},@{N='Comerciante';W=100},@{N='Mapa';W=130},@{N='% captura';W=80},@{N='Ultimo evento historico';W=150},@{N='Vinculo';W=250})) { [void]$captureList.Columns.Add([string]$col.N,[int]$col.W) }
            foreach ($r in @($v.Filas | Sort-Object Nombre)) {
                if ($q -and ("$($r.Nombre) $($r.Comerciante) $($r.Mapa) $($r.Id) $($r.Vinculo)").IndexOf($q,[StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
                $tag=[string]$i; $i++; $script:captureRows[$tag]=$r; Add-ListRow $captureList @($r.Nombre,$r.Comerciante,$r.Mapa,([string]$r.Porcentaje+'%'),$r.Ultimo,$r.Vinculo) $tag
            }
        }
        $saveText=if ($script:captureSaved) {'Guardada localmente'} else {'Vista previa; sin guardar'}
        $captureSummary.Text=('Permanente | Fecha de captura: '+$v.FechaLocal+' | '+$saveText)+"`r`n"+('SIDE: {0} | Vinculadas: {1} | Revisar: {2} | STORY: {3} objetivos | Mostrados: {4}' -f $v.Filas.Count,$v.Vinculadas,($v.Filas.Count-$v.Vinculadas),$v.Historia.Count,$i)
        $captureSave.Enabled=(!$script:captureSaved -and !$AuditarHistorico)
    } finally { $captureList.EndUpdate() }
}
function Refresh-Captures {
    $script:captureView=$null
    try {
        $c=Get-CaptureCycle; $path=Capture-Path $c
        if ([IO.File]::Exists($path)) {
            $saved=ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($path,[Text.Encoding]::UTF8))
            if ($saved.Esquema -ne 1 -or $saved.Tipo -cne 'Captura local vinculada' -or $saved.CicloID -cne $c.Id -or $saved.HuellaPerfil -cne $c.HuellaPerfil) { throw 'Archivo local no coincide con ciclo e identidad.' }
            $script:captureDoc=$saved.Observaciones; $script:captureSaved=$true; $script:captureLoadedPath=$path
        } elseif ($script:captureSaved) { $script:captureDoc=$null; $script:captureSaved=$false; $script:captureLoadedPath='' }
        if (!$script:captureDoc) { $captureSummary.Text='Selecciona el JSON de capturas de Permanente.'; Render-Captures; return }
        if (!$script:catalogs.ContainsKey('regular')) { throw 'Descarga primero el catalogo Permanente.' }
        $v=Resolve-Capture $script:captureDoc $c $script:catalogs['regular']
        if ($script:captureSaved) {
            $oldLinks=@($saved.Vinculos); if ($oldLinks.Count -ne $v.Filas.Count) { throw 'Vinculos guardados incompletos.' }
            for ($i=0;$i -lt $oldLinks.Count;$i++) {
                $a=$oldLinks[$i]; $b=$v.Filas[$i]
                if ($a.Nombre -cne $b.Nombre -or $a.Comerciante -cne $b.Comerciante -or [string]$a.Id -cne [string]$b.Id) { throw 'El catalogo cambio los vinculos. Archivo guardado intacto; requiere revision.' }
            }
        }
        $script:captureView=$v; Render-Captures
    } catch { $script:captureView=$null; $captureSummary.Text='Capturas sin verificar: '+$_.Exception.Message; Render-Captures }
}
$captureKind.Add_SelectedIndexChanged({ Render-Captures })
$captureSearch.Add_TextChanged({ Render-Captures })
$captureList.Add_SelectedIndexChanged({
    $captureDetail.Clear(); if ($captureList.SelectedItems.Count -ne 1) { return }
    $r=$script:captureRows[[string]$captureList.SelectedItems[0].Tag]; if (!$r) { return }
    if ($captureKind.SelectedIndex -eq 1) { $captureDetail.Text=(@($r.Capitulo,$r.Descripcion,$r.Detalle,$r.Estado,$r.Fuente) -join "`r`n") }
    else {
        $lines=@($r.Nombre,('ID: '+$r.Id+' | '+$r.Vinculo),('Activa en captura: '+$r.Porcentaje+'% | '+$script:captureView.FechaLocal),('Ultimo evento historico: '+$r.Ultimo+' | '+$r.FechaEvento),$r.Fuente)
        if ($r.DetalleObjetivos) {
            $lines+=@('',('Objetivos observados: '+$r.DetalleObjetivos.FechaLocal),$r.DetalleObjetivos.Fuente)
            foreach ($o in @($r.DetalleObjetivos.Objetivos)) {
                $count=if ($null -ne $o.Requerido) {' | '+$o.Actual+'/'+$o.Requerido} else {''}
                $lines+=('- '+$o.Descripcion+' | '+$o.Estado+$count)
            }
        }
        $lines+=@('','No se resuelve precedencia ni se estima progreso actual.')
        $captureDetail.Text=$lines -join "`r`n"
    }
})
$captureLoad.Add_Click({
    $dialog=New-Object Windows.Forms.OpenFileDialog; $dialog.Filter='JSON de observaciones (*.json)|*.json'; $dialog.CheckFileExists=$true; $dialog.Multiselect=$false
    try {
        $c=Get-CaptureCycle
        if ([IO.File]::Exists((Capture-Path $c))) { throw 'Este ciclo ya tiene una captura guardada. Esta version no la reemplaza.' }
        if ($dialog.ShowDialog($form) -ne [Windows.Forms.DialogResult]::OK) { return }
        if ((Get-Item -LiteralPath $dialog.FileName).Length -gt 2000000) { throw 'JSON demasiado grande.' }
        $d=ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($dialog.FileName,[Text.Encoding]::UTF8))
        if (!$script:catalogs.ContainsKey('regular')) { throw 'Descarga primero el catalogo Permanente.' }
        $v=Resolve-Capture $d $c $script:catalogs['regular']
        $script:captureDoc=$d; $script:captureView=$v; $script:captureSaved=$false; Render-Captures
    } catch { [void][Windows.Forms.MessageBox]::Show($_.Exception.Message,'Capturas') } finally { $dialog.Dispose() }
})
$captureSave.Add_Click({
    $tmp=$null
    try {
        if ($AuditarHistorico -or !$script:captureView -or $script:captureSaved) { return }
        $c=Get-CaptureCycle; $path=Capture-Path $c
        $v=Resolve-Capture $script:captureDoc $c $script:catalogs['regular']
        if ([IO.File]::Exists($path)) { throw 'Ya existe una captura para este ciclo.' }
        $answer=[Windows.Forms.MessageBox]::Show($form,('Confirmas que las capturas pertenecen a Permanente, huella '+$c.HuellaPerfil.Substring(0,12)+' y fecha '+$v.FechaLocal+'? Se conservaran tambien las filas sin vinculo. No se modificara Core ni ciclos.'),'Guardar evidencia manual',[Windows.Forms.MessageBoxButtons]::YesNo,[Windows.Forms.MessageBoxIcon]::Question,[Windows.Forms.MessageBoxDefaultButton]::Button2)
        if ($answer -ne [Windows.Forms.DialogResult]::Yes) { return }
        # Verify that the real registry and evidence still match the reader's validated view.
        $h1=(Get-FileHash -LiteralPath (Join-Path $Core 'evidencia-v1.json') -Algorithm SHA256).Hash.ToLowerInvariant(); $h2=(Get-FileHash -LiteralPath (Join-Path $Core 'ciclos-v1.json') -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($h1 -cne $script:cycleData.HashEvidencia -or $h2 -cne $script:cycleData.HashRegistro) { throw 'Core o ciclos cambiaron. Releer antes de guardar.' }
        $record=[pscustomobject]@{Esquema=1;Tipo='Captura local vinculada';CicloID=$c.Id;HuellaPerfil=$c.HuellaPerfil;GuardadoUTC=[datetime]::UtcNow.ToString('o');CatalogoUTC=$script:catalogs['regular'].CapturadoUTC;Observaciones=$script:captureDoc;Vinculos=@($v.Filas | Select-Object Nombre,Comerciante,Id,Vinculo)}
        [void][IO.Directory]::CreateDirectory($captureFolder); $tmp=Join-Path $captureFolder ([guid]::NewGuid().ToString('N')+'.tmp')
        [IO.File]::WriteAllText($tmp,(ConvertTo-Json -InputObject $record -Depth 12),(New-Object Text.UTF8Encoding($false)))
        [IO.File]::Move($tmp,$path); Refresh-Captures
    } catch { [void][Windows.Forms.MessageBox]::Show($_.Exception.Message,'Capturas') } finally { if ($tmp -and [IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) } }
})

# Consolidation is a separate view. It consumes only verified cycle base and persisted capture.
$null=Label $consolidatedPage 'Ciclo:' 16 13 75 24
$consolidatedCycle=New-Object Windows.Forms.ComboBox; $consolidatedCycle.DropDownStyle='DropDownList'; Put $consolidatedPage $consolidatedCycle 92 10 350 28
$consolidatedInclude=New-Object Windows.Forms.CheckBox; $consolidatedInclude.Text='Incluir solo catalogo'; Put $consolidatedPage $consolidatedInclude 455 10 250 28
$null=Label $consolidatedPage 'Buscar:' 16 52 75 24
$consolidatedSearch=New-Object Windows.Forms.TextBox; $consolidatedSearch.BackColor=$dark; $consolidatedSearch.ForeColor=[Drawing.Color]::WhiteSmoke; Put $consolidatedPage $consolidatedSearch 92 49 350 28
$consolidatedFilter=New-Object Windows.Forms.ComboBox; $consolidatedFilter.DropDownStyle='DropDownList'; Put $consolidatedPage $consolidatedFilter 455 49 250 28
foreach($s in @('Todos los estados','Activa observada','Aceptada registrada','Entregada registrada','Fallo registrado','Revisar (todos)','Desconocido')) { [void]$consolidatedFilter.Items.Add($s) }; $consolidatedFilter.SelectedIndex=0
$consolidatedSummary=Label $consolidatedPage 'Esperando evidencia verificada...' 16 85 950 64; $consolidatedSummary.ForeColor=$muted
$consolidatedList=New-List $consolidatedPage 16 151 960 150 @(@{Nombre='Mision (catalogo actual)';Ancho=220},@{Nombre='Estado derivado';Ancho=170},@{Nombre='% captura';Ancho=78},@{Nombre='Fuente';Ancho=120},@{Nombre='Comerciante';Ancho=105},@{Nombre='Mapa';Ancho=125},@{Nombre='ID';Ancho=205}); $consolidatedList.Anchor='Top, Left'
$consolidatedDetail=New-Object Windows.Forms.TextBox; $consolidatedDetail.Multiline=$true; $consolidatedDetail.ReadOnly=$true; $consolidatedDetail.ScrollBars='Vertical'; $consolidatedDetail.BackColor=$dark; $consolidatedDetail.ForeColor=[Drawing.Color]::WhiteSmoke; Put $consolidatedPage $consolidatedDetail 16 309 960 100
$consolidatedNote=Label $consolidatedPage 'Vista derivada provisional. % = observacion fechada, no en vivo. [Ref.] = nombre de otro modo. Ciclo abierto: candidatos sin asignar. STORY en Capturas.' 16 440 950 42; $consolidatedNote.ForeColor=$muted
$script:consolidatedCycles=@(); $script:consolidatedView=$null; $script:consolidatedRows=@{}; $script:consolidatedBusy=$false; $script:consolidatedInfo=''
function Read-ConsolidationCapture($cycle,$catalog) {
    $path=Capture-Path $cycle
    if (![IO.File]::Exists($path)) { return $null }
    if (!$catalog) { throw 'Falta catalogo Permanente para verificar vinculos.' }
    $raw=[IO.File]::ReadAllText($path,[Text.Encoding]::UTF8)
    $saved=ConvertFrom-Json -InputObject $raw
    if ($saved.Esquema -ne 1 -or $saved.Tipo -cne 'Captura local vinculada' -or $saved.CicloID -cne $cycle.Id -or $saved.HuellaPerfil -cne $cycle.HuellaPerfil) { throw 'Captura no coincide con ciclo e identidad.' }
    $v=Resolve-Capture $saved.Observaciones $cycle $catalog
    $oldLinks=@($saved.Vinculos); if ($oldLinks.Count -ne $v.Filas.Count) { throw 'Vinculos guardados incompletos.' }
    for ($i=0;$i -lt $oldLinks.Count;$i++) {
        $a=$oldLinks[$i]; $b=$v.Filas[$i]
        if ($a.Nombre -cne $b.Nombre -or $a.Comerciante -cne $b.Comerciante -or [string]$a.Id -cne [string]$b.Id) { throw 'Vinculos cambiaron; revisar captura.' }
    }
    if ($raw -cne [IO.File]::ReadAllText($path,[Text.Encoding]::UTF8)) { throw 'Captura cambio durante lectura.' }
    return $v
}
function Render-Consolidated {
    if ($script:consolidatedBusy) { return }
    $consolidatedList.BeginUpdate()
    try {
        $selected=''; if($consolidatedList.SelectedItems.Count -eq 1){$selected=[string]$consolidatedList.SelectedItems[0].Tag}
        $consolidatedList.Items.Clear(); $consolidatedDetail.Clear(); $script:consolidatedRows=@{}
        if (!$script:consolidatedView) { $consolidatedSummary.Text=$script:consolidatedInfo; return }
        $v=$script:consolidatedView; $q=$consolidatedSearch.Text.Trim(); $f=[string]$consolidatedFilter.SelectedItem
        $eligible=@($v.Filas | Where-Object {$consolidatedInclude.Checked -or $_.E -or $_.O})
        $rows=@(foreach($r in $eligible) {
            if ($f -ceq 'Revisar (todos)') { if ($r.Estado -notlike 'Revisar *') {continue} }
            elseif ($f -and $f -cne 'Todos los estados' -and $r.Estado -cne $f) {continue}
            if ($q -and ("$($r.Nombre) $($r.Mapa) $($r.Comerciante) $($r.Id) $($r.Estado) $($r.Fuente)").IndexOf($q,[StringComparison]::OrdinalIgnoreCase) -lt 0) {continue}
            $r
        })
        foreach ($r in @($rows|Sort-Object Nombre)) {
            $script:consolidatedRows[$r.Id]=$r
            Add-ListRow $consolidatedList @($r.Nombre,$r.Estado,$r.Porcentaje,$r.Fuente,$r.Comerciante,$r.Mapa,$r.Id) $r.Id
        }
        $review=@($eligible|Where-Object {$_.Estado -like 'Revisar *'}).Count
        $consolidatedSummary.Text=$script:consolidatedInfo+"`r`n"+('Mostradas: {0}/{1} | Revisar estado: {2} | Capturas sin vinculo: {3}' -f $rows.Count,$eligible.Count,$review,$v.SinVinculo)
        if ($selected -and $script:consolidatedRows.ContainsKey($selected)) {foreach($item in $consolidatedList.Items){if($item.Tag -ceq $selected){$item.Selected=$true;break}}}
    } finally { $consolidatedList.EndUpdate() }
}
function Refresh-ConsolidatedData {
    if ($script:consolidatedBusy) { return }
    $script:consolidatedView=$null; $script:consolidatedInfo='Sin ciclo verificado. Consultar Temporadas.'
    try {
        if (!$script:cycleData -or !$script:cycleData.Disponible -or $consolidatedCycle.SelectedIndex -lt 0 -or $consolidatedCycle.SelectedIndex -ge $script:consolidatedCycles.Count) {return}
        $c=$script:consolidatedCycles[$consolidatedCycle.SelectedIndex]
        # A previously validated reader result must still match the on-disk files.
        $p1=Join-Path $Core 'evidencia-v1.json'; $p2=Join-Path $Core 'ciclos-v1.json'
        if ((Local-Hash $p1) -cne $script:cycleData.HashEvidencia -or (Local-Hash $p2) -cne $script:cycleData.HashRegistro) {throw 'Core o ciclos cambiaron. Presiona Leer ahora.'}
        $mode=if($c.Modo -ceq 'Regular'){'regular'}else{'pvp-season'}; $cat=$script:catalogs[$mode]; $cap=$null
        $ct='Sin captura para este modo (v1 solo Permanente).'
        if ($c.Modo -ceq 'Regular') {
            try { $cap=Read-ConsolidationCapture $c $cat; $ct=if($cap){'Captura guardada: '+$cap.FechaLocal}else{'Sin captura guardada'} }
            catch { $ct='Captura no utilizable; consultar Capturas.' }
        }
        $p=Build-Consolidated $c $cat $cap $true ([bool]$ConfirmarHorasCapturas)
        foreach ($row in @($p.Filas)) { if (!$row.M -or $row.M.Nombre -like 'Sin nombre:*') { $row.Nombre=Resolve-CatalogName15 $script:catalogs $mode $row.Id } }
        if ((Local-Hash $p1) -cne $script:cycleData.HashEvidencia -or (Local-Hash $p2) -cne $script:cycleData.HashRegistro) {throw 'Core o ciclos cambiaron durante la lectura.'}
        $script:consolidatedView=$p
        if ($cap -and $ConfirmarHorasCapturas) { $ct+=' | Horas de nombres declaradas; reloj local provisional' }
        $catalogInfo=if($cat){'Catalogo actual'}else{'Sin catalogo local; referencias por ID si existen'}
        $script:consolidatedInfo=('Ciclo: '+$c.Estado+' | Eventos en vista: '+$c.Total+' | '+$catalogInfo)+"`r`n"+$ct
        if ($c.Estado -ceq 'Pendiente de apertura') {$script:consolidatedInfo='Ciclo pendiente de apertura; no se proyecta progreso.'}
    } catch { $script:consolidatedView=$null; $script:consolidatedInfo='Consolidacion no verificada: '+$_.Exception.Message }
    finally { Render-Consolidated }
}
function Refresh-Consolidated {
    if ((Get-VisiblePage) -ne $consolidatedPage) {return}
    $old=''; if($consolidatedCycle.SelectedIndex -ge 0 -and $consolidatedCycle.SelectedIndex -lt $script:consolidatedCycles.Count){$old=[string]$script:consolidatedCycles[$consolidatedCycle.SelectedIndex].Id}
    $script:consolidatedBusy=$true
    try {
        $consolidatedCycle.Items.Clear(); $script:consolidatedCycles=@(); $selected=0
        if($script:cycleData -and $script:cycleData.Disponible){$script:consolidatedCycles=@($script:cycleData.Historial)}
        for($i=0;$i -lt $script:consolidatedCycles.Count;$i++){
            $c=$script:consolidatedCycles[$i]; [void]$consolidatedCycle.Items.Add($c.Nombre); if($c.Id -ceq $old){$selected=$i}
        }
        if($script:consolidatedCycles.Count){$consolidatedCycle.SelectedIndex=$selected}
    } finally {$script:consolidatedBusy=$false}
    Refresh-ConsolidatedData
}
$consolidatedCycle.Add_SelectedIndexChanged({ Refresh-ConsolidatedData })
$consolidatedInclude.Add_CheckedChanged({ Render-Consolidated })
$consolidatedSearch.Add_TextChanged({ Render-Consolidated })
$consolidatedFilter.Add_SelectedIndexChanged({ Render-Consolidated })
$consolidatedList.Add_SelectedIndexChanged({
    $consolidatedDetail.Clear(); if($consolidatedList.SelectedItems.Count -ne 1){return}
    $r=$script:consolidatedRows[[string]$consolidatedList.SelectedItems[0].Tag]; if(!$r){return}
    $lines=@($r.Nombre,('ID: '+$r.Id),('Estado derivado: '+$r.Estado+' | '+$r.Fuente),$r.Motivo)
    if($r.E){$lines+=@('',('Ultimo evento: '+$r.E.Ultimo+' | '+$r.E.Fecha),('Orden: '+$r.E.OrdenTemporal+' | '+$r.E.Categoria),'Eventos de base (orden de almacenamiento):'); foreach($ev in @($r.E.Eventos)){$lines+=('  '+$ev.FechaLog+' | '+$ev.Estado)}}
    if($r.O){
        $stamp=$r.FechaCaptura
        if ($null -ne $r.HoraCaptura) { $stamp=$r.HoraCaptura.ToString('yyyy-MM-dd HH:mm:ss',[Globalization.CultureInfo]::InvariantCulture)+' (nombre declarado; local)' }
        $lines+=@('',('Captura: '+$stamp+' | '+$r.Porcentaje+' observado'),$r.O.Vinculo,$r.O.Fuente)
        if($r.O.DetalleObjetivos){
            $lines+=@(('Objetivos observados: '+$r.O.DetalleObjetivos.FechaLocal),$r.O.DetalleObjetivos.Fuente)
            foreach($o in @($r.O.DetalleObjetivos.Objetivos)){$count=if($null -ne $o.Requerido){' | '+$o.Actual+'/'+$o.Requerido}else{''}; $lines+=('- '+$o.Descripcion+' | '+$o.Estado+$count)}
        }
    }
    if($r.M){$lines+=@('','OBJETIVOS DE REFERENCIA (catalogo actual; no se infiere cumplimiento):');foreach($o in @($r.M.Objetivos)){$lines+=('- '+$o.Descripcion)}}
    $consolidatedDetail.Text=$lines -join "`r`n"
})

# Explicit layout after page sizes settle, avoiding incorrect anchor offsets on hidden tabs.
function Layout-Page {
    $page=Get-VisiblePage; if (!$page) { return }
    $w=[Math]::Max(100,$page.ClientSize.Width-32); $h=$page.ClientSize.Height
    if ($h -lt 300) { return }
    if ($page -eq $homePage) {
        $cards.SetBounds(12,12,($w+8),93); $summary.SetBounds(16,115,$w,43)
        $profileList.SetBounds(16,193,$w,[Math]::Max(60,$h-250)); $homeNote.SetBounds(16,($h-50),$w,44)
    } elseif ($page -eq $activityPage) {
        $activitySummary.SetBounds(16,47,$w,35); $activityList.SetBounds(16,88,$w,[Math]::Max(60,$h-145)); $activityNote.SetBounds(16,($h-50),$w,44)
    } elseif ($page -eq $seasonPage) {
        $seasonTitle.SetBounds(16,12,$w,26); $seasonStatus.SetBounds(16,43,$w,28); $seasonSummary.SetBounds(16,75,$w,48)
        $seasonList.SetBounds(16,128,$w,128); $seasonDetail.SetBounds(16,264,$w,[Math]::Max(42,$h-350))
        $backupButton.SetBounds(16,($h-80),230,32); $wipeButton.SetBounds(254,($h-80),210,32); $seasonNote.SetBounds(16,($h-42),$w,40)
    } elseif ($page -eq $missionPage) {
        $split=[int][Math]::Max(70,($h-200)*0.54); $y=125+$split
        $catalogStatus.SetBounds(16,83,$w,40); $missionList.SetBounds(16,125,$w,$split)
        $objectiveTitle.SetBounds(16,($y+5),$w,24); $objectiveBox.SetBounds(16,($y+30),$w,[Math]::Max(40,$h-$y-79)); $catalogNote.SetBounds(16,($h-45),$w,42)
    } elseif ($page -eq $progressPage) {
        $split=[int][Math]::Max(70,($h-218)*0.52); $y=138+$split
        $progressSummary.SetBounds(16,83,$w,48); $progressList.SetBounds(16,138,$w,$split)
        $progressTitle.SetBounds(16,($y+5),$w,24); $progressDetail.SetBounds(16,($y+30),$w,[Math]::Max(40,$h-$y-79)); $progressNote.SetBounds(16,($h-45),$w,42)
    } elseif ($page -eq $capturePage) {
        $split=[int][Math]::Max(65,($h-220)*0.55); $y=145+$split
        $captureSummary.SetBounds(16,85,$w,56); $captureList.SetBounds(16,145,$w,$split); $captureDetail.SetBounds(16,($y+8),$w,[Math]::Max(40,$h-$y-57)); $captureNote.SetBounds(16,($h-45),$w,42)
    } elseif ($page -eq $consolidatedPage) {
        $split=[int][Math]::Max(65,($h-220)*0.52); $y=151+$split
        $consolidatedSummary.SetBounds(16,85,$w,64); $consolidatedList.SetBounds(16,151,$w,$split); $consolidatedDetail.SetBounds(16,($y+8),$w,[Math]::Max(40,$h-$y-57)); $consolidatedNote.SetBounds(16,($h-45),$w,42)
    } elseif ($page -eq $diag) {
        $settingsTitle.SetBounds(16,12,$w,25); $settingsHint.SetBounds(16,84,$w,45)
        $details.SetBounds(16,135,$w,[Math]::Max(100,$h-151))
    }
}
foreach ($control in @($cards,$summary,$profileList,$homeNote,$activitySummary,$activityList,$activityNote,$seasonList,$details)) { $control.Anchor='Top, Left' }
foreach ($navigation in @($tabs,$homeTabs,$missionTabs)) {
    $navigation.Add_SelectedIndexChanged({ Layout-Page; Refresh-Consolidated })
    $navigation.Add_SizeChanged({ Layout-Page })
}
$settingsCatalog.Add_Click({ $missionTabs.SelectedTab=$missionPage; $tabs.SelectedTab=$missionsRoot; Layout-Page })
$settingsCapture.Add_Click({ $missionTabs.SelectedTab=$capturePage; $tabs.SelectedTab=$missionsRoot; Layout-Page })
$settingsCycles.Add_Click({ $tabs.SelectedTab=$seasonPage; Layout-Page })
foreach ($page in @($homePage,$activityPage,$seasonPage,$missionPage,$progressPage,$capturePage,$consolidatedPage,$diag)) { $page.Add_SizeChanged({ Layout-Page }) }

function Update-Activity {
    if ($script:refreshing -or $null -eq $script:panelData -or $filter.SelectedIndex -lt 0) { return }
    $selected=$script:filterIds[$filter.SelectedIndex]; $data=$script:panelData
    $rows=@($data.Actividad | Where-Object { $selected -ceq '*' -or $_.Id -ceq $selected })
    $activityList.BeginUpdate()
    try {
        $activityList.Items.Clear()
        foreach ($r in @($rows | Select-Object -First 200)) {
            Add-ListRow $activityList @($r.Fecha,(Mode-Label $r.Modo),$r.Evento,(Catalog-ActivityName $r.Modo $r.Mision),$r.Mision,$r.Clasificacion,$r.Huella) $r.Origen
        }
        $activitySummary.Text=('Mostrados: {0}/{1} | Bandeja total: {2} origenes' -f [Math]::Min(200,$rows.Count),$rows.Count,$data.TotalBandeja)
    } finally { $activityList.EndUpdate() }
}
function Clear-Dashboard {
    $script:panelData=$null; $script:refreshing=$true
    try {
        foreach ($c in @($coreCard,$trayCard,$matchCard,$pendingCard)) { $c.Text='-' }
        $profileList.Items.Clear(); $activityList.Items.Clear(); $filter.Items.Clear(); $script:filterIds=@('*','')
        [void]$filter.Items.Add('Todos los perfiles'); [void]$filter.Items.Add('Sin atribuir / conflictos'); $filter.SelectedIndex=0
        $summary.Text='Lectura no confirmada. Consultar Configuracion.'; $activitySummary.Text='Datos no disponibles en esta lectura.'
    } finally { $script:refreshing=$false }
}
function Update-Dashboard($r) {
    if ($null -eq $r.PSObject.Properties['Panel'] -or $null -eq $r.Panel) { Clear-Dashboard; return }
    $d=$r.Panel; $script:panelData=$d; $oldId='*'
    if ($filter.SelectedIndex -ge 0) { $oldId=$script:filterIds[$filter.SelectedIndex] }
    $coreCard.Text=if ($d.CoreDisponible) {[string]$d.TotalCore} else {'-'}
    $trayCard.Text=[string]$d.TotalBandeja; $matchCard.Text=if ($d.CoreDisponible) {[string]$d.Coinciden} else {'-'}
    $pendingCard.Text=[string]$d.SinAtribuir
    $summary.Text=('Sesiones: {0}/{1} | Aplazadas: {2} | Nuevos en bandeja: {3} | Conflictos: {4}' -f $r.SesionesOK,$r.SesionesTotal,$r.Aplazadas,$r.Nuevos,$d.Conflictos)+"`r`n"+$(if($d.CoreDisponible){'Core leido; fuera o identidad nueva: '+$d.FueraCore+' | Incorporados en lectura: '+$r.Importados}else{'Core no disponible; las coincidencias no se pueden verificar.'})
    $script:refreshing=$true; $profileList.BeginUpdate()
    try {
        $profileList.Items.Clear(); $filter.Items.Clear(); $script:filterIds=@('*','')
        [void]$filter.Items.Add('Todos los perfiles'); [void]$filter.Items.Add('Sin atribuir / conflictos')
        foreach ($p in @($d.Perfiles)) {
            $label=Mode-Label $p.Modo; $short=$p.Id.Substring(0,12)
            $known=if($p.Conocido){'Conocida en Core'}elseif($d.CoreDisponible){'Candidata nueva'}else{'Sin verificar'}
            $n=if($d.CoreDisponible){[string]$p.Core}else{'-'}; $m=if($d.CoreDisponible){[string]$p.Coinciden}else{'-'}
            Add-ListRow $profileList @($label,$short,$n,[string]$p.Bandeja,$m,[string]$p.Otros,$known) $p.Id
            $script:filterIds+=@([string]$p.Id); [void]$filter.Items.Add(($label+' | '+$short))
        }
        $i=[Array]::IndexOf($script:filterIds,$oldId); if($i -lt 0){$i=0}; $filter.SelectedIndex=$i
    } finally { $profileList.EndUpdate(); $script:refreshing=$false }
    Update-Activity
}
$filter.Add_SelectedIndexChanged({ Update-Activity })
$profileList.Add_DoubleClick({
    if ($profileList.SelectedItems.Count -eq 1) {
        $i=[Array]::IndexOf($script:filterIds,[string]$profileList.SelectedItems[0].Tag)
        if ($i -ge 0) { $filter.SelectedIndex=$i; $homeTabs.SelectedTab=$activityPage; $tabs.SelectedTab=$homeRoot; Layout-Page }
    }
})
$timer = New-Object Windows.Forms.Timer; $timer.Interval=250
function Start-Read([bool]$manual) {
    if ($script:job -or $script:closing) { return }
    try {
        $script:job = [PowerShell]::Create()
        [void]$script:job.AddScript($worker.ToString()).AddArgument($Logs).AddArgument($destino).AddArgument($manual).AddArgument($Desde).AddArgument($Core).AddArgument($Respaldos).AddArgument($false).AddArgument([bool]$IncorporarEventos).AddArgument('').AddArgument([bool]$Autonomo).AddArgument([bool]$AuditarHistorico).AddArgument($CarpetaSync)
        $script:async = $script:job.BeginInvoke()
        $status.Text='Leyendo...'; $status.ForeColor=[Drawing.Color]::Khaki; $read.Enabled=$false
    } catch {
        if ($script:job) { $script:job.Dispose() }; $script:job=$null; $script:async=$null
        $status.Text='No se pudo iniciar el lector'; $status.ForeColor=[Drawing.Color]::LightSalmon
        $read.Enabled=$true; $script:next=[datetime]::Now.AddSeconds($Intervalo)
    }
}
$timer.Add_Tick({
    if ($script:job -and $script:async.IsCompleted) {
        try {
            $output = @($script:job.EndInvoke($script:async))
            if ($output.Count -ne 1 -or $script:job.HadErrors) { throw 'Respuesta no valida.' }
            $r=$output[0]; $status.Text=[string]$r.Estado
            $status.ForeColor=if ($r.Correcto) {[Drawing.Color]::LightGreen} else {[Drawing.Color]::Khaki}
            $details.Text=(Get-CatalogDiagnostics15)+"`r`n`r`n"+[string]$r.Detalle
            Update-Dashboard $r
            Update-Seasons $r
        } catch { $status.Text='Error de ejecucion del lector'; $status.ForeColor=[Drawing.Color]::LightSalmon; $details.Text='No se confirmo la lectura.'; Clear-Dashboard; Clear-Seasons 'Lectura no confirmada.' }
        finally { $script:job.Dispose(); $script:job=$null; $script:async=$null }
        $last.Text='Ultimo intento: '+[datetime]::Now.ToString('HH:mm:ss'); $read.Enabled=$true
        $script:next=[datetime]::Now.AddSeconds($Intervalo)
        if ($script:closing) { $form.Close(); return }
    }
    if ($script:closing) { $countdown.Text='Cerrando al terminar la lectura...'; return }
    if ($script:job) { $countdown.Text='Lectura en curso'; return }
    if ($script:paused) { $countdown.Text='Seguimiento pausado'; return }
    $remaining=[Math]::Max(0,[Math]::Ceiling(($script:next-[datetime]::Now).TotalSeconds))
    $countdown.Text='Proxima lectura: '+$remaining+' s'
    if ($remaining -eq 0) { Start-Read $false }
})
$read.Add_Click({ Start-Read $true })
$pause.Add_Click({ $script:paused=!$script:paused; $pause.Text=if ($script:paused) {'Reanudar'} else {'Pausar'}; if (!$script:paused) { $script:next=[datetime]::Now } })
$open.Add_Click({ if (Test-Path -LiteralPath $destino -PathType Container) { Start-Process explorer.exe -ArgumentList ('"'+$destino+'"') } else { [void][Windows.Forms.MessageBox]::Show('Todavia no hay observaciones guardadas.','Tarkoide') } })
$close.Add_Click({ $form.Close() })
$form.Add_FormClosing({ param($sender,$e)
    if ($script:job -and $e.CloseReason -notin @([Windows.Forms.CloseReason]::WindowsShutDown,[Windows.Forms.CloseReason]::TaskManagerClosing)) {
        $e.Cancel=$true; $script:closing=$true; $read.Enabled=$false; $pause.Enabled=$false; $close.Enabled=$false
    }
})

# Closure assistant. Default operation uses a private copy only.
function Local-Hash([string]$path) { (Get-FileHash -LiteralPath $path -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant() }
function Local-Json([string]$path) { ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($path,[Text.Encoding]::UTF8)) }
function Compact-Local($obj) { ConvertTo-Json -InputObject $obj -Depth 20 -Compress }
function Assert-NoGame {
    if (@(Get-Process -Name 'EscapeFromTarkov' -ErrorAction SilentlyContinue).Count -ne 0) { throw 'Cerrar Tarkov antes del ensayo o archivado.' }
}
function Invoke-WipeFresh {
    Assert-NoGame
    # Same reader as the UI; runs locally, no new console and no Core writes.
    $runner=[PowerShell]::Create()
    try {
        [void]$runner.AddScript($worker.ToString()).AddArgument($Logs).AddArgument($destino).AddArgument($true).AddArgument($Desde).AddArgument($Core).AddArgument($Respaldos)
        $out=@($runner.Invoke())
        if ($runner.HadErrors -or $out.Count -ne 1) { throw 'Lectura nueva no verificable.' }
        $r=$out[0]
    } finally { $runner.Dispose() }
    Assert-NoGame
    if (!$r.Correcto -or !$r.Leido -or !$r.Panel.CoreDisponible -or !$r.Ciclos.Disponible -or $r.SesionesTotal -lt 1 -or $r.Aplazadas -ne 0 -or $r.SesionesOK -ne $r.SesionesTotal) { throw 'Lectura incompleta o ciclos sin verificar. No se permite cerrar.' }
    if ($r.Panel.Conflictos -ne 0 -or $r.Panel.SinAtribuir -ne 0 -or $r.Panel.FueraCore -ne 0 -or $r.Panel.Coinciden -ne $r.Panel.TotalBandeja -or $r.Ciclos.Total -ne $r.Ciclos.TotalBase) { throw 'Hay eventos pendientes o fuera de base. Revisarlos antes de cerrar.' }
    if ($r.Ciclos.Etapa -cne 'Bloqueado: cierre anterior pendiente' -or $r.Ciclos.Activo) { throw 'El cierre no corresponde al estado actual.' }
    Update-Dashboard $r; Update-Seasons $r; $details.Text=[string]$r.Detalle
    return $r
}
function Assert-ClosedRegistry($before,$after) {
    $old=@($before.Ciclos | Where-Object Nombre -ceq 'Seasonal - base anterior')
    $new=@($after.Ciclos | Where-Object Nombre -ceq 'Seasonal - base anterior')
    if ($old.Count -ne 1 -or $new.Count -ne 1 -or $old[0].Estado -cne 'Base provisional' -or $new[0].Estado -cne 'Archivado provisional' -or !$new[0].CierreConfirmadoPorUsuarioUTC -or $new[0].Habilitado -ne $false -or $null -ne $new[0].FinUTC) { throw 'El resultado de archivo no coincide con lo esperado.' }
    # Normalize only the three fields changed by the existing archiving module.
    $new[0].Estado=$old[0].Estado
    $new[0].PSObject.Properties.Remove('CierreConfirmadoPorUsuarioUTC')
    $new[0].PSObject.Properties.Remove('NotaArchivo')
    if ((Compact-Local $before) -cne (Compact-Local $after)) { throw 'Se detectaron otros cambios de registro.' }
}
function Invoke-WipeAction {
    $r=Invoke-WipeFresh
    $evidence=Join-Path $Core 'evidencia-v1.json'; $registry=Join-Path $Core 'ciclos-v1.json'
    $originalEvidence=Local-Hash $evidence; $originalRegistry=Local-Hash $registry
    if ($originalEvidence -cne $r.Ciclos.HashEvidencia -or $originalRegistry -cne $r.Ciclos.HashRegistro) { throw 'Core o registro cambio tras la lectura.' }
    $before=Local-Json $registry
    # All targets below are constructed under a fresh laboratory directory.
        $lab=Join-Path (Join-Path $env:LOCALAPPDATA 'TarkoideWipeLab') ('ensayo-'+[guid]::NewGuid().ToString('N'))
        $localCore=Join-Path $lab 'Core'; $backupRoot=Join-Path $lab 'Respaldos'
        $copyBackup=Join-Path $backupRoot (Split-Path -Leaf $r.Ciclos.Respaldo)
        foreach ($dir in @($localCore,$copyBackup)) { [void][IO.Directory]::CreateDirectory($dir) }
        $target=Join-Path $localCore 'evidencia-v1.json'; $targetRegistry=Join-Path $localCore 'ciclos-v1.json'
        [IO.File]::Copy($evidence,$target); [IO.File]::Copy($registry,$targetRegistry)
        foreach ($name in @('evidencia-v1.json','manifest.json')) {
            $source=Join-Path $r.Ciclos.Respaldo $name; $copy=Join-Path $copyBackup $name
            [IO.File]::Copy($source,$copy)
            if ((Local-Hash $source) -cne (Local-Hash $copy)) { throw 'Copia de respaldo invalida.' }
        }
        if ((Local-Hash $target) -cne $originalEvidence -or (Local-Hash $targetRegistry) -cne $originalRegistry) { throw 'Copia de Core invalida.' }
    Assert-NoGame
    if ((Local-Hash $evidence) -cne $originalEvidence -or (Local-Hash $registry) -cne $originalRegistry) { throw 'Core real cambio; cancelar y revisar.' }
    # The module itself uses the exclusive laboratory Core lock and replaces only the copied cycles JSON.
    $preview=(& $archiveWorker -Almacen $target -Respaldos $backupRoot 6>&1 | Out-String)
    if ((Local-Hash $targetRegistry) -cne $originalRegistry) { throw 'La vista previa modifico el registro.' }
    Assert-NoGame
    if ((Local-Hash $target) -cne $originalEvidence -or (Local-Hash $targetRegistry) -cne $originalRegistry) { throw 'Datos cambiaron antes del cierre.' }
    $result=(& $archiveWorker -Almacen $target -Respaldos $backupRoot -ConfirmarCierre -HashEvidenciaEsperado $originalEvidence -HashRegistroEsperado $originalRegistry 6>&1 | Out-String)
    if ((Local-Hash $target) -cne $originalEvidence) { throw 'La evidencia cambio inesperadamente.' }
    $after=Local-Json $targetRegistry
    Assert-ClosedRegistry $before $after
    if ((Local-Hash $evidence) -cne $originalEvidence -or (Local-Hash $registry) -cne $originalRegistry) { throw 'No se pudo confirmar que el Core real siga intacto.' }
    return ("ENSAYO CORRECTO | Solo copia aislada`r`nCore real y ciclos intactos: SHA-256 correcto.`r`nSeasonal anterior: archivado provisional EN COPIA.`r`nSeasonal siguiente: bloqueado.`r`nCarpeta: $lab`r`n`r`n"+$result)
}
# Real closure is deliberately separate from the laboratory path.
function Invoke-RealClose([string]$declaration) {
    if (!$HabilitarCierreReal -or $declaration -cne 'WIPE CONFIRMADO') { throw 'Cierre real no autorizado.' }
    $r=Invoke-WipeFresh
    $evidence=Join-Path $Core 'evidencia-v1.json'; $registry=Join-Path $Core 'ciclos-v1.json'
    $eh=[string]$r.Ciclos.HashEvidencia; $rh=[string]$r.Ciclos.HashRegistro
    if ((Local-Hash $evidence) -cne $eh -or (Local-Hash $registry) -cne $rh) { throw 'Core o registro cambio tras la lectura.' }
    $before=Local-Json $registry
    Assert-NoGame
    # The embedded archiving module takes the exclusive lock, verifies the expected
    # input hashes and atomically replaces only ciclos-v1.json, retaining its previous bytes.
    $result=(& $archiveWorker -Almacen $evidence -Respaldos $Respaldos -ConfirmarCierre -HashEvidenciaEsperado $eh -HashRegistroEsperado $rh 6>&1 | Out-String)
    # If post-verification fails, do not retry automatically: the write may have happened.
    $lock=[IO.File]::Open((Join-Path $Core 'almacen.lock'),[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    try {
        if ((Local-Hash $evidence) -cne $eh) { throw 'Evidencia cambio; revisar antes de continuar.' }
        Assert-ClosedRegistry $before (Local-Json $registry)
        $copies=@(Get-ChildItem -LiteralPath $Core -File -Filter 'ciclos-antes-archivo-*.json' | Where-Object { (Local-Hash $_.FullName) -ceq $rh })
        if ($copies.Count -lt 1) { throw 'No se encontro una copia anterior identica; revisar.' }
    } finally { $lock.Dispose() }
    return ("CIERRE REAL VERIFICADO | Archivado provisional`r`nEvidencia intacta; copia anterior SHA-256 correcta.`r`nPermanente sin cambios. Seasonal siguiente BLOQUEADO.`r`nNo se deduce la fecha efectiva del wipe.`r`n`r`n"+$result)
}
# Apertura: reutiliza el laboratorio de 54 comprobaciones, nunca el registro real.
function Invoke-OpeningLab {
    Assert-NoGame
    $realEvidence=Join-Path $Core 'evidencia-v1.json'
    $realRegistry=Join-Path $Core 'ciclos-v1.json'
    $eh=Local-Hash $realEvidence; $rh=Local-Hash $realRegistry
    $moduleRoot=Join-Path ([IO.Path]::GetTempPath()) ('Tarkoide-Modulos-Apertura-'+[guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($moduleRoot)
    $sources=@{
        'Tarkoide-Respaldo-PreWipe.ps1' = @'
# Tarkoide Core | Respaldo historico pre-wipe v0.1 | Windows PowerShell 5.1
# No modifica evidencia original, Agent, juego ni servicios externos.
param(
    [string]$Almacen = (Join-Path $env:LOCALAPPDATA 'TarkoideCorePreview\evidencia-v1.json'),
    [string]$Destino = (Join-Path $env:LOCALAPPDATA 'TarkoideBackups'),
    [string]$Etiqueta = 'Kord Breach - pre-cierre'
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$Almacen = [IO.Path]::GetFullPath($Almacen)
if (!(Test-Path -LiteralPath $Almacen -PathType Leaf)) { throw 'No se encontro evidencia-v1.json.' }
$lockPath = Join-Path (Split-Path -Path $Almacen -Parent) 'almacen.lock'
# Mismo bloqueo que Tarkoide-Almacen-Local.ps1. Si esta ocupado, no continuar.
$lock = [IO.File]::Open($lockPath,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
try { $bytes = [IO.File]::ReadAllBytes($Almacen) } finally { $lock.Dispose() }
$texto = [Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF)
$doc = ConvertFrom-Json -InputObject $texto
if ($doc.Esquema -ne 1 -or $doc.Tipo -cne 'Evidencia historica sin ciclo verificado') { throw 'Esquema de evidencia incompatible.' }
$huellas = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
$claves = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
$perfiles = @(foreach ($p in @($doc.Perfiles)) {
    $h = [string]$p.HuellaPerfil; $modo = [string]$p.Modo
    if ($h -cnotmatch '^[0-9a-f]{64}$' -or $modo -cnotin @('Regular','PvpSeason') -or !$huellas.Add($h)) { throw 'Identidad invalida o duplicada.' }
    $eventos = @($p.Eventos)
    foreach ($e in $eventos) {
        if ($e.HuellaPerfil -cne $h -or $e.Modo -cne $modo -or $e.Ciclo -cne 'Sin verificar') { throw 'Evento fuera de su perfil o esquema.' }
        if ([string]$e.MisionID -cnotmatch '^[0-9a-f]{24}$') { throw 'ID de mision invalido.' }
        $estado = switch ([string]$e.Tipo) { '10' {'Aceptada'} '11' {'Fallida'} '12' {'Completada'} default { throw 'Tipo desconocido.' } }
        $clave = '{0}|{1}|{2}|{3}|{4}|{5}' -f $h,$e.Sesion,$e.Archivo,$e.Orden,$e.Tipo,$e.MisionID
        if ($e.Estado -cne $estado -or $e.ClaveOrigen -cne $clave -or !$claves.Add($clave)) { throw 'Evento inconsistente o duplicado.' }
    }
    [pscustomobject][ordered]@{ Modo=$modo; HuellaPerfil=$h; Eventos=$eventos.Count; Ciclo='Sin verificar' }
})
if ($perfiles.Count -eq 0) { throw 'No hay perfiles en el almacen.' }
$sha = [Security.Cryptography.SHA256]::Create()
try { $hash = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','').ToLowerInvariant() } finally { $sha.Dispose() }
$root = [IO.Path]::GetFullPath($Destino)
[void][IO.Directory]::CreateDirectory($root)
$stamp = [datetimeoffset]::UtcNow
$nombre = 'prewipe-' + $stamp.ToString('yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N')
$final = Join-Path $root $nombre
$tmp = Join-Path $root ('.incompleto-' + $nombre)
[void][IO.Directory]::CreateDirectory($tmp)
try {
    $copia = Join-Path $tmp 'evidencia-v1.json'
    [IO.File]::WriteAllBytes($copia,$bytes)
    if ((Get-FileHash -LiteralPath $copia -Algorithm SHA256).Hash.ToLowerInvariant() -cne $hash) { throw 'La copia no coincide con el original leido.' }
    $manifest = [pscustomobject][ordered]@{
        Esquema=1; Tipo='Snapshot de evidencia historica'; Etiqueta=$Etiqueta
        CapturadoUTC=$stamp.ToString('o'); SHA256=$hash; Archivo='evidencia-v1.json'
        TotalEventos=$claves.Count; Perfiles=$perfiles; CiclosConfirmados=$false
        Nota='La etiqueta identifica el respaldo, no asigna temporadas a los eventos. No es una copia completa del personaje.'
    }
    $manifestPath = Join-Path $tmp 'manifest.json'
    [IO.File]::WriteAllText($manifestPath,(ConvertTo-Json -InputObject $manifest -Depth 6),(New-Object Text.UTF8Encoding($false)))
    $check = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($check.SHA256 -cne $hash -or $check.TotalEventos -ne $claves.Count -or @($check.Perfiles).Count -ne $perfiles.Count) { throw 'Manifest inconsistente.' }
    [IO.Directory]::Move($tmp,$final)
} catch {
    # Un directorio incompleto no se considera un respaldo valido.
    throw
}
Write-Host 'TARKOIDE | Respaldo previo al wipe verificado' -ForegroundColor Green
$perfiles | Sort-Object Modo | Select-Object Modo,@{N='Huella';E={$_.HuellaPerfil.Substring(0,12)}},Eventos,Ciclo | Format-Table -AutoSize
Write-Host ('Total respaldado: ' + $claves.Count)
Write-Host 'SHA-256: correcto' -ForegroundColor Green
Write-Host ('Carpeta: ' + $final)
Write-Host 'No se asignaron ciclos ni se modifico el almacen original. No se enviaron datos.' -ForegroundColor Cyan
'@
        'Tarkoide-Preparar-Ciclos.ps1' = @'
# Tarkoide Core | Registro de ciclos v0.1 | Windows PowerShell 5.1
# Crea un registro provisional a partir de un respaldo verificado.
# No activa temporadas, no modifica la evidencia y no envia datos.
param(
    [string]$Almacen = (Join-Path $env:LOCALAPPDATA 'TarkoideCorePreview\evidencia-v1.json'),
    [string]$Respaldos = (Join-Path $env:LOCALAPPDATA 'TarkoideBackups'),
    [string]$Respaldo = ''
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
function Hash-Bytes([byte[]]$bytes) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','').ToLowerInvariant() }
    finally { $sha.Dispose() }
}
function Leer-Json([byte[]]$bytes) {
    ConvertFrom-Json -InputObject ([Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF))
}
function Mostrar-Registro($reg, [string]$ruta) {
    Write-Host 'TARKOIDE | Registro de ciclos' -ForegroundColor Green
    $reg.Ciclos | Select-Object Modo,Nombre,Estado,EventosBase | Format-Table -AutoSize
    Write-Host ('Eventos de base conservados: ' + $reg.TotalBase)
    Write-Host ('Archivo: ' + $ruta)
    Write-Host 'Ciclo nuevo no habilitado. Los eventos nuevos no se asignan automaticamente.' -ForegroundColor Cyan
    Write-Host 'No se modifico la evidencia, el Agent ni Google Sheets.' -ForegroundColor Cyan
}
$Almacen = [IO.Path]::GetFullPath($Almacen)
$root = Split-Path -Path $Almacen -Parent
$ruta = Join-Path $root 'ciclos-v1.json'
if (!(Test-Path -LiteralPath $Almacen -PathType Leaf)) { throw 'No se encontro el almacen.' }
$lock = [IO.File]::Open((Join-Path $root 'almacen.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
$tmp = $null
try {
    if (Test-Path -LiteralPath $ruta -PathType Leaf) {
        $reg = Leer-Json ([IO.File]::ReadAllBytes($ruta))
        if ($reg.Esquema -ne 1 -or $reg.Tipo -cne 'Registro provisional de ciclos') { throw 'Registro existente incompatible. No se sobrescribira.' }
        Write-Host 'Registro existente: sin cambios.'
        Mostrar-Registro $reg $ruta
        return
    }
    if (!$Respaldo) {
        $ultimo = Get-ChildItem -LiteralPath $Respaldos -Directory -Filter 'prewipe-*' | Where-Object {
            (Test-Path -LiteralPath (Join-Path $_.FullName 'manifest.json') -PathType Leaf) -and
            (Test-Path -LiteralPath (Join-Path $_.FullName 'evidencia-v1.json') -PathType Leaf)
        } | Sort-Object Name -Descending | Select-Object -First 1
        if (!$ultimo) { throw 'No hay respaldos completos.' }
        $Respaldo = $ultimo.FullName
    }
    $Respaldo = [IO.Path]::GetFullPath($Respaldo)
    $manifest = Leer-Json ([IO.File]::ReadAllBytes((Join-Path $Respaldo 'manifest.json')))
    $bytes = [IO.File]::ReadAllBytes((Join-Path $Respaldo 'evidencia-v1.json'))
    $hash = Hash-Bytes $bytes
    if ($manifest.Esquema -ne 1 -or $manifest.Tipo -cne 'Snapshot de evidencia historica' -or $manifest.Archivo -cne 'evidencia-v1.json' -or $manifest.SHA256 -cne $hash) { throw 'Respaldo no valido.' }
    if ((Hash-Bytes ([IO.File]::ReadAllBytes($Almacen))) -cne $hash) { throw 'El almacen cambio desde el respaldo. Genera un nuevo respaldo antes de preparar los ciclos.' }
    $doc = Leer-Json $bytes
    if ($doc.Esquema -ne 1 -or $doc.Tipo -cne 'Evidencia historica sin ciclo verificado') { throw 'Esquema de evidencia incompatible.' }
    $claves = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $huellas = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $ciclos = @(foreach ($p in @($doc.Perfiles)) {
        $h = [string]$p.HuellaPerfil; $modo = [string]$p.Modo
        if ($h -cnotmatch '^[0-9a-f]{64}$' -or $modo -cnotin @('Regular','PvpSeason') -or !$huellas.Add($h)) { throw 'Perfil invalido.' }
        $eventos = @($p.Eventos)
        $m = @($manifest.Perfiles | Where-Object { $_.HuellaPerfil -ceq $h -and $_.Modo -ceq $modo })
        if ($m.Count -ne 1 -or $m[0].Eventos -ne $eventos.Count) { throw 'Manifest de perfil inconsistente.' }
        $keys = @(foreach ($e in $eventos) {
            if ($e.HuellaPerfil -cne $h -or $e.Modo -cne $modo -or $e.Ciclo -cne 'Sin verificar') { throw 'Evento fuera de perfil.' }
            $estado = switch ([string]$e.Tipo) { '10' {'Aceptada'} '11' {'Fallida'} '12' {'Completada'} default { throw 'Tipo de evento invalido.' } }
            $k = '{0}|{1}|{2}|{3}|{4}|{5}' -f $h,$e.Sesion,$e.Archivo,$e.Orden,$e.Tipo,$e.MisionID
            if ($e.MisionID -cnotmatch '^[0-9a-f]{24}$' -or $e.Estado -cne $estado -or $e.ClaveOrigen -cne $k -or !$claves.Add($k)) { throw 'Evento inconsistente o duplicado.' }
            $k
        })
        $nombre = if ($modo -ceq 'Regular') { 'Permanente - base historica' } else { 'Seasonal - base anterior' }
        [pscustomobject][ordered]@{
            CicloID=[guid]::NewGuid().ToString('N'); Modo=$modo; Nombre=$nombre
            Estado='Base provisional'; HuellaPerfil=$h; PerfilAnterior=$null
            EventosBase=$keys.Count; ClavesBase=$keys; InicioUTC=$null; FinUTC=$null
            Habilitado=$false
        }
        if ($modo -ceq 'PvpSeason') {
            [pscustomobject][ordered]@{
                CicloID=[guid]::NewGuid().ToString('N'); Modo=$modo; Nombre='Seasonal - siguiente'
                Estado='Pendiente de apertura'; HuellaPerfil=$null; PerfilAnterior=$h
                EventosBase=0; ClavesBase=@(); InicioUTC=$null; FinUTC=$null; Habilitado=$false
            }
        }
    })
    if ($huellas.Count -ne @($manifest.Perfiles).Count -or $claves.Count -ne $manifest.TotalEventos -or $huellas.Count -eq 0) { throw 'Totales inconsistentes.' }
    $reg = [pscustomobject][ordered]@{
        Esquema=1; Tipo='Registro provisional de ciclos'; CreadoUTC=[datetimeoffset]::UtcNow.ToString('o')
        Respaldo= (Split-Path -Path $Respaldo -Leaf); SHA256Base=$hash; CapturadoUTC=$manifest.CapturadoUTC
        TotalBase=$claves.Count; Ciclos=$ciclos
        Politica='ClavesBase son evidencia anterior al respaldo, no una asignacion de temporada confirmada. Toda evidencia no incluida queda sin asignar. Activacion requiere limite temporal e identidad confirmados.'
    }
    $tmp = Join-Path $root ('ciclos-' + [guid]::NewGuid().ToString('N') + '.tmp')
    [IO.File]::WriteAllText($tmp,(ConvertTo-Json -InputObject $reg -Depth 8),(New-Object Text.UTF8Encoding($false)))
    $check = Leer-Json ([IO.File]::ReadAllBytes($tmp))
    if ((ConvertTo-Json -InputObject $check -Depth 8 -Compress) -cne (ConvertTo-Json -InputObject $reg -Depth 8 -Compress)) { throw 'Validacion de serializacion fallida.' }
    [IO.File]::Move($tmp,$ruta)
    Mostrar-Registro $reg $ruta
} finally {
    if ($tmp -and (Test-Path -LiteralPath $tmp)) { Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue }
    $lock.Dispose()
}
'@
        'Tarkoide-Activar-Seasonal-v02.ps1' = @'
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
'@
        'Tarkoide-Probar-Apertura-v03.ps1' = @'
# Tarkoide | Laboratorio de apertura persistente v0.3 | Windows PowerShell 5.1
# Ejecuta los cuatro modulos reales con rutas temporales y datos ficticios.
# No usa LOCALAPPDATA, datos del juego, Google Drive ni servicios externos.
[CmdletBinding()]
param([string]$Modulos = '')
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
# Resolver la ruta una vez dentro del cuerpo del script, no en el valor por defecto.
if ([string]::IsNullOrWhiteSpace($Modulos)) { $Modulos = $PSScriptRoot }
if ([string]::IsNullOrWhiteSpace($Modulos)) {
    throw 'No se pudo determinar la carpeta de modulos. Indicar -Modulos con la ruta de Descargas.'
}
if (!(Test-Path -LiteralPath $Modulos -PathType Container)) {
    throw ('Carpeta de modulos inexistente: ' + $Modulos)
}
$Modulos = (Get-Item -LiteralPath $Modulos).FullName
Write-Host ('TARKOIDE | Laboratorio v0.3 | Modulos: ' + $Modulos) -ForegroundColor Cyan
$script:Pruebas = 0
function Comprobar($real,$esperado,[string]$nombre) {
    if ($real -cne $esperado) { throw ('FALLO: {0} | esperado: {1} | obtenido: {2}' -f $nombre,$esperado,$real) }
    $script:Pruebas++
    Write-Host ('OK | ' + $nombre) -ForegroundColor Green
}
function Leer([string]$p) { ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($p,[Text.Encoding]::UTF8)) }
function Json($o) { ConvertTo-Json -InputObject $o -Depth 12 -Compress }
function Escribir([string]$p,$o) { [IO.File]::WriteAllText($p,(Json $o),(New-Object Text.UTF8Encoding($false))) }
function Hash([string]$p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash }
function Rechazo([scriptblock]$accion,[string]$mensaje,[string]$nombre) {
    $ok = $false
    try { & $accion | Out-Null } catch {
        if ($_.Exception.Message -notlike ('*' + $mensaje + '*')) { throw }
        $ok = $true
    }
    Comprobar $ok $true $nombre
}
function Evento([string]$h,[string]$modo,[string]$fecha,[int]$orden) {
    $id = '1234567890abcdef12345678'; $sesion = 'log_simulacion'; $archivo = 'simulacion push-notifications_000.log'
    [pscustomobject][ordered]@{
        ClaveOrigen=('{0}|{1}|{2}|{3}|12|{4}' -f $h,$sesion,$archivo,$orden,$id)
        HuellaPerfil=$h; Modo=$modo; Ciclo='Sin verificar'; MisionID=$id
        Tipo=12; Estado='Completada'; FechaLog=$fecha; Sesion=$sesion; Archivo=$archivo; Orden=$orden
    }
}
function Perfil([string]$h,[string]$modo,[object[]]$eventos) {
    [pscustomobject][ordered]@{ Modo=$modo; HuellaPerfil=$h; Eventos=$eventos }
}
function Documento([object[]]$perfiles) {
    [pscustomobject][ordered]@{ Esquema=1; Tipo='Evidencia historica sin ciclo verificado'; Perfiles=$perfiles }
}
$backupScript = Join-Path $Modulos 'Tarkoide-Respaldo-PreWipe.ps1'
$prepareScript = Join-Path $Modulos 'Tarkoide-Preparar-Ciclos.ps1'
$archiveScript = Join-Path $Modulos 'Tarkoide-Archivar-Seasonal.ps1'
$activateScript = Join-Path $Modulos 'Tarkoide-Activar-Seasonal-v02.ps1'
foreach ($p in @($backupScript,$prepareScript,$archiveScript,$activateScript)) {
    if (!(Test-Path -LiteralPath $p -PathType Leaf)) { throw ('Falta modulo: ' + $p) }
}
$root = Join-Path ([IO.Path]::GetTempPath()) ('Tarkoide-Lab-Apertura-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($root)
$regular = 'a' * 64; $season = 'b' * 64; $newSeason = 'c' * 64; $ajeno = 'd' * 64
# Limites ficticios pasados, relativos al reloj, para ejercitar las validaciones reales.
$now = [datetimeoffset]::UtcNow
$f = $now.AddDays(-4); $i = $now.AddDays(-3)
$cierre = $f.ToString('o'); $inicio = $i.ToString('o')
$fechaBase = $f.AddDays(-1).ToString('o')
$eRegular = Evento $regular 'Regular' $fechaBase 1
$eOld = Evento $season 'PvpSeason' $fechaBase 2
$baseDoc = Documento @((Perfil $regular 'Regular' @($eRegular)),(Perfil $season 'PvpSeason' @($eOld)))
Write-Host 'TARKOIDE | Laboratorio de apertura persistente' -ForegroundColor Cyan
try {
    foreach ($caso in @('Misma identidad','Nueva identidad')) {
        Write-Host ('CASO: ' + $caso) -ForegroundColor Cyan
        $dir = Join-Path $root ($caso.Replace(' ','-'))
        [void][IO.Directory]::CreateDirectory($dir)
        $almacen = Join-Path $dir 'evidencia-v1.json'; $respaldos = Join-Path $dir 'respaldos'; $registro = Join-Path $dir 'ciclos-v1.json'
        Escribir $almacen $baseDoc
        & $backupScript -Almacen $almacen -Destino $respaldos -Etiqueta 'LABORATORIO FICTICIO'
        & $prepareScript -Almacen $almacen -Respaldos $respaldos
        $huella = if ($caso -ceq 'Misma identidad') { $season } else { $newSeason }
        $params = @{ Almacen=$almacen; Respaldos=$respaldos; Huella=$huella; Cierre=$cierre; Apertura=$inicio }
        $hashPreparado = Hash $registro
        Rechazo { & $activateScript @params -ConfirmarApertura } 'El cierre anterior debe estar confirmado' 'Bloqueo antes de archivar'
        Comprobar (Hash $registro) $hashPreparado 'Rechazo inicial no modifica registro'
        & $archiveScript -Almacen $almacen -Respaldos $respaldos -ConfirmarCierre -HashEvidenciaEsperado ((Hash $almacen).ToLowerInvariant()) -HashRegistroEsperado ((Hash $registro).ToLowerInvariant())
        $arch = Leer $registro; $hashArch = Hash $registro
        if ($caso -ceq 'Misma identidad') {
            Rechazo { & $activateScript @params -ConfirmarApertura } 'No hay evidencia nueva' 'No abrir sin eventos nuevos'
        } else {
            Rechazo { & $activateScript @params -ConfirmarApertura } 'Huella inexistente' 'No abrir con identidad no registrada'
        }
        # Datos adicionales: evento en el limite de apertura, otro jugador, permanente y fecha sin zona.
        $eNuevo = Evento $huella 'PvpSeason' ($i.ToString('yyyy.MM.dd HH:mm:ss.fffffff zzz',[Globalization.CultureInfo]::InvariantCulture)) 3
        $eSinZona = Evento $huella 'PvpSeason' ($i.AddHours(2).ToString('yyyy-MM-ddTHH:mm:ss')) 4
        $eAjeno = Evento $ajeno 'PvpSeason' ($i.AddHours(1).ToString('o')) 5
        $eRegularNuevo = Evento $regular 'Regular' ($i.AddHours(1).ToString('o')) 6
        $ps = @((Perfil $regular 'Regular' @($eRegular,$eRegularNuevo)))
        if ($huella -ceq $season) { $ps += (Perfil $season 'PvpSeason' @($eOld,$eNuevo,$eSinZona)) }
        else { $ps += (Perfil $season 'PvpSeason' @($eOld)); $ps += (Perfil $huella 'PvpSeason' @($eNuevo,$eSinZona)) }
        $ps += (Perfil $ajeno 'PvpSeason' @($eAjeno))
        # Una fecha sin zona no debe bastar por si sola para abrir el ciclo.
        $sinZonaPerfiles = @((Perfil $regular 'Regular' @($eRegular)))
        if ($huella -ceq $season) { $sinZonaPerfiles += (Perfil $season 'PvpSeason' @($eOld,$eSinZona)) }
        else { $sinZonaPerfiles += (Perfil $season 'PvpSeason' @($eOld)); $sinZonaPerfiles += (Perfil $huella 'PvpSeason' @($eSinZona)) }
        Escribir $almacen (Documento $sinZonaPerfiles)
        Rechazo { & $activateScript @params -ConfirmarApertura } 'No hay evidencia nueva' 'Fecha sin zona no habilita apertura'
        $eAntes = Evento $huella 'PvpSeason' ($f.AddHours(-1).ToString('o')) 7
        $conAnterior = Leer $almacen
        $seleccionado = @($conAnterior.Perfiles | Where-Object HuellaPerfil -ceq $huella)[0]
        $seleccionado.Eventos = @($seleccionado.Eventos) + @($eNuevo,$eAntes)
        Escribir $almacen $conAnterior
        Rechazo { & $activateScript @params -ConfirmarApertura } 'Hay evidencia anterior al cierre' 'Rechazar evidencia anterior pendiente de identidad elegida'
        Comprobar (Hash $registro) $hashArch 'Rechazos conservan registro archivado'
        Escribir $almacen (Documento $ps)
        # Regresion: si cambia la huella, un evento previo al cierre de la
        # identidad anterior tambien debe bloquear la activacion.
        if ($caso -ceq 'Nueva identidad') {
            $conTardio = Leer $almacen
            $perfilAnterior = @($conTardio.Perfiles | Where-Object HuellaPerfil -ceq $season)[0]
            $eTardio = Evento $season 'PvpSeason' ($f.AddHours(-2).ToString('o')) 8
            $perfilAnterior.Eventos = @($perfilAnterior.Eventos) + @($eTardio)
            Escribir $almacen $conTardio
            Rechazo { & $activateScript @params -ConfirmarApertura } 'Hay evidencia anterior al cierre' 'Rechazar evento tardio de identidad anterior con huella nueva'
            Comprobar (Hash $registro) $hashArch 'Rechazo de evento tardio conserva registro archivado'
            Escribir $almacen (Documento $ps)
        }
        $hashEvidencia = Hash $almacen
        $regParams = $params.Clone(); $regParams.Huella = $regular
        Rechazo { & $activateScript @regParams -ConfirmarApertura } 'Huella inexistente, ambigua o de otro modo' 'Rechazar perfil permanente'
        $futParams = $params.Clone(); $futParams.Apertura = $now.AddDays(1).ToString('o')
        Rechazo { & $activateScript @futParams -ConfirmarApertura } 'Limites invertidos o futuros' 'Rechazar apertura futura'
        $invParams = $params.Clone(); $invParams.Apertura = $f.AddDays(-1).ToString('o')
        Rechazo { & $activateScript @invParams -ConfirmarApertura } 'Limites invertidos o futuros' 'Rechazar limites invertidos'
        & $activateScript @params
        Comprobar (Hash $registro) $hashArch 'Vista previa no escribe'
        & $activateScript @params -ConfirmarApertura
        $activo = Leer $registro; $hashActivo = Hash $registro
        $old = @($activo.Ciclos | Where-Object Nombre -ceq 'Seasonal - base anterior')[0]
        $next = @($activo.Ciclos | Where-Object Nombre -ceq 'Seasonal - siguiente')[0]
        $prevOld = @($arch.Ciclos | Where-Object Nombre -ceq 'Seasonal - base anterior')[0]
        $prevNext = @($arch.Ciclos | Where-Object Nombre -ceq 'Seasonal - siguiente')[0]
        Comprobar $next.Estado 'Activo confirmado' 'Nuevo ciclo activo en disco'
        Comprobar $next.Habilitado $true 'Nuevo ciclo habilitado'
        Comprobar $next.HuellaPerfil $huella 'Identidad elegida correctamente'
        Comprobar $next.InicioUTC $inicio 'Limite de apertura persistido'
        Comprobar $old.FinUTC $cierre 'Limite de cierre persistido'
        Comprobar $old.Estado 'Archivado provisional' 'Historial anterior sigue archivado'
        Comprobar (Json @($old.ClavesBase)) (Json @($prevOld.ClavesBase)) 'Claves historicas sin cambios'
        Comprobar $next.CicloID $prevNext.CicloID 'No crea ciclos duplicados'
        Comprobar $next.EventosBase 0 'Sin asignacion prematura de eventos'
        Comprobar (Json (@($activo.Ciclos | Where-Object Modo -ceq 'Regular')[0])) (Json (@($arch.Ciclos | Where-Object Modo -ceq 'Regular')[0])) 'Ciclo permanente intacto'
        Comprobar (Hash $almacen) $hashEvidencia 'Evidencia intacta tras apertura'
        $copias = @(Get-ChildItem -LiteralPath $dir -File -Filter 'ciclos-antes-apertura-*.json')
        Comprobar $copias.Count 1 'Copia previa creada'
        Comprobar (Hash $copias[0].FullName) $hashArch 'Copia previa identica'
        Rechazo { & $activateScript @params -ConfirmarApertura } 'Ciclo ya activo' 'Segunda confirmacion rechazada'
        & $activateScript -Almacen $almacen -Respaldos $respaldos
        Comprobar (Hash $registro) $hashActivo 'Repetir diagnostico no cambia registro'
        Comprobar (Hash $almacen) $hashEvidencia 'Evidencia sigue intacta'
    }
    if ($script:Pruebas -ne 54) { throw 'Cantidad de comprobaciones inesperada.' }
    Write-Host ('RESULTADO: 54/54 comprobaciones correctas') -ForegroundColor Green
    Write-Host 'Solo se modificaron archivos ficticios del laboratorio. No se enviaron datos.' -ForegroundColor Cyan
} catch {
    Write-Host ('ERROR | Comprobaciones superadas: ' + $script:Pruebas) -ForegroundColor Red
    Write-Host ('Ubicacion: ' + $_.InvocationInfo.PositionMessage) -ForegroundColor Red
    Write-Host ('Pila: ' + $_.ScriptStackTrace) -ForegroundColor Red
    throw
} finally {
    Write-Host ('Laboratorio conservado: ' + $root)
}
'@
    }
    # The archive module is the very same hardened worker used by the current UI.
    $sources['Tarkoide-Archivar-Seasonal.ps1']=$archiveWorker.ToString()
    $encoding=New-Object Text.UTF8Encoding($true)
    foreach ($name in $sources.Keys) {
        [IO.File]::WriteAllText((Join-Path $moduleRoot $name),[string]$sources[$name],$encoding)
    }
    $output=''
    try {
        $labPath=Join-Path $moduleRoot 'Tarkoide-Probar-Apertura-v03.ps1'
        # Every module receives an explicit fictitious path from the laboratory.
        $output=(& $labPath -Modulos $moduleRoot 6>&1 | Out-String -Width 180)
        if ($output -notmatch 'RESULTADO: 54/54 comprobaciones correctas') { throw 'No se obtuvo el resultado completo del laboratorio.' }
    } finally {
        if ((Local-Hash $realEvidence) -cne $eh -or (Local-Hash $realRegistry) -cne $rh) {
            throw 'El Core o registro real cambio durante el ensayo; revisar antes de continuar.'
        }
    }
    return ("APERTURA FICTICIA VERIFICADA | 54/54 comprobaciones`r`nEvidencia y ciclos reales intactos: SHA-256 correcto.`r`nLa apertura real no se ejecuto.`r`n`r`n"+$output)
}

$wipeButton.Add_Click({
    if ($IncorporarEventos) { [void][Windows.Forms.MessageBox]::Show('Reabrir sin IncorporarEventos para usar el asistente.','Tarkoide'); return }
    if ($script:job -or $script:closing) { [void][Windows.Forms.MessageBox]::Show('Hay una lectura en curso. Reintentar cuando termine.','Tarkoide'); return }
    $timer.Stop()
    $dialog=$null
    try {
        $dialog=New-Object Windows.Forms.Form; $dialog.Text='Tarkoide | Asistente de wipe'; $dialog.StartPosition='CenterParent'; $dialog.ClientSize=New-Object Drawing.Size(650,520); $dialog.FormBorderStyle='FixedDialog'; $dialog.MaximizeBox=$false; $dialog.MinimizeBox=$false; $dialog.BackColor=$bg; $dialog.ForeColor=[Drawing.Color]::WhiteSmoke; $dialog.Font=$form.Font
        $heading=Label $dialog 'TRANSICION SEASONAL' 16 14 610 28; $heading.ForeColor=$gold
        $intro=Label $dialog 'Ensayos aislados; cierre real opt-in. Cerrar Tarkov. La apertura solo se ensaya con datos ficticios; no se activa el ciclo real.' 16 48 610 48
        $labButton=New-Object Windows.Forms.Button; $labButton.Text='Ensayar cierre en copia'; $labButton.FlatStyle='Flat'; $labButton.BackColor=$surface; Put $dialog $labButton 16 100 235 36
        $realButton=New-Object Windows.Forms.Button; $realButton.Text='Archivar Seasonal real'; $realButton.FlatStyle='Flat'; $realButton.BackColor=$surface; $realButton.Enabled=$false; Put $dialog $realButton 260 100 235 36
        $canClose=[bool]($HabilitarCierreReal -and $script:cycleData -and $script:cycleData.Etapa -ceq 'Bloqueado: cierre anterior pendiente')
        $message=if ($canClose) {'Solo si el wipe ya ocurrio: escribe WIPE CONFIRMADO para habilitar el cierre.'} else {'Cierre real bloqueado. Apertura real no disponible; ensayo ficticio habilitado.'}
        $hint=Label $dialog $message 16 145 610 44
        $declaration=New-Object Windows.Forms.TextBox; $declaration.BackColor=$dark; $declaration.ForeColor=[Drawing.Color]::WhiteSmoke; $declaration.Enabled=$canClose; Put $dialog $declaration 16 191 300 28
        $declaration.Add_TextChanged({ $realButton.Enabled=($canClose -and $declaration.Text -ceq 'WIPE CONFIRMADO') })
        $openingButton=New-Object Windows.Forms.Button; $openingButton.Text='Ensayar apertura ficticia'; $openingButton.FlatStyle='Flat'; $openingButton.BackColor=$surface; Put $dialog $openingButton 330 188 300 34
        $resultBox=New-Object Windows.Forms.TextBox; $resultBox.Multiline=$true; $resultBox.ReadOnly=$true; $resultBox.ScrollBars='Both'; $resultBox.WordWrap=$false; $resultBox.BackColor=$dark; $resultBox.ForeColor=[Drawing.Color]::WhiteSmoke; Put $dialog $resultBox 16 230 615 235
        $resultBox.Text='Sin ejecutar. No se modifica el registro real al ensayar.'
        $done=New-Object Windows.Forms.Button; $done.Text='Volver'; $done.FlatStyle='Flat'; $done.BackColor=$surface; Put $dialog $done 500 478 130 30; $done.Add_Click({$dialog.Close()})
        $openingButton.Add_Click({
            $dialog.UseWaitCursor=$true; $labButton.Enabled=$false; $realButton.Enabled=$false; $openingButton.Enabled=$false; $done.Enabled=$false; $declaration.Enabled=$false
            try { $resultBox.Text=Invoke-OpeningLab }
            catch { $resultBox.Text='APERTURA FICTICIA NO VERIFICADA: '+$_.Exception.Message }
            finally { $dialog.UseWaitCursor=$false; $labButton.Enabled=$true; $openingButton.Enabled=$true; $done.Enabled=$true; $declaration.Enabled=$canClose; $realButton.Enabled=($canClose -and $declaration.Text -ceq 'WIPE CONFIRMADO') }
        })
        $labButton.Add_Click({
            $dialog.UseWaitCursor=$true; $labButton.Enabled=$false; $realButton.Enabled=$false; $openingButton.Enabled=$false; $done.Enabled=$false
            try { $resultBox.Text=Invoke-WipeAction }
            catch { $resultBox.Text='ENSAYO NO CONFIRMADO: '+$_.Exception.Message }
            finally { $dialog.UseWaitCursor=$false; $labButton.Enabled=$true; $openingButton.Enabled=$true; $realButton.Enabled=($canClose -and $declaration.Text -ceq 'WIPE CONFIRMADO'); $done.Enabled=$true }
        })
        $realButton.Add_Click({
            if (!$canClose -or !$declaration.Enabled -or $declaration.Text -cne 'WIPE CONFIRMADO') { return }
            $answer=[Windows.Forms.MessageBox]::Show($dialog,'Confirmas que el wipe YA ocurrio realmente? Se archivara la base Seasonal anterior y la siguiente seguira bloqueada. No se abrira ningun ciclo.','Confirmacion de cierre real',[Windows.Forms.MessageBoxButtons]::YesNo,[Windows.Forms.MessageBoxIcon]::Warning,[Windows.Forms.MessageBoxDefaultButton]::Button2)
            if ($answer -ne [Windows.Forms.DialogResult]::Yes) { return }
            $dialog.UseWaitCursor=$true; $labButton.Enabled=$false; $realButton.Enabled=$false; $openingButton.Enabled=$false; $declaration.Enabled=$false; $done.Enabled=$false
            try { $resultBox.Text=Invoke-RealClose $declaration.Text }
            catch { $resultBox.Text='CIERRE NO VERIFICADO: '+$_.Exception.Message+"`r`nEl registro pudo haberse escrito. Volver y revisar Temporadas; no repetir automaticamente." }
            finally { $dialog.UseWaitCursor=$false; $canClose=$false; $declaration.Clear(); $realButton.Enabled=$false; $openingButton.Enabled=$true; $done.Enabled=$true }
        })
        [void]$dialog.ShowDialog($form)
    } catch { [void][Windows.Forms.MessageBox]::Show($_.Exception.Message,'Asistente de wipe') }
    finally { if($dialog){$dialog.Dispose()}; $script:next=[datetime]::Now; $timer.Start(); Start-Read $true }
})

$form.Add_Shown({ Layout-Page; Start-Read $false; $timer.Start(); $catalogTimer.Start() })
try { [void]$form.ShowDialog() }
finally {
    $timer.Stop(); $timer.Dispose()
    $catalogTimer.Stop(); $catalogTimer.Dispose()
    if ($script:catalogJob) { try { $script:catalogJob.Stop() } catch {}; $script:catalogJob.Dispose() }
    if ($script:job) { try { $script:job.Stop() } catch {}; $script:job.Dispose() }
    $form.Dispose(); if ($owned) { $mutex.ReleaseMutex() }; $mutex.Dispose()
}
