#Requires -Version 7

Import-Module "D:\Repositories\Apps\HLS-Converter\Modules\Media-Storage.psm1"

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

function Collect-CompletedUploadJobs {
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
    foreach ($result in (Collect-CompletedUploadJobs -UploadJobs $UploadJobs -UploadResults $UploadResults)) {
        [void]$collectedResults.Add($result)
    }

    if ($MaxParallelUploads -lt 1) {
        return @($collectedResults)
    }

    $activeJobs = @($UploadJobs | Where-Object { $_.Job.State -in @("NotStarted", "Running") })
    while ($activeJobs.Count -ge $MaxParallelUploads) {
        Wait-Job -Job $activeJobs[0].Job | Out-Null
        foreach ($result in (Collect-CompletedUploadJobs -UploadJobs $UploadJobs -UploadResults $UploadResults)) {
            [void]$collectedResults.Add($result)
        }
        $activeJobs = @($UploadJobs | Where-Object { $_.Job.State -in @("NotStarted", "Running") })
    }

    return @($collectedResults)
}

function Start-UploadJob {
    param(
        [Parameter(Mandatory)]
        [psobject]$ConversionResult,

        [Parameter(Mandatory)]
        [string]$EpisodeLabel,

        [switch]$DryRun,
        [switch]$EnableDebugLogging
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
    $job = Start-ThreadJob -Name "s3-upload-$([guid]::NewGuid().ToString('N'))" -ArgumentList @(
        $resolvedStoragePlan,
        [bool]$DryRun,
        [bool]$EnableDebugLogging,
        $EpisodeLabel,
        $ConversionResult.SourcePath
    ) -ScriptBlock {
        param(
            $StoragePlan,
            [bool]$DryRunValue,
            [bool]$EnableDebugLoggingValue,
            [string]$EpisodeValue,
            [string]$SourcePathValue
        )

        Import-Module "D:\Repositories\Apps\HLS-Converter\Modules\Media-Storage.psm1"

        try {
            Invoke-MediaUploadWorker -StoragePlan $StoragePlan -Episode $EpisodeValue -SourcePath $SourcePathValue -DryRun:$DryRunValue -EnableDebugLogging:$EnableDebugLoggingValue
        }
        catch {
            New-HlsUploadResult `
                -Episode $EpisodeValue `
                -Backend $StoragePlan.Backend `
                -SourcePath $SourcePathValue `
                -TargetPath $StoragePlan.TargetPath `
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
        SourcePath = $ConversionResult.SourcePath
        Backend = $resolvedStoragePlan.Backend
        TargetPath = $resolvedStoragePlan.TargetPath
    }
}

Export-ModuleMember -Function Receive-UploadJobResult, Collect-CompletedUploadJobs, Wait-ForUploadSlot, Start-UploadJob
