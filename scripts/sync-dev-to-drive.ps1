[CmdletBinding()]
param(
    [string]$DriveDevFolder = "",
    [switch]$NoZip
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot

if ([string]::IsNullOrWhiteSpace($DriveDevFolder)) {
    $candidates = Get-PSDrive -PSProvider FileSystem | ForEach-Object {
        @("$($_.Root)Mi unidad\Tarkoide_Dev", "$($_.Root)My Drive\Tarkoide_Dev")
    }
    $DriveDevFolder = $candidates | Where-Object { Test-Path $_ } | Select-Object -First 1
}

if ([string]::IsNullOrWhiteSpace($DriveDevFolder)) {
    throw "No se encontro la carpeta local Tarkoide_Dev en Google Drive. Pasa -DriveDevFolder explicitamente."
}

# Safety guard: NEVER touch TarkoideSync
if ($DriveDevFolder -match 'TarkoideSync') {
    throw "Bloqueado por seguridad: nunca escribir dentro de TarkoideSync."
}

$mirrorDir = Join-Path $DriveDevFolder 'workspace_actual'
$snapshotsDir = Join-Path $DriveDevFolder 'snapshots'
New-Item -ItemType Directory -Force -Path $mirrorDir | Out-Null
New-Item -ItemType Directory -Force -Path $snapshotsDir | Out-Null

$excludedDirs = @('.git', '__pycache__', '.venv', '.venv_build', 'venv', 'build', 'dist', '.cache', '.pytest_cache', 'node_modules', 'logs', 'backups')
$excludedExts = @('.pyc', '.pyo', '.log', '.lock', '.tmp', '.exe', '.lnk')

function Should-IncludeFile {
    param([IO.FileInfo]$File, [string]$BasePath)
    $rel = $File.FullName.Substring($BasePath.Length).TrimStart('\')
    $parts = $rel.Split('\')
    foreach ($p in $parts) {
        if ($excludedDirs -contains $p) { return $false }
    }
    if ($excludedExts -contains $File.Extension.ToLowerInvariant()) { return $false }
    if ($File.Name -match '(?i)(^\.env|secret|token|credential|cookie|oauth_client)') { return $false }
    return $true
}

$allFiles = Get-ChildItem -Path $root -Recurse -File | Where-Object { Should-IncludeFile -File $_ -BasePath $root }
if ($allFiles.Count -eq 0) {
    throw "No se encontraron archivos elegibles para sincronizar."
}

# Build clean staging copy in temp, then mirror safely
$stageDir = Join-Path ([IO.Path]::GetTempPath()) ("tarkoide-stage-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $stageDir | Out-Null

try {
    $manifest = New-Object 'System.Collections.Generic.List[object]'
    foreach ($f in $allFiles) {
        $rel = $f.FullName.Substring($root.Length).TrimStart('\')
        $dest = Join-Path $stageDir $rel
        $destParent = Split-Path -Parent $dest
        if (-not (Test-Path $destParent)) {
            New-Item -ItemType Directory -Force -Path $destParent | Out-Null
        }
        Copy-Item -LiteralPath $f.FullName -Destination $dest -Force
        $hash = (Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash.ToLowerInvariant()
        $manifest.Add([ordered]@{
            path = $rel.Replace('\', '/')
            bytes = $f.Length
            sha256 = $hash
        })
    }

    $stamp = [datetime]::UtcNow.ToString('yyyyMMdd-HHmmssZ')
    $manifestObj = [ordered]@{
        generatedUtc = [datetime]::UtcNow.ToString('o')
        sourceHost = $env:COMPUTERNAME
        fileCount = $manifest.Count
        totalBytes = ($allFiles | Measure-Object -Property Length -Sum).Sum
        files = $manifest
    }
    $manifestJson = $manifestObj | ConvertTo-Json -Depth 5
    $manifestStagePath = Join-Path $stageDir 'MANIFEST_SHA256.json'
    [IO.File]::WriteAllText($manifestStagePath, $manifestJson, [Text.UTF8Encoding]::new($false))

    # Sync mirror directory cleanly (remove stale files from mirrorDir only)
    $existingMirrorFiles = Get-ChildItem -Path $mirrorDir -Recurse -File -ErrorAction SilentlyContinue
    $stagedRelSet = @{}
    foreach ($item in $manifest) { $stagedRelSet[$item.path] = $true }
    $stagedRelSet['MANIFEST_SHA256.json'] = $true

    foreach ($ef in $existingMirrorFiles) {
        $rel = $ef.FullName.Substring($mirrorDir.Length).TrimStart('\').Replace('\', '/')
        if (-not $stagedRelSet.ContainsKey($rel)) {
            Remove-Item -LiteralPath $ef.FullName -Force
        }
    }

    Copy-Item -Path (Join-Path $stageDir '*') -Destination $mirrorDir -Recurse -Force

    # Optional atomic Git bundle if .git exists and git is available
    $gitCmd = Get-Command git -ErrorAction SilentlyContinue
    $gitDir = Join-Path $root '.git'
    $bundleOut = $null
    if ($gitCmd -and (Test-Path $gitDir)) {
        $bundleOut = Join-Path $DriveDevFolder 'tarkoide-repo.bundle'
        Push-Location $root
        try {
            & git bundle create $bundleOut --all | Out-Null
        } finally {
            Pop-Location
        }
    }

    $zipPath = $null
    if (-not $NoZip) {
        $zipPath = Join-Path $snapshotsDir ("tarkoide-dev-$stamp.zip")
        Compress-Archive -Path (Join-Path $stageDir '*') -DestinationPath $zipPath -Force
        $zipHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
        Write-Host "Snapshot ZIP creado: $zipPath (SHA-256: $zipHash)" -ForegroundColor Green
    }

    Write-Host "Espejo sincronizado: $mirrorDir ($($manifest.Count) archivos)" -ForegroundColor Green
    if ($bundleOut) {
        Write-Host "Git bundle actualizado: $bundleOut" -ForegroundColor Green
    }
} finally {
    if (Test-Path $stageDir) {
        Remove-Item -LiteralPath $stageDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
