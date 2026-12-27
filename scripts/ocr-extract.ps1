#requires -Version 5.1
<#
.SYNOPSIS
    Local, zero-cost Windows.Media.Ocr extractor for TARKOIDE screenshots.
.DESCRIPTION
    Reads one or more PNG/JPG/JPEG images (or a folder of screenshots) using the
    built-in Windows 10/11 WinRT OCR engine and outputs UTF-8 JSON to stdout.
    100% offline, read-only, no external dependencies, no paid AI APIs.
#>
[CmdletBinding()]
param(
    [string[]]$Imagen = @(),
    [string]$Carpeta = '',
    [string]$Idioma = 'en'
)

$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSEdition -ne 'Desktop') {
    throw 'Usar Windows PowerShell 5.1 (powershell.exe), no PowerShell 7.'
}

try {
    [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
} catch {}

Add-Type -AssemblyName System.Runtime.WindowsRuntime
try { Add-Type -AssemblyName System.Drawing } catch {}
$null = [Windows.Storage.StorageFile,Windows.Storage,ContentType=WindowsRuntime]
$null = [Windows.Storage.FileAccessMode,Windows.Storage,ContentType=WindowsRuntime]
$null = [Windows.Storage.Streams.IRandomAccessStream,Windows.Storage.Streams,ContentType=WindowsRuntime]
$null = [Windows.Graphics.Imaging.BitmapDecoder,Windows.Foundation,ContentType=WindowsRuntime]
$null = [Windows.Graphics.Imaging.SoftwareBitmap,Windows.Foundation,ContentType=WindowsRuntime]
$null = [Windows.Media.Ocr.OcrEngine,Windows.Foundation,ContentType=WindowsRuntime]
$null = [Windows.Media.Ocr.OcrResult,Windows.Foundation,ContentType=WindowsRuntime]

$script:asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.IsGenericMethodDefinition -and $_.GetGenericArguments().Length -eq 1 -and
    $_.GetParameters().Length -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
} | Select-Object -First 1

if ($null -eq $script:asTask) { throw 'No se encontro adaptador WinRT AsTask.' }

function Wait-WinRtResult {
    param([object]$Operation, [Type]$ResultType)
    $task = $script:asTask.MakeGenericMethod($ResultType).Invoke($null, @($Operation))
    if (-not $task.Wait(60000)) { throw 'OCR: timeout de 60 segundos.' }
    return $task.Result
}

$langs = @([Windows.Media.Ocr.OcrEngine]::AvailableRecognizerLanguages)
$langPrefix = [regex]::Escape($Idioma)
$lang = $langs | Where-Object { $_.LanguageTag -match ("^" + $langPrefix + "(?:-|$)") } | Select-Object -First 1
if ($null -eq $lang) {
    $lang = $langs | Select-Object -First 1
}
if ($null -eq $lang) {
    throw 'No hay idiomas de Windows OCR instalados.'
}
$engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($lang)
if ($null -eq $engine) {
    throw ('Windows no pudo inicializar OCR para ' + $lang.LanguageTag)
}

$paths = New-Object 'System.Collections.Generic.List[string]'
foreach ($p in $Imagen) {
    if (-not [string]::IsNullOrWhiteSpace($p)) { $paths.Add($p) }
}
if (-not [string]::IsNullOrWhiteSpace($Carpeta)) {
    if (-not (Test-Path -LiteralPath $Carpeta -PathType Container)) {
        throw "Carpeta de capturas no encontrada: $Carpeta"
    }
    foreach ($f in (Get-ChildItem -LiteralPath $Carpeta -File | Sort-Object Name)) {
        if ($f.Extension.ToLowerInvariant() -in @('.png', '.jpg', '.jpeg')) {
            $paths.Add($f.FullName)
        }
    }
}

if ($paths.Count -eq 0) {
    throw 'Indica al menos una imagen (-Imagen) o carpeta (-Carpeta).'
}

$maxDim = [Windows.Media.Ocr.OcrEngine]::MaxImageDimension
$results = New-Object 'System.Collections.Generic.List[object]'

