# Tarkoide | Laboratorio de transicion Seasonal v0.1 | PowerShell 5.1
# Solo datos ficticios. Los tres modulos existentes se ejecutan con rutas de laboratorio.
# La activacion y el enrutamiento se prueban en memoria: NO se instalan en produccion.
param([string]$Modulos = $PSScriptRoot)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$script:Pruebas = 0
function Assert-Igual($real,$esperado,[string]$nombre) {
    if ($real -cne $esperado) { throw ('FALLO: {0} | esperado: {1} | obtenido: {2}' -f $nombre,$esperado,$real) }
    $script:Pruebas++
    Write-Host ('OK | ' + $nombre) -ForegroundColor Green
}
function Leer([string]$p) { ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($p)) }
function Json($o) { ConvertTo-Json -InputObject $o -Depth 12 -Compress }
function Copia($o) { ConvertFrom-Json -InputObject (Json $o) }
function Escribir([string]$p,$o) { [IO.File]::WriteAllText($p,(Json $o),(New-Object Text.UTF8Encoding($false))) }
function Hash([string]$p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash }
function Evento([string]$h,[string]$modo,[string]$fecha,[int]$orden) {
    $id = '1234567890abcdef12345678'
    $sesion = 'log_simulacion'
    $archivo = 'simulacion push-notifications_000.log'
    [pscustomobject][ordered]@{
        ClaveOrigen=('{0}|{1}|{2}|{3}|12|{4}' -f $h,$sesion,$archivo,$orden,$id)
        HuellaPerfil=$h; Modo=$modo; Ciclo='Sin verificar'; MisionID=$id
        Tipo=12; Estado='Completada'; FechaLog=$fecha; Sesion=$sesion; Archivo=$archivo; Orden=$orden
    }
}
function Instante([string]$s) {
    # No inventar zona horaria; solo aceptar un instante ISO explicito de esta prueba.
    if ($s -cnotmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,7})?(?:Z|[+-]\d{2}:\d{2})$') { throw 'Instante sin zona o formato invalido.' }
    [datetimeoffset]::Parse($s,[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::None).ToUniversalTime()
}
function Abrir-Simulado($registro,[string]$huella,[string]$inicio,[string]$cierre,[bool]$vinculoConfirmado) {
    $r = Copia $registro
    $old = @($r.Ciclos | Where-Object { $_.Nombre -ceq 'Seasonal - base anterior' })
    $new = @($r.Ciclos | Where-Object { $_.Nombre -ceq 'Seasonal - siguiente' })
    if ($old.Count -ne 1 -or $new.Count -ne 1) { throw 'Pareja ambigua.' }
    if ($old[0].Estado -cne 'Archivado provisional' -or $new[0].Estado -cne 'Pendiente de apertura' -or $new[0].Habilitado) { throw 'Transicion no permitida.' }
    if (!$vinculoConfirmado -or $huella -cnotmatch '^[0-9a-f]{64}$') { throw 'Identidad nueva no confirmada.' }
    if (@($r.Ciclos | Where-Object { $_.Modo -cne 'PvpSeason' -and $_.HuellaPerfil -ceq $huella }).Count -gt 0) { throw 'Identidad de otro modo.' }
    $t = Instante $inicio; $f = Instante $cierre
    if ($t -lt $f) { throw 'Apertura anterior al cierre.' }
    # Prototipo: ambos limites son aportados y confirmados, no deducidos de la fecha de ejecucion.
    $old[0].FinUTC = $f.ToString('o')
    $new[0].HuellaPerfil = $huella
    $new[0].InicioUTC = $t.ToString('o')
    $new[0].Estado = 'Activo simulado'
    $new[0].Habilitado = $true
    return $r
}
function Ruta-Simulada($r,$e,[bool]$sesionVerificada) {
    if (!$sesionVerificada) { return 'Sin asignar' }
    $base = @($r.Ciclos | Where-Object { $_.HuellaPerfil -ceq $e.HuellaPerfil -and $_.Modo -ceq $e.Modo -and $_.ClavesBase -ccontains $e.ClaveOrigen })
    if ($base.Count -eq 1) { return [string]$base[0].CicloID }
    if ($base.Count -gt 1) { return 'Sin asignar' }
    # Una clave historica con identidad o modo inconsistentes no se recicla.
    if (@($r.Ciclos | Where-Object { $_.ClavesBase -ccontains $e.ClaveOrigen }).Count -gt 0) { return 'Sin asignar' }
    $n = @($r.Ciclos | Where-Object { $_.Modo -ceq 'PvpSeason' -and $_.Modo -ceq $e.Modo -and $_.HuellaPerfil -ceq $e.HuellaPerfil -and $_.Habilitado -eq $true -and $_.Estado -ceq 'Activo simulado' })
    if ($n.Count -ne 1) { return 'Sin asignar' }
    try { $t = Instante $e.FechaLog; $i = Instante $n[0].InicioUTC } catch { return 'Sin asignar' }
    if ($t -lt $i) { return 'Sin asignar' }
    return [string]$n[0].CicloID
}
function Esperar-Rechazo([scriptblock]$accion,[string]$nombre,[string]$mensaje) {
    $rechazo = $false
    try { $null = & $accion } catch {
        if ($_.Exception.Message -notlike ('*' + $mensaje + '*')) { throw }
        $rechazo = $true
    }
    Assert-Igual $rechazo $true $nombre
}
$backupScript = Join-Path $Modulos 'Tarkoide-Respaldo-PreWipe.ps1'
$prepareScript = Join-Path $Modulos 'Tarkoide-Preparar-Ciclos.ps1'
$archiveScript = Join-Path $Modulos 'Tarkoide-Archivar-Seasonal.ps1'
foreach ($p in @($backupScript,$prepareScript,$archiveScript)) {
    if (!(Test-Path -LiteralPath $p -PathType Leaf)) { throw ('Falta modulo del laboratorio: ' + $p) }
}
$root = Join-Path ([IO.Path]::GetTempPath()) ('Tarkoide-Lab-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($root)
$almacen = Join-Path $root 'evidencia-v1.json'
$respaldos = Join-Path $root 'respaldos'
$ciclos = Join-Path $root 'ciclos-v1.json'
$regular = 'a' * 64; $season = 'b' * 64; $newSeason = 'c' * 64; $ajeno = 'd' * 64
$cierre = '2030-01-02T00:00:00Z'; $inicio = '2030-01-03T00:00:00Z'
$eRegular = Evento $regular 'Regular' '2030-01-01T12:00:00Z' 1
$eOld = Evento $season 'PvpSeason' '2030-01-01T12:00:00Z' 2
$eExtra = Evento $season 'PvpSeason' '2030-01-01T15:00:00Z' 3
$eSame = Evento $season 'PvpSeason' '2030-01-03T00:00:00Z' 4
$eNew = Evento $newSeason 'PvpSeason' '2030-01-03T00:00:01Z' 5
$doc = [pscustomobject][ordered]@{ Esquema=1; Tipo='Evidencia historica sin ciclo verificado'; Perfiles=@(
    [pscustomobject]@{ Modo='Regular'; HuellaPerfil=$regular; Eventos=@($eRegular) },
    [pscustomobject]@{ Modo='PvpSeason'; HuellaPerfil=$season; Eventos=@($eOld) }
) }
Write-Host 'TARKOIDE | Simulacion de wipe (datos ficticios)' -ForegroundColor Cyan
Write-Host ('Laboratorio: ' + $root)
try {
    Escribir $almacen $doc
    $hashOriginal = Hash $almacen
    & $backupScript -Almacen $almacen -Destino $respaldos -Etiqueta 'LABORATORIO FICTICIO'
    & $prepareScript -Almacen $almacen -Respaldos $respaldos
    $antes = Leer $ciclos; $hashAntes = Hash $ciclos
    Assert-Igual (@($antes.Ciclos).Count) 3 'Registro de tres ciclos'
    Assert-Igual $antes.TotalBase 2 'Base ficticia conservada'
    & $archiveScript -Almacen $almacen -Respaldos $respaldos
    Assert-Igual (Hash $ciclos) $hashAntes 'Vista previa no modifica registro'
    Esperar-Rechazo { Abrir-Simulado $antes $season $inicio $cierre $true } 'No abrir antes de archivar' 'Transicion no permitida'
    $extraDoc = Copia $doc
    $extraDoc.Perfiles[1].Eventos = @($eOld,$eExtra)
    Escribir $almacen $extraDoc
    Esperar-Rechazo { & $archiveScript -Almacen $almacen -Respaldos $respaldos -ConfirmarCierre } 'Cierre rechazado con evidencia extra' 'Hay evidencia adicional Seasonal'
    Assert-Igual (Hash $ciclos) $hashAntes 'Rechazo conserva registro'
    Escribir $almacen $doc
    Assert-Igual (Hash $almacen) $hashOriginal 'Fixture restaurada'
    & $archiveScript -Almacen $almacen -Respaldos $respaldos -ConfirmarCierre
    $arch = Leer $ciclos; $hashArch = Hash $ciclos
    $b = @($arch.Ciclos | Where-Object { $_.Nombre -ceq 'Seasonal - base anterior' })[0]
    $n = @($arch.Ciclos | Where-Object { $_.Nombre -ceq 'Seasonal - siguiente' })[0]
    $p = @($arch.Ciclos | Where-Object { $_.Modo -ceq 'Regular' })[0]
    $pAntes = @($antes.Ciclos | Where-Object { $_.Modo -ceq 'Regular' })[0]
    Assert-Igual $b.Estado 'Archivado provisional' 'Cierre de base Seasonal'
    Assert-Igual $n.Habilitado $false 'Siguiente sigue bloqueado'
    Assert-Igual (Json $p) (Json $pAntes) 'Permanente intacto tras cierre'
    & $archiveScript -Almacen $almacen -Respaldos $respaldos -ConfirmarCierre
    Assert-Igual (Hash $ciclos) $hashArch 'Repetir cierre no cambia registro'
    Assert-Igual (Ruta-Simulada $arch $eSame $true) 'Sin asignar' 'Evento nuevo bloqueado antes de apertura'
    Esperar-Rechazo { Abrir-Simulado $arch $newSeason $inicio $cierre $false } 'Rechazar identidad no confirmada' 'Identidad nueva no confirmada'
    Esperar-Rechazo { Abrir-Simulado $arch $regular $inicio $cierre $true } 'Rechazar huella de Permanente' 'Identidad de otro modo'
    Esperar-Rechazo { Abrir-Simulado $arch $season '2030-01-01T00:00:00Z' $cierre $true } 'Rechazar limites invertidos' 'Apertura anterior al cierre'
    $same = Abrir-Simulado $arch $season $inicio $cierre $true
    $different = Abrir-Simulado $arch $newSeason $inicio $cierre $true
    Assert-Igual (Ruta-Simulada $same $eOld $true) $b.CicloID 'Misma huella: historia queda en base'
    Assert-Igual (Ruta-Simulada $same $eSame $true) $n.CicloID 'Misma huella: evento en apertura va al nuevo ciclo'
    Assert-Igual (Ruta-Simulada $different $eOld $true) $b.CicloID 'Huella nueva: historia queda en base'
    Assert-Igual (Ruta-Simulada $different $eNew $true) $n.CicloID 'Huella nueva: evento va al nuevo ciclo'
    Assert-Igual (Ruta-Simulada $different $eSame $true) 'Sin asignar' 'Huella anterior no entra en ciclo nuevo de otra identidad'
    Assert-Igual (Ruta-Simulada $same $eExtra $true) 'Sin asignar' 'Evento antiguo no incluido queda pendiente'
    $gap = Evento $season 'PvpSeason' '2030-01-02T12:00:00Z' 6
    Assert-Igual (Ruta-Simulada $same $gap $true) 'Sin asignar' 'Evento en intervalo cerrado queda pendiente'
    $noZone = Evento $season 'PvpSeason' '2030-01-03T10:00:00' 7
    Assert-Igual (Ruta-Simulada $same $noZone $true) 'Sin asignar' 'Fecha sin zona no se asigna'
    $other = Evento $ajeno 'PvpSeason' '2030-01-03T10:00:00Z' 8
    Assert-Igual (Ruta-Simulada $same $other $true) 'Sin asignar' 'Otro jugador no entra en ciclo actual'
    Assert-Igual (Ruta-Simulada $same $eSame $false) 'Sin asignar' 'Sesion ambigua excluida'
    Assert-Igual (Ruta-Simulada $same $eRegular $true) $p.CicloID 'Permanente conserva su ciclo'
    Assert-Igual (Hash $almacen) $hashOriginal 'Evidencia ficticia original intacta'
    Assert-Igual (Hash $ciclos) $hashArch 'Aperturas solo en memoria'
    Write-Host ('RESULTADO: {0}/{0} comprobaciones correctas' -f $script:Pruebas) -ForegroundColor Green
    Write-Host 'No se abrio ni archivo ninguna temporada real. No se enviaron datos.' -ForegroundColor Cyan
} finally {
    # No borrar archivos de usuario. El laboratorio se conserva para inspeccion.
    Write-Host ('Archivos ficticios del laboratorio: ' + $root)
}
