#requires -Version 5.1
[CmdletBinding()]
param([string[]]$Imagen, [switch]$SoloAutopruebas)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

# Independent, read-only test. Never opens game, logs, Core, cycles or Drive.
function Get-VisualCandidates {
    param([string[]]$Lines)
    $names = @(); $states = @(); $counts = @()
    foreach ($line in $Lines) {
        $s = ([string]$line).Trim()
        foreach ($m in [regex]::Matches($s, '(?i)\b(?:exit the location|find and transfer|elimination)\b')) {
            $names += $m.Value
        }
        # Candidate text only. Do not infer actual state from the button or description.
        foreach ($m in [regex]::Matches($s, '(?i)\b(?:ready|active)\b!?')) {
            $states += $m.Value
        }
        foreach ($m in [regex]::Matches($s, '(?<![\d/])\d{1,6}\s*/\s*\d{1,6}(?![\d/])')) {
            $counts += ($m.Value -replace '\s','')
        }
    }
    [pscustomobject]@{Titles=@($names | Select-Object -Unique); States=@($states | Select-Object -Unique); Counters=@($counts | Select-Object -Unique)}
}
function Test-VisualCandidates {
    $r = Get-VisualCandidates @('Elimination    Any location    ready','Eliminate Scavs 0 / 3')
    if ($r.Titles.Count -ne 1 -or $r.Titles[0] -ne 'Elimination' -or $r.States[0] -ne 'ready' -or $r.Counters[0] -ne '0/3') { throw 'Prueba 1 fallo.' }
    $r = Get-VisualCandidates @('Find and transfer active!','Hand over the item 0/2')
    if ($r.Titles[0] -ne 'Find and transfer' -or $r.States[0] -ne 'active!' -or $r.Counters[0] -ne '0/2') { throw 'Prueba 2 fallo.' }
    $r = Get-VisualCandidates @('Exit the location ready','Survive on the location')
    if ($r.Titles[0] -ne 'Exit the location' -or $r.Counters.Count -ne 0) { throw 'Prueba 3 fallo.' }
    $r = Get-VisualCandidates @('Unknown text','No counters')
    if ($r.Titles.Count -ne 0 -or $r.States.Count -ne 0 -or $r.Counters.Count -ne 0) { throw 'Prueba 4 fallo.' }
    Write-Host 'Autopruebas 18a: 4/4 correctas (texto ficticio; no prueban OCR).' -ForegroundColor Green
}
function Wait-WinRtResult {
    param([object]$Operation,[Type]$ResultType)
    $task = $script:asTask.MakeGenericMethod($ResultType).Invoke($null, @($Operation))
    if (-not $task.Wait(60000)) { throw 'OCR: operacion excedio el limite de 60 segundos.' }
    return $task.Result
}
Test-VisualCandidates
if ($SoloAutopruebas) { return }
if ($PSVersionTable.PSEdition -ne 'Desktop') { throw 'Usar Windows PowerShell 5.1 (powershell.exe), no PowerShell 7.' }
try {
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    Add-Type -AssemblyName System.Windows.Forms
    $null = [Windows.Storage.StorageFile,Windows.Storage,ContentType=WindowsRuntime]
    $null = [Windows.Storage.FileAccessMode,Windows.Storage,ContentType=WindowsRuntime]
    $null = [Windows.Storage.Streams.IRandomAccessStream,Windows.Storage.Streams,ContentType=WindowsRuntime]
    $null = [Windows.Graphics.Imaging.BitmapDecoder,Windows.Foundation,ContentType=WindowsRuntime]
    $null = [Windows.Graphics.Imaging.SoftwareBitmap,Windows.Foundation,ContentType=WindowsRuntime]
    $null = [Windows.Media.Ocr.OcrEngine,Windows.Foundation,ContentType=WindowsRuntime]
    $null = [Windows.Media.Ocr.OcrResult,Windows.Foundation,ContentType=WindowsRuntime]
    $langs = @([Windows.Media.Ocr.OcrEngine]::AvailableRecognizerLanguages)
    $script:asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.IsGenericMethodDefinition -and $_.GetGenericArguments().Length -eq 1 -and
        $_.GetParameters().Length -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
    } | Select-Object -First 1
    if ($null -eq $script:asTask) { throw 'No se encontro adaptador WinRT.' }
    $lang = $langs | Where-Object {$_.LanguageTag -match '^en(?:-|$)'} | Select-Object -First 1
    if ($null -eq $lang) {
        Write-Host ('Idiomas OCR disponibles: ' + (($langs | ForEach-Object {$_.LanguageTag}) -join ', '))
        throw 'No hay OCR ingles instalado. No se instala nada automaticamente.'
    }
    $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($lang)
    if ($null -eq $engine) { throw 'Windows no pudo iniciar el OCR ingles.' }
    Write-Host ('TARKOIDE | 18a | Diagnostico visual local | OCR: ' + $lang.LanguageTag) -ForegroundColor Cyan
    if (-not $Imagen) {
        $dialog = New-Object System.Windows.Forms.OpenFileDialog
        try {
            $dialog.Title = 'Elegir recortes de misiones (sin datos personales)'
            $dialog.Filter = 'Imagen PNG o JPEG|*.png;*.jpg;*.jpeg'
            $dialog.Multiselect = $true
            $dialog.CheckFileExists = $true
            if ($dialog.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { Write-Host 'Cancelado.'; return }
            $Imagen = @($dialog.FileNames)
        } finally { $dialog.Dispose() }
    }
    $n = 0; $ok=0; $bad=0
    foreach ($path in $Imagen) {
        $n++; $stream=$null; $bitmap=$null
        try {
            $item = Get-Item -LiteralPath $path
            if ($item.PSIsContainer -or $item.Extension -notin @('.png','.jpg','.jpeg') -or $item.Length -gt 20MB) { throw 'Formato no admitido o archivo mayor de 20 MB.' }
            $file = Wait-WinRtResult ([Windows.Storage.StorageFile]::GetFileFromPathAsync($item.FullName)) ([Windows.Storage.StorageFile])
            $stream = Wait-WinRtResult ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
            $decoder = Wait-WinRtResult ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
            $max = [Windows.Media.Ocr.OcrEngine]::MaxImageDimension
            if ($decoder.PixelWidth -gt $max -or $decoder.PixelHeight -gt $max) { throw ('Imagen demasiado grande. Limite OCR: ' + $max + ' px por lado.') }
            $bitmap = Wait-WinRtResult ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
            $result = Wait-WinRtResult ($engine.RecognizeAsync($bitmap)) ([Windows.Media.Ocr.OcrResult])
            $lines = @(foreach ($l in $result.Lines) { [string]$l.Text })
            $r = Get-VisualCandidates -Lines $lines
            Write-Host "`nIMAGEN $n | $($decoder.PixelWidth)x$($decoder.PixelHeight) | Lineas OCR: $($lines.Count)" -ForegroundColor Cyan
            Write-Host ('Titulo candidato: ' + ($r.Titles -join ' | '))
            Write-Host ('Texto de estado candidato: ' + ($r.States -join ' | '))
            Write-Host ('Contadores candidatos: ' + ($r.Counters -join ' | '))
            Write-Host 'TEXTO OCR DEL RECORTE (sin interpretar):' -ForegroundColor Cyan
            if ($lines.Count -eq 0) { Write-Host '(Sin texto reconocido)' -ForegroundColor Yellow }
            foreach ($line in $lines) { Write-Host $line }
            $ok++
        } catch {
            $bad++; Write-Host "Imagen ${n}: no procesada; $($_.Exception.GetType().Name)" -ForegroundColor Yellow
            # Fixed hints only: errors may include local file names.
            Write-Host 'Comprobar formato PNG/JPEG, dimensiones, permisos y soporte OCR.' -ForegroundColor Yellow
        } finally {
            if ($null -ne $bitmap) { $bitmap.Dispose() }
            if ($null -ne $stream) { $stream.Dispose() }
        }
    }
    Write-Host "`nResumen: procesadas=$ok | fallidas=$bad" -ForegroundColor Cyan
    Write-Host 'Solo candidatos visuales: no se asigna perfil, ciclo, instancia ni estado. No se guarda ni se envia nada.' -ForegroundColor Green
} catch {
    Write-Host ('Diagnostico detenido: ' + $_.Exception.Message) -ForegroundColor Yellow
    exit 1
}
