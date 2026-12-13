# Tarkoide | Preflight temporal Preview 11b | Windows PowerShell 5.1
# Solo lectura: no normaliza, no importa, no abre ciclos, no usa red.
[CmdletBinding()]
param(
    [string]$Logs = 'D:\Jueguitos\steamapps\common\Escape from Tarkov\build\Logs',
    [string]$Core = (Join-Path $env:LOCALAPPDATA 'TarkoideCorePreview'),
    [string]$LimiteUTC = '',
    [switch]$SoloAutopruebas
)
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
    Write-Host ('Autopruebas temporales: '+$tests+'/'+$tests+' correctas (datos ficticios).') -ForegroundColor Green
}
Test-TemporalPolicy
if ($SoloAutopruebas) { return }
$limit=$null
if ($LimiteUTC) { $limit=Get-Limit $LimiteUTC }

if (Get-Process -Name 'EscapeFromTarkov' -ErrorAction SilentlyContinue) { throw 'Cerrar Tarkov antes del diagnostico.' }
$evidence = Join-Path $Core 'evidencia-v1.json'
$cycles = Join-Path $Core 'ciclos-v1.json'
$hashE = (Get-FileHash -LiteralPath $evidence -Algorithm SHA256).Hash
$hashC = (Get-FileHash -LiteralPath $cycles -Algorithm SHA256).Hash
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
                    $dtRows.Add([pscustomobject]@{Sesion=$session;Modo=[string]$e.Modo;Formato=$r.Formato;Local=$r.Local;Utc=$r.Utc;DiferenciaBrutaSeg=$r.DiferenciaBrutaSeg;DiferenciaHipotesisSeg=$r.DiferenciaHipotesisSeg;Comparacion=$r.Comparacion})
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
        $report.Add([pscustomobject]@{Sesion=$session;Modo=[string]$e.Modo;Estado=$status;FechaEjemplo=$sample})
    }
}
if ($hashE -cne (Get-FileHash -LiteralPath $evidence -Algorithm SHA256).Hash -or $hashC -cne (Get-FileHash -LiteralPath $cycles -Algorithm SHA256).Hash) { throw 'Core o ciclos cambiaron durante el diagnostico. Repetir con el Agent detenido.' }
Write-Host 'TARKOIDE | Preflight temporal 11b (solo lectura)' -ForegroundColor Cyan
Write-Host ('Eventos revisados: '+$report.Count)
$report | Group-Object Modo,Estado | ForEach-Object {
    [pscustomobject]@{ Modo=$_.Group[0].Modo; Resultado=$_.Group[0].Estado; Eventos=$_.Count }
} | Format-Table -AutoSize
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
        [pscustomobject]@{Sesion=$g.Name;Modo=$r.Modo;Estado=$w.Estado;UTC=$w.Utc;Desde=$w.Desde;Hasta=$w.Hasta;Residual=$w.Residual;Limite=$side}
    })
    foreach ($w in $sessionWindows) { $windows.Add($w) }
    foreach ($r in @($g.Group | Where-Object Estado -cne 'Origen sin zona')) {
        $windows.Add([pscustomobject]@{Sesion=$g.Name;Modo=$r.Modo;Estado='Pendiente: origen no comparable';UTC=$null;Desde=$null;Hasta=$null;Residual=$null;Limite='Pendiente temporal'})
    }
    $ok=@($sessionWindows | Where-Object Estado -ceq 'UTC candidato corroborado').Count
    $offsetText='-'
    if ($null -ne $policy.Offset) { $offsetText=('{0:+0.00;-0.00;0.00} h' -f ($policy.Offset/3600.0)) }
    $summary.Add([pscustomobject]@{Sesion=$g.Name;Eventos=$g.Count;Anclas=$policy.Anclas;Offset=$offsetText;Candidatos=$ok;Pendientes=$g.Count-$ok;Estado=$policy.Estado})
}
if ($windows.Count -ne $report.Count) { throw 'Conteo temporal no coincide; no se emite resultado.' }
Write-Host 'COHERENCIA POR SESION (sin usar la zona Windows para decidir)' -ForegroundColor Cyan
$summary | Sort-Object Sesion | Format-Table -AutoSize
Write-Host 'RESULTADO POR MODO' -ForegroundColor Cyan
$windows | Group-Object Modo,Estado | ForEach-Object {
    [pscustomobject]@{Modo=$_.Group[0].Modo;Estado=$_.Group[0].Estado;Eventos=$_.Count}
} | Format-Table -AutoSize
$okTotal=@($windows | Where-Object Estado -ceq 'UTC candidato corroborado').Count
Write-Host ('UTC candidatos corroborados: '+$okTotal+' | Pendientes: '+($windows.Count-$okTotal))
Write-Host 'DIFERENCIAS > 5 s CON OFFSET COHERENTE (sin IDs de jugador o mision)' -ForegroundColor Cyan
$windows | Where-Object Estado -ceq 'Pendiente: diferencia > 5 s' | Select-Object Sesion,Modo,Residual | Format-Table -AutoSize
if ($null -ne $limit) {
    Write-Host ('SIMULACION DE LIMITE: '+$limit.ToString('o')+' | No declara un wipe real.') -ForegroundColor Cyan
    $windows | Group-Object Modo,Limite | ForEach-Object {
        [pscustomobject]@{Modo=$_.Group[0].Modo;Clasificacion=$_.Group[0].Limite;Eventos=$_.Count}
    } | Format-Table -AutoSize
} else { Write-Host 'Sin limite real ni simulado indicado. No se clasifican ciclos.' }
if ($hashE -cne (Get-FileHash -LiteralPath $evidence -Algorithm SHA256).Hash -or $hashC -cne (Get-FileHash -LiteralPath $cycles -Algorithm SHA256).Hash) { throw 'Core o ciclos cambiaron durante el diagnostico.' }
Write-Host 'Politica de prueba: 3 anclas, diferencia <=5 s y margen de 60 s. No certifica semantica ni demora maxima.' -ForegroundColor Yellow
Write-Host 'Core y ciclos intactos: SHA-256 correcto. No se escribieron archivos ni se enviaron datos.' -ForegroundColor Green
