# Tarkoide | Ensayo de incorporacion pre-wipe | Windows PowerShell 5.1
# Solo escribe en una nueva carpeta de ensayo local. No publica cambios al Core.
[CmdletBinding()]
param([string]$Modulos = '')
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
function Require($ok,[string]$msg) { if (!$ok) { throw $msg } }
function Hash([string]$p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLowerInvariant() }
function ReadJson([string]$p) { ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($p,[Text.Encoding]::UTF8)) }
function Compact($obj) { ConvertTo-Json -InputObject $obj -Depth 20 -Compress }
function WriteJson([string]$p,$obj) {
    [IO.File]::WriteAllText($p,(ConvertTo-Json -InputObject $obj -Depth 20),(New-Object Text.UTF8Encoding($false)))
    Require ((Compact (ReadJson $p)) -ceq (Compact $obj)) 'Error de serializacion.'
}
function AddIndex($e,$owner,$idx,$blocks) {
    Require ($e.HuellaPerfil -ceq $owner.HuellaPerfil -and $e.Modo -ceq $owner.Modo -and $e.Ciclo -ceq 'Sin verificar') 'Perfil o ciclo incompatible.'
    $state = switch ([string]$e.Tipo) { '10' {'Aceptada'} '11' {'Fallida'} '12' {'Completada'} default { throw 'Tipo desconocido.' } }
    $order = 0
    Require ([int]::TryParse([string]$e.Orden,[ref]$order) -and $order -gt 0) 'Orden invalido.'
    Require ($e.MisionID -cmatch '^[0-9a-f]{24}$' -and $e.Estado -ceq $state -and $e.Sesion -cmatch '^log_[^|/\\]+$' -and $e.Archivo -cmatch '^[^|/\\]*push-notifications[^|/\\]*\.log$') 'Evento invalido.'
    $block = '{0}|{1}|{2}' -f $e.Sesion,$e.Archivo,$order
    $key = '{0}|{1}|{2}|{3}' -f $e.HuellaPerfil,$block,$e.Tipo,$e.MisionID
    Require ($e.ClaveOrigen -ceq $key -and !$idx.ContainsKey($key) -and !$blocks.ContainsKey($block)) 'Origen duplicado o conflicto de bloque.'
    $idx.Add($key,$e); $blocks.Add($block,$key)
}
$lock = $null; $stage = $null
try {
    if (!$Modulos) { $Modulos = $PSScriptRoot }
    $backupScript = Join-Path $Modulos 'Tarkoide-Respaldo-PreWipe.ps1'
    $activationScript = Join-Path $Modulos 'Tarkoide-Activar-Seasonal-v02.ps1'
    foreach ($f in @($backupScript,$activationScript)) { Require (Test-Path -LiteralPath $f -PathType Leaf) ('Falta modulo: '+$f) }
    $core = Join-Path $env:LOCALAPPDATA 'TarkoideCorePreview'
    $originalBackups = Join-Path $env:LOCALAPPDATA 'TarkoideBackups'
    $ep = Join-Path $core 'evidencia-v1.json'; $cp = Join-Path $core 'ciclos-v1.json'
    $digest = 'e97a76268b08ad00591a8bf924f35013042488132aff53e7c25aa1f2e69d2bc4'
    $batchPath = Join-Path (Join-Path $env:LOCALAPPDATA 'TarkoideRecuperacionPreview') ('candidatos-'+$digest+'.json')
    Write-Host 'TARKOIDE | Ensayo de incorporacion v0.1 (Core real sin cambios)' -ForegroundColor Cyan
    $lock = [IO.File]::Open((Join-Path $core 'almacen.lock'),[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    $he = Hash $ep; $hc = Hash $cp
    Require ((Hash $batchPath) -ceq $digest) 'Lote no coincide con el SHA-256 esperado.'
    $batch = ReadJson $batchPath; $doc = ReadJson $ep; $reg = ReadJson $cp
    Require ($batch.Esquema -eq 1 -and $batch.Tipo -ceq 'Candidatos temporales no importados' -and $batch.TotalCore -eq 383 -and $batch.TotalCandidatos -eq 85 -and @($batch.Candidatos).Count -eq 85 -and $batch.MargenSegundos -eq 10) 'Lote inesperado.'
    Require ($batch.SHA256Evidencia -ceq $he -and $batch.SHA256Ciclos -ceq $hc) 'El Core cambio desde la recuperacion; no se puede usar este lote.'
    Require ($doc.Esquema -eq 1 -and $doc.Tipo -ceq 'Evidencia historica sin ciclo verificado' -and @($doc.Perfiles).Count -eq 2) 'Almacen incompatible.'
    Require ($reg.Esquema -eq 1 -and $reg.Tipo -ceq 'Registro provisional de ciclos' -and $reg.TotalBase -eq 383 -and @($reg.Ciclos).Count -eq 3 -and $reg.SHA256Base -ceq $he) 'Registro base incompatible.'
    Require ($reg.Respaldo -cmatch '^prewipe-[0-9]{8}-[0-9]{6}-[0-9a-f]{32}$') 'Referencia de respaldo invalida.'
    $oldBackup = Join-Path $originalBackups $reg.Respaldo
    Require ((Hash (Join-Path $oldBackup 'evidencia-v1.json')) -ceq $he) 'Respaldo anterior no coincide.'
    $byMode = @{}; $idx = @{}; $blocks = @{}; $oldRows = @{}
    $expected = @{ Regular=61; PvpSeason=322 }; $added = @{ Regular=0; PvpSeason=0 }
    $prefixes = @{Regular='207e137814d7'; PvpSeason='a115c2208d58'}
    foreach ($p in @($doc.Perfiles)) {
        Require ($p.Modo -cin @('Regular','PvpSeason') -and !$byMode.ContainsKey($p.Modo)) 'Modo inesperado o duplicado.'
        Require ($p.HuellaPerfil -cmatch '^[0-9a-f]{64}$' -and $p.HuellaPerfil.StartsWith($prefixes[$p.Modo],[StringComparison]::Ordinal) -and @($p.Eventos).Count -eq $expected[$p.Modo]) 'Perfil distinto del esperado.'
        $byMode.Add($p.Modo,$p)
        foreach ($e in @($p.Eventos)) { AddIndex $e $p $idx $blocks; $oldRows.Add($e.ClaveOrigen,(Compact $e)) }
    }
    Require ($idx.Count -eq 383) 'Total inicial incorrecto.'
    $oldIDs = @($reg.Ciclos | ForEach-Object {$_.CicloID})
    Require (@($oldIDs | Sort-Object -Unique).Count -eq 3) 'IDs de ciclo duplicados.'
    $next = @($reg.Ciclos | Where-Object Nombre -ceq 'Seasonal - siguiente')
    Require ($next.Count -eq 1 -and $next[0].Estado -ceq 'Pendiente de apertura' -and $next[0].Habilitado -eq $false -and $next[0].EventosBase -eq 0 -and @($next[0].ClavesBase).Count -eq 0 -and $null -eq $next[0].InicioUTC -and $null -eq $next[0].FinUTC -and $null -eq $next[0].HuellaPerfil) 'El ciclo siguiente no esta bloqueado.'
    $nextBefore = Compact $next[0]
    $baseNames = @{Regular='Permanente - base historica'; PvpSeason='Seasonal - base anterior'}
    $bases = @{}
    foreach ($mode in @('Regular','PvpSeason')) {
        $c = @($reg.Ciclos | Where-Object { $_.Modo -ceq $mode -and $_.Nombre -ceq $baseNames[$mode] })
        Require ($c.Count -eq 1 -and $c[0].Estado -ceq 'Base provisional' -and $c[0].Habilitado -eq $false -and $null -eq $c[0].FinUTC -and $null -eq $c[0].InicioUTC -and $c[0].HuellaPerfil -ceq $byMode[$mode].HuellaPerfil -and $c[0].EventosBase -eq $expected[$mode]) 'Ciclo base distinto del esperado.'
        $keys = @($byMode[$mode].Eventos | ForEach-Object {$_.ClaveOrigen} | Sort-Object)
        Require (($keys -join "`n") -ceq (@($c[0].ClavesBase | Sort-Object) -join "`n")) 'Claves originales de ciclo inconsistentes.'
        $bases.Add($mode,$c[0])
    }
    # Verify the original register in a separate copy using the already tested activation module.
    $stage = Join-Path (Join-Path $env:LOCALAPPDATA 'TarkoideIncorporacionPreview') ('ensayo-'+[guid]::NewGuid().ToString('N'))
    $stageCore = Join-Path $stage 'core'; $stageBackups = Join-Path $stage 'respaldos'; $stageOld = Join-Path $stage 'originales'
    foreach ($dir in @($stageCore,$stageBackups,$stageOld)) { [void][IO.Directory]::CreateDirectory($dir) }
    $se = Join-Path $stageCore 'evidencia-v1.json'; $sc = Join-Path $stageCore 'ciclos-v1.json'
    Copy-Item -LiteralPath $ep -Destination $se; Copy-Item -LiteralPath $cp -Destination $sc
    Copy-Item -LiteralPath $ep -Destination (Join-Path $stageOld 'evidencia-v1.json')
    Copy-Item -LiteralPath $cp -Destination (Join-Path $stageOld 'ciclos-v1.json')
    Copy-Item -LiteralPath $batchPath -Destination (Join-Path $stageOld ('candidatos-'+$digest+'.json'))
    Require ((Hash $se) -ceq $he -and (Hash $sc) -ceq $hc) 'Copia original incorrecta.'
    & $activationScript -Almacen $se -Respaldos $originalBackups
    Write-Host 'OK | Base original validada.' -ForegroundColor Green
    $sessionCounts = @{}; $allowed = @{'2026.09.05_10-35'=4;'2026.09.13_12-41'=4;'2026.11.30_18-39'=74;'2026.12.06_14-22'=3}
    foreach ($e in @($batch.Candidatos)) {
        Require ($byMode.ContainsKey($e.Modo)) 'Identidad nueva no admitida en este ensayo.'
        $p = $byMode[$e.Modo]
        $prefix = @($allowed.Keys | Where-Object { $e.Sesion.StartsWith(('log_'+$_+'-'),[StringComparison]::Ordinal) })
        Require ($prefix.Count -eq 1) 'Sesion fuera del lote pre-wipe revisado.'
        $k = $prefix[0]; if (!$sessionCounts.ContainsKey($k)) { $sessionCounts[$k]=0 }; $sessionCounts[$k]++
        $obs = @($batch.Observaciones | Where-Object Sesion -ceq $e.Sesion)
        Require ($obs.Count -eq 1 -and @($obs[0].Archivos | Where-Object Nombre -ceq $e.Archivo).Count -eq 1) 'Origen no consta en observaciones.'
        Require (@($obs[0].Segmentos | Where-Object { $_.Modo -ceq $e.Modo -and $_.Huella -ceq $e.HuellaPerfil }).Count -gt 0) 'No consta segmento compatible.'
        AddIndex $e $p $idx $blocks
        $p.Eventos = @($p.Eventos) + @($e); $added[$p.Modo]++
    }
    foreach ($k in $allowed.Keys) { Require ($sessionCounts.ContainsKey($k) -and $sessionCounts[$k] -eq $allowed[$k]) 'Cantidad por sesion inesperada.' }
    Require ($idx.Count -eq 468 -and $added.Regular -eq 76 -and $added.PvpSeason -eq 9) 'Totales de incorporacion inesperados.'
    foreach ($p in @($doc.Perfiles)) { $p.Eventos = @($p.Eventos | Sort-Object ClaveOrigen) }
    WriteJson $se $doc
    $checkDoc = ReadJson $se; $checkIndex = @{}; $checkBlocks = @{}
    foreach ($p in @($checkDoc.Perfiles)) { foreach ($e in @($p.Eventos)) { AddIndex $e $p $checkIndex $checkBlocks } }
    Require ($checkIndex.Count -eq 468) 'Total en disco incorrecto.'
    foreach ($k in $oldRows.Keys) { Require ($checkIndex.ContainsKey($k) -and (Compact $checkIndex[$k]) -ceq $oldRows[$k]) 'Evento anterior modificado.' }
    foreach ($e in @($batch.Candidatos)) { Require ($checkIndex.ContainsKey($e.ClaveOrigen) -and (Compact $checkIndex[$e.ClaveOrigen]) -ceq (Compact $e)) 'Candidato perdido o alterado.' }
    Write-Host 'OK | 383 eventos originales y 85 candidatos conservados sin conflictos de origen.' -ForegroundColor Green
    & $backupScript -Almacen $se -Destino $stageBackups -Etiqueta 'Ensayo pre-wipe - base provisional ampliada'
    $backups = @(Get-ChildItem -LiteralPath $stageBackups -Directory -Filter 'prewipe-*')
    Require ($backups.Count -eq 1) 'No se genero un respaldo unico.'
    $manifest = ReadJson (Join-Path $backups[0].FullName 'manifest.json')
    $newHash = Hash $se
    Require ($manifest.SHA256 -ceq $newHash -and $manifest.TotalEventos -eq 468 -and (Hash (Join-Path $backups[0].FullName 'evidencia-v1.json')) -ceq $newHash) 'Respaldo ampliado incorrecto.'
    # Extend provisional membership only in the staged registry; preserve cycle identities.
    foreach ($mode in @('Regular','PvpSeason')) {
        $bases[$mode].ClavesBase = @($byMode[$mode].Eventos | ForEach-Object {$_.ClaveOrigen} | Sort-Object)
        $bases[$mode].EventosBase = @($bases[$mode].ClavesBase).Count
    }
    $reg.Respaldo = $backups[0].Name; $reg.SHA256Base = $newHash; $reg.CapturadoUTC = $manifest.CapturadoUTC; $reg.TotalBase = 468
    WriteJson $sc $reg
    $newCycleHash = Hash $sc
    Require ((Compact $next[0]) -ceq $nextBefore -and (@($reg.Ciclos | ForEach-Object {$_.CicloID}) -join ',') -ceq ($oldIDs -join ',')) 'El ensayo cambio un ID o el ciclo siguiente.'
    & $activationScript -Almacen $se -Respaldos $stageBackups
    Require ((Hash $se) -ceq $newHash -and (Hash $sc) -ceq $newCycleHash) 'El diagnostico cambio el ensayo.'
    Require ((Hash $ep) -ceq $he -and (Hash $cp) -ceq $hc -and (Hash $batchPath) -ceq $digest) 'El Core original o lote cambio durante el ensayo.'
    WriteJson (Join-Path $stage 'ensayo-verificado.json') ([pscustomobject][ordered]@{Tipo='Ensayo provisional; no publicar automaticamente'; SHA256OriginalEvidencia=$he; SHA256OriginalCiclos=$hc; SHA256Lote=$digest; SHA256EnsayoEvidencia=$newHash; SHA256EnsayoCiclos=$newCycleHash; Total=468; Respaldo=$backups[0].Name})
    Write-Host 'RESULTADO: ensayo verificado.' -ForegroundColor Green
    Write-Host 'Regular: 137 | PvpSeason: 331 | Total: 468 | Ciclo siguiente: bloqueado.'
    Write-Host 'Core real: 383 eventos, SHA-256 intacto. No se confirmaron ciclos ni se enviaron datos.' -ForegroundColor Cyan
    Write-Host ('Carpeta del ensayo: '+$stage)
} catch {
    Write-Host ('ENSAYO NO VALIDADO: '+$_.Exception.Message+' | linea '+$_.InvocationInfo.ScriptLineNumber) -ForegroundColor Yellow
    if ($stage) { Write-Host ('Carpeta de ensayo incompleta: '+$stage) }
    exit 1
} finally { if ($null -ne $lock) { $lock.Dispose() } }
