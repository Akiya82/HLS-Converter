#Requires -Version 7
param(
    [string]$FirstVideoPath,
    [string]$OutputPath,
    [string]$NameMovie,
    [string]$S3Storage,
    [string]$MediaType,
    [Nullable[int]]$InternalAudioIndex,
    [Nullable[int]]$ExternalAudioIndex,
    [switch]$TranscodeAc3ToAac,
    [string[]]$InputQueue,
    [string]$InputQueueJson,
    [switch]$Debug,
    [switch]$DryRun,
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

Invoke-HlsQueueWorkflow @invokeParams
