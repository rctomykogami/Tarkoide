# Tarkoide Core | Respaldo historico pre-wipe v0.1 | Windows PowerShell 5.1
# No modifica evidencia original, Agent, juego ni servicios externos.
param(
    [string]$Almacen = (Join-Path $env:LOCALAPPDATA 'TarkoideCorePreview\evidencia-v1.json'),
    [string]$Destino = (Join-Path $env:LOCALAPPDATA 'TarkoideBackups'),
    [string]$Etiqueta = 'Kord Breach - pre-cierre'
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$Almacen = [IO.Path]::GetFullPath($Almacen)
if (!(Test-Path -LiteralPath $Almacen -PathType Leaf)) { throw 'No se encontro evidencia-v1.json.' }
$lockPath = Join-Path (Split-Path -Path $Almacen -Parent) 'almacen.lock'
# Mismo bloqueo que Tarkoide-Almacen-Local.ps1. Si esta ocupado, no continuar.
$lock = [IO.File]::Open($lockPath,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
try { $bytes = [IO.File]::ReadAllBytes($Almacen) } finally { $lock.Dispose() }
$texto = [Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF)
$doc = ConvertFrom-Json -InputObject $texto
if ($doc.Esquema -ne 1 -or $doc.Tipo -cne 'Evidencia historica sin ciclo verificado') { throw 'Esquema de evidencia incompatible.' }
$huellas = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
$claves = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
$perfiles = @(foreach ($p in @($doc.Perfiles)) {
    $h = [string]$p.HuellaPerfil; $modo = [string]$p.Modo
    if ($h -cnotmatch '^[0-9a-f]{64}$' -or $modo -cnotin @('Regular','PvpSeason') -or !$huellas.Add($h)) { throw 'Identidad invalida o duplicada.' }
    $eventos = @($p.Eventos)
    foreach ($e in $eventos) {
        if ($e.HuellaPerfil -cne $h -or $e.Modo -cne $modo -or $e.Ciclo -cne 'Sin verificar') { throw 'Evento fuera de su perfil o esquema.' }
        if ([string]$e.MisionID -cnotmatch '^[0-9a-f]{24}$') { throw 'ID de mision invalido.' }
        $estado = switch ([string]$e.Tipo) { '10' {'Aceptada'} '11' {'Fallida'} '12' {'Completada'} default { throw 'Tipo desconocido.' } }
        $clave = '{0}|{1}|{2}|{3}|{4}|{5}' -f $h,$e.Sesion,$e.Archivo,$e.Orden,$e.Tipo,$e.MisionID
        if ($e.Estado -cne $estado -or $e.ClaveOrigen -cne $clave -or !$claves.Add($clave)) { throw 'Evento inconsistente o duplicado.' }
    }
    [pscustomobject][ordered]@{ Modo=$modo; HuellaPerfil=$h; Eventos=$eventos.Count; Ciclo='Sin verificar' }
})
if ($perfiles.Count -eq 0) { throw 'No hay perfiles en el almacen.' }
$sha = [Security.Cryptography.SHA256]::Create()
try { $hash = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','').ToLowerInvariant() } finally { $sha.Dispose() }
$root = [IO.Path]::GetFullPath($Destino)
[void][IO.Directory]::CreateDirectory($root)
$stamp = [datetimeoffset]::UtcNow
$nombre = 'prewipe-' + $stamp.ToString('yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N')
$final = Join-Path $root $nombre
$tmp = Join-Path $root ('.incompleto-' + $nombre)
[void][IO.Directory]::CreateDirectory($tmp)
try {
    $copia = Join-Path $tmp 'evidencia-v1.json'
    [IO.File]::WriteAllBytes($copia,$bytes)
    if ((Get-FileHash -LiteralPath $copia -Algorithm SHA256).Hash.ToLowerInvariant() -cne $hash) { throw 'La copia no coincide con el original leido.' }
    $manifest = [pscustomobject][ordered]@{
        Esquema=1; Tipo='Snapshot de evidencia historica'; Etiqueta=$Etiqueta
        CapturadoUTC=$stamp.ToString('o'); SHA256=$hash; Archivo='evidencia-v1.json'
        TotalEventos=$claves.Count; Perfiles=$perfiles; CiclosConfirmados=$false
        Nota='La etiqueta identifica el respaldo, no asigna temporadas a los eventos. No es una copia completa del personaje.'
    }
    $manifestPath = Join-Path $tmp 'manifest.json'
    [IO.File]::WriteAllText($manifestPath,(ConvertTo-Json -InputObject $manifest -Depth 6),(New-Object Text.UTF8Encoding($false)))
    $check = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($check.SHA256 -cne $hash -or $check.TotalEventos -ne $claves.Count -or @($check.Perfiles).Count -ne $perfiles.Count) { throw 'Manifest inconsistente.' }
    [IO.Directory]::Move($tmp,$final)
} catch {
    # Un directorio incompleto no se considera un respaldo valido.
    throw
}
Write-Host 'TARKOIDE | Respaldo previo al wipe verificado' -ForegroundColor Green
$perfiles | Sort-Object Modo | Select-Object Modo,@{N='Huella';E={$_.HuellaPerfil.Substring(0,12)}},Eventos,Ciclo | Format-Table -AutoSize
Write-Host ('Total respaldado: ' + $claves.Count)
Write-Host 'SHA-256: correcto' -ForegroundColor Green
Write-Host ('Carpeta: ' + $final)
Write-Host 'No se asignaron ciclos ni se modifico el almacen original. No se enviaron datos.' -ForegroundColor Cyan
