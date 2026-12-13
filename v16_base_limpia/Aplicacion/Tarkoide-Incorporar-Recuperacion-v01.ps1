# Tarkoide | Publicacion local de un ensayo verificado | PowerShell 5.1
# Sin -Confirmar: solo lectura. No activa ni archiva temporadas.
[CmdletBinding()]
param([string]$Ensayo = '', [switch]$Confirmar)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
function Require($ok,[string]$msg) { if (!$ok) { throw $msg } }
function Hash([string]$p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLowerInvariant() }
function ReadJson([string]$p) { ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($p,[Text.Encoding]::UTF8)) }
function Compact($o) { ConvertTo-Json -InputObject $o -Depth 20 -Compress }
function Verify([string]$p,[string]$h) { Require ((Hash $p) -ceq $h) ('SHA-256 incorrecto: '+$p) }
function CopyChecked([string]$src,[string]$dst,[string]$h) {
    Verify $src $h
    [IO.File]::Copy($src,$dst,$false)
    Verify $dst $h
}
function Index($doc,$counts) {
    Require ($doc.Esquema -eq 1 -and $doc.Tipo -ceq 'Evidencia historica sin ciclo verificado' -and @($doc.Perfiles).Count -eq 2) 'Esquema de evidencia inesperado.'
    $idx=@{}; $blocks=@{}; $modes=@{}
    foreach ($p in @($doc.Perfiles)) {
        Require ($counts.ContainsKey($p.Modo) -and !$modes.ContainsKey($p.Modo) -and $p.HuellaPerfil -cmatch '^[0-9a-f]{64}$' -and @($p.Eventos).Count -eq $counts[$p.Modo]) 'Perfil o total inesperado.'
        $modes.Add($p.Modo,$p.HuellaPerfil)
        foreach ($e in @($p.Eventos)) {
            $state=switch ([string]$e.Tipo) { '10' {'Aceptada'} '11' {'Fallida'} '12' {'Completada'} default {throw 'Tipo invalido.'} }
            $order=0
            Require ([int]::TryParse([string]$e.Orden,[ref]$order) -and $order -gt 0) 'Orden invalido.'
            $block='{0}|{1}|{2}' -f $e.Sesion,$e.Archivo,$order
            $key='{0}|{1}|{2}|{3}' -f $p.HuellaPerfil,$block,$e.Tipo,$e.MisionID
            Require ($e.HuellaPerfil -ceq $p.HuellaPerfil -and $e.Modo -ceq $p.Modo -and $e.Ciclo -ceq 'Sin verificar' -and $e.Estado -ceq $state -and $e.MisionID -cmatch '^[0-9a-f]{24}$' -and $e.ClaveOrigen -ceq $key -and !$idx.ContainsKey($key) -and !$blocks.ContainsKey($block)) 'Evento invalido o conflicto de origen.'
            $idx.Add($key,$e); $blocks.Add($block,$true)
        }
    }
    return ,$idx
}
function PublishFile([string]$src,[string]$dst,[string]$old,[string]$new) {
    $current=Hash $dst
    if ($current -ceq $new) { return }
    Require ($current -ceq $old) ('Archivo real cambio: '+$dst)
    $tmp=$dst+'.publicacion-'+[guid]::NewGuid().ToString('N')+'.tmp'
    $bak=$dst+'.antes-'+[guid]::NewGuid().ToString('N')+'.bak'
    CopyChecked $src $tmp $new
    [IO.File]::Replace($tmp,$dst,$bak)
    Verify $dst $new; Verify $bak $old
}
$lock=$null; $integrationLock=$null; $journal=''
try {
    $root=Join-Path $env:LOCALAPPDATA 'TarkoideCorePreview'
    $preview=Join-Path $env:LOCALAPPDATA 'TarkoideIncorporacionPreview'
    $backupRoot=Join-Path $env:LOCALAPPDATA 'TarkoideBackups'
    $ep=Join-Path $root 'evidencia-v1.json'; $cp=Join-Path $root 'ciclos-v1.json'
    $digest='e97a76268b08ad00591a8bf924f35013042488132aff53e7c25aa1f2e69d2bc4'
    if (!$Ensayo) {
        $choices=@(Get-ChildItem -LiteralPath $preview -Directory -Filter 'ensayo-*' | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'ensayo-verificado.json') -PathType Leaf })
        Require ($choices.Count -eq 1) 'Debe existir un unico ensayo verificado; si hay varios, indicar -Ensayo con la ruta exacta.'
        $Ensayo=$choices[0].FullName
    }
    $Ensayo=[IO.Path]::GetFullPath($Ensayo)
    Require ((Split-Path -Path $Ensayo -Leaf) -cmatch '^ensayo-[0-9a-f]{32}$' -and (Split-Path -Path $Ensayo -Parent) -eq $preview) 'Ruta de ensayo inesperada.'
    Write-Host 'TARKOIDE | Incorporacion de recuperacion v0.1' -ForegroundColor Cyan
    Write-Host ('Ensayo: '+$Ensayo)
    # Same order as Integracion-v01: integration lock, then shared store lock.
    $integrationPath=Join-Path $env:LOCALAPPDATA 'TarkoideIntegracionPreview\integracion.lock'
    Require (Test-Path -LiteralPath $integrationPath -PathType Leaf) 'Falta bloqueo de integracion esperado.'
    $integrationLock=[IO.File]::Open($integrationPath,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    $lock=[IO.File]::Open((Join-Path $root 'almacen.lock'),[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    $m=ReadJson (Join-Path $Ensayo 'ensayo-verificado.json')
    Require ($m.Tipo -ceq 'Ensayo provisional; no publicar automaticamente' -and $m.Total -eq 468 -and $m.SHA256Lote -ceq $digest -and $m.Respaldo -cmatch '^prewipe-[0-9]{8}-[0-9]{6}-[0-9a-f]{32}$') 'Manifest del ensayo incompatible.'
    $oe=[string]$m.SHA256OriginalEvidencia; $oc=[string]$m.SHA256OriginalCiclos
    $ne=[string]$m.SHA256EnsayoEvidencia; $nc=[string]$m.SHA256EnsayoCiclos
    foreach ($h in @($oe,$oc,$ne,$nc)) { Require ($h -cmatch '^[0-9a-f]{64}$') 'Hash invalido.' }
    Require ($oe -cne $ne -and $oc -cne $nc) 'No existe cambio de base.'
    $oldE=Join-Path $Ensayo 'originales\evidencia-v1.json'; $oldC=Join-Path $Ensayo 'originales\ciclos-v1.json'
    $newE=Join-Path $Ensayo 'core\evidencia-v1.json'; $newC=Join-Path $Ensayo 'core\ciclos-v1.json'
    $batchPath=Join-Path $Ensayo ('originales\candidatos-'+$digest+'.json')
    Verify $oldE $oe; Verify $oldC $oc; Verify $newE $ne; Verify $newC $nc; Verify $batchPath $digest
    Verify (Join-Path $env:LOCALAPPDATA ('TarkoideRecuperacionPreview\candidatos-'+$digest+'.json')) $digest
    $batch=ReadJson $batchPath
    Require ($batch.TotalCore -eq 383 -and $batch.TotalCandidatos -eq 85 -and @($batch.Candidatos).Count -eq 85 -and $batch.SHA256Evidencia -ceq $oe -and $batch.SHA256Ciclos -ceq $oc) 'Lote no corresponde a los originales.'
    $a=Index (ReadJson $oldE) @{Regular=61;PvpSeason=322}
    $bDoc=ReadJson $newE; $b=Index $bDoc @{Regular=137;PvpSeason=331}
    Require ($a.Count -eq 383 -and $b.Count -eq 468) 'Totales incorrectos.'
    foreach ($k in $a.Keys) { Require ($b.ContainsKey($k) -and (Compact $a[$k]) -ceq (Compact $b[$k])) 'Evento anterior perdido o alterado.' }
    $seen=@{}
    foreach ($e in @($batch.Candidatos)) {
        $k=$e.ClaveOrigen
        Require (!$a.ContainsKey($k) -and !$seen.ContainsKey($k) -and $b.ContainsKey($k) -and (Compact $b[$k]) -ceq (Compact $e)) 'Candidato duplicado, perdido o alterado.'
        $seen.Add($k,$true)
    }
    $oldReg=ReadJson $oldC; $newReg=ReadJson $newC
    Require ($oldReg.Esquema -eq 1 -and $oldReg.Tipo -ceq 'Registro provisional de ciclos' -and $oldReg.TotalBase -eq 383 -and $oldReg.SHA256Base -ceq $oe -and @($oldReg.Ciclos).Count -eq 3 -and $oldReg.Respaldo -cmatch '^prewipe-[0-9]{8}-[0-9]{6}-[0-9a-f]{32}$') 'Registro original incompatible.'
    Verify (Join-Path (Join-Path $backupRoot $oldReg.Respaldo) 'evidencia-v1.json') $oe
    $next=@($oldReg.Ciclos | Where-Object Nombre -ceq 'Seasonal - siguiente')
    Require ($next.Count -eq 1 -and $next[0].Modo -ceq 'PvpSeason' -and $next[0].Estado -ceq 'Pendiente de apertura' -and $next[0].Habilitado -eq $false -and $next[0].EventosBase -eq 0 -and @($next[0].ClavesBase).Count -eq 0 -and $null -eq $next[0].InicioUTC -and $null -eq $next[0].FinUTC -and $null -eq $next[0].HuellaPerfil) 'Temporada siguiente no bloqueada.'
    Require (@($oldReg.Ciclos | Select-Object -ExpandProperty CicloID -Unique).Count -eq 3) 'IDs de ciclo duplicados.'
    $stageBackup=Join-Path (Join-Path $Ensayo 'respaldos') $m.Respaldo
    $snapshot=Join-Path $stageBackup 'evidencia-v1.json'; $manifest=Join-Path $stageBackup 'manifest.json'
    Verify $snapshot $ne; $mh=Hash $manifest; $bm=ReadJson $manifest
    Require ($bm.Esquema -eq 1 -and $bm.Tipo -ceq 'Snapshot de evidencia historica' -and $bm.Archivo -ceq 'evidencia-v1.json' -and $bm.TotalEventos -eq 468 -and $bm.SHA256 -ceq $ne -and $bm.CiclosConfirmados -eq $false -and @($bm.Perfiles).Count -eq 2) 'Respaldo ampliado incompatible.'
    $names=@{Regular='Permanente - base historica';PvpSeason='Seasonal - base anterior'}
    foreach ($p in @($bDoc.Perfiles)) {
        $c=@($oldReg.Ciclos | Where-Object { $_.Modo -ceq $p.Modo -and $_.Nombre -ceq $names[$p.Modo] })
        Require ($c.Count -eq 1 -and $c[0].HuellaPerfil -ceq $p.HuellaPerfil -and $c[0].Estado -ceq 'Base provisional' -and $c[0].Habilitado -eq $false -and $null -eq $c[0].InicioUTC -and $null -eq $c[0].FinUTC) 'Ciclo base inesperado.'
        $keys=@($a.Values | Where-Object Modo -ceq $p.Modo | ForEach-Object {$_.ClaveOrigen} | Sort-Object)
        Require ($c[0].EventosBase -eq $keys.Count -and (@($c[0].ClavesBase | Sort-Object) -join "`n") -ceq ($keys -join "`n")) 'Base original incoherente.'
        $c[0].ClavesBase=@($p.Eventos | ForEach-Object {$_.ClaveOrigen} | Sort-Object)
        $c[0].EventosBase=@($c[0].ClavesBase).Count
        $bp=@($bm.Perfiles | Where-Object { $_.Modo -ceq $p.Modo -and $_.HuellaPerfil -ceq $p.HuellaPerfil })
        Require ($bp.Count -eq 1 -and $bp[0].Eventos -eq $c[0].EventosBase -and $bp[0].Ciclo -ceq 'Sin verificar') 'Manifest de perfil incorrecto.'
    }
    $oldReg.Respaldo=$m.Respaldo; $oldReg.SHA256Base=$ne; $oldReg.CapturadoUTC=$bm.CapturadoUTC; $oldReg.TotalBase=468
    Require ((Compact $oldReg) -ceq (Compact $newReg)) 'El nuevo registro difiere de la ampliacion autorizada.'
    $realBackup=Join-Path $backupRoot $m.Respaldo
    $journal=Join-Path $backupRoot ('incorporacion-'+(Split-Path -Path $Ensayo -Leaf))
    $eh=Hash $ep; $ch=Hash $cp
    Require ($eh -cin @($oe,$ne) -and $ch -cin @($oc,$nc)) 'Core real cambio desde el ensayo. No se permite sobrescribirlo.'
    $ready=Join-Path $journal 'PREPARADO.txt'
    $journalExists=Test-Path -LiteralPath $journal
    if ($journalExists) {
        Require (Test-Path -LiteralPath $ready -PathType Leaf) 'Transaccion incompleta en preparacion. No continuar sin revisar.'
        Require (([IO.File]::ReadAllText($ready)) -ceq ($oe+'|'+$oc+'|'+$ne+'|'+$nc)) 'Marcador de transaccion incorrecto.'
        Verify (Join-Path $journal 'evidencia-original.json') $oe; Verify (Join-Path $journal 'ciclos-original.json') $oc
        Verify (Join-Path $journal 'evidencia-nueva.json') $ne; Verify (Join-Path $journal 'ciclos-nuevos.json') $nc
    }
    if ($eh -ceq $ne -or $ch -ceq $nc) { Require $journalExists 'Core ya modificado sin transaccion reconocida. No continuar.' }
    if (Test-Path -LiteralPath $realBackup) {
        Verify (Join-Path $realBackup 'evidencia-v1.json') $ne; Verify (Join-Path $realBackup 'manifest.json') $mh
    }
    Write-Host 'OK | 383 originales y 85 candidatos exactos; sin conflictos de origen.' -ForegroundColor Green
    Write-Host 'OK | IDs de ciclos y temporada siguiente conservados.' -ForegroundColor Green
    Write-Host 'Regular: 137 | PvpSeason: 331 | Total: 468'
    if ($eh -ceq $ne -and $ch -ceq $nc) {
        Require (Test-Path -LiteralPath $realBackup -PathType Container) 'Falta respaldo ampliado.'
        Write-Host 'RESULTADO: incorporacion ya aplicada; sin cambios.' -ForegroundColor Green
        return
    }
    if (!$Confirmar) { Write-Host 'VISTA PREVIA: sin cambios. Usar -Confirmar para aplicar o reanudar.' -ForegroundColor Yellow; return }
    Require (@(Get-Process -Name 'EscapeFromTarkov' -ErrorAction SilentlyContinue).Count -eq 0) 'Cerrar Tarkov antes de publicar.'
    if (!$journalExists) {
        $jtmp=$journal+'.incompleto-'+[guid]::NewGuid().ToString('N')
        [void][IO.Directory]::CreateDirectory($jtmp)
        CopyChecked $oldE (Join-Path $jtmp 'evidencia-original.json') $oe; CopyChecked $oldC (Join-Path $jtmp 'ciclos-original.json') $oc
        CopyChecked $newE (Join-Path $jtmp 'evidencia-nueva.json') $ne; CopyChecked $newC (Join-Path $jtmp 'ciclos-nuevos.json') $nc
        [IO.File]::WriteAllText((Join-Path $jtmp 'PREPARADO.txt'),($oe+'|'+$oc+'|'+$ne+'|'+$nc))
        [IO.Directory]::Move($jtmp,$journal)
    }
    # Install the referenced backup before publishing the registry.
    if (!(Test-Path -LiteralPath $realBackup)) {
        $bt=$realBackup+'.incompleto-'+[guid]::NewGuid().ToString('N')
        [void][IO.Directory]::CreateDirectory($bt)
        CopyChecked $snapshot (Join-Path $bt 'evidencia-v1.json') $ne; CopyChecked $manifest (Join-Path $bt 'manifest.json') $mh
        [IO.Directory]::Move($bt,$realBackup)
    }
    Verify (Join-Path $realBackup 'evidencia-v1.json') $ne; Verify (Join-Path $realBackup 'manifest.json') $mh
    # Evidence first: the old registry still references a valid historical subset.
    PublishFile (Join-Path $journal 'evidencia-nueva.json') $ep $oe $ne
    PublishFile (Join-Path $journal 'ciclos-nuevos.json') $cp $oc $nc
    Verify $ep $ne; Verify $cp $nc
    Write-Host 'RESULTADO: incorporacion verificada en Core real.' -ForegroundColor Green
    Write-Host 'Regular: 137 | PvpSeason: 331 | Total: 468 | Ciclo siguiente: bloqueado.'
    Write-Host ('Respaldo pre-wipe: '+$realBackup)
    Write-Host ('Copias de la transaccion: '+$journal)
    Write-Host 'Ciclos provisionales; no se activaron ni archivaron temporadas. Agent y Sheets sin cambios.' -ForegroundColor Cyan
} catch {
    Write-Host ('OPERACION DETENIDA: '+$_.Exception.Message+' | linea '+$_.InvocationInfo.ScriptLineNumber) -ForegroundColor Red
    if ($journal) { Write-Host ('Ruta de transaccion: '+$journal) }
    Write-Host 'No ejecutar otros modulos del Core hasta revisar el resultado. Si se interrumpio la publicacion, repetir primero sin -Confirmar.' -ForegroundColor Yellow
    exit 1
} finally {
    if ($null -ne $lock) { $lock.Dispose() }
    if ($null -ne $integrationLock) { $integrationLock.Dispose() }
}
