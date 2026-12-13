# Tarkoide | Diagnostico de fechas de origen y message.dt | Windows PowerShell 5.1
# Solo lectura: no normaliza, no importa, no abre ciclos, no usa red.
[CmdletBinding()]
param(
    [string]$Logs = 'D:\Jueguitos\steamapps\common\Escape from Tarkov\build\Logs',
    [string]$Core = (Join-Path $env:LOCALAPPDATA 'TarkoideCorePreview')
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

if (Get-Process -Name 'EscapeFromTarkov' -ErrorAction SilentlyContinue) { throw 'Cerrar Tarkov antes del diagnostico.' }
$evidence = Join-Path $Core 'evidencia-v1.json'
$cycles = Join-Path $Core 'ciclos-v1.json'
$hashE = (Get-FileHash -LiteralPath $evidence -Algorithm SHA256).Hash
$hashC = (Get-FileHash -LiteralPath $cycles -Algorithm SHA256).Hash
$doc = Get-Content -LiteralPath $evidence -Raw | ConvertFrom-Json
$all = @(foreach ($p in @($doc.Perfiles)) { foreach ($e in @($p.Eventos)) { $e } })
$fields = @{}
$dtRows = New-Object 'System.Collections.Generic.List[object]'
$zone = [TimeZoneInfo]::Local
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
                    $dtRows.Add([pscustomobject]@{Modo=[string]$e.Modo;Formato=$r.Formato;Local=$r.Local;Utc=$r.Utc;DiferenciaBrutaSeg=$r.DiferenciaBrutaSeg;DiferenciaHipotesisSeg=$r.DiferenciaHipotesisSeg;Comparacion=$r.Comparacion})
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
        $report.Add([pscustomobject]@{Modo=[string]$e.Modo;Estado=$status;FechaEjemplo=$sample})
    }
}
if ($hashE -cne (Get-FileHash -LiteralPath $evidence -Algorithm SHA256).Hash -or $hashC -cne (Get-FileHash -LiteralPath $cycles -Algorithm SHA256).Hash) { throw 'Core o ciclos cambiaron durante el diagnostico. Repetir con el Agent detenido.' }
Write-Host 'TARKOIDE | Diagnostico de fechas v0.2 (solo lectura)' -ForegroundColor Cyan
Write-Host ('Eventos revisados: '+$report.Count)
$report | Group-Object Modo,Estado | ForEach-Object {
    [pscustomobject]@{ Modo=$_.Group[0].Modo; Resultado=$_.Group[0].Estado; Eventos=$_.Count; Ejemplo=$_.Group[0].FechaEjemplo }
} | Format-Table -AutoSize
Write-Host 'Campos temporales potenciales en JSON (sin valores; no prueban UTC):' -ForegroundColor Cyan
if ($fields.Count -eq 0) { Write-Host 'Ninguno detectado en los dos niveles examinados.' }
else { $fields.GetEnumerator() | Sort-Object Name | Select-Object Name,Value | Format-Table -AutoSize }
Write-Host ('Zona Windows actual (hipotesis, no certifica el pasado): '+$zone.Id)
Write-Host ('Eventos comparados con message.dt: '+$dtRows.Count)
Write-Host 'FORMATOS DT POR MODO' -ForegroundColor Cyan
$dtRows | Group-Object Modo,Formato | ForEach-Object {
    [pscustomobject]@{Modo=$_.Group[0].Modo;Formato=$_.Group[0].Formato;Eventos=$_.Count}
} | Format-Table -AutoSize
Write-Host 'DIFERENCIA ENTRE RELOJ LOCAL Y DT INTERPRETADO COMO UTC (sin convertir el log)' -ForegroundColor Cyan
$dtRows | Where-Object {$null -ne $_.DiferenciaBrutaSeg} | Group-Object Modo | ForEach-Object {
    $nums = @($_.Group | ForEach-Object {$_.DiferenciaBrutaSeg} | Sort-Object)
    [pscustomobject]@{Modo=$_.Group[0].Modo;Pares=$nums.Count;MinSeg=$nums[0];MedianaSeg=$nums[[int][math]::Floor(($nums.Count-1)/2)];MaxSeg=$nums[-1]}
} | Format-Table -AutoSize
Write-Host 'DIFERENCIAS TRAS APLICAR LA ZONA WINDOWS ACTUAL AL RELOJ DEL LOG (solo hipotesis)' -ForegroundColor Cyan
$dtRows | Group-Object Modo,Comparacion | ForEach-Object {
    [pscustomobject]@{Modo=$_.Group[0].Modo;Comparacion=$_.Group[0].Comparacion;Eventos=$_.Count}
} | Format-Table -AutoSize
Write-Host 'ULTIMOS 6 PARES POR MODO (sin identificadores)' -ForegroundColor Cyan
$dtRows | Where-Object {$null -ne $_.Local -and $null -ne $_.Utc} | Group-Object Modo | ForEach-Object {
    $_.Group | Sort-Object Local -Descending | Select-Object -First 6 | ForEach-Object {
        [pscustomobject]@{Modo=$_.Modo;LogLocal=$_.Local.ToString('yyyy-MM-dd HH:mm:ss.fff');DtUtcCandidato=$_.Utc.ToString('yyyy-MM-dd HH:mm:ss.fff')+'Z';DeltaSeg=$_.DiferenciaHipotesisSeg}
    }
} | Format-Table -AutoSize
Write-Host 'Coincidencia temporal no demuestra por si sola la semantica de dt. No se normalizaron fechas ni se asignaron ciclos.' -ForegroundColor Yellow
Write-Host 'Core y ciclos intactos: SHA-256 correcto. No se escribieron archivos ni se enviaron datos.' -ForegroundColor Green
