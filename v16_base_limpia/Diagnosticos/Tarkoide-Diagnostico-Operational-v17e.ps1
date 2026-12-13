# Tarkoide 17e - inspeccion estructural local, Windows PowerShell 5.1
[CmdletBinding()]
param(
    [string]$Logs = 'D:\jueguitos\steamapps\common\Escape from Tarkov\build\Logs',
    [switch]$SoloAutopruebas
)
$ErrorActionPreference = 'Stop'
$stamp='(?m)^\d{4}[-.]\d{2}[-.]\d{2}[ \t]+\d{2}:\d{2}:\d{2}'
$culture=[Globalization.CultureInfo]::InvariantCulture
$allowed=@('quests','repeatablequests','questid','qid','templateid','status','state','conditions','conditioncounters','objectives','progress','available','active','completed','accepted','traderid','endtime','starttime','expiration','err','error','errmsg','data','profile','profiles','type')
function Get-Shape($node,$depth,$bag) {
    if($null -eq $node -or $depth -gt 12){return}
    if($node -is [System.Array]){foreach($x in $node){Get-Shape $x ($depth+1) $bag};return}
    if($node -is [pscustomobject]){
        foreach($prop in $node.PSObject.Properties){
            $k=$prop.Name.ToLowerInvariant()
            if($allowed -contains $k){[void]$bag.Add($k)}
            Get-Shape $prop.Value ($depth+1) $bag
        }
    }
}
function Get-Facts([string]$body,[string]$kind){
    foreach($block in [regex]::Split($body,('(?='+$stamp+')'))){
        $s=[regex]::Match($block,$stamp).Value
        if(!$s){continue}
        try{$t=[datetime]::ParseExact(($s -replace '\.','-' -replace '\s+',' '),'yyyy-MM-dd HH:mm:ss',$culture)}catch{continue}
        if($t.ToString('yyyy-MM-dd') -ne '2026-12-06'){continue}
        $time=$t.ToString('HH:mm:ss')
        $window=if($time -ge '20:15:00' -and $time -lt '20:30:00'){'Control'}elseif($time -ge '22:00:00' -and $time -lt '23:00:00'){'Prueba'}else{''}
        if(!$window){continue}
        $family=if($block -match '(?i)repeatable|repeatalbe|operational'){'Operational / repeatable'}elseif($block -match '(?i)/client/(?:[^\s"''?<>]+/)?quests?(?:/|\b)'){'Ruta quests'}elseif($block -match '(?i)/client/game/profile/items/moving\b'){'Items moving'}else{''}
        if(!$family){continue}
        $direction=if($block -match '(?i)\brequest\b' -and $block -match '(?i)\bresponse\b'){'Mixto'}elseif($block -match '(?i)\brequest\b'){'Request'}elseif($block -match '(?i)\bresponse\b'){'Response'}else{'Sin marcador'}
        $shape='Sin JSON delimitado';$bag=New-Object 'System.Collections.Generic.HashSet[string]'
        # Detect only embedded complete JSON objects/arrays; do not display values.
        $matchesJson=@([regex]::Matches($block,'\{\s*"|\[\s*\{|\[\s*\]|\{\s*\}'))
        if($matchesJson.Count){$shape='JSON no interpretable completo'}
        foreach($m in @($matchesJson | Select-Object -First 12)){
            $start=$m.Index;$end=if($block[$start] -eq '{'){$block.LastIndexOf('}')}else{$block.LastIndexOf(']')}
            if($end -lt $start){continue}
            try{
                $raw=$block.Substring($start,$end-$start+1)
                $obj=ConvertFrom-Json -InputObject $raw -ErrorAction Stop
                $shape='JSON interpretable';Get-Shape $obj 0 $bag;break
            }catch{}
        }
        $keys=(@($bag | Sort-Object) -join ',')
        if(!$keys){$keys='-'}
        [pscustomobject]@{Ventana=$window;Hora=$time;Archivo=$kind;Familia=$family;Direccion=$direction;Cuerpo=$shape;Campos=$keys}
    }
}
function Test-Local {
    $sample=@'
2026-12-06 20:22:18.000 | response /client/quests/list {"data":{"quests":[{"qid":"SECRET123","status":2}]},"token":"SECRET456"}
2026-12-06 22:27:32.000 | request /client/repeatalbequests/activity SECRET789
2026-12-06 22:27:33.000 | response /client/quests/list {"data":
2026-12-06 23:00:00.000 | response /client/quests/list {}
'@
    $r=@(Get-Facts $sample 'ficticio')
    if($r.Count -ne 3 -or $r[0].Cuerpo -ne 'JSON interpretable' -or $r[0].Campos -ne 'data,qid,quests,status' -or $r[1].Familia -ne 'Operational / repeatable' -or $r[1].Cuerpo -ne 'Sin JSON delimitado' -or $r[2].Cuerpo -ne 'JSON no interpretable completo' -or ($r | ConvertTo-Json -Depth 4) -match 'SECRET|token'){throw 'Autoprueba 17e incorrecta'}
    Write-Host 'Autoprueba 17e: correcta (datos ficticios).' -ForegroundColor Green
}
Test-Local
if($SoloAutopruebas){return}
if(!(Test-Path -LiteralPath $Logs -PathType Container)){throw 'Carpeta Logs no encontrada. Use -Logs.'}
$min=[datetime]::ParseExact('2026-12-06 20:15:00','yyyy-MM-dd HH:mm:ss',$culture)
$files=@(Get-ChildItem -LiteralPath $Logs -Directory | Where-Object Name -like 'log_*' | ForEach-Object {Get-ChildItem -LiteralPath $_.FullName -File -Filter '*.log'} | Where-Object {$_.LastWriteTime -ge $min})
$rows=New-Object 'System.Collections.Generic.List[object]';$read=0;$skip=0;$fail=0
foreach($f in $files){
    if($f.Length -gt 32MB){$skip++;continue}
    $kind=if($f.Name -like '*push-notifications*'){'push'}elseif($f.Name -like '*application*'){'application'}elseif($f.Name -like '*backend*'){'backend'}else{'otro log'}
    try{
        $stream=[IO.File]::Open($f.FullName,[IO.FileMode]::Open,[IO.FileAccess]::Read,([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        try{$reader=New-Object IO.StreamReader($stream);try{$body=$reader.ReadToEnd()}finally{$reader.Dispose()}}finally{$stream.Dispose()}
        foreach($row in @(Get-Facts $body $kind)){$rows.Add($row)}
        $read++
    }catch{$fail++}
}
Write-Host "TARKOIDE | 17e | Archivos: $($files.Count) | Leidos: $read | Omitidos: $skip | Fallos: $fail" -ForegroundColor Cyan
Write-Host '1. ESTRUCTURA POR VENTANA, FAMILIA Y DIRECCION (bloques, no acciones unicas)' -ForegroundColor Cyan
$rows | Group-Object Ventana,Familia,Direccion,Cuerpo | Select-Object Count,Name | Format-Table -AutoSize -Wrap
Write-Host '2. CAMPOS JSON PERMITIDOS EN RESPUESTAS (solo nombres, no valores)' -ForegroundColor Cyan
$rows | Where-Object {$_.Direccion -eq 'Response' -and $_.Cuerpo -eq 'JSON interpretable'} | Group-Object Ventana,Familia,Campos | Select-Object Count,Name | Format-Table -AutoSize -Wrap
Write-Host '3. OPERATIONAL / REPEATABLE: TODAS LAS COINCIDENCIAS DE LA PRUEBA' -ForegroundColor Cyan
$rows | Where-Object {$_.Ventana -eq 'Prueba' -and $_.Familia -eq 'Operational / repeatable'} | Sort-Object Hora | Select-Object Hora,Archivo,Direccion,Cuerpo,Campos | Format-Table -AutoSize -Wrap
Write-Host 'Solo indicios. JSON ausente o no interpretable no excluye otros formatos. No se correlacionan solicitudes y respuestas.' -ForegroundColor Yellow
Write-Host 'Solo lectura de logs. Sin Core, ciclos, escritura ni red.' -ForegroundColor Green
