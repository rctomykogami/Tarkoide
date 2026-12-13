# Tarkoide | Exportacion aislada multiperfil v0.1 | Windows PowerShell 5.1
# Lee logs y crea una exportacion local nueva. No modifica Agent, Drive, Apps Script ni los logs.
# El resultado es evidencia historica sin ciclo verificado, NO progreso actual.
param(
    [string]$Logs = 'D:\Jueguitos\steamapps\common\Escape from Tarkov\build\Logs',
    [string]$PerfilLocal = (Join-Path $env:LOCALAPPDATA 'TarkoideAgent\profile.txt'),
    [string]$Destino = (Join-Path $env:LOCALAPPDATA 'TarkoidePreview')
)
$ErrorActionPreference = 'Stop'
if (Get-Process -Name 'EscapeFromTarkov' -ErrorAction SilentlyContinue) { throw 'Cierra Escape from Tarkov antes de exportar el historial.' }
if (!(Test-Path -LiteralPath $Logs -PathType Container)) { throw 'No se encuentra la carpeta de logs.' }
$legacy = ''
if (Test-Path -LiteralPath $PerfilLocal -PathType Leaf) {
    $legacy = ([string](Get-Content -LiteralPath $PerfilLocal -Raw)).Trim()
    if ($legacy -notmatch '^\w+$') { throw 'El identificador local del Agent no tiene el formato esperado.' }
}
function Get-Huella([string]$modo, [string]$perfil, [string]$cuenta) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes(('tarkoide-profile-v1|{0}|{1}|{2}' -f $modo.ToLowerInvariant(), $cuenta, $perfil.ToLowerInvariant()))
        return [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '').ToLowerInvariant()
    } finally { $sha.Dispose() }
}
$rows = @(foreach ($dir in (Get-ChildItem -LiteralPath $Logs -Directory)) {
    if ($dir.Name -notmatch '^log_(\d{4}\.\d{2}\.\d{2}_\d{1,2}-\d{2}-\d{2})_') { continue }
    $date = [datetime]::MinValue
    $ok = [datetime]::TryParseExact($Matches[1], [string[]]@('yyyy.MM.dd_H-mm-ss','yyyy.MM.dd_HH-mm-ss'), [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$date)
    if (!$ok) { continue }
    $status = 'Sin identidad'; $mode = '-'; $fp = ''; $matchLegacy = '-'
    try {
        $files = @(Get-ChildItem -LiteralPath $dir.FullName -File -Filter '*application*.log' | Sort-Object Name)
        $body = ($files | ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw }) -join "`n"
        $modes = @([regex]::Matches($body, 'Session mode:\s*([^\s|]+)') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
        $pairs = @([regex]::Matches($body, 'ProfileId:\s*(\w+)\s+AccountId:\s*(\d+)') | ForEach-Object { $_.Groups[1].Value.ToLowerInvariant() + '|' + $_.Groups[2].Value } | Sort-Object -Unique)
        if ($modes.Count -gt 0) { $mode = $modes -join ', ' }
        if ($modes.Count -gt 1 -or $pairs.Count -gt 1) { $status = 'Ambigua' }
        elseif ($modes.Count -eq 1 -and $pairs.Count -eq 1) {
            if ($modes[0] -cnotin @('Regular','PvpSeason')) { $status = 'Modo no habilitado' }
            else {
                $parts = $pairs[0].Split('|')
                $fp = Get-Huella $modes[0] $parts[0] $parts[1]
                $status = 'Identificada'
                if ($legacy) {
                    if ($modes[0] -ceq 'Regular' -and $parts[0] -ieq $legacy) { $matchLegacy = 'Si' }
                    else { $matchLegacy = 'No' }
                }
            }
        }
    } catch { $status = 'Error de lectura'; $fp = ''; $matchLegacy = '-' }
    [pscustomobject]@{ Fecha = $date; Modo = $mode; HuellaCompleta = $fp; Estado = $status; Legado = $matchLegacy; Carpeta = $dir.FullName }
})
$valid = @($rows | Where-Object { $_.Estado -eq 'Identificada' })
$prefix = '(?m)(?=^\d{4}[-.]\d{2}[-.]\d{2}\s+\d{2}:\d{2}:\d{2})'
if ($valid.Count -eq 0) { throw 'No hay sesiones identificadas.' }
$exports = New-Object 'System.Collections.Generic.List[object]'
$report = @(foreach ($g in ($valid | Group-Object HuellaCompleta)) {
    $accepted = 0; $failed = 0; $completed = 0; $parseErrors = 0
    $fileErrors = 0; $noFiles = 0
    $quests = New-Object 'System.Collections.Generic.HashSet[string]'
    $keys = New-Object 'System.Collections.Generic.HashSet[string]'
    $events = New-Object 'System.Collections.Generic.List[object]'
    foreach ($session in ($g.Group | Sort-Object Fecha,Carpeta)) {
        try {
            $files = @(Get-ChildItem -LiteralPath $session.Carpeta -File -Filter '*push-notifications*.log' -ErrorAction Stop | Sort-Object Name)
        } catch { $fileErrors++; continue }
        if ($files.Count -eq 0) { $noFiles++; continue }
        foreach ($file in $files) {
            try { $body = Get-Content -LiteralPath $file.FullName -Raw -ErrorAction Stop }
            catch { $fileErrors++; continue }
            if ([string]::IsNullOrWhiteSpace($body)) { continue }
            $sequence = 0
            foreach ($block in [regex]::Split($body, $prefix)) {
                $sequence++
                if ($block -notmatch 'Got notification\s*\|\s*ChatMessageReceived') { continue }
                $start = $block.IndexOf('{'); $end = $block.LastIndexOf('}')
                if ($start -lt 0 -or $end -lt $start) { $parseErrors++; continue }
                try {
                    $data = $block.Substring($start, $end - $start + 1) | ConvertFrom-Json -ErrorAction Stop
                    $type = [int]$data.message.type
                    $quest = ([string]$data.message.templateId -split '\s+')[0]
                } catch { $parseErrors++; continue }
                if ($type -notin 10,11,12 -or $quest -notmatch '^[a-fA-F0-9]{24}$') { continue }
                $quest = $quest.ToLowerInvariant()
                $time = [regex]::Match($block, '^\d{4}[-.]\d{2}[-.]\d{2}\s+\d{2}:\d{2}:\d{2}(?:[.,]\d+)?(?:\s*[+-]\d{2}:\d{2})?').Value
                if (!$time) { $parseErrors++; continue }
                $state = switch ($type) { 10 {'Aceptada'} 11 {'Fallida'} 12 {'Completada'} }
                $sessionName = Split-Path -Path $session.Carpeta -Leaf
                # Identidad de origen: estable al volver a leer los mismos logs.
                # No garantiza deduplicacion semantica entre dispositivos.
                $key = '{0}|{1}|{2}|{3}|{4}|{5}' -f $g.Name,$sessionName,$file.Name,$sequence,$type,$quest
                if (!$keys.Add($key)) { throw 'Origen de evento duplicado dentro de la exportacion.' }
                $events.Add([pscustomobject][ordered]@{
                    ClaveOrigen = $key
                    HuellaPerfil = $g.Name
                    Modo = $session.Modo
                    Ciclo = 'Sin verificar'
                    MisionID = $quest
                    Tipo = $type
                    Estado = $state
                    FechaLog = $time
                    Sesion = $sessionName
                    Archivo = $file.Name
                    Orden = $sequence
                })
                [void]$quests.Add($quest)
                switch ($type) { 10 { $accepted++ } 11 { $failed++ } 12 { $completed++ } }
            }
        }
    }
    $exports.Add([pscustomobject]@{
        Huella = $g.Name
        Modo = $g.Group[0].Modo
        Eventos = $events
    })
    [pscustomobject]@{
        Modo = $g.Group[0].Modo
        Huella = $g.Name.Substring(0,12)
        Legado = $g.Group[0].Legado
        Sesiones = $g.Count
        Aceptaciones = $accepted
        Fallos = $failed
        Finalizaciones = $completed
        Eventos = $accepted + $failed + $completed
        MisionesDistintas = $quests.Count
        SesionesSinNotificaciones = $noFiles
        ErroresLectura = $fileErrors
        BloquesNoInterpretados = $parseErrors
    }
})
Write-Host 'TARKOIDE | Exportacion local aislada multiperfil' -ForegroundColor Cyan
Write-Host ('Sesiones analizadas: ' + $rows.Count)
Write-Host ('Sesiones excluidas: ' + ($rows.Count - $valid.Count))
Write-Host "`nEVENTOS POR IDENTIDAD" -ForegroundColor Green
$report | Sort-Object Modo,Huella | Format-List
Write-Host 'SESIONES EXCLUIDAS (sin importar eventos)' -ForegroundColor Cyan
$rows | Where-Object { $_.Estado -ne 'Identificada' } | Sort-Object Fecha | Select-Object @{N='Fecha';E={$_.Fecha.ToString('yyyy-MM-dd HH:mm')}},Modo,Estado | Format-Table -AutoSize
Write-Host 'Los conteos son eventos brutos, no estados actuales ni eventos deduplicados.'
if (@($report | Where-Object { $_.ErroresLectura -gt 0 -or $_.BloquesNoInterpretados -gt 0 -or $_.SesionesSinNotificaciones -gt 0 }).Count -gt 0 -or @($rows | Where-Object { $_.Estado -eq 'Error de lectura' }).Count -gt 0) {
    throw 'Hay lecturas incompletas. No se escribira una exportacion.'
}
# Cada ejecucion crea su propio espacio local. No toca exportaciones previas.
$root = [IO.Path]::GetFullPath($Destino)
$runName = ('exportacion-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N'))
$run = Join-Path $root $runName
[void](New-Item -ItemType Directory -Path $root -Force)
[void](New-Item -ItemType Directory -Path $run)
$manifest = @(foreach ($export in $exports) {
    $name = '{0}-{1}.csv' -f $export.Modo,$export.Huella
    if ($export.Eventos.Count -eq 0) { $name = '' }
    else {
        $path = Join-Path $run $name
        $export.Eventos | Export-Csv -LiteralPath $path -NoTypeInformation -Encoding UTF8
        $check = @(Import-Csv -LiteralPath $path)
        if ($check.Count -ne $export.Eventos.Count -or @($check | Where-Object { $_.HuellaPerfil -cne $export.Huella -or $_.Modo -cne $export.Modo }).Count -gt 0) {
            throw 'Validacion del CSV fallida; exportacion no confirmada.'
        }
    }
    [pscustomobject]@{ Modo = $export.Modo; HuellaPerfil = $export.Huella; Ciclo = 'Sin verificar'; Archivo = $name; Eventos = $export.Eventos.Count }
})
$manifest | Export-Csv -LiteralPath (Join-Path $run 'manifest.csv') -NoTypeInformation -Encoding UTF8
$excluded = @($rows | Where-Object { $_.Estado -ne 'Identificada' })
if ($excluded.Count -gt 0) {
    $excluded | Sort-Object Fecha | Select-Object @{N='Sesion';E={Split-Path -Path $_.Carpeta -Leaf}},Modo,Estado | Export-Csv -LiteralPath (Join-Path $run 'sesiones-excluidas.csv') -NoTypeInformation -Encoding UTF8
}
# Este marcador solo se escribe si todos los CSV y validaciones finalizaron.
Set-Content -LiteralPath (Join-Path $run 'EXPORTACION-COMPLETA.txt') -Value 'Evidencia historica local. Ciclos sin verificar. No importar como progreso actual.' -Encoding UTF8
Write-Host "`nARCHIVOS VERIFICADOS" -ForegroundColor Green
$manifest | Select-Object Modo,Eventos,Ciclo | Format-Table -AutoSize
Write-Host ('Total eventos exportados: ' + (($manifest | Measure-Object Eventos -Sum).Sum))
Write-Host ('Carpeta local: ' + $run)
Write-Host 'Exportacion local completa. No se enviaron datos ni se modifico el Agent.' -ForegroundColor Green
