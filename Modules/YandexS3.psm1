#Requires -Version 7
function Get-TimestampFromCurrentDateAndDays {
    param(
    [Parameter(Mandatory=$true)]
    [int]$Days
    )

    $futureDate = (Get-Date).AddDays($Days)

    $timestamp = $futureDate.ToString("yyyy-MM-ddTHH:mm:ssZ")

    return $timestamp
}
function UploadYandexS3Parallel {
    param (
        [string]$SourcePath,
        [string]$BucketName,
        [string]$FolderName,
        [string]$ExpireTimestamp,
        [switch]$DryRun,
        [switch]$Debug
    )
    
    $files = Get-ChildItem -Path "$($SourcePath.Trim('"'))\*"
    $files = $files | Sort-Object {
        if ($_.Name -ccontains ".m3u8") { 1 }
        elseif ($_.Name -ccontains ".mpd") { 2 }
        elseif ($_.Name -ccontains ".mp4") { 3 }
        else { 4 }
    }, Name
    $totalFiles = $files.Count
    # Создаем потокобезопасный счетчик с механизмом блокировки
    $syncObject = [hashtable]::Synchronized(@{
        Counter = 0
        Lock = [System.Threading.Mutex]::new()
    })

    $job = $files | ForEach-Object -Parallel {
        if (($using:FolderName).Split('/').Count -gt 1) {
           $FolderNameParts = ($using:FolderName).Split('/')
            $s3Path = @(
                "s3:/",
                ($using:BucketName).Trim('"')
            )
            foreach ($part in $FolderNameParts) {
                $s3Path += $(($part).ToLower().Trim('"') -replace ' ', '-')
            }
            $s3Path += $PSItem.Name
        }
        else {
            $s3Path = @(
                "s3:/",
                ($using:BucketName).Trim('"'),
                $(($using:FolderName).ToLower().Trim('"') -replace ' ', '-'),
                $PSItem.Name
            )
        }
        $ycargs = @(
            "storage", "s3", "cp",
            "--only-show-errors",
            "`"$($PSItem)`"",
            "$($s3Path -join '/')"
        )
        switch ($PSItem.Extension) {
            '.m3u8' { $ContentType = "application/vnd.apple.mpegurl" }
            '.m4s'  { $ContentType = "video/iso.segment" }
            '.ts'   { $ContentType = "video/MP2T" }
            '.vtt'  { $ContentType = "text/vtt" }
            '.mp4'  { $ContentType = "video/mp4" }
            '.mkv'  { $ContentType = "video/x-matroska" }
            '.mp3'  { $ContentType = "audio/mpeg" }
            '.flac' { $ContentType = "audio/flac" }
            '.txt'  { $ContentType = "text/plain" }
        }

        if ($ContentType) {
            $ycargs += @("--content-type", $ContentType)
        }
        if ($using:ExpireTimestamp) {
            $ycargs += @("--expires", $using:ExpireTimestamp)
        }
        if ($using:DryRun -eq $true) {
            $ycargs += @("--dryrun")
        }
        if ($using:DryRun -eq $true -and $using:Debug -eq $true)
        {
            Write-Host "yc $($ycargs -join ' ')" -ForegroundColor Yellow
            # Атомарное увеличение счетчика с использованием мьютекса
            $sync = $using:syncObject
            if ($sync.Lock.WaitOne()) {
                try {
                    $sync.Counter++
                }
                finally {
                    $sync.Lock.ReleaseMutex()
                }
            }
            return
        }
        Start-Sleep -Milliseconds (Get-Random -Minimum 325 -Maximum 975)
        $process = Start-Process -FilePath "yc" -ArgumentList $ycargs -NoNewWindow -Wait -PassThru
        
        if ($process.ExitCode -ne 0) {
            throw "yc завершился с ошибкой (код $($process.ExitCode))"
        }

        # Атомарное увеличение счетчика с использованием мьютекса
        $sync = $using:syncObject
        if ($sync.Lock.WaitOne()) {
            try {
                $sync.Counter++
            }
            finally {
                $sync.Lock.ReleaseMutex()
            }
        }
    } -ThrottleLimit 16 -AsJob

    # Progress display loop
    while ($job.State -eq 'Running') {
        $completed = $syncObject.Counter
        $percentComplete = ($completed / $totalFiles) * 100
        Write-Progress -Activity "Загрузка файлов в Yandex S3" `
            -Status "Обработано $completed из $totalFiles файлов" `
            -PercentComplete $percentComplete
        Start-Sleep -Milliseconds 200
    }

    # Final progress update
    Write-Progress -Activity "Загрузка файлов в Yandex S3" -Completed

    # Получение результатов выполнения
    $job | Receive-Job -Wait -AutoRemoveJob
}