# Tarkoide | Diagnostico de transiciones v0.1 | Windows PowerShell 5.1
# Solo lectura de logs. No asigna eventos, no modifica Core ni Agent.
[CmdletBinding()]
param(
    [string]$Logs = 'D:\Jueguitos\steamapps\common\Escape from Tarkov\build\Logs',
    [ValidateRange(1,10)][int]$MaxSesiones = 3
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

$prefix = '(?m)(?=^\d{4}[-.]\d{2}[-.]\d{2}\s+\d{2}:\d{2}:\d{2})'
$timePattern = '^\d{4}[-.]\d{2}[-.]\d{2}\s+\d{2}:\d{2}:\d{2}(?:[.,]\d+)?(?:\s*[+-]\d{2}:\d{2})?'
function Get-Stamp([string]$block) {
    $stamp = [regex]::Match($block,$timePattern).Value
    if (!$stamp) { return '[fecha no reconocida]' }
    return $stamp
}
function Write-Markers($snapshot) {
    $n = 0
    foreach ($file in @($snapshot | Where-Object Nombre -like '*application*.log')) {
        Write-Host ('Archivo: ' + $file.Nombre)
        $order = 0
        foreach ($block in [regex]::Split($file.Texto,$prefix)) {
            $order++
            $stamp = Get-Stamp $block
            $markers = [regex]::Matches($block,'Session mode:\s*(?<mode>[^\s|]+)|ProfileId:\s*(?<profile>\w+)\s+AccountId:\s*(?<account>\d+)')
            foreach ($marker in $markers) {
                $n++
                if ($marker.Groups['mode'].Success) {
                    $mode = $marker.Groups['mode'].Value
                    if ($mode -cnotin @('Regular','PvpSeason')) { $mode = 'Otro modo' }
                    Write-Host ('  {0} | bloque {1} | MODO: {2}' -f $stamp,$order,$mode)
                } else {
                    $profileId = $marker.Groups['profile'].Value
                    $account = $marker.Groups['account'].Value
                    $regular = (Get-Huella 'Regular' $profileId $account).Substring(0,12)
                    $seasonal = (Get-Huella 'PvpSeason' $profileId $account).Substring(0,12)
                    Write-Host ('  {0} | bloque {1} | IDENTIDAD: Regular={2} / Seasonal={3} (hipotesis)' -f $stamp,$order,$regular,$seasonal)
                }
            }
        }
    }
    Write-Host ('Marcadores de identidad/modo: ' + $n)
}
function Write-Notifications($snapshot) {
    $n = 0; $unparsed = 0
    foreach ($file in @($snapshot | Where-Object Nombre -like '*push-notifications*.log')) {
        Write-Host ('Archivo: ' + $file.Nombre)
        $order = 0
        foreach ($block in [regex]::Split($file.Texto,$prefix)) {
            $order++
            if ($block -notmatch 'Got notification\s*\|\s*ChatMessageReceived') { continue }
            $start = $block.IndexOf('{'); $end = $block.LastIndexOf('}')
            if ($start -lt 0 -or $end -lt $start) { $unparsed++; continue }
            try {
                $data = $block.Substring($start,$end-$start+1) | ConvertFrom-Json -ErrorAction Stop
                $type = [int]$data.message.type
                $quest = ([string]$data.message.templateId -split '\s+')[0]
            } catch { $unparsed++; continue }
            if ($type -notin 10,11,12) { continue }
            if ($quest -notmatch '^[a-fA-F0-9]{24}$') { $unparsed++; continue }
            $state = switch ($type) { 10 {'Aceptada'} 11 {'Fallida'} 12 {'Completada'} }
            $n++
            Write-Host ('  {0} | bloque {1} | {2} ({3}) | mision {4}' -f (Get-Stamp $block),$order,$state,$type,$quest.ToLowerInvariant())
        }
    }
    Write-Host ('Eventos de mision sin asignar: ' + $n)
    Write-Host ('Notificaciones no interpretadas: ' + $unparsed)
}
try {
    Write-Host 'TARKOIDE | Diagnostico de transiciones v0.1 (solo lectura)' -ForegroundColor Cyan
    $today = (Get-Date).Date
    $sessions = @(foreach ($d in (Get-ChildItem -LiteralPath $Logs -Directory)) {
        if ($d.Name -notmatch '^log_(\d{4}\.\d{2}\.\d{2}_\d{1,2}-\d{2}-\d{2})_') { continue }
        $date = [datetime]::MinValue
        if ([datetime]::TryParseExact($Matches[1],[string[]]@('yyyy.MM.dd_H-mm-ss','yyyy.MM.dd_HH-mm-ss'),[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::None,[ref]$date) -and $date.Date -eq $today) {
            [pscustomobject]@{ Nombre=$d.Name; Ruta=$d.FullName; Fecha=$date }
        }
    })
    $sessions = @($sessions | Sort-Object Fecha -Descending | Select-Object -First $MaxSesiones | Sort-Object Fecha)
    if ($sessions.Count -eq 0) { throw 'No se encontraron sesiones de hoy.' }
    $ok = 0
    foreach ($session in $sessions) {
        Write-Host ("`nSESION: " + $session.Nombre) -ForegroundColor Cyan
        try {
            $a = @(Get-Snapshot $session.Ruta)
            Start-Sleep -Milliseconds 750
            $b = @(Get-Snapshot $session.Ruta)
            if (!(Same-Snapshot $a $b)) { throw 'Logs cambiaron entre lecturas.' }
        } catch {
            Write-Host ('Lectura aplazada: ' + $_.Exception.Message) -ForegroundColor Yellow
            continue
        }
        $ok++
        Write-Host 'MARCADORES DE APLICACION (orden por archivo)' -ForegroundColor Green
        Write-Markers $b
        Write-Host 'NOTIFICACIONES DE MISION (sin identidad asignada)' -ForegroundColor Green
        Write-Notifications $b
    }
    Write-Host ("`nSesiones con lectura estable: {0}/{1}" -f $ok,$sessions.Count)
    Write-Host 'Los horarios son los del log; las huellas alternativas no prueban el modo.' -ForegroundColor Yellow
    Write-Host 'No se asignaron eventos ni se escribieron archivos. No se enviaron datos.' -ForegroundColor Cyan
    if ($ok -ne $sessions.Count) { exit 1 }
} catch {
    Write-Host ('DIAGNOSTICO APLAZADO: ' + $_.Exception.Message) -ForegroundColor Yellow
    exit 1
}
