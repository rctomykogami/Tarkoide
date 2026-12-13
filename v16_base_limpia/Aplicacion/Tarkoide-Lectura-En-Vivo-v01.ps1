# Tarkoide | Live read preview v0.1 | Windows PowerShell 5.1
# Read only. Never imports evidence, opens cycles, or accesses game memory.
[CmdletBinding()]
param(
    [string]$Logs = 'D:\Jueguitos\steamapps\common\Escape from Tarkov\build\Logs'
)
$ErrorActionPreference = 'Stop'

function Get-Game {
    $p = @(Get-Process -Name 'EscapeFromTarkov' -ErrorAction SilentlyContinue)
    if ($p.Count -ne 1) { throw 'Se requiere exactamente una instancia de Escape from Tarkov abierta.' }
    return [pscustomobject]@{ Id = $p[0].Id; Inicio = $p[0].StartTime }
}
function Get-LatestSession([string]$root) {
    $sessions = @(foreach ($d in (Get-ChildItem -LiteralPath $root -Directory)) {
        if ($d.Name -notmatch '^log_(\d{4}\.\d{2}\.\d{2}_\d{1,2}-\d{2}-\d{2})_') { continue }
        $date = [datetime]::MinValue
        if ([datetime]::TryParseExact($Matches[1], [string[]]@('yyyy.MM.dd_H-mm-ss','yyyy.MM.dd_HH-mm-ss'), [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$date)) {
            [pscustomobject]@{ Nombre=$d.Name; Ruta=$d.FullName; Fecha=$date }
        }
    })
    $sorted = @($sessions | Sort-Object Fecha -Descending)
    if ($sorted.Count -eq 0) { throw 'No hay carpetas de sesiones reconocibles.' }
    if ($sorted.Count -gt 1 -and $sorted[0].Fecha -eq $sorted[1].Fecha) { throw 'Hay dos sesiones igualmente recientes; lectura aplazada.' }
    return $sorted[0]
}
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
function Read-Events($snapshot,[string]$session,[string]$mode,[string]$fingerprint) {
    # Identical split and origin-key construction to Tarkoide-Exportar-Multiperfil.ps1.
    $prefix = '(?m)(?=^\d{4}[-.]\d{2}[-.]\d{2}\s+\d{2}:\d{2}:\d{2})'
    foreach ($file in @($snapshot | Where-Object Nombre -like '*push-notifications*.log')) {
        if ([string]::IsNullOrWhiteSpace($file.Texto)) { continue }
        $sequence = 0
        foreach ($block in [regex]::Split($file.Texto,$prefix)) {
            $sequence++
            if ($block -notmatch 'Got notification\s*\|\s*ChatMessageReceived') { continue }
            $start = $block.IndexOf('{'); $end = $block.LastIndexOf('}')
            if ($start -lt 0 -or $end -lt $start) { throw 'Notificacion incompleta; reintentar.' }
            try {
                $data = $block.Substring($start,$end-$start+1) | ConvertFrom-Json -ErrorAction Stop
                $type = [int]$data.message.type
                $quest = ([string]$data.message.templateId -split '\s+')[0]
            } catch { throw 'Notificacion no interpretable; no se confirma la lectura.' }
            if ($type -notin 10,11,12 -or $quest -notmatch '^[a-fA-F0-9]{24}$') { continue }
            $quest = $quest.ToLowerInvariant()
            $time = [regex]::Match($block,'^\d{4}[-.]\d{2}[-.]\d{2}\s+\d{2}:\d{2}:\d{2}(?:[.,]\d+)?(?:\s*[+-]\d{2}:\d{2})?').Value
            if (!$time) { throw 'Fecha de notificacion no interpretable.' }
            $state = switch ($type) { 10 {'Aceptada'} 11 {'Fallida'} 12 {'Completada'} }
            $key = '{0}|{1}|{2}|{3}|{4}|{5}' -f $fingerprint,$session,$file.Nombre,$sequence,$type,$quest
            [pscustomobject][ordered]@{
                ClaveOrigen=$key; HuellaPerfil=$fingerprint; Modo=$mode; Ciclo='Sin verificar'; MisionID=$quest; Tipo=$type; Estado=$state; FechaLog=$time; Sesion=$session; Archivo=$file.Nombre; Orden=$sequence
            }
        }
    }
}
$lock = $null
try {
    Write-Host 'TARKOIDE | Lectura en vivo v0.1 (solo lectura)' -ForegroundColor Cyan
    $game = Get-Game
    $session = Get-LatestSession $Logs
    # A recent folder is only a candidate, not proof of the currently selected character.
    if ($session.Fecha -lt $game.Inicio.AddMinutes(-2)) { throw 'La ultima carpeta parece anterior al proceso actual. Entra al menu del personaje y reintenta.' }
    $a = @(Get-Snapshot $session.Ruta)
    Start-Sleep -Milliseconds 750
    $b = @(Get-Snapshot $session.Ruta)
    $check = Get-LatestSession $Logs
    $game2 = Get-Game
    if ($check.Ruta -cne $session.Ruta -or $game.Id -ne $game2.Id -or $game.Inicio -ne $game2.Inicio -or !(Same-Snapshot $a $b)) { throw 'La sesion o los logs cambiaron entre lecturas; reintentar.' }
    $body = (@($b | Where-Object Nombre -like '*application*.log') | ForEach-Object { $_.Texto }) -join "`n"
    $modes = @([regex]::Matches($body,'Session mode:\s*([^\s|]+)') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
    $pairs = @([regex]::Matches($body,'ProfileId:\s*(\w+)\s+AccountId:\s*(\d+)') | ForEach-Object { $_.Groups[1].Value.ToLowerInvariant() + '|' + $_.Groups[2].Value } | Sort-Object -Unique)
    if ($modes.Count -ne 1 -or $pairs.Count -ne 1) { throw 'Sesion sin identidad unica o ambigua. No se confirma ningun evento.' }
    $mode = $modes[0]
    if ($mode -cnotin @('Regular','PvpSeason')) { throw 'Modo no habilitado en esta version.' }
    $parts = $pairs[0].Split('|')
    $fingerprint = Get-Huella $mode $parts[0] $parts[1]
    $events = @(Read-Events $b $session.Nombre $mode $fingerprint)
    $keys = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach ($e in $events) { if (!$keys.Add($e.ClaveOrigen)) { throw 'Origen duplicado en la lectura.' } }
    # Read the current Core under its existing lock; do not create or write any file.
    $core = Join-Path $env:LOCALAPPDATA 'TarkoideCorePreview'
    $lock = [IO.File]::Open((Join-Path $core 'almacen.lock'),[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::None)
    $doc = Get-Content -LiteralPath (Join-Path $core 'evidencia-v1.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($doc.Esquema -ne 1 -or $doc.Tipo -cne 'Evidencia historica sin ciclo verificado') { throw 'Almacen no compatible.' }
    $profiles = @($doc.Perfiles | Where-Object HuellaPerfil -ceq $fingerprint)
    if ($profiles.Count -gt 1 -or ($profiles.Count -eq 1 -and $profiles[0].Modo -cne $mode)) { throw 'Identidad inconsistente en almacen.' }
    $index = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    if ($profiles.Count -eq 1) { foreach ($e in @($profiles[0].Eventos)) { $index.Add([string]$e.ClaveOrigen,$e) } }
    $new = 0; $repeat = 0
    foreach ($e in $events) {
        if ($index.ContainsKey($e.ClaveOrigen)) {
            $old = $index[$e.ClaveOrigen]
            foreach ($field in @('ClaveOrigen','HuellaPerfil','Modo','Ciclo','MisionID','Tipo','Estado','FechaLog','Sesion','Archivo','Orden')) {
                if ([string]($old.$field) -cne [string]($e.$field)) { throw 'Conflicto de contenido para una clave de origen existente.' }
            }
            $repeat++
        } else { $new++ }
    }
    $lock.Dispose(); $lock = $null
    Write-Host ('Sesion candidata: ' + $session.Nombre)
    Write-Host ('Modo: ' + $mode)
    Write-Host ('Huella: ' + $fingerprint.Substring(0,12))
    Write-Host ('Identidad conocida en Core: ' + ($profiles.Count -eq 1))
    Write-Host ('Eventos de la sesion: ' + $events.Count)
    Write-Host ('Eventos ya almacenados: ' + $repeat)
    Write-Host ('Eventos nuevos candidatos: ' + $new)
    if ($events.Count -gt 0) { $events | Group-Object Estado | Select-Object Name,Count | Format-Table -AutoSize | Out-Host }
    Write-Host 'RESULTADO: dos lecturas coincidentes; vista previa correcta.' -ForegroundColor Green
    Write-Host 'No se confirma el perfil activo ni se asignan ciclos. No se escribieron archivos ni se enviaron datos.' -ForegroundColor Cyan
} catch {
    Write-Host ('LECTURA APLAZADA: ' + $_.Exception.Message) -ForegroundColor Yellow
    Write-Host 'No se importo evidencia ni se modificaron ciclos.' -ForegroundColor Cyan
    exit 1
} finally { if ($null -ne $lock) { $lock.Dispose() } }
