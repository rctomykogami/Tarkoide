# TARKOIDE - diagnostic v19b1 (independent, read-only, Windows PowerShell 5.1)
[CmdletBinding()]
param(
    [string]$Desde,
    [string]$Accion,
    [string]$Hasta,
    [string]$Logs,
    [switch]$Autoprueba
)
$ErrorActionPreference = 'Stop'
$inv = [Globalization.CultureInfo]::InvariantCulture
$stamp = '(?m)^[ \t]*(?:\[)?(?<fecha>\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}:\d{2})(?:[.,]\d+)?'
$rules = [ordered]@{
    'Palabra STORY' = '(?i)\bstory(?:line)?\b|\bstoryQuest\b|\bstoryTask\b'
    'Palabra SIDE' = '(?i)\bside[ _-]?(?:quest|task|mission)\b|"(?:side|sideQuest|sideTask)"'
    'Palabra OPERATIONAL' = '(?i)\boperational\b|\boperational(?:Quest|Task)\b'
    'Palabra SEASONAL' = '(?i)\bseasonal\b|\bseasonal(?:Quest|Task)\b'
    'Clave quest/task' = '(?i)"(?:quest|quests|questId|qid|task|tasks|taskId)"\s*:'
    'Clave objective/condition' = '(?i)"(?:objective|objectives|objectiveId|condition|conditions|conditionId|completedConditions)"\s*:'
    'Clave status/progress' = '(?i)"(?:questStatus|taskStatus|progress|progressValue|status|statusTimers)"\s*:'
    'Clave contador' = '(?i)"(?:counter|counters|counterId|counterValue|currentValue|targetValue|isCompleted)"\s*:'
    'Ruta quest/task' = '(?i)/(?:quest|quests|task|tasks)(?=/|[?\s"''|]|$)'
    'Palabra quest/task' = '(?i)\b(?:quest|quests|task|tasks|questId|taskId)\b'
    'Palabra accept/start' = '(?i)\b(?:acceptQuest|startQuest|questAccept|questStart|acceptTask|startTask)\b|/(?:quest|task)/(?:accept|start)\b'
    'Palabra complete/finish' = '(?i)\b(?:completeQuest|finishQuest|questComplete|questFinish|completeTask|finishTask)\b|/(?:quest|task)/(?:complete|finish)\b'
    'Marcador Regular' = '(?i)\bRegular\b'
    'Marcador PvpSeason' = '(?i)\bPvpSeason\b'
}
function Convert-Clock([string]$Value) {
    [datetime]::ParseExact($Value.Replace('T',' '), 'yyyy-MM-dd HH:mm:ss', $inv, [Globalization.DateTimeStyles]::None)
}
function Get-Signals([string]$Block) {
    foreach ($key in $rules.Keys) {
        if ([regex]::IsMatch($Block, $rules[$key])) { $key }
    }
    # Only fixed numeric types already observed in v19a. Not proof of a quest event.
    foreach ($kind in @(2,10,12)) {
        if ($Block -match ('(?i)"(?:type|notificationType)"\s*:\s*"?' + $kind + '"?(?![\d.])')) {
            "Campo type $kind"
        }
    }
}
function Get-LogKind([string]$Name) {
    if ($Name -match '(?i)push') { 'push' }
    elseif ($Name -match '(?i)application') { 'application' }
    elseif ($Name -match '(?i)backend') { 'backend' }
    else { 'otro log' }
}
function Test-Diagnostic {
    $sample = "2026-12-06 19:50:00.123 +03:00|fake`n{""questId"":""example"",""type"":10,""objectiveId"":""x""}`n2026-12-06 19:50:01.000 +03:00|PvpSeason"
    $hits = [regex]::Matches($sample,$stamp)
    $signals = @(Get-Signals $sample)
    if ($hits.Count -ne 2 -or $signals -notcontains 'Clave quest/task' -or $signals -notcontains 'Campo type 10' -or $signals -notcontains 'Marcador PvpSeason' -or $signals -notcontains 'Clave objective/condition') { throw 'Autoprueba fallida.' }
    if (@(Get-Signals '{"type":100}').Count -ne 0) { throw 'Autoprueba de limite numerico fallida.' }
    if ((Convert-Clock '2026-12-06 19:50:00').Second -ne 0) { throw 'Autoprueba de reloj fallida.' }
    Write-Host 'Autoprueba v19b1 correcta (datos ficticios).' -ForegroundColor Green
}
Test-Diagnostic
if ($Autoprueba) { return }
if (-not $Desde -or -not $Accion) { throw 'Indicar -Desde y -Accion en formato yyyy-MM-dd HH:mm:ss.' }
$start = Convert-Clock $Desde
$actionTime = Convert-Clock $Accion
if ($Hasta) { $end = Convert-Clock $Hasta } else { $end = Get-Date }
if ($start -ge $actionTime -or $actionTime -ge $end) { throw 'Debe cumplirse Desde < Accion < Hasta.' }
if (-not $Logs) {
    $candidates = @()
    foreach ($root in @($env:ProgramFiles, ${env:ProgramFiles(x86)}, 'C:\Battlestate Games', 'D:\Battlestate Games', 'E:\Battlestate Games')) {
        # Directory.Exists returns false for absent drives/directories.
        # Path.Combine constructs a string without resolving a PowerShell drive.
        if ($root -and [IO.Directory]::Exists($root)) {
            $candidates += [IO.Path]::Combine($root, 'EFT\Logs')
            $candidates += [IO.Path]::Combine($root, 'Escape from Tarkov\Logs')
            $candidates += [IO.Path]::Combine($root, 'Battlestate Games\EFT\Logs')
        }
    }
    $found = @($candidates | Sort-Object -Unique | Where-Object { [IO.Directory]::Exists($_) })
    if ($found.Count -ne 1) { throw 'No se encontro una unica carpeta Logs. Repetir con -Logs "ruta completa a la carpeta Logs de EFT".' }
    $Logs = $found[0]
}
if (-not (Test-Path -LiteralPath $Logs -PathType Container -ErrorAction SilentlyContinue)) { throw 'La carpeta indicada con -Logs no existe.' }
# Restrict discovery to the selected log directory. No writes, no registry, no network calls.
$enumErrors = @()
$files = @(Get-ChildItem -LiteralPath $Logs -File -Recurse -Filter '*.log' -ErrorAction SilentlyContinue -ErrorVariable enumErrors)
if ($files.Count -eq 0) { throw 'No se encontraron archivos .log en la carpeta indicada.' }
$counts = @{}
$coverage = @{}
$timeline = New-Object 'System.Collections.Generic.List[object]'
$read = 0; $failed = 0; $oversize = 0; $noStamp = 0; $badStamp = 0; $skippedLargeBlock = 0
foreach ($file in $files) {
    if ($file.Length -gt 32MB) { $oversize++; continue }
    $kind = Get-LogKind $file.Name
    $reader = $null; $stream = $null
    try {
        $stream = [IO.File]::Open($file.FullName,[IO.FileMode]::Open,[IO.FileAccess]::Read,([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        if ($stream.Length -gt 32MB) { $oversize++; continue }
        $reader = [IO.StreamReader]::new($stream)
        # Read only the file size observed when opening, with a hard character ceiling.
        $limit = [int][Math]::Min($stream.Length, 32MB)
        if ($limit -eq 0) { $content = '' } else {
            $buffer = New-Object 'char[]' $limit
            $n = $reader.ReadBlock($buffer,0,$limit)
            $content = [string]::new($buffer,0,$n)
        }
        $read++
    } catch { $failed++; continue }
    finally {
        if ($null -ne $reader) { $reader.Dispose() }
        elseif ($null -ne $stream) { $stream.Dispose() }
    }
    $hits = [regex]::Matches($content,$stamp)
    if ($hits.Count -eq 0) { $noStamp++; continue }
    for ($i=0; $i -lt $hits.Count; $i++) {
        $hit = $hits[$i]
        try { $when = Convert-Clock $hit.Groups['fecha'].Value } catch { $badStamp++; continue }
        if ($when -lt $start -or $when -ge $end) { continue }
        if ($when -lt $actionTime) { $phase = 'A-previo' } else { $phase = 'B-accion' }
        $coverKey = "$phase|$kind"
        $coverage[$coverKey] = 1 + [int]$coverage[$coverKey]
        if ($i + 1 -lt $hits.Count) { $stop = $hits[$i+1].Index } else { $stop = $content.Length }
        $len = $stop - $hit.Index
        if ($len -gt 1MB) { $skippedLargeBlock++; continue }
        $block = $content.Substring($hit.Index,$len)
        $signals = @(Get-Signals $block)
        foreach ($signal in $signals) {
            $key = "$phase|$kind|$signal"
            $counts[$key] = 1 + [int]$counts[$key]
        }
        if ($signals.Count -gt 0) {
            $timeline.Add([pscustomobject]@{ Fecha=$when; Fase=$phase; Archivo=$kind; Indicios=($signals -join '; ') })
        }
    }
}
Write-Host "`nTARKOIDE | v19b1 | STORY/SIDE - comparacion controlada" -ForegroundColor Cyan
Write-Host ('A-previo: {0:yyyy-MM-dd HH:mm:ss} a {1:yyyy-MM-dd HH:mm:ss} ({2:N0} s)' -f $start,$actionTime,($actionTime-$start).TotalSeconds)
Write-Host ('B-accion: {0:yyyy-MM-dd HH:mm:ss} a {1:yyyy-MM-dd HH:mm:ss} ({2:N0} s)' -f $actionTime,$end,($end-$actionTime).TotalSeconds)
Write-Host "Archivos: $($files.Count) | Leidos: $read | >32MB: $oversize | Fallos: $failed | Errores enumeracion: $($enumErrors.Count)"
Write-Host "Sin fecha reconocida: $noStamp | Fechas invalidas: $badStamp | Bloques >1MB omitidos: $skippedLargeBlock"
Write-Host "`n1. COBERTURA - bloques con fecha, no eventos unicos" -ForegroundColor Cyan
$covRows = @(foreach ($kind in @('application','backend','push','otro log')) {
    [pscustomobject]@{ Archivo=$kind; Previo=[int]$coverage["A-previo|$kind"]; Accion=[int]$coverage["B-accion|$kind"] }
})
$covRows | Format-Table -AutoSize
Write-Host '2. INDICIOS - conteos por bloque; las etiquetas pueden coincidir' -ForegroundColor Cyan
$rows = @(foreach ($kind in @('application','backend','push','otro log')) {
    foreach ($signal in (@($rules.Keys) + @('Campo type 2','Campo type 10','Campo type 12'))) {
        $a = [int]$counts["A-previo|$kind|$signal"]; $b = [int]$counts["B-accion|$kind|$signal"]
        if ($a -gt 0 -or $b -gt 0) { [pscustomobject]@{ Archivo=$kind; Indicio=$signal; Previo=$a; Accion=$b } }
    }
})
if ($rows.Count) { $rows | Format-Table -AutoSize } else { Write-Host 'Sin coincidencias en las reglas examinadas.' }
Write-Host '3. CRONOLOGIA - ultimos 25 bloques con indicios de cada fase' -ForegroundColor Cyan
foreach ($phase in @('A-previo','B-accion')) {
    $items = @($timeline | Where-Object { $_.Fase -eq $phase } | Sort-Object Fecha,Archivo)
    Write-Host ("$phase : " + $items.Count + ' bloques con indicios')
    $items | Select-Object -Last 25 | Format-Table @{Label='Fecha';Expression={$_.Fecha.ToString('HH:mm:ss')}},Archivo,Indicios -Wrap -AutoSize
}
Write-Host 'No se infiere categoria, modo ni progreso. No se deduplican archivos.' -ForegroundColor Yellow
Write-Host 'Comparar ventanas de duracion similar. Ausencia de indicios no demuestra ausencia de datos.' -ForegroundColor Yellow
Write-Host 'Solo lectura de .log; no se muestran IDs, rutas, URLs ni contenido original.' -ForegroundColor Green
