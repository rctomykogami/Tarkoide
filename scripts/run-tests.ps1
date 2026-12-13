[CmdletBinding()]
param(
    [switch]$SkipPowerShell,
    [switch]$SkipPython
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$v16 = Join-Path $root 'v16_base_limpia'
$failed = $false

function Run-Step {
    param(
        [string]$Label,
        [scriptblock]$Action
    )
    Write-Host ""
    Write-Host "=== $Label ===" -ForegroundColor Cyan
    & $Action
    if ($LASTEXITCODE -ne 0) {
        Write-Host "FAILED: $Label (exit code $LASTEXITCODE)" -ForegroundColor Red
        $script:failed = $true
    } else {
        Write-Host "OK: $Label" -ForegroundColor Green
    }
}

if (-not $SkipPowerShell) {
    Push-Location $v16
    try {
        Run-Step "Agent2 Preview v16 (117+ autopruebas)" {
            powershell.exe -NoProfile -STA -ExecutionPolicy RemoteSigned -File ".\Aplicacion\Tarkoide-Agent2-Preview-v16.ps1" -SoloAutopruebas
        }
        Run-Step "Diagnostico STORY v19b1" {
            powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File ".\Diagnosticos\Tarkoide-Diagnostico-Story-v19b1.ps1" -Autoprueba
        }
        Run-Step "Diagnostico Operational v17e" {
            powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File ".\Diagnosticos\Tarkoide-Diagnostico-Operational-v17e.ps1" -SoloAutopruebas
        }
        Run-Step "Diagnostico Visual v18a (4/4)" {
            powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File ".\Diagnosticos\Tarkoide-Diagnostico-Visual-v18a.ps1" -SoloAutopruebas
        }
    } finally {
        Pop-Location
    }
}

if (-not $SkipPython) {
    $testsDir = Join-Path $root 'tests'
    if (Test-Path $testsDir) {
        Push-Location $root
        try {
            Run-Step "TARKOIDE AI / MCP Python Tests" {
                python -m unittest discover -s tests -v
            }
        } finally {
            Pop-Location
        }
    } else {
        Write-Host "Skipping Python tests: no tests/ directory found." -ForegroundColor Yellow
    }
}

Write-Host ""
if ($failed) {
    Write-Host "RESULTADO FINAL: FALLARON UNA O MAS SUITES." -ForegroundColor Red
    exit 1
}

Write-Host "RESULTADO FINAL: TODAS LAS SUITES PASARON CORRECTAMENTE." -ForegroundColor Green
exit 0
