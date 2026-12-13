# Tarkoide Core | Registro de ciclos v0.1 | Windows PowerShell 5.1
# Crea un registro provisional a partir de un respaldo verificado.
# No activa temporadas, no modifica la evidencia y no envia datos.
param(
    [string]$Almacen = (Join-Path $env:LOCALAPPDATA 'TarkoideCorePreview\evidencia-v1.json'),
    [string]$Respaldos = (Join-Path $env:LOCALAPPDATA 'TarkoideBackups'),
    [string]$Respaldo = ''
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
function Hash-Bytes([byte[]]$bytes) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','').ToLowerInvariant() }
    finally { $sha.Dispose() }
}
function Leer-Json([byte[]]$bytes) {
    ConvertFrom-Json -InputObject ([Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF))
}
function Mostrar-Registro($reg, [string]$ruta) {
    Write-Host 'TARKOIDE | Registro de ciclos' -ForegroundColor Green
    $reg.Ciclos | Select-Object Modo,Nombre,Estado,EventosBase | Format-Table -AutoSize
    Write-Host ('Eventos de base conservados: ' + $reg.TotalBase)
    Write-Host ('Archivo: ' + $ruta)
    Write-Host 'Ciclo nuevo no habilitado. Los eventos nuevos no se asignan automaticamente.' -ForegroundColor Cyan
    Write-Host 'No se modifico la evidencia, el Agent ni Google Sheets.' -ForegroundColor Cyan
}
$Almacen = [IO.Path]::GetFullPath($Almacen)
$root = Split-Path -Path $Almacen -Parent
$ruta = Join-Path $root 'ciclos-v1.json'
if (!(Test-Path -LiteralPath $Almacen -PathType Leaf)) { throw 'No se encontro el almacen.' }
$lock = [IO.File]::Open((Join-Path $root 'almacen.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
$tmp = $null
try {
    if (Test-Path -LiteralPath $ruta -PathType Leaf) {
        $reg = Leer-Json ([IO.File]::ReadAllBytes($ruta))
        if ($reg.Esquema -ne 1 -or $reg.Tipo -cne 'Registro provisional de ciclos') { throw 'Registro existente incompatible. No se sobrescribira.' }
        Write-Host 'Registro existente: sin cambios.'
        Mostrar-Registro $reg $ruta
        return
    }
    if (!$Respaldo) {
        $ultimo = Get-ChildItem -LiteralPath $Respaldos -Directory -Filter 'prewipe-*' | Where-Object {
            (Test-Path -LiteralPath (Join-Path $_.FullName 'manifest.json') -PathType Leaf) -and
            (Test-Path -LiteralPath (Join-Path $_.FullName 'evidencia-v1.json') -PathType Leaf)
        } | Sort-Object Name -Descending | Select-Object -First 1
        if (!$ultimo) { throw 'No hay respaldos completos.' }
        $Respaldo = $ultimo.FullName
    }
    $Respaldo = [IO.Path]::GetFullPath($Respaldo)
    $manifest = Leer-Json ([IO.File]::ReadAllBytes((Join-Path $Respaldo 'manifest.json')))
    $bytes = [IO.File]::ReadAllBytes((Join-Path $Respaldo 'evidencia-v1.json'))
    $hash = Hash-Bytes $bytes
    if ($manifest.Esquema -ne 1 -or $manifest.Tipo -cne 'Snapshot de evidencia historica' -or $manifest.Archivo -cne 'evidencia-v1.json' -or $manifest.SHA256 -cne $hash) { throw 'Respaldo no valido.' }
    if ((Hash-Bytes ([IO.File]::ReadAllBytes($Almacen))) -cne $hash) { throw 'El almacen cambio desde el respaldo. Genera un nuevo respaldo antes de preparar los ciclos.' }
    $doc = Leer-Json $bytes
    if ($doc.Esquema -ne 1 -or $doc.Tipo -cne 'Evidencia historica sin ciclo verificado') { throw 'Esquema de evidencia incompatible.' }
    $claves = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $huellas = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $ciclos = @(foreach ($p in @($doc.Perfiles)) {
        $h = [string]$p.HuellaPerfil; $modo = [string]$p.Modo
        if ($h -cnotmatch '^[0-9a-f]{64}$' -or $modo -cnotin @('Regular','PvpSeason') -or !$huellas.Add($h)) { throw 'Perfil invalido.' }
        $eventos = @($p.Eventos)
        $m = @($manifest.Perfiles | Where-Object { $_.HuellaPerfil -ceq $h -and $_.Modo -ceq $modo })
        if ($m.Count -ne 1 -or $m[0].Eventos -ne $eventos.Count) { throw 'Manifest de perfil inconsistente.' }
        $keys = @(foreach ($e in $eventos) {
            if ($e.HuellaPerfil -cne $h -or $e.Modo -cne $modo -or $e.Ciclo -cne 'Sin verificar') { throw 'Evento fuera de perfil.' }
            $estado = switch ([string]$e.Tipo) { '10' {'Aceptada'} '11' {'Fallida'} '12' {'Completada'} default { throw 'Tipo de evento invalido.' } }
            $k = '{0}|{1}|{2}|{3}|{4}|{5}' -f $h,$e.Sesion,$e.Archivo,$e.Orden,$e.Tipo,$e.MisionID
            if ($e.MisionID -cnotmatch '^[0-9a-f]{24}$' -or $e.Estado -cne $estado -or $e.ClaveOrigen -cne $k -or !$claves.Add($k)) { throw 'Evento inconsistente o duplicado.' }
            $k
        })
        $nombre = if ($modo -ceq 'Regular') { 'Permanente - base historica' } else { 'Seasonal - base anterior' }
        [pscustomobject][ordered]@{
            CicloID=[guid]::NewGuid().ToString('N'); Modo=$modo; Nombre=$nombre
            Estado='Base provisional'; HuellaPerfil=$h; PerfilAnterior=$null
            EventosBase=$keys.Count; ClavesBase=$keys; InicioUTC=$null; FinUTC=$null
            Habilitado=$false
        }
        if ($modo -ceq 'PvpSeason') {
            [pscustomobject][ordered]@{
                CicloID=[guid]::NewGuid().ToString('N'); Modo=$modo; Nombre='Seasonal - siguiente'
                Estado='Pendiente de apertura'; HuellaPerfil=$null; PerfilAnterior=$h
                EventosBase=0; ClavesBase=@(); InicioUTC=$null; FinUTC=$null; Habilitado=$false
            }
        }
    })
    if ($huellas.Count -ne @($manifest.Perfiles).Count -or $claves.Count -ne $manifest.TotalEventos -or $huellas.Count -eq 0) { throw 'Totales inconsistentes.' }
    $reg = [pscustomobject][ordered]@{
        Esquema=1; Tipo='Registro provisional de ciclos'; CreadoUTC=[datetimeoffset]::UtcNow.ToString('o')
        Respaldo= (Split-Path -Path $Respaldo -Leaf); SHA256Base=$hash; CapturadoUTC=$manifest.CapturadoUTC
        TotalBase=$claves.Count; Ciclos=$ciclos
        Politica='ClavesBase son evidencia anterior al respaldo, no una asignacion de temporada confirmada. Toda evidencia no incluida queda sin asignar. Activacion requiere limite temporal e identidad confirmados.'
    }
    $tmp = Join-Path $root ('ciclos-' + [guid]::NewGuid().ToString('N') + '.tmp')
    [IO.File]::WriteAllText($tmp,(ConvertTo-Json -InputObject $reg -Depth 8),(New-Object Text.UTF8Encoding($false)))
    $check = Leer-Json ([IO.File]::ReadAllBytes($tmp))
    if ((ConvertTo-Json -InputObject $check -Depth 8 -Compress) -cne (ConvertTo-Json -InputObject $reg -Depth 8 -Compress)) { throw 'Validacion de serializacion fallida.' }
    [IO.File]::Move($tmp,$ruta)
    Mostrar-Registro $reg $ruta
} finally {
    if ($tmp -and (Test-Path -LiteralPath $tmp)) { Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue }
    $lock.Dispose()
}
