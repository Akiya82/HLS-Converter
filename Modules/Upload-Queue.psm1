#Requires -Version 7

Import-Module (Join-Path $PSScriptRoot 'Media-Storage.psm1')

function Receive-UploadJobResult {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [psobject]$JobInfo
    )

    $job = $JobInfo.Job
    $jobError = $null
    $jobOutput = $null

    try {
        $jobOutput = Receive-Job -Job $job -Wait -AutoRemoveJob -ErrorAction Stop
    }
    catch {
        $jobError = $_.Exception.Message
    }

    $result = $jobOutput | Where-Object {
        $_ -is [psobject] -and $_.PSTypeNames -contains "HlsUploadResult"
    } | Select-Object -Last 1

    if (-not $result) {
        $reason = if ($job.ChildJobs -and $job.ChildJobs[0].JobStateInfo.Reason) {
            $job.ChildJobs[0].JobStateInfo.Reason.Message
        }
        else {
            $null
        }

        $errorMessage = $jobError
        if ([string]::IsNullOrWhiteSpace($errorMessage) -and -not [string]::IsNullOrWhiteSpace($reason)) {
            $errorMessage = $reason
        }
        if ([string]::IsNullOrWhiteSpace($errorMessage)) {
            $errorMessage = "Фоновая загрузка не вернула итоговый результат."
        }

        $result = New-HlsUploadResult `
            -Episode $JobInfo.Episode `
            -Backend $JobInfo.Backend `
            -SourcePath $JobInfo.SourcePath `
            -TargetPath $JobInfo.TargetPath `
            -Success $false `
            -ExitCode 1 `
            -ErrorMessage $errorMessage `
            -StartedAt $null `
            -FinishedAt (Get-Date)
    }

    return $result
}

function Receive-CompletedUploadJob {
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[object]]$UploadJobs,

        [AllowEmptyCollection()]
        [System.Collections.Generic.List[object]]$UploadResults
    )

    $collectedResults = [System.Collections.Generic.List[object]]::new()
    $completedJobs = @($UploadJobs | Where-Object { $_.Job.State -notin @("NotStarted", "Running") })
    foreach ($completedJob in $completedJobs) {
        $result = Receive-UploadJobResult -JobInfo $completedJob
        [void]$UploadResults.Add($result)
        [void]$collectedResults.Add($result)
        [void]$UploadJobs.Remove($completedJob)
    }

    return @($collectedResults)
}

function Wait-ForUploadSlot {
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[object]]$UploadJobs,

        [AllowEmptyCollection()]
        [System.Collections.Generic.List[object]]$UploadResults,

        [int]$MaxParallelUploads = 1
    )

    $collectedResults = [System.Collections.Generic.List[object]]::new()
    foreach ($result in (Receive-CompletedUploadJob -UploadJobs $UploadJobs -UploadResults $UploadResults)) {
        [void]$collectedResults.Add($result)
    }

    if ($MaxParallelUploads -lt 1) {
        return @($collectedResults)
    }

    $activeJobs = @($UploadJobs | Where-Object { $_.Job.State -in @("NotStarted", "Running") })
    while ($activeJobs.Count -ge $MaxParallelUploads) {
        Wait-Job -Job $activeJobs[0].Job | Out-Null
        foreach ($result in (Receive-CompletedUploadJob -UploadJobs $UploadJobs -UploadResults $UploadResults)) {
            [void]$collectedResults.Add($result)
        }
        $activeJobs = @($UploadJobs | Where-Object { $_.Job.State -in @("NotStarted", "Running") })
    }

    return @($collectedResults)
}

function Start-UploadJob {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [psobject]$ConversionResult,

        [Parameter(Mandatory)]
        [string]$EpisodeLabel,

        [switch]$DryRun,
        [switch]$EnableDebugLogging,

        [string]$MediaStorageModulePath = (Join-Path $PSScriptRoot 'Media-Storage.psm1')
    )

    if (-not $ConversionResult.StoragePlan) {
        throw "Не удалось поставить upload для '$EpisodeLabel': в результате конвертации отсутствует StoragePlan."
    }
    if ([string]::IsNullOrWhiteSpace([string]$ConversionResult.SourcePath)) {
        throw "Не удалось поставить upload для '$EpisodeLabel': в результате конвертации отсутствует SourcePath."
    }
    if ([string]::IsNullOrWhiteSpace([string]$ConversionResult.S3Storage)) {
        throw "Не удалось поставить upload для '$EpisodeLabel': в результате конвертации отсутствует S3Storage."
    }

    $resolvedStoragePlan = Resolve-MediaStoragePlan -StoragePlan $ConversionResult.StoragePlan
    $sourcePath = [string]$ConversionResult.SourcePath
    $dryRunEnabled = [bool]$DryRun
    $debugLoggingEnabled = [bool]$EnableDebugLogging
    $mediaStorageImportPath = $MediaStorageModulePath
    $resolvedBackend = [string]$resolvedStoragePlan.Backend
    $resolvedTargetPath = [string]$resolvedStoragePlan.TargetPath
    $job = Start-ThreadJob -Name "s3-upload-$([guid]::NewGuid().ToString('N'))" -ScriptBlock {
        Import-Module $using:mediaStorageImportPath

        try {
            Invoke-MediaUploadWorker `
                -StoragePlan $using:resolvedStoragePlan `
                -Episode $using:EpisodeLabel `
                -SourcePath $using:sourcePath `
                -DryRun:$using:dryRunEnabled `
                -EnableDebugLogging:$using:debugLoggingEnabled
        }
        catch {
            New-HlsUploadResult `
                -Episode $using:EpisodeLabel `
                -Backend $using:resolvedBackend `
                -SourcePath $using:sourcePath `
                -TargetPath $using:resolvedTargetPath `
                -Success $false `
                -ExitCode 1 `
                -ErrorMessage $_.Exception.Message `
                -StartedAt (Get-Date) `
                -FinishedAt (Get-Date)
        }
    }

    return [pscustomobject]@{
        Job = $job
        Episode = $EpisodeLabel
        SourcePath = $sourcePath
        Backend = $resolvedBackend
        TargetPath = $resolvedTargetPath
    }
}

Export-ModuleMember -Function Receive-UploadJobResult, Receive-CompletedUploadJob, Wait-ForUploadSlot, Start-UploadJob
