# Tarkoide Core | Progreso historico v0.1 | Windows PowerShell 5.1
# Solo lectura. No asigna ciclos, no afirma estados actuales y no modifica el Agent.
param([string]$Almacen = (Join-Path $env:LOCALAPPDATA 'TarkoideCorePreview\evidencia-v1.json'))
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

# Referencia comunitaria (SPT), no confirmacion de la version oficial de EFT.
# https://github.com/sp-tarkov/server-csharp/blob/main/Libraries/SPTarkov.Server.Assets/SPT_Data/configs/quest.json
$plantillas = @{
    '61604635c725987e815b1a46' = 'Entrega'
    '616052ea3054fc0e2c24ce6e' = 'Eliminacion'
    '616041eb031af660100c9967' = 'Exploracion'
}
function Convertir-FechaLocal([string]$texto) {
    # Conserva el reloj local del log. No supone la zona horaria de esta PC.
    $m = [regex]::Match($texto, '^(?<dia>\d{4}[-.]\d{2}[-.]\d{2})\s+(?<hora>\d{2}:\d{2}:\d{2})(?:[.,](?<fraccion>\d+))?(?:\s*(?<zona>[+-]\d{2}:\d{2}))?$')
    if (!$m.Success) { throw 'Fecha de log no admitida.' }
    $base = $m.Groups['dia'].Value.Replace('.','-') + ' ' + $m.Groups['hora'].Value
    $fecha = [datetime]::ParseExact($base,'yyyy-MM-dd HH:mm:ss',[Globalization.CultureInfo]::InvariantCulture)
    $f = $m.Groups['fraccion'].Value.PadRight(7,'0').Substring(0,7)
    $fecha = $fecha.AddTicks([long]$f)
    $zona = $m.Groups['zona'].Value
    $utc = $null
    if ($zona) {
        $dto = [datetimeoffset]::ParseExact(($base + '.' + $f + ' ' + $zona),'yyyy-MM-dd HH:mm:ss.fffffff zzz',[Globalization.CultureInfo]::InvariantCulture)
        $utc = $dto.UtcDateTime.Ticks
    }
    [pscustomobject]@{ Local=$fecha.Ticks; UTC=$utc; Dia=$fecha.ToString('yyyy-MM-dd'); Zona=$zona }
}
function Get-TarkoideResumenHistorico($perfil) {
    $h = [string]$perfil.HuellaPerfil
    if ($h -cnotmatch '^[0-9a-f]{64}$' -or $perfil.Modo -cnotin @('Regular','PvpSeason')) { throw 'Perfil invalido.' }
    $claves = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $eventos = @(foreach ($e in @($perfil.Eventos)) {
        if ($e.HuellaPerfil -cne $h -or $e.Modo -cne $perfil.Modo -or $e.Ciclo -cne 'Sin verificar') { throw 'Evento fuera de perfil o ciclo.' }
        if ([string]$e.MisionID -cnotmatch '^[0-9a-f]{24}$') { throw 'ID de mision invalido.' }
        $estado = switch ([string]$e.Tipo) { '10' {'Aceptada'} '11' {'Fallida'} '12' {'Completada'} default { throw 'Tipo invalido.' } }
        if ($e.Estado -cne $estado -or !$claves.Add([string]$e.ClaveOrigen)) { throw 'Estado inconsistente o clave duplicada.' }
        $orden = [int]$e.Orden
        if ($orden -lt 1) { throw 'Orden invalido.' }
        $fecha = Convertir-FechaLocal ([string]$e.FechaLog)
        [pscustomobject]@{ ID=[string]$e.MisionID; Estado=$estado; Dia=$fecha.Dia; FechaLog=[string]$e.FechaLog; Local=$fecha.Local; UTC=$fecha.UTC; Zona=$fecha.Zona; Sesion=[string]$e.Sesion; Archivo=[string]$e.Archivo; Orden=$orden }
    })
    $filas = @(foreach ($g in ($eventos | Group-Object ID)) {
        $reg = @($g.Group)
        $dias = @($reg | Where-Object Estado -eq 'Completada' | Select-Object -ExpandProperty Dia | Sort-Object -Unique)
        $categoria = 'ID sin clasificar'
        if ($plantillas.ContainsKey($g.Name)) { $categoria = 'Plantilla repetible probable' }
        elseif ($dias.Count -gt 1) { $categoria = 'Finalizaciones repetidas: revisar' }
        # UTC si todos tienen offset, de lo contrario reloj local solo como vista historica.
        $conZona = @($reg | Where-Object { $null -ne $_.UTC }).Count
        $campo = if ($conZona -eq $reg.Count) { 'UTC' } else { 'Local' }
        $ordenTemporal = if ($campo -eq 'UTC') { 'UTC' } else { 'Reloj local (provisional)' }
        # Sort-Object conserva los ticks exactos.
        $ordenados = @($reg | Sort-Object -Property $campo -Descending)
        $ultimoTiempo = $ordenados[0].$campo
        $empate = @($reg | Where-Object { $_.$campo -eq $ultimoTiempo })
        $origenes = @($empate | ForEach-Object { $_.Sesion + '|' + $_.Archivo } | Sort-Object -Unique)
        if ($origenes.Count -eq 1) { $empate = @($empate | Sort-Object Orden -Descending | Select-Object -First 1) }
        $estados = @($empate | Select-Object -ExpandProperty Estado -Unique)
        $ultimo = if ($estados.Count -eq 1) { $estados[0] } else { 'Orden ambiguo' }
        if ($conZona -gt 0 -and $conZona -lt $reg.Count) { $ultimo = 'Orden no verificado (zonas mixtas)' }
        [pscustomobject]@{ MisionID=$g.Name; Categoria=$categoria; UltimoEvento=$ultimo; Eventos=$reg.Count; DiasFinalizacion=$dias.Count; OrdenTemporal=$ordenTemporal }
    })
    [pscustomobject]@{ Modo=$perfil.Modo; Huella=$h.Substring(0,12); Ciclo='Sin verificar'; TotalEventos=$eventos.Count; Filas=$filas }
}
if (!(Test-Path -LiteralPath $Almacen -PathType Leaf)) { throw 'No se encontro el almacen local.' }
$doc = Get-Content -LiteralPath $Almacen -Raw -Encoding UTF8 | ConvertFrom-Json
if ($doc.Esquema -ne 1 -or $doc.Tipo -cne 'Evidencia historica sin ciclo verificado') { throw 'Esquema incompatible.' }
$perfiles = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
Write-Host 'TARKOIDE CORE | Resumen historico por perfil (solo lectura)' -ForegroundColor Cyan
foreach ($p in @($doc.Perfiles | Sort-Object Modo,HuellaPerfil)) {
    if (!$perfiles.Add([string]$p.HuellaPerfil)) { throw 'Perfil duplicado.' }
    $r = Get-TarkoideResumenHistorico $p
    Write-Host ("`nPERFIL: {0} | {1} | ciclo sin verificar" -f $r.Modo,$r.Huella) -ForegroundColor Green
    Write-Host ('Eventos: ' + $r.TotalEventos)
    Write-Host ('IDs distintos: ' + @($r.Filas).Count)
    $probables = @($r.Filas | Where-Object Categoria -eq 'Plantilla repetible probable')
    $revisar = @($r.Filas | Where-Object Categoria -eq 'Finalizaciones repetidas: revisar')
    $resto = @($r.Filas | Where-Object Categoria -eq 'ID sin clasificar')
    Write-Host ('IDs de plantillas repetibles probables: ' + $probables.Count)
    Write-Host ('Eventos de esas plantillas: ' + (($probables | Measure-Object Eventos -Sum).Sum + 0))
    Write-Host ('Otros IDs con finalizaciones en dias distintos: ' + $revisar.Count)
    @($probables + $revisar) | Select-Object MisionID,Categoria,Eventos,DiasFinalizacion | Format-Table -AutoSize
    Write-Host ('IDs restantes (sin clasificar): ' + $resto.Count)
    Write-Host 'Ultimo evento registrado por ID restante; NO es el estado actual:'
    $resto | Group-Object UltimoEvento | Select-Object Name,Count | Format-Table -AutoSize
}
Write-Host 'No se confirmaron ciclos, no se asignaron estados actuales ni se modificaron archivos.' -ForegroundColor Cyan
