#requires -Version 5.1
<#
.SYNOPSIS
    Compila TARKOIDE Desktop 2.0 standalone:
    - Tarkoide.exe     (sin consola, icono tactico, Bandeja del sistema + UI Desktop + Gateway HTTP/MCP)
    - Tarkoide-MCP.exe (consola stdio limpia para MCP/CLI, compartiendo el mismo runtime _internal)
    Genera tambien dist\Tarkoide-Desktop-2.0-Portable.zip listo para cualquier PC Windows sin Python.
#>
[CmdletBinding()]
param(
    [switch]$Clean,
    [switch]$IncludeOAuthClient
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$venvPy = Join-Path $root '.venv_build\Scripts\python.exe'
if (-not (Test-Path -LiteralPath $venvPy)) {
    throw "Falta .venv_build. Crea el entorno con python -m venv .venv_build e instala pystray pillow pyinstaller."
}

$distDir = Join-Path $root 'dist'
$buildDir = Join-Path $root 'build'
$iconPath = Join-Path $buildDir 'tarkoide.ico'
$specPath = Join-Path $buildDir 'tarkoide_dual.spec'
New-Item -ItemType Directory -Force -Path $buildDir | Out-Null

Push-Location $root
try {
    # 0. Read canonical version from tarkoide_ai/__init__.py
    $appVersion = (& $venvPy -c "import tarkoide_ai; print(tarkoide_ai.__version__)").Trim()
    if (-not $appVersion) { $appVersion = "1.0.0-beta.2.5" }

    # 1. Use official tactical .ico from tarkoide_ai\assets\tarkoide.ico (fallback to Pillow)
    $officialIco = Join-Path $root 'tarkoide_ai\assets\tarkoide.ico'
    if (Test-Path -LiteralPath $officialIco) {
        Copy-Item -LiteralPath $officialIco -Destination $iconPath -Force
    } else {
        & $venvPy -c "from tarkoide_ai.desktop_app import create_tactical_icon_image; img = create_tactical_icon_image(256); img.save(r'$iconPath', format='ICO', sizes=[(256,256),(128,128),(64,64),(32,32),(16,16)])"
    }
    if (-not (Test-Path -LiteralPath $iconPath)) {
        throw "No se pudo generar el icono tarkoide.ico"
    }

    # 2. Write dual-EXE spec sharing a single _internal runtime folder
    $rootEsc = $root.Replace('\', '\\')
    $iconEsc = $iconPath.Replace('\', '\\')
    $specContent = @"
# -*- mode: python ; coding: utf-8 -*-
from pathlib import Path

ROOT = Path(r"$rootEsc")
DATAS = [
    (str(ROOT / "tarkoide_ai" / "ui" / "index.html"), "tarkoide_ai/ui"),
    (str(ROOT / "tarkoide_ai" / "assets"), "tarkoide_ai/assets"),
    (str(ROOT / "scripts" / "ocr-extract.ps1"), "scripts"),
]
HIDDEN = ["pystray._win32"]

a_gui = Analysis(
    [str(ROOT / "tarkoide_entry.py")],
    pathex=[str(ROOT)],
    binaries=[],
    datas=DATAS,
    hiddenimports=HIDDEN,
    hookspath=[],
    runtime_hooks=[],
    excludes=["tkinter", "unittest", "test"],
    noarchive=False,
)
pyz_gui = PYZ(a_gui.pure)

exe_gui = EXE(
    pyz_gui,
    a_gui.scripts,
    [],
    exclude_binaries=True,
    name="Tarkoide",
    debug=False,
    bootloader_ignore_signals=False,
    strip=False,
    upx=False,
    console=False,
    icon=r"$iconEsc",
)

exe_mcp = EXE(
    pyz_gui,
    a_gui.scripts,
    [],
    exclude_binaries=True,
    name="Tarkoide-MCP",
    contents_directory=".",
    debug=False,
    bootloader_ignore_signals=False,
    strip=False,
    upx=False,
    console=True,
    icon=r"$iconEsc",
)

coll = COLLECT(
    exe_gui,
    exe_mcp,
    a_gui.binaries,
    a_gui.datas,
    strip=False,
    upx=False,
    name="Tarkoide",
)
"@
    [IO.File]::WriteAllText($specPath, $specContent, [Text.UTF8Encoding]::new($false))

    $pyiArgs = @('-m', 'PyInstaller', '--noconfirm', '--distpath', $distDir, '--workpath', (Join-Path $buildDir 'work'))
    if ($Clean) { $pyiArgs += '--clean' }
    $pyiArgs += $specPath

    & $venvPy @pyiArgs
    if ($LASTEXITCODE -ne 0) {
        throw "PyInstaller fallo con codigo $LASTEXITCODE"
    }

    $exeGui = Join-Path $distDir 'Tarkoide\Tarkoide.exe'
    $exeMcpRaw = Join-Path $distDir 'Tarkoide\Tarkoide-MCP.exe'
    $exeMcp = Join-Path $distDir 'Tarkoide\_internal\Tarkoide-MCP.exe'
    if (Test-Path -LiteralPath $exeMcpRaw) {
        Move-Item -LiteralPath $exeMcpRaw -Destination $exeMcp -Force
    }
    if (-not (Test-Path -LiteralPath $exeGui) -or -not (Test-Path -LiteralPath $exeMcp)) {
        throw "Faltan ejecutables compilados en dist\Tarkoide."
    }

    # 2b. Optionally embed Desktop OAuth client JSON for 1-click Google Sign-In on a second PC
    $bundledOAuthDest = Join-Path $distDir 'Tarkoide\_internal\oauth_client.json'
    if (Test-Path -LiteralPath $bundledOAuthDest) { Remove-Item -LiteralPath $bundledOAuthDest -Force }
    if ($IncludeOAuthClient) {
        $localOAuth = Join-Path $env:LOCALAPPDATA 'TarkoideDesktop\oauth_client.json'
        if (Test-Path -LiteralPath $localOAuth) {
            Copy-Item -LiteralPath $localOAuth -Destination $bundledOAuthDest -Force
            Write-Host "  OAUTH    : incluido desde $localOAuth" -ForegroundColor Yellow
        } else {
            Write-Warning "Se pidio -IncludeOAuthClient pero no existe $localOAuth"
        }
    }

    # 2c. Write concise quick-start guide inside portable folder
    $readmePortable = @"
TARKOIDE v$appVersion — Paquete Portable para Windows
=====================================================

1. Descomprimí toda esta carpeta donde prefieras (ej: C:\Tarkoide).
2. Hacé doble clic en Tarkoide.exe (no requiere instalar Python ni iniciar sesión).
3. TARKOIDE arranca directo en Modo Local autónomo leyendo tus logs de Escape from Tarkov.
   - Opcional · TarkovTracker: vinculalo en la pestaña "Vincular Apps".
   - Opcional · Google Sheets / Drive: vinculalo en "Conectar IA & Google".
   - Opcional · Conectar con tu IA (Gemini, ChatGPT, Claude, DeepSeek, Cursor, VS Code, etc.):
     en la pestaña "Conectar IA & Google".

Modo Portable (opcional):
- Si creás un archivo vacío llamado "portable.flag" junto a Tarkoide.exe,
  TARKOIDE guardará su base local, configuración y caché dentro de "TarkoideData\"
  en esta misma carpeta (ideal para pendrive o carpeta portable).

Protección Multi-PC:
- Si esta PC tiene logs de otra cuenta de Escape from Tarkov, TARKOIDE los
  bloquea automáticamente para nunca mezclar progreso. Podés revisarlo en
  "Vincular Apps -> Protección Multi-PC".
"@
    [IO.File]::WriteAllText((Join-Path $distDir 'Tarkoide\README_PORTABLE.txt'), $readmePortable, [Text.UTF8Encoding]::new($false))

    # 3. Create portable ZIP distribution
    $zipName = "Tarkoide-v$appVersion-win64-portable.zip"
    $zipPath = Join-Path $distDir $zipName
    if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
    $oldZip = Join-Path $distDir 'Tarkoide-Desktop-2.0-Portable.zip'
    if (Test-Path -LiteralPath $oldZip) { Remove-Item -LiteralPath $oldZip -Force }
    Compress-Archive -Path (Join-Path $distDir 'Tarkoide\*') -DestinationPath $zipPath -Force
    $zipHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $zipSizeMB = [Math]::Round((Get-Item -LiteralPath $zipPath).Length / 1MB, 2)

    Write-Host ""
    Write-Host "BUILD EXITOSO! (TARKOIDE v$appVersion)" -ForegroundColor Green
    Write-Host "  GUI/TRAY : $exeGui" -ForegroundColor Cyan
    Write-Host "  MCP/CLI  : $exeMcp" -ForegroundColor Cyan
    Write-Host "  PORTABLE : $zipPath ($zipSizeMB MB)" -ForegroundColor Cyan
    Write-Host "  SHA-256  : $zipHash" -ForegroundColor Gray
} finally {
    Pop-Location
}
