# Tarkoide | Bandeja de evidencia recuperada v0.1 | Windows PowerShell 5.1
# Guarda candidatos en un lote local separado. No importa al Core ni asigna ciclos.
[CmdletBinding()]
param(
    [string]$Logs = 'D:\Jueguitos\steamapps\common\Escape from Tarkov\build\Logs',
    [string]$Core = (Join-Path $env:LOCALAPPDATA 'TarkoideCorePreview'),
    [ValidateRange(1,120)][int]$MargenSegundos = 10,
    [string]$Bandeja = (Join-Path $env:LOCALAPPDATA 'TarkoideRecuperacionPreview'),
    [string[]]$SesionesMinuto = @('2026-05-23 09:20','2026-06-09 14:08','2026-09-05 10:35','2026-09-13 12:41','2026-09-13 17:34','2026-11-30 18:39','2026-12-06 14:22')
)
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
function Invoke-Analysis($snapshot,[int]$guard) {
    $app = @($snapshot | Where-Object Nombre -like '*application*.log')
    $push = @($snapshot | Where-Object Nombre -like '*push-notifications*.log')
    # Rotated log files need a separately verified ordering scheme.
    if ($app.Count -ne 1 -or $push.Count -ne 1) { throw 'Esta version requiere un application y un push-notifications por sesion.' }
    $markers = @(Get-Markers $app[0].Texto)
    $events = @(Get-Notifications $push[0].Texto)
    $zones = @(@($markers | ForEach-Object {$_.Tiempo.Zona}) + @($events | ForEach-Object {$_.Tiempo.Zona}) | Sort-Object -Unique)
    if ($zones.Count -gt 1) { throw 'Los dos logs no usan una base temporal comparable.' }
    $segments = @(Get-Segments $markers)
    $rows = @(Resolve-Events $events $segments $guard)
    return [pscustomobject]@{ Segmentos=$segments; Filas=$rows; Zonas=($zones -join ', ') }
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
    Write-Host 'Autoprueba sintetica: correcta (8 eventos, 3 segmentos).' -ForegroundColor Green
}
function Get-SourceKey([string]$session,[string]$file,[int]$order,[int]$type,[string]$quest) {
    return ('{0}|{1}|{2}|{3}|{4}' -f $session,$file,$order,$type,$quest)
}
function Get-Status($row,[string]$session,[string]$file,$profiles,$index) {
    $key = Get-SourceKey $session $file $row.Bloque $row.Tipo $row.Mision
    if ($index.ContainsKey($key)) {
        $old = $index[$key]
        if ($row.Resultado -ne 'Candidato temporal') { return 'Origen existente; atribucion no verificada' }
        if ($old.HuellaPerfil -cne $row.HuellaCompleta -or $old.Modo -cne $row.Modo -or $old.FechaLog -cne $row.FechaOriginal -or $old.Estado -cne $row.Estado) { return 'Conflicto de origen' }
        return 'Ya almacenado'
    }
    if ($row.Resultado -ne 'Candidato temporal') { return 'Pendiente temporal' }
    if (!$profiles.ContainsKey($row.HuellaCompleta) -or $profiles[$row.HuellaCompleta] -cne $row.Modo) { return 'Identidad no registrada' }
    return 'Nuevo candidato conocido'
}
function Get-HashBytes([byte[]]$bytes) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','').ToLowerInvariant() }
    finally { $sha.Dispose() }
}
function Get-BlockKey([string]$session,[string]$file,[int]$order) {
    return ('{0}|{1}|{2}' -f $session,$file,$order)
}
$lock = $null; $tmp = $null
try {
    Write-Host 'TARKOIDE | Bandeja de recuperacion v0.1 (sin importar al Core)'  -ForegroundColor Cyan
    Test-Rules
    $ep = Join-Path $Core 'evidencia-v1.json'
    $cp = Join-Path $Core 'ciclos-v1.json'
    if (!(Test-Path -LiteralPath $ep -PathType Leaf) -or !(Test-Path -LiteralPath $cp -PathType Leaf)) { throw 'Core ausente.' }
    $lock = [IO.File]::Open((Join-Path $Core 'almacen.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    $hashE = (Get-FileHash -LiteralPath $ep -Algorithm SHA256).Hash
    $hashC = (Get-FileHash -LiteralPath $cp -Algorithm SHA256).Hash
    $doc = Get-Content -LiteralPath $ep -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($doc.Esquema -ne 1 -or $doc.Tipo -cne 'Evidencia historica sin ciclo verificado') { throw 'Esquema no admitido.' }
    $profiles = @{}; $index = @{}; $blocks = @{}
    foreach ($p in @($doc.Perfiles)) {
        if ($p.HuellaPerfil -cnotmatch '^[0-9a-f]{64}$' -or $p.Modo -cnotin @('Regular','PvpSeason') -or $profiles.ContainsKey($p.HuellaPerfil)) { throw 'Perfil no valido.' }
        $profiles.Add($p.HuellaPerfil,$p.Modo)
        foreach ($e in @($p.Eventos)) {
            $key = Get-SourceKey $e.Sesion $e.Archivo $e.Orden $e.Tipo $e.MisionID
            if ($index.ContainsKey($key) -or $e.HuellaPerfil -cne $p.HuellaPerfil -or $e.Modo -cne $p.Modo -or $e.ClaveOrigen -cne ($p.HuellaPerfil+'|'+$key)) { throw 'Origen ambiguo en almacen.' }
            $blockKey = Get-BlockKey $e.Sesion $e.Archivo $e.Orden
            if ($blocks.ContainsKey($blockKey)) { throw 'Bloque duplicado en Core.' }
            $blocks.Add($blockKey,$key)
            $index.Add($key,$e)
        }
    }
    Write-Host ('Eventos ya almacenados: ' + $index.Count)
    $dirs = @(foreach ($d in (Get-ChildItem -LiteralPath $Logs -Directory)) {
        if ($d.Name -notmatch '^log_(\d{4}\.\d{2}\.\d{2}_\d{1,2}-\d{2}-\d{2})_') { continue }
        $date = [datetime]::MinValue
        if ([datetime]::TryParseExact($Matches[1],[string[]]@('yyyy.MM.dd_H-mm-ss','yyyy.MM.dd_HH-mm-ss'),[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::None,[ref]$date)) {
            [pscustomobject]@{Nombre=$d.Name;Ruta=$d.FullName;Minuto=$date.ToString('yyyy-MM-dd HH:mm',[Globalization.CultureInfo]::InvariantCulture)}
        }
    })
    $summary = New-Object 'System.Collections.Generic.List[object]'
    $results = New-Object 'System.Collections.Generic.List[object]'
    $candidates = New-Object 'System.Collections.Generic.List[object]'
    $observations = New-Object 'System.Collections.Generic.List[object]'
    $seen = @{}
    foreach ($minute in @($SesionesMinuto | Sort-Object -Unique)) {
        $selected = @($dirs | Where-Object Minuto -ceq $minute)
        if ($selected.Count -ne 1) {
            $summary.Add([pscustomobject]@{Sesion=$minute;Estado='Ruta ausente o multiple';Segmentos=0;Eventos=0;Nuevos=0;Pendientes=0})
            continue
        }
        $s = $selected[0]
        Write-Host ("`nSESION: " + $s.Nombre) -ForegroundColor Cyan
        try {
            $a = @(Get-Snapshot $s.Ruta)
            Start-Sleep -Milliseconds 750
            $b = @(Get-Snapshot $s.Ruta)
            if (!(Same-Snapshot $a $b)) { throw 'Lectura inestable.' }
            $r = Invoke-Analysis $b $MargenSegundos
            $file = @($b | Where-Object Nombre -like '*push-notifications*.log')[0].Nombre
        } catch {
            Write-Host 'Aplazada: logs ausentes, rotados, cambiantes o formato/cronologia no admitidos.' -ForegroundColor Yellow
            $summary.Add([pscustomobject]@{Sesion=$minute;Estado='Aplazada';Segmentos=0;Eventos=0;Nuevos=0;Pendientes=0})
            continue
        }
        $new = 0; $pending = 0
        $observations.Add([pscustomobject][ordered]@{
            Sesion=$s.Nombre; BaseTemporal=$r.Zonas
            Archivos=@(foreach ($snap in $b) { [pscustomobject][ordered]@{ Nombre=$snap.Nombre; SHA256TextoUTF8=(Get-HashBytes ([Text.Encoding]::UTF8.GetBytes($snap.Texto))) } })
            Segmentos=@($r.Segmentos)
        })
        foreach ($row in $r.Filas) {
            $status = Get-Status $row $s.Nombre $file $profiles $index
            $source = Get-SourceKey $s.Nombre $file $row.Bloque $row.Tipo $row.Mision
            $blockKey = Get-BlockKey $s.Nombre $file $row.Bloque
            if ($seen.ContainsKey($blockKey)) { throw 'Bloque repetido en esta lectura.' }
            $seen.Add($blockKey,$true)
            if ($blocks.ContainsKey($blockKey) -and $blocks[$blockKey] -cne $source) { $status = 'Conflicto de origen' }
            if ($status -ceq 'Conflicto de origen' -or $status -ceq 'Origen existente; atribucion no verificada') { throw 'Conflicto con evidencia existente; no se publicara lote.' }
            if ($status -ceq 'Nuevo candidato conocido') {
                $new++
                $candidates.Add([pscustomobject][ordered]@{
                    ClaveOrigen=($row.HuellaCompleta+'|'+$source); HuellaPerfil=$row.HuellaCompleta
                    Modo=$row.Modo; Ciclo='Sin verificar'; MisionID=$row.Mision; Tipo=$row.Tipo
                    Estado=$row.Estado; FechaLog=$row.FechaOriginal; Sesion=$s.Nombre; Archivo=$file; Orden=$row.Bloque
                })
            }
            elseif ($status -cne 'Ya almacenado') { $pending++ }
            $results.Add([pscustomobject]@{Modo=$row.Modo;Resultado=$status})
            Write-Host ('{0} | {1} | {2} | {3} | {4} | {5}' -f $row.Fecha,$row.Estado,$row.Mision,$row.Modo,$row.Huella,$status)
        }
        $summary.Add([pscustomobject]@{Sesion=$minute;Estado='Leida';Segmentos=$r.Segmentos.Count;Eventos=$r.Filas.Count;Nuevos=$new;Pendientes=$pending})
    }
    if ($hashE -cne (Get-FileHash -LiteralPath $ep -Algorithm SHA256).Hash -or $hashC -cne (Get-FileHash -LiteralPath $cp -Algorithm SHA256).Hash) { throw 'Core cambio durante el diagnostico; descartar resultados y repetir.' }
    Write-Host "`nRESUMEN POR SESION" -ForegroundColor Cyan
    $summary | Format-Table -AutoSize | Out-Host
    Write-Host 'RESULTADOS POR MODO Y CLASIFICACION' -ForegroundColor Cyan
    $results | Group-Object Modo,Resultado | Select-Object Name,Count | Format-Table -AutoSize | Out-Host
    Write-Host ('Sesiones leidas: {0}/{1}' -f @($summary | Where-Object Estado -eq 'Leida').Count,$summary.Count)
    Write-Host ('Eventos observados: ' + $results.Count)
    Write-Host ('Nuevos candidatos conocidos: ' + @($results | Where-Object Resultado -eq 'Nuevo candidato conocido').Count)
    Write-Host 'Evidencia y ciclos intactos: SHA-256 correcto.' -ForegroundColor Green
    if ($candidates.Count -gt 0) {
        # Content-addressed immutable batch. Repeat with identical inputs reuses the same file.
        $batch = [pscustomobject][ordered]@{
            Esquema=1; Tipo='Candidatos temporales no importados'; MargenSegundos=$MargenSegundos
            SHA256Evidencia=$hashE.ToLowerInvariant(); SHA256Ciclos=$hashC.ToLowerInvariant()
            TotalCore=$index.Count; TotalCandidatos=$candidates.Count
            Sesiones=@($summary.ToArray()); Observaciones=@($observations.ToArray())
            Candidatos=@($candidates.ToArray() | Sort-Object ClaveOrigen)
        }
        $json = ConvertTo-Json -InputObject $batch -Depth 12
        $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes($json)
        $digest = Get-HashBytes $bytes
        $out = [IO.Path]::GetFullPath($Bandeja)
        $corePath = [IO.Path]::GetFullPath($Core).TrimEnd([char[]]@([char]92,[char]47))
        if ($out.TrimEnd([char[]]@([char]92,[char]47)) -ieq $corePath -or $out.StartsWith($corePath+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) { throw 'La bandeja debe estar fuera del Core.' }
        [void][IO.Directory]::CreateDirectory($out)
        $dest = Join-Path $out ('candidatos-'+$digest+'.json')
        if (Test-Path -LiteralPath $dest -PathType Leaf) {
            if ((Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash.ToLowerInvariant() -cne $digest) { throw 'Lote existente alterado.' }
            Write-Host 'Lote identico ya conservado.' -ForegroundColor Green
        } else {
            $tmp = Join-Path $out ('lote-'+[guid]::NewGuid().ToString('N')+'.tmp')
            [IO.File]::WriteAllBytes($tmp,$bytes)
            $check = Get-Content -LiteralPath $tmp -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($check.TotalCandidatos -ne $candidates.Count -or @($check.Candidatos).Count -ne $candidates.Count -or (Get-FileHash -LiteralPath $tmp -Algorithm SHA256).Hash.ToLowerInvariant() -cne $digest) { throw 'Verificacion de lote fallida.' }
            [IO.File]::Move($tmp,$dest)
            Write-Host 'Lote nuevo conservado.' -ForegroundColor Green
        }
        Write-Host ('Candidatos guardados en bandeja: '+$candidates.Count)
        Write-Host ('SHA-256 lote: '+$digest)
        Write-Host ('Archivo: '+$dest)
    } else { Write-Host 'No hay candidatos nuevos para conservar.' }
    Write-Host 'Core sin importar; ciclos sin asignar; no se enviaron datos.' -ForegroundColor Cyan
} catch {
    Write-Host ('RECUPERACION NO VALIDADA. Tipo de error: '+$_.Exception.GetType().Name+' | linea: '+$_.InvocationInfo.ScriptLineNumber) -ForegroundColor Yellow
    exit 1
} finally {
    if ($tmp -and (Test-Path -LiteralPath $tmp)) { Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue }
    if ($null -ne $lock) { $lock.Dispose() }
}
