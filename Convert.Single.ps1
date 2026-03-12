#Requires -Version 7
param(
    [switch]$Debug = $false,
    [switch]$DryRun = $false,
    [string]$NameMovie,
    [string]$SourcePath,
    [string]$OutputPath,
    [string]$S3Storage,
    [string]$MediaType,
    [Nullable[bool]]$ReEncode,
    [Nullable[bool]]$IncreaseVol,
    [Nullable[bool]]$UseExternalAudio,
    [string]$ExternalAudioPath,
    [Nullable[int]]$InternalAudioIndex,
    [Nullable[bool]]$UseHardsub,
    [ValidateSet("external", "internal")]
    [string]$SubtitleSource,
    [string]$ExternalSubtitlesPath,
    [Nullable[int]]$InternalSubtitlesIndex,
    [switch]$AutoConfirm,
    [switch]$NonInteractive
)

Import-Module "D:\Repositories\Apps\HLS-Converter\Modules\Media-Storage.psm1"

$convertParams = @{
    Debug = $Debug
    DryRun = $DryRun
    NameMovie = $NameMovie
    SourcePath = $SourcePath
    OutputPath = $OutputPath
    S3Storage = $S3Storage
    MediaType = $MediaType
    ReEncode = $ReEncode
    IncreaseVol = $IncreaseVol
    UseExternalAudio = $UseExternalAudio
    InternalAudioIndex = $InternalAudioIndex
    UseHardsub = $UseHardsub
    InternalSubtitlesIndex = $InternalSubtitlesIndex
    AutoConfirm = $AutoConfirm
    NonInteractive = $NonInteractive
}

if (-not [string]::IsNullOrWhiteSpace($ExternalAudioPath)) {
    $convertParams.ExternalAudioPath = $ExternalAudioPath
}

if (-not [string]::IsNullOrWhiteSpace($SubtitleSource)) {
    $convertParams.SubtitleSource = $SubtitleSource
}

if (-not [string]::IsNullOrWhiteSpace($ExternalSubtitlesPath)) {
    $convertParams.ExternalSubtitlesPath = $ExternalSubtitlesPath
}

$conversionOutput = & "$PSScriptRoot\Convert.HardSub.ps1" @convertParams
foreach ($entry in $conversionOutput) {
    if ($entry -is [psobject] -and $entry.PSTypeNames -contains "HlsConvertResult") {
        continue
    }
    Write-Output $entry
}

$conversionResult = $conversionOutput | Where-Object {
    $_ -is [psobject] -and $_.PSTypeNames -contains "HlsConvertResult"
} | Select-Object -Last 1
if (-not $conversionResult -or -not $conversionResult.Success) {
    throw "Конвертация не вернула успешный результат."
}

Write-Host "Запуск синхронной загрузки в S3..." -ForegroundColor Green
$uploadResult = Invoke-MediaStorageUpload `
    -StoragePlan $conversionResult.StoragePlan `
    -Episode ([System.IO.Path]::GetFileName($conversionResult.SourcePath)) `
    -SourcePath $conversionResult.SourcePath `
    -DryRun:$DryRun `
    -EnableDebugLogging:$Debug

if ($uploadResult.CommandLine) {
    Write-Host "Команда upload: $($uploadResult.CommandLine)" -ForegroundColor Yellow
}

Write-Host "`nОбработка завершена успешно!"
$conversionResult