foreach ($path in $paths) {
    $stream = $null
    $bitmap = $null
    try {
        $item = Get-Item -LiteralPath $path -ErrorAction Stop
        if ($item.PSIsContainer -or $item.Extension.ToLowerInvariant() -notin @('.png', '.jpg', '.jpeg') -or $item.Length -gt 25MB) {
            throw 'Formato no admitido o archivo > 25 MB.'
        }
        $file = Wait-WinRtResult ([Windows.Storage.StorageFile]::GetFileFromPathAsync($item.FullName)) ([Windows.Storage.StorageFile])
        $stream = Wait-WinRtResult ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
        $decoder = Wait-WinRtResult ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
        if ($decoder.PixelWidth -gt $maxDim -or $decoder.PixelHeight -gt $maxDim) {
            throw "Imagen demasiado grande (limite: $maxDim px)."
        }
        $bitmap = Wait-WinRtResult ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
        $ocr = Wait-WinRtResult ($engine.RecognizeAsync($bitmap)) ([Windows.Media.Ocr.OcrResult])
        $imgW = [int]$decoder.PixelWidth
        $imgH = [int]$decoder.PixelHeight

        $gdiBmp = $null
        try {
            $gdiBmp = New-Object System.Drawing.Bitmap($item.FullName)
        } catch {
            $gdiBmp = $null
        }

        $lines = New-Object 'System.Collections.Generic.List[object]'
        foreach ($l in $ocr.Lines) {
            $minX = [double]::MaxValue; $minY = [double]::MaxValue
            $maxX = 0.0; $maxY = 0.0
            foreach ($w in $l.Words) {
                $r = $w.BoundingRect
                if ($r.X -lt $minX) { $minX = $r.X }
                if ($r.Y -lt $minY) { $minY = $r.Y }
                if (($r.X + $r.Width) -gt $maxX) { $maxX = $r.X + $r.Width }
                if (($r.Y + $r.Height) -gt $maxY) { $maxY = $r.Y + $r.Height }
            }
            if ($minX -eq [double]::MaxValue) { $minX = 0; $minY = 0 }
            $lx = [int][Math]::Round($minX)
            $ly = [int][Math]::Round($minY)
            $lw = [int][Math]::Round([Math]::Max(0, $maxX - $minX))
            $lh = [int][Math]::Round([Math]::Max(0, $maxY - $minY))

            $rowBg = $null
            $lockRedPx = 0
            $rowGreenPx = 0

            $isLandscape = ($imgW -ge 960 -and $imgW -ge [int]($imgH * 1.15))
            $sidebarRight = if ($isLandscape) { [int]($imgW * 0.292) } else { [Math]::Max(1, $imgW - 4) }
            $inSidebar = if ($isLandscape) { $lx -lt [int]($imgW * 0.32) } else { $lx -lt [int]($imgW * 0.85) }

            if ($null -ne $gdiBmp -and $imgW -ge 200 -and $imgH -ge 50 -and $inSidebar) {
                try {
                    # Sample clean background inside the quest row (between 70% and 85% of sidebar width, avoiding text)
                    $sx0 = [Math]::Max(0, [Math]::Min($sidebarRight - 4, [Math]::Max($lx + $lw + 10, [int]($sidebarRight * 0.70))))
                    $sx1 = [Math]::Max($sx0 + 1, [Math]::Min($sidebarRight - 2, [int]($sidebarRight * 0.86)))
                    if ($sx1 -le $sx0) {
                        $sx0 = [Math]::Max(0, [Math]::Min($sidebarRight - 10, [int]($sidebarRight * 0.72)))
                        $sx1 = [Math]::Min($sidebarRight - 2, $sx0 + 16)
                    }
                    $sy0 = [Math]::Max(0, $ly - 2)
                    $sy1 = [Math]::Min($imgH - 1, $ly + $lh + 2)
                    $sumR = 0.0; $sumG = 0.0; $sumB = 0.0; $cnt = 0
                    $stepX = [Math]::Max(1, [int](($sx1 - $sx0) / 8))
                    $stepY = [Math]::Max(1, [int](($sy1 - $sy0) / 5))
                    for ($px = $sx0; $px -le $sx1; $px += $stepX) {
                        for ($py = $sy0; $py -le $sy1; $py += $stepY) {
                            $c = $gdiBmp.GetPixel($px, $py)
                            $sumR += $c.R; $sumG += $c.G; $sumB += $c.B; $cnt++
                        }
                    }
                    if ($cnt -gt 0) {
                        $rowBg = @(
                            [int][Math]::Round($sumR / $cnt),
                            [int][Math]::Round($sumG / $cnt),
                            [int][Math]::Round($sumB / $cnt)
                        )
                    }

                    # Sample right edge of sidebar row for red lock icon or green completion badge
                    $rx0 = [Math]::Max(0, [int]($sidebarRight * 0.84))
                    $rx1 = [Math]::Min($imgW - 1, $sidebarRight)
                    $ry0 = [Math]::Max(0, $ly - 6)
                    $ry1 = [Math]::Min($imgH - 1, $ly + $lh + 6)
                    for ($px = $rx0; $px -le $rx1; $px += 2) {
                        for ($py = $ry0; $py -le $ry1; $py += 2) {
                            $c = $gdiBmp.GetPixel($px, $py)
                            if ($c.R -gt 145 -and ($c.R - $c.G) -gt 55 -and ($c.R - $c.B) -gt 55) {
                                $lockRedPx++
                            }
                            if ($c.G -gt 110 -and ($c.G - $c.R) -gt 25 -and ($c.G - $c.B) -gt 20) {
                                $rowGreenPx++
                            }
                        }
                    }
                } catch {}
            }

            $lineObj = [ordered]@{
                text = [string]$l.Text
                x = $lx
                y = $ly
                width = $lw
                height = $lh
            }
            if ($null -ne $rowBg) {
                $lineObj['row_bg_rgb'] = $rowBg
                $lineObj['lock_red_px'] = $lockRedPx
                $lineObj['row_green_px'] = $rowGreenPx
            }
            $lines.Add($lineObj)
        }
        if ($null -ne $gdiBmp) { $gdiBmp.Dispose() }

        $results.Add([ordered]@{
            file = $item.FullName
            ok = $true
            width = $imgW
            height = $imgH
            lines = @($lines.ToArray())
        })
    } catch {
        $results.Add([ordered]@{
            file = $path
            ok = $false
            error = $_.Exception.Message
            lines = @()
        })
    } finally {
        if ($null -ne $bitmap) { $bitmap.Dispose() }
        if ($null -ne $stream) { $stream.Dispose() }
    }
}

$output = [ordered]@{
    engine = 'Windows.Media.Ocr'
    language = [string]$lang.LanguageTag
    images_count = $results.Count
    images = @($results.ToArray())
}

Write-Output ($output | ConvertTo-Json -Depth 8 -Compress)
