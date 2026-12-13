[CmdletBinding()]
param(
    [switch]$InjectExtraQuest,
    [switch]$CompileLauncherOnly,
    [switch]$NoWindow
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$v16 = Join-Path $root 'v16_base_limpia'
$agentScript = Join-Path $v16 'Aplicacion\Tarkoide-Agent2-Preview-v16.ps1'
$launcherInstaller = Join-Path $v16 'Instalar-Tarkoide-Launcher-v02.ps1'

$sandbox = Join-Path $env:TEMP 'TarkoideSandbox'
$logsDir = Join-Path $sandbox 'Logs'
$sessionDir = Join-Path $logsDir 'log_2026.12.09_14-00-00_1.0.4.9.45133'
$coreDir = Join-Path $sandbox 'Core'
$backupsDir = Join-Path $sandbox 'Backups'
$syncDir = Join-Path $sandbox 'TarkoideSync'
$binDir = Join-Path $sandbox 'bin'

if ($InjectExtraQuest) {
    $pushFile = Join-Path $sessionDir '2026.12.09_14-00-00_1.0.4.9.45133 push-notifications_000.log'
    if (-not (Test-Path -LiteralPath $pushFile)) {
        throw "Primero ejecuta launch-sandbox-demo.ps1 para crear el sandbox."
    }
    $nowStr = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss.fff')
    $extraLine = "$nowStr|1.0.4.9.45133|Info|push-notifications|Got notification | ChatMessageReceived {`"message`":{`"type`":10,`"templateId`":`"5967530a86f77462ba22226b`"}}"
    Add-Content -LiteralPath $pushFile -Value $extraLine -Encoding UTF8
    Write-Host "Evento simulado inyectado (Bad Rep Evidence - Aceptada) en: $pushFile" -ForegroundColor Green
    exit 0
}

# Clean and recreate isolated sandbox
if (Test-Path -LiteralPath $sandbox) {
    Remove-Item -LiteralPath $sandbox -Recurse -Force -ErrorAction SilentlyContinue
}
foreach ($d in @($sessionDir, $coreDir, $backupsDir, $syncDir, $binDir)) {
    New-Item -ItemType Directory -Force -Path $d | Out-Null
}

# 1. Verify C# compilation of Launcher v02 completely isolated in sandbox
$installerText = [IO.File]::ReadAllText($launcherInstaller, [Text.Encoding]::UTF8)
$m = [regex]::Match($installerText, '(?s)\$code\s*=\s*@''\r?\n(.*?)\r?\n''@')
if (-not $m.Success) {
    throw "No se pudo extraer el codigo C# de Instalar-Tarkoide-Launcher-v02.ps1"
}
$csPath = Join-Path $binDir 'Launcher.cs'
$exePath = Join-Path $binDir 'Tarkoide-Launcher-v02.exe'
[IO.File]::WriteAllText($csPath, $m.Groups[1].Value, [Text.UTF8Encoding]::new($true))

$csc = Join-Path ([Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()) 'csc.exe'
if (-not (Test-Path -LiteralPath $csc)) {
    $csc = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'
}
& $csc '/nologo' '/target:winexe' '/optimize+' '/reference:System.Windows.Forms.dll' "/out:$exePath" $csPath
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $exePath)) {
    throw "Fallo la compilacion aislada de Launcher v02."
}
$exeInfo = Get-Item -LiteralPath $exePath
Write-Host "LAUNCHER_V02_COMPILED_OK: $($exeInfo.FullName) ($($exeInfo.Length) bytes)" -ForegroundColor Green

if ($CompileLauncherOnly) {
    exit 0
}

# 2. Populate realistic simulated EFT session logs
$appLog = Join-Path $sessionDir '2026.12.09_14-00-00_1.0.4.9.45133 application_000.log'
$pushLog = Join-Path $sessionDir '2026.12.09_14-00-00_1.0.4.9.45133 push-notifications_000.log'

@(
    '2026-12-09 14:00:01.100|1.0.4.9.45133|Info|application|Session mode: PvpSeason'
    '2026-12-09 14:00:02.250|1.0.4.9.45133|Info|application|ProfileId: SandboxPlayer AccountId: 999001'
) | Set-Content -LiteralPath $appLog -Encoding UTF8

@(
    '2026-12-09 14:01:10.500|1.0.4.9.45133|Info|push-notifications|Got notification | ChatMessageReceived {"message":{"type":10,"templateId":"5936da9e86f7742d65037edf"}}'
    '2026-12-09 14:02:20.750|1.0.4.9.45133|Info|push-notifications|Got notification | ChatMessageReceived {"message":{"type":12,"templateId":"657315ddab5a49b71f098853"}}'
) | Set-Content -LiteralPath $pushLog -Encoding UTF8

# 3. Bootstrap a valid synthetic sandbox Core (Regular + PvpSeason -> 3 cycles expected by v16)
$sha = [Security.Cryptography.SHA256]::Create()
try {
    $fpPvpBytes = [Text.Encoding]::UTF8.GetBytes('tarkoide-profile-v1|pvpseason|999001|sandboxplayer')
    $fpPvp = [BitConverter]::ToString($sha.ComputeHash($fpPvpBytes)).Replace('-', '').ToLowerInvariant()
    $fpRegBytes = [Text.Encoding]::UTF8.GetBytes('tarkoide-profile-v1|regular|999001|sandboxplayer')
    $fpReg = [BitConverter]::ToString($sha.ComputeHash($fpRegBytes)).Replace('-', '').ToLowerInvariant()
} finally { $sha.Dispose() }

$seedReg = [ordered]@{
    ClaveOrigen = "$fpReg|log_2026.12.07_10-00-00_1.0.4.9.45133|push-notifications_000.log|1|10|5936da9e86f7742d65037edf"
    HuellaPerfil = $fpReg
    Modo = 'Regular'
    Ciclo = 'Sin verificar'
    MisionID = '5936da9e86f7742d65037edf'
    Tipo = 10
    Estado = 'Aceptada'
    FechaLog = '2026-12-07 10:01:00.000'
    Sesion = 'log_2026.12.07_10-00-00_1.0.4.9.45133'
    Archivo = 'push-notifications_000.log'
    Orden = 1
}
$seedPvp = [ordered]@{
    ClaveOrigen = "$fpPvp|log_2026.12.08_10-00-00_1.0.4.9.45133|push-notifications_000.log|1|10|657315ddab5a49b71f098853"
    HuellaPerfil = $fpPvp
    Modo = 'PvpSeason'
    Ciclo = 'Sin verificar'
    MisionID = '657315ddab5a49b71f098853'
    Tipo = 10
    Estado = 'Aceptada'
    FechaLog = '2026-12-08 10:01:00.000'
    Sesion = 'log_2026.12.08_10-00-00_1.0.4.9.45133'
    Archivo = 'push-notifications_000.log'
    Orden = 1
}
$evDoc = [ordered]@{
    Esquema = 1
    Tipo = 'Evidencia historica sin ciclo verificado'
    Perfiles = @(
        [ordered]@{
            HuellaPerfil = $fpReg
            Modo = 'Regular'
            Eventos = @($seedReg)
        },
        [ordered]@{
            HuellaPerfil = $fpPvp
            Modo = 'PvpSeason'
            Eventos = @($seedPvp)
        }
    )
}
$evPath = Join-Path $coreDir 'evidencia-v1.json'
[IO.File]::WriteAllText($evPath, ($evDoc | ConvertTo-Json -Depth 10 -Compress), [Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllText((Join-Path $coreDir 'almacen.lock'), '', [Text.UTF8Encoding]::new($false))

$backupScript = Join-Path $v16 'Aplicacion\Tarkoide-Respaldo-PreWipe.ps1'
$cyclesScript = Join-Path $v16 'Aplicacion\Tarkoide-Preparar-Ciclos.ps1'
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $backupScript -Almacen $evPath -Destino $backupsDir | Out-Null
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $cyclesScript -Almacen $evPath -Respaldos $backupsDir | Out-Null

Write-Host "SANDBOX_CORE_BOOTSTRAPPED_OK: $coreDir" -ForegroundColor Green
Write-Host "SANDBOX_LOGS_READY: $sessionDir" -ForegroundColor Cyan
Write-Host "SANDBOX_SYNC: $syncDir" -ForegroundColor Cyan

if (-not $NoWindow) {
    $argsList = @(
        '-NoProfile',
        '-STA',
        '-ExecutionPolicy', 'Bypass',
        '-File', ('"' + $agentScript + '"'),
        '-Logs', ('"' + $logsDir + '"'),
        '-Core', ('"' + $coreDir + '"'),
        '-Respaldos', ('"' + $backupsDir + '"'),
        '-Intervalo', '15',
        '-Autonomo',
        '-CarpetaSync', ('"' + $syncDir + '"')
    )
    $proc = Start-Process -FilePath 'powershell.exe' -ArgumentList $argsList -PassThru
    Write-Host "AGENT2_UI_LAUNCHED_PID=$($proc.Id)" -ForegroundColor Green
}
