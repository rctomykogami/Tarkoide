# Tarkoide | Diagnostico de perfiles v0.1 | Windows PowerShell 5.1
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
    [pscustomobject]@{ Fecha = $date; Modo = $mode; HuellaCompleta = $fp; Estado = $status; Legado = $matchLegacy }
})
$valid = @($rows | Where-Object { $_.Estado -eq 'Identificada' })
$summary = @(foreach ($g in ($valid | Group-Object HuellaCompleta)) {
    $ordered = @($g.Group | Sort-Object Fecha)
    [pscustomobject]@{
        Modo = $ordered[0].Modo
        Huella = $g.Name.Substring(0,12)
        Sesiones = $g.Count
        Primera = $ordered[0].Fecha.ToString('yyyy-MM-dd HH:mm')
        Ultima = $ordered[-1].Fecha.ToString('yyyy-MM-dd HH:mm')
        Legado = $ordered[0].Legado
    }
})
Write-Host 'TARKOIDE | Diagnostico multiperfil (solo lectura)' -ForegroundColor Cyan
Write-Host ('Perfil local previo encontrado: ' + [bool]$legacy)
Write-Host ('Sesiones analizadas: ' + $rows.Count)
Write-Host ('Identidades candidatas: ' + $summary.Count)
Write-Host "`nPERFILES DETECTADOS" -ForegroundColor Green
$summary | Sort-Object Modo,Primera | Format-Table -AutoSize
Write-Host 'CLASIFICACION DE SESIONES' -ForegroundColor Cyan
$rows | Group-Object Estado | Select-Object Name,Count | Format-Table -AutoSize
Write-Host 'ULTIMAS 8 SESIONES (no indica que el juego este abierto)' -ForegroundColor Cyan
$rows | Sort-Object Fecha -Descending | Select-Object -First 8 @{N='Fecha';E={$_.Fecha.ToString('yyyy-MM-dd HH:mm')}},Modo,@{N='Huella';E={if ($_.HuellaCompleta) {$_.HuellaCompleta.Substring(0,12)} else {'-'}}},Estado,Legado | Format-Table -AutoSize
Write-Host 'Una huella identifica un candidato, no una temporada ni un ciclo verificado.'
Write-Host 'No se modificaron archivos ni se enviaron datos.' -ForegroundColor Green
