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
    [Nullable[bool]]$UseAbr,
    [Nullable[bool]]$IncreaseVol,
    [Nullable[bool]]$UseExternalAudio,
    [string]$ExternalAudioPath,
    [Nullable[int]]$ExternalAudioIndex,
    [Nullable[int]]$InternalAudioIndex,
    [switch]$TranscodeAc3ToAac,
    [Nullable[bool]]$UseHardsub,
    [ValidateSet('external', 'internal')]
    [string]$SubtitleSource,
    [string]$ExternalSubtitlesPath,
    [Nullable[int]]$InternalSubtitlesIndex,
    [switch]$AutoConfirm,
    [switch]$NonInteractive,
    [string]$BucketName,
    [string]$StorageAlias,
    [int]$ExpireDays = 1,
    [string]$MinioClientExecutablePath
)

Import-Module (Join-Path $PSScriptRoot 'Modules\Hls-Converter.psm1')

$invokeParams = @{}
foreach ($key in $PSBoundParameters.Keys) {
    $invokeParams[$key] = $PSBoundParameters[$key]
}

Invoke-HlsSingleWorkflow @invokeParams
