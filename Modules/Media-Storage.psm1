#Requires -Version 7

Import-Module "D:\Repositories\Apps\HLS-Converter\Modules\Minio-Utilities.psm1"
Import-Module "D:\Repositories\Apps\HLS-Converter\Modules\YandexS3.psm1"

function Get-MediaStorageBackend {
    param([string]$S3Storage)

    if ($S3Storage -eq "2") {
        return "yandex"
    }

    return "minio"
}

function New-HlsUploadResult {
    [CmdletBinding()]
    param(
        [string]$Episode,
        [string]$Backend,
        [string]$SourcePath,
        [string]$TargetPath,
        [bool]$Success,
        [int]$ExitCode = 0,
        [string]$ErrorMessage,
        [string]$CommandLine,
        [Nullable[datetime]]$StartedAt,
        [Nullable[datetime]]$FinishedAt
    )

    [pscustomobject]@{
        PSTypeName = "HlsUploadResult"
        Episode = $Episode
        Backend = $Backend
        SourcePath = $SourcePath
        TargetPath = $TargetPath
        Success = $Success
        ExitCode = $ExitCode
        ErrorMessage = $ErrorMessage
        CommandLine = $CommandLine
        StartedAt = $StartedAt
        FinishedAt = $FinishedAt
    }
}

function Get-MediaStoragePlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$NameMovie,

        [Parameter(Mandatory)]
        [string]$OutputPath,

        [Parameter(Mandatory)]
        [ValidateSet("series", "movie", "music")]
        [string]$MediaType,

        [Parameter(Mandatory)]
        [string]$S3Storage
    )

    $backend = Get-MediaStorageBackend -S3Storage $S3Storage
    $expireDays = 1
    switch ($MediaType) {
        "movie" {
            $folderName = $NameMovie
        }
        "music" {
            $folderName = "music/$NameMovie"
        }
        default {
            $folderName = "$NameMovie/$(Split-Path -Path $OutputPath.Trim('"') -Leaf)"
        }
    }

    if ($MediaType -eq "music") {
        $uploadPath = "spaceyard/music"
    }
    else {
        $folderParent = Split-Path -Path $folderName -Parent
        $storageFolder = if ($MediaType -eq "movie") {
            "movies/$folderParent"
        }
        else {
            "series/$folderParent"
        }
        $uploadPath = "spaceyard/$storageFolder"
    }

    $targetPath = if ($backend -eq "yandex") {
        "s3://ak82-movies/$folderName"
    }
    else {
        $uploadPath
    }

    [pscustomobject]@{
        NameMovie = $NameMovie
        OutputPath = $OutputPath
        MediaType = $MediaType
        S3Storage = $S3Storage
        Backend = $backend
        ExpireDays = $expireDays
        BucketName = "ak82-movies"
        FolderName = $folderName
        UploadPath = $uploadPath
        TargetPath = $targetPath
        ClientExecutablePath = $null
    }
}

function Resolve-MediaStoragePlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [psobject]$StoragePlan
    )

    $resolvedProperties = [ordered]@{}
    foreach ($property in $StoragePlan.PSObject.Properties) {
        $resolvedProperties[$property.Name] = $property.Value
    }

    if (-not $resolvedProperties.Contains("Backend") -or [string]::IsNullOrWhiteSpace([string]$resolvedProperties.Backend)) {
        $resolvedProperties["Backend"] = Get-MediaStorageBackend -S3Storage $StoragePlan.S3Storage
    }
    if (-not $resolvedProperties.Contains("TargetPath") -or [string]::IsNullOrWhiteSpace([string]$resolvedProperties.TargetPath)) {
        $resolvedProperties["TargetPath"] = if ($resolvedProperties.Backend -eq "yandex") {
            "s3://$($StoragePlan.BucketName)/$($StoragePlan.FolderName)"
        }
        else {
            $StoragePlan.UploadPath
        }
    }

    if ($resolvedProperties.Backend -eq "minio" -and [string]::IsNullOrWhiteSpace([string]$resolvedProperties.ClientExecutablePath)) {
        $resolvedProperties["ClientExecutablePath"] = Resolve-MinioClientPath
    }

    return [pscustomobject]$resolvedProperties
}

function Invoke-MediaUploadWorker {
    param(
        [Parameter(Mandatory)]
        [psobject]$StoragePlan,

        [string]$Episode,
        [string]$SourcePath,
        [switch]$DryRun,
        [switch]$EnableDebugLogging
    )

    $resolvedPlan = Resolve-MediaStoragePlan -StoragePlan $StoragePlan
    $startedAt = Get-Date

    try {
        if ($EnableDebugLogging) {
            Write-Host "Запуск upload worker: backend=$($resolvedPlan.Backend), source=$SourcePath, target=$($resolvedPlan.TargetPath)" -ForegroundColor Yellow
        }

        if ($resolvedPlan.Backend -eq "yandex") {
            UploadYandexS3Parallel `
                -SourcePath $resolvedPlan.OutputPath `
                -BucketName $resolvedPlan.BucketName `
                -FolderName $resolvedPlan.FolderName `
                -ExpireTimestamp (Get-TimestampFromCurrentDateAndDays $resolvedPlan.ExpireDays) `
                -DryRun:$DryRun `
                -Debug:$EnableDebugLogging

            return New-HlsUploadResult `
                -Episode $Episode `
                -Backend $resolvedPlan.Backend `
                -SourcePath $SourcePath `
                -TargetPath $resolvedPlan.TargetPath `
                -Success $true `
                -ExitCode 0 `
                -CommandLine "yc storage s3 cp (parallel)" `
                -StartedAt $startedAt `
                -FinishedAt (Get-Date)
        }

        $processResult = SyncBucketFiles `
            -LocalPath $resolvedPlan.OutputPath `
            -UploadPath $resolvedPlan.UploadPath `
            -ClientExecutablePath $resolvedPlan.ClientExecutablePath `
            -DryRun:$DryRun

        return New-HlsUploadResult `
            -Episode $Episode `
            -Backend $resolvedPlan.Backend `
            -SourcePath $SourcePath `
            -TargetPath $resolvedPlan.TargetPath `
            -Success ([bool]$processResult.Success) `
            -ExitCode ([int]$processResult.ExitCode) `
            -ErrorMessage $processResult.ErrorMessage `
            -CommandLine $processResult.CommandLine `
            -StartedAt $processResult.StartedAt `
            -FinishedAt $processResult.FinishedAt
    }
    catch {
        return New-HlsUploadResult `
            -Episode $Episode `
            -Backend $resolvedPlan.Backend `
            -SourcePath $SourcePath `
            -TargetPath $resolvedPlan.TargetPath `
            -Success $false `
            -ExitCode 1 `
            -ErrorMessage $_.Exception.Message `
            -StartedAt $startedAt `
            -FinishedAt (Get-Date)
    }
}

function Invoke-MediaStorageUpload {
    param(
        [Parameter(Mandatory)]
        [psobject]$StoragePlan,

        [string]$Episode,
        [string]$SourcePath,
        [switch]$DryRun,
        [switch]$EnableDebugLogging
    )

    $result = Invoke-MediaUploadWorker -StoragePlan $StoragePlan -Episode $Episode -SourcePath $SourcePath -DryRun:$DryRun -EnableDebugLogging:$EnableDebugLogging
    if (-not $result.Success) {
        throw $result.ErrorMessage
    }

    return $result
}

Export-ModuleMember -Function Get-MediaStoragePlan, Resolve-MediaStoragePlan, Invoke-MediaUploadWorker, Invoke-MediaStorageUpload, New-HlsUploadResult
