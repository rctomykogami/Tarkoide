# Tarkoide | Laboratorio de apertura persistente v0.3 | Windows PowerShell 5.1
# Ejecuta los cuatro modulos reales con rutas temporales y datos ficticios.
# No usa LOCALAPPDATA, datos del juego, Google Drive ni servicios externos.
[CmdletBinding()]
param([string]$Modulos = '')
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
# Resolver la ruta una vez dentro del cuerpo del script, no en el valor por defecto.
if ([string]::IsNullOrWhiteSpace($Modulos)) { $Modulos = $PSScriptRoot }
if ([string]::IsNullOrWhiteSpace($Modulos)) {
    throw 'No se pudo determinar la carpeta de modulos. Indicar -Modulos con la ruta de Descargas.'
}
if (!(Test-Path -LiteralPath $Modulos -PathType Container)) {
    throw ('Carpeta de modulos inexistente: ' + $Modulos)
}
$Modulos = (Get-Item -LiteralPath $Modulos).FullName
Write-Host ('TARKOIDE | Laboratorio v0.3 | Modulos: ' + $Modulos) -ForegroundColor Cyan
$script:Pruebas = 0
function Comprobar($real,$esperado,[string]$nombre) {
    if ($real -cne $esperado) { throw ('FALLO: {0} | esperado: {1} | obtenido: {2}' -f $nombre,$esperado,$real) }
    $script:Pruebas++
    Write-Host ('OK | ' + $nombre) -ForegroundColor Green
}
function Leer([string]$p) { ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($p,[Text.Encoding]::UTF8)) }
function Json($o) { ConvertTo-Json -InputObject $o -Depth 12 -Compress }
function Escribir([string]$p,$o) { [IO.File]::WriteAllText($p,(Json $o),(New-Object Text.UTF8Encoding($false))) }
function Hash([string]$p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash }
function Rechazo([scriptblock]$accion,[string]$mensaje,[string]$nombre) {
    $ok = $false
    try { & $accion | Out-Null } catch {
        if ($_.Exception.Message -notlike ('*' + $mensaje + '*')) { throw }
        $ok = $true
    }
    Comprobar $ok $true $nombre
}
function Evento([string]$h,[string]$modo,[string]$fecha,[int]$orden) {
    $id = '1234567890abcdef12345678'; $sesion = 'log_simulacion'; $archivo = 'simulacion push-notifications_000.log'
    [pscustomobject][ordered]@{
        ClaveOrigen=('{0}|{1}|{2}|{3}|12|{4}' -f $h,$sesion,$archivo,$orden,$id)
        HuellaPerfil=$h; Modo=$modo; Ciclo='Sin verificar'; MisionID=$id
        Tipo=12; Estado='Completada'; FechaLog=$fecha; Sesion=$sesion; Archivo=$archivo; Orden=$orden
    }
}
function Perfil([string]$h,[string]$modo,[object[]]$eventos) {
    [pscustomobject][ordered]@{ Modo=$modo; HuellaPerfil=$h; Eventos=$eventos }
}
function Documento([object[]]$perfiles) {
    [pscustomobject][ordered]@{ Esquema=1; Tipo='Evidencia historica sin ciclo verificado'; Perfiles=$perfiles }
}
$backupScript = Join-Path $Modulos 'Tarkoide-Respaldo-PreWipe.ps1'
$prepareScript = Join-Path $Modulos 'Tarkoide-Preparar-Ciclos.ps1'
$archiveScript = Join-Path $Modulos 'Tarkoide-Archivar-Seasonal.ps1'
$activateScript = Join-Path $Modulos 'Tarkoide-Activar-Seasonal-v02.ps1'
foreach ($p in @($backupScript,$prepareScript,$archiveScript,$activateScript)) {
    if (!(Test-Path -LiteralPath $p -PathType Leaf)) { throw ('Falta modulo: ' + $p) }
}
$root = Join-Path ([IO.Path]::GetTempPath()) ('Tarkoide-Lab-Apertura-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($root)
$regular = 'a' * 64; $season = 'b' * 64; $newSeason = 'c' * 64; $ajeno = 'd' * 64
# Limites ficticios pasados, relativos al reloj, para ejercitar las validaciones reales.
$now = [datetimeoffset]::UtcNow
$f = $now.AddDays(-4); $i = $now.AddDays(-3)
$cierre = $f.ToString('o'); $inicio = $i.ToString('o')
$fechaBase = $f.AddDays(-1).ToString('o')
$eRegular = Evento $regular 'Regular' $fechaBase 1
$eOld = Evento $season 'PvpSeason' $fechaBase 2
$baseDoc = Documento @((Perfil $regular 'Regular' @($eRegular)),(Perfil $season 'PvpSeason' @($eOld)))
Write-Host 'TARKOIDE | Laboratorio de apertura persistente' -ForegroundColor Cyan
try {
    foreach ($caso in @('Misma identidad','Nueva identidad')) {
        Write-Host ('CASO: ' + $caso) -ForegroundColor Cyan
        $dir = Join-Path $root ($caso.Replace(' ','-'))
        [void][IO.Directory]::CreateDirectory($dir)
        $almacen = Join-Path $dir 'evidencia-v1.json'; $respaldos = Join-Path $dir 'respaldos'; $registro = Join-Path $dir 'ciclos-v1.json'
        Escribir $almacen $baseDoc
        & $backupScript -Almacen $almacen -Destino $respaldos -Etiqueta 'LABORATORIO FICTICIO'
        & $prepareScript -Almacen $almacen -Respaldos $respaldos
        $huella = if ($caso -ceq 'Misma identidad') { $season } else { $newSeason }
        $params = @{ Almacen=$almacen; Respaldos=$respaldos; Huella=$huella; Cierre=$cierre; Apertura=$inicio }
        $hashPreparado = Hash $registro
        Rechazo { & $activateScript @params -ConfirmarApertura } 'El cierre anterior debe estar confirmado' 'Bloqueo antes de archivar'
        Comprobar (Hash $registro) $hashPreparado 'Rechazo inicial no modifica registro'
        & $archiveScript -Almacen $almacen -Respaldos $respaldos -ConfirmarCierre
        $arch = Leer $registro; $hashArch = Hash $registro
        if ($caso -ceq 'Misma identidad') {
            Rechazo { & $activateScript @params -ConfirmarApertura } 'No hay evidencia nueva' 'No abrir sin eventos nuevos'
        } else {
            Rechazo { & $activateScript @params -ConfirmarApertura } 'Huella inexistente' 'No abrir con identidad no registrada'
        }
        # Datos adicionales: evento en el limite de apertura, otro jugador, permanente y fecha sin zona.
        $eNuevo = Evento $huella 'PvpSeason' ($i.ToString('yyyy.MM.dd HH:mm:ss.fffffff zzz',[Globalization.CultureInfo]::InvariantCulture)) 3
        $eSinZona = Evento $huella 'PvpSeason' ($i.AddHours(2).ToString('yyyy-MM-ddTHH:mm:ss')) 4
        $eAjeno = Evento $ajeno 'PvpSeason' ($i.AddHours(1).ToString('o')) 5
        $eRegularNuevo = Evento $regular 'Regular' ($i.AddHours(1).ToString('o')) 6
        $ps = @((Perfil $regular 'Regular' @($eRegular,$eRegularNuevo)))
        if ($huella -ceq $season) { $ps += (Perfil $season 'PvpSeason' @($eOld,$eNuevo,$eSinZona)) }
        else { $ps += (Perfil $season 'PvpSeason' @($eOld)); $ps += (Perfil $huella 'PvpSeason' @($eNuevo,$eSinZona)) }
        $ps += (Perfil $ajeno 'PvpSeason' @($eAjeno))
        # Una fecha sin zona no debe bastar por si sola para abrir el ciclo.
        $sinZonaPerfiles = @((Perfil $regular 'Regular' @($eRegular)))
        if ($huella -ceq $season) { $sinZonaPerfiles += (Perfil $season 'PvpSeason' @($eOld,$eSinZona)) }
        else { $sinZonaPerfiles += (Perfil $season 'PvpSeason' @($eOld)); $sinZonaPerfiles += (Perfil $huella 'PvpSeason' @($eSinZona)) }
        Escribir $almacen (Documento $sinZonaPerfiles)
        Rechazo { & $activateScript @params -ConfirmarApertura } 'No hay evidencia nueva' 'Fecha sin zona no habilita apertura'
        $eAntes = Evento $huella 'PvpSeason' ($f.AddHours(-1).ToString('o')) 7
        $conAnterior = Leer $almacen
        $seleccionado = @($conAnterior.Perfiles | Where-Object HuellaPerfil -ceq $huella)[0]
        $seleccionado.Eventos = @($seleccionado.Eventos) + @($eNuevo,$eAntes)
        Escribir $almacen $conAnterior
        Rechazo { & $activateScript @params -ConfirmarApertura } 'Hay evidencia anterior al cierre' 'Rechazar evidencia anterior pendiente de identidad elegida'
        Comprobar (Hash $registro) $hashArch 'Rechazos conservan registro archivado'
        Escribir $almacen (Documento $ps)
        # Regresion: si cambia la huella, un evento previo al cierre de la
        # identidad anterior tambien debe bloquear la activacion.
        if ($caso -ceq 'Nueva identidad') {
            $conTardio = Leer $almacen
            $perfilAnterior = @($conTardio.Perfiles | Where-Object HuellaPerfil -ceq $season)[0]
            $eTardio = Evento $season 'PvpSeason' ($f.AddHours(-2).ToString('o')) 8
            $perfilAnterior.Eventos = @($perfilAnterior.Eventos) + @($eTardio)
            Escribir $almacen $conTardio
            Rechazo { & $activateScript @params -ConfirmarApertura } 'Hay evidencia anterior al cierre' 'Rechazar evento tardio de identidad anterior con huella nueva'
            Comprobar (Hash $registro) $hashArch 'Rechazo de evento tardio conserva registro archivado'
            Escribir $almacen (Documento $ps)
        }
        $hashEvidencia = Hash $almacen
        $regParams = $params.Clone(); $regParams.Huella = $regular
        Rechazo { & $activateScript @regParams -ConfirmarApertura } 'Huella inexistente, ambigua o de otro modo' 'Rechazar perfil permanente'
        $futParams = $params.Clone(); $futParams.Apertura = $now.AddDays(1).ToString('o')
        Rechazo { & $activateScript @futParams -ConfirmarApertura } 'Limites invertidos o futuros' 'Rechazar apertura futura'
        $invParams = $params.Clone(); $invParams.Apertura = $f.AddDays(-1).ToString('o')
        Rechazo { & $activateScript @invParams -ConfirmarApertura } 'Limites invertidos o futuros' 'Rechazar limites invertidos'
        & $activateScript @params
        Comprobar (Hash $registro) $hashArch 'Vista previa no escribe'
        & $activateScript @params -ConfirmarApertura
        $activo = Leer $registro; $hashActivo = Hash $registro
        $old = @($activo.Ciclos | Where-Object Nombre -ceq 'Seasonal - base anterior')[0]
        $next = @($activo.Ciclos | Where-Object Nombre -ceq 'Seasonal - siguiente')[0]
        $prevOld = @($arch.Ciclos | Where-Object Nombre -ceq 'Seasonal - base anterior')[0]
        $prevNext = @($arch.Ciclos | Where-Object Nombre -ceq 'Seasonal - siguiente')[0]
        Comprobar $next.Estado 'Activo confirmado' 'Nuevo ciclo activo en disco'
        Comprobar $next.Habilitado $true 'Nuevo ciclo habilitado'
        Comprobar $next.HuellaPerfil $huella 'Identidad elegida correctamente'
        Comprobar $next.InicioUTC $inicio 'Limite de apertura persistido'
        Comprobar $old.FinUTC $cierre 'Limite de cierre persistido'
        Comprobar $old.Estado 'Archivado provisional' 'Historial anterior sigue archivado'
        Comprobar (Json @($old.ClavesBase)) (Json @($prevOld.ClavesBase)) 'Claves historicas sin cambios'
        Comprobar $next.CicloID $prevNext.CicloID 'No crea ciclos duplicados'
        Comprobar $next.EventosBase 0 'Sin asignacion prematura de eventos'
        Comprobar (Json (@($activo.Ciclos | Where-Object Modo -ceq 'Regular')[0])) (Json (@($arch.Ciclos | Where-Object Modo -ceq 'Regular')[0])) 'Ciclo permanente intacto'
        Comprobar (Hash $almacen) $hashEvidencia 'Evidencia intacta tras apertura'
        $copias = @(Get-ChildItem -LiteralPath $dir -File -Filter 'ciclos-antes-apertura-*.json')
        Comprobar $copias.Count 1 'Copia previa creada'
        Comprobar (Hash $copias[0].FullName) $hashArch 'Copia previa identica'
        Rechazo { & $activateScript @params -ConfirmarApertura } 'Ciclo ya activo' 'Segunda confirmacion rechazada'
        & $activateScript -Almacen $almacen -Respaldos $respaldos
        Comprobar (Hash $registro) $hashActivo 'Repetir diagnostico no cambia registro'
        Comprobar (Hash $almacen) $hashEvidencia 'Evidencia sigue intacta'
    }
    if ($script:Pruebas -ne 54) { throw 'Cantidad de comprobaciones inesperada.' }
    Write-Host ('RESULTADO: 54/54 comprobaciones correctas') -ForegroundColor Green
    Write-Host 'Solo se modificaron archivos ficticios del laboratorio. No se enviaron datos.' -ForegroundColor Cyan
} catch {
    Write-Host ('ERROR | Comprobaciones superadas: ' + $script:Pruebas) -ForegroundColor Red
    Write-Host ('Ubicacion: ' + $_.InvocationInfo.PositionMessage) -ForegroundColor Red
    Write-Host ('Pila: ' + $_.ScriptStackTrace) -ForegroundColor Red
    throw
} finally {
    Write-Host ('Laboratorio conservado: ' + $root)
}
