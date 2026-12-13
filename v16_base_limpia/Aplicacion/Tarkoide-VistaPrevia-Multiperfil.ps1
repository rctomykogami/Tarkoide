# Tarkoide | Vista previa de eventos multiperfil v0.1 | Windows PowerShell 5.1
# SOLO LECTURA. No modifica archivos, el Agent, Drive ni Apps Script.
param(
    [string]$Logs = 'D:\Jueguitos\steamapps\common\Escape from Tarkov\build\Logs',
    [string]$PerfilLocal = (Join-Path $env:LOCALAPPDATA 'TarkoideAgent\profile.txt')
)
$ErrorActionPreference = 'Stop'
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
$report = @(foreach ($g in ($valid | Group-Object HuellaCompleta)) {
    $accepted = 0; $failed = 0; $completed = 0; $parseErrors = 0
    $fileErrors = 0; $noFiles = 0
    $quests = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($session in $g.Group) {
        try {
            $files = @(Get-ChildItem -LiteralPath $session.Carpeta -File -Filter '*push-notifications*.log' -ErrorAction Stop)
        } catch { $fileErrors++; continue }
        if ($files.Count -eq 0) { $noFiles++; continue }
        foreach ($file in $files) {
            try { $body = Get-Content -LiteralPath $file.FullName -Raw -ErrorAction Stop }
            catch { $fileErrors++; continue }
            if ([string]::IsNullOrWhiteSpace($body)) { continue }
            foreach ($block in [regex]::Split($body, $prefix)) {
                if ($block -notmatch 'Got notification\s*\|\s*ChatMessageReceived') { continue }
                $start = $block.IndexOf('{'); $end = $block.LastIndexOf('}')
                if ($start -lt 0 -or $end -lt $start) { $parseErrors++; continue }
                try {
                    $data = $block.Substring($start, $end - $start + 1) | ConvertFrom-Json -ErrorAction Stop
                    $type = [int]$data.message.type
                    $quest = ([string]$data.message.templateId -split '\s+')[0]
                } catch { $parseErrors++; continue }
                if ($type -notin 10,11,12 -or $quest -notmatch '^[a-fA-F0-9]{24}$') { continue }
                [void]$quests.Add($quest.ToLowerInvariant())
                switch ($type) { 10 { $accepted++ } 11 { $failed++ } 12 { $completed++ } }
            }
        }
    }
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
Write-Host 'TARKOIDE | Vista previa de eventos multiperfil (solo lectura)' -ForegroundColor Cyan
Write-Host ('Sesiones analizadas: ' + $rows.Count)
Write-Host ('Sesiones excluidas: ' + ($rows.Count - $valid.Count))
Write-Host "`nEVENTOS POR IDENTIDAD" -ForegroundColor Green
$report | Sort-Object Modo,Huella | Format-List
Write-Host 'SESIONES EXCLUIDAS (sin importar eventos)' -ForegroundColor Cyan
$rows | Where-Object { $_.Estado -ne 'Identificada' } | Sort-Object Fecha | Select-Object @{N='Fecha';E={$_.Fecha.ToString('yyyy-MM-dd HH:mm')}},Modo,Estado | Format-Table -AutoSize
Write-Host 'Los conteos son eventos brutos, no estados actuales ni eventos deduplicados.'
Write-Host 'No se ha verificado un ciclo de temporada. No se modificaron archivos ni se enviaron datos.' -ForegroundColor Green
