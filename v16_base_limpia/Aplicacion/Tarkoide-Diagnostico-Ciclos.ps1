# Tarkoide | Diagnostico de ciclos v0.1 | Windows PowerShell 5.1
# Solo lectura: no escribe datos, no asigna ciclos ni consulta servicios externos.
param([string]$Almacen = (Join-Path $env:LOCALAPPDATA 'TarkoideCorePreview\evidencia-v1.json'))
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
if (!(Test-Path -LiteralPath $Almacen -PathType Leaf)) { throw 'No se encontro el almacen local.' }
$doc = Get-Content -LiteralPath $Almacen -Raw -Encoding UTF8 | ConvertFrom-Json
if ($doc.Esquema -ne 1 -or $doc.Tipo -cne 'Evidencia historica sin ciclo verificado') { throw 'Esquema de evidencia no compatible.' }
Write-Host 'TARKOIDE | Diagnostico de ciclos (solo lectura)' -ForegroundColor Cyan
foreach ($p in @($doc.Perfiles | Sort-Object Modo,HuellaPerfil)) {
    $h = [string]$p.HuellaPerfil
    if ($h -cnotmatch '^[0-9a-f]{64}$' -or $p.Modo -cnotin @('Regular','PvpSeason')) { throw 'Perfil invalido.' }
    $events = @(foreach ($e in @($p.Eventos)) {
        if ($e.HuellaPerfil -cne $h -or $e.Modo -cne $p.Modo -or $e.Ciclo -cne 'Sin verificar') { throw 'Evento incompatible con el perfil.' }
        if ($e.Tipo -notin 10,11,12 -or [string]$e.MisionID -cnotmatch '^[0-9a-f]{24}$') { throw 'Evento invalido.' }
        $date = [string]$e.FechaLog
        if ($date -notmatch '^\d{4}[-.]\d{2}[-.]\d{2}\s+\d{2}:\d{2}:\d{2}') { throw 'Fecha invalida.' }
        $day = [datetime]::ParseExact($date.Substring(0,10).Replace('.','-'),'yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture)
        [pscustomobject]@{ Dia=$day.ToString('yyyy-MM-dd'); Mes=$day.ToString('yyyy-MM'); ID=[string]$e.MisionID; Tipo=[int]$e.Tipo }
    })
    Write-Host ("`nPERFIL: {0} | {1} | {2} eventos" -f $p.Modo,$h.Substring(0,12),$events.Count) -ForegroundColor Green
    if ($events.Count -eq 0) { continue }
    Write-Host 'DISTRIBUCION MENSUAL (fecha local del log)'
    $monthly = @(foreach ($g in ($events | Group-Object Mes | Sort-Object Name)) {
        [pscustomobject]@{Mes=$g.Name; Aceptadas=@($g.Group | Where-Object Tipo -eq 10).Count; Fallidas=@($g.Group | Where-Object Tipo -eq 11).Count; Completadas=@($g.Group | Where-Object Tipo -eq 12).Count; Total=$g.Count}
    })
    $monthly | Format-Table -AutoSize
    $repeated = @(); $laterAccepted = @()
    foreach ($g in ($events | Group-Object ID)) {
        $finished = @($g.Group | Where-Object Tipo -eq 12 | Select-Object -ExpandProperty Dia | Sort-Object -Unique)
        if ($finished.Count -gt 1) {
            $repeated += [pscustomobject]@{MisionID=$g.Name; Dias=($finished -join ', ')}
        }
        if ($finished.Count -gt 0) {
            $first = $finished[0]
            $later = @($g.Group | Where-Object { $_.Tipo -eq 10 -and $_.Dia -gt $first } | Select-Object -ExpandProperty Dia | Sort-Object -Unique)
            if ($later.Count -gt 0) {
                $laterAccepted += [pscustomobject]@{MisionID=$g.Name; PrimeraFinalizacion=$first; AceptacionesPosteriores=($later -join ', ')}
            }
        }
    }
    Write-Host ('Misiones finalizadas en dias distintos: ' + $repeated.Count)
    if ($repeated.Count -gt 0) { $repeated | Format-Table -AutoSize -Wrap }
    Write-Host ('Misiones aceptadas en un dia posterior a una finalizacion: ' + $laterAccepted.Count)
    if ($laterAccepted.Count -gt 0) { $laterAccepted | Format-Table -AutoSize -Wrap }
}
Write-Host 'Las repeticiones son indicios, no prueba de wipe. Se omiten comparaciones dentro del mismo dia.' -ForegroundColor Yellow
Write-Host 'Sin ciclos asignados. No se modificaron archivos ni se enviaron datos.' -ForegroundColor Cyan
