#Requires -Version 7

Import-Module (Join-Path $PSScriptRoot 'Path-Utilities.psm1')

$script:DefaultMinioClientPath = $env:HLS_MINIO_CLIENT_PATH
if ([string]::IsNullOrWhiteSpace($script:DefaultMinioClientPath)) {
    $script:DefaultMinioClientPath = "mc.exe"
}

function Format-ProcessCommandLine {
    param(
        [Parameter(Mandatory)]
        [string]$ExecutablePath,

        [Parameter(Mandatory)]
        [string[]]$ArgumentList
    )

    $parts = @('"' + $ExecutablePath + '"')
    foreach ($argument in $ArgumentList) {
        if ([string]::IsNullOrWhiteSpace($argument)) {
            $parts += '""'
            continue
        }

        if ($argument -match '\s|"') {
            $escapedArgument = $argument.Replace('"', '\"')
            $parts += '"' + $escapedArgument + '"'
        }
        else {
            $parts += $argument
        }
    }

    return ($parts -join ' ')
}

function Resolve-MinioClientPath {
    [CmdletBinding()]
    param(
        [string]$ClientExecutablePath
    )

    if (-not [string]::IsNullOrWhiteSpace($ClientExecutablePath)) {
        return $ClientExecutablePath
    }

    $command = Get-Command -Name "mc.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command -and -not [string]::IsNullOrWhiteSpace($command.Source)) {
        return $command.Source
    }

    if ($script:DefaultMinioClientPath -eq 'mc.exe') {
        return $script:DefaultMinioClientPath
    }

    if (Test-Path -LiteralPath $script:DefaultMinioClientPath) {
        return $script:DefaultMinioClientPath
    }

    throw "MinIO client 'mc.exe' was not found in PATH and no valid fallback path was configured."
}

function Invoke-ProcessWithResult {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ExecutablePath,

        [Parameter(Mandatory)]
        [string[]]$ArgumentList,

        [string]$WorkingDirectory
    )

    $stdoutFile = [System.IO.Path]::GetTempFileName()
    $stderrFile = [System.IO.Path]::GetTempFileName()
    $startedAt = Get-Date
    $commandLine = Format-ProcessCommandLine -ExecutablePath $ExecutablePath -ArgumentList $ArgumentList

    try {
        $startProcessParams = @{
            FilePath = $ExecutablePath
            ArgumentList = $ArgumentList
            NoNewWindow = $true
            Wait = $true
            PassThru = $true
            RedirectStandardOutput = $stdoutFile
            RedirectStandardError = $stderrFile
            ErrorAction = 'Stop'
        }
        if (-not [string]::IsNullOrWhiteSpace($WorkingDirectory)) {
            $startProcessParams.WorkingDirectory = $WorkingDirectory
        }

        $process = Start-Process @startProcessParams
        $stdout = Get-Content -Path $stdoutFile -ErrorAction SilentlyContinue | Out-String
        $stderr = Get-Content -Path $stderrFile -ErrorAction SilentlyContinue | Out-String
        $success = $process.ExitCode -eq 0
        $errorMessage = $null
        if (-not $success) {
            $errorText = ($stderr.Trim(), $stdout.Trim() | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) -join " "
            $errorMessage = if ([string]::IsNullOrWhiteSpace($errorText)) {
                "Процесс завершился с ошибкой (код $($process.ExitCode))."
            }
            else {
                "Процесс завершился с ошибкой (код $($process.ExitCode)): $errorText"
            }
        }

        return [pscustomobject]@{
            Success = $success
            ExitCode = $process.ExitCode
            CommandLine = $commandLine
            StdOut = $stdout.Trim()
            StdErr = $stderr.Trim()
            StartedAt = $startedAt
            FinishedAt = Get-Date
            ErrorMessage = $errorMessage
        }
    }
    finally {
        Remove-Item -LiteralPath $stdoutFile -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $stderrFile -Force -ErrorAction SilentlyContinue
    }
}

# Функция для проверки HLS плейлиста
function Test-HlsPlaylist {
    param([string]$hlsPlaylistPath)
    
     $formattedPath = Format-FilePath $hlsPlaylistPath
    
    if (-not (Test-HlsPath $formattedPath)) {
        Write-Host "Файл плейлиста не найден: $formattedPath" -ForegroundColor Red
        return $false
    }

    $logFile = Join-Path (Split-Path $formattedPath.Trim('"')) "hls_errors.log"
    
    try {
        $arguments = @(
            "-v", "error",
            "-i", $formattedPath,
            "-f", "null",
            "-"
        )
        
        # Используем Start-Process для надежного выполнения
        $process = Start-Process -FilePath "ffmpeg" -ArgumentList $arguments `
                    -NoNewWindow -Wait -PassThru -RedirectStandardError $logFile
        
        if ($process.ExitCode -ne 0) {
            Write-Warning "Ошибка проверки плейлиста (код $($process.ExitCode))"
        }
        
        if (Test-Path $logFile) {
            $errors = Get-Content $logFile -ErrorAction SilentlyContinue
            if ($errors -and $errors -match "error|fail|warning") {
                Write-Error "Найдены ошибки в HLS плейлисте:"
                Write-Error ($errors -join "`n")
                return $false
            }
        }
        return $true
    }
    catch {
        Write-Error "Ошибка при проверке HLS: $_"
        return $false
    }
    finally {
        if (Test-Path $logFile) { Remove-Item $logFile -Force -ErrorAction SilentlyContinue }
    }
}

function Set-ExpiryPolicy {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$StorageAlias,

        [Parameter(Mandatory)]
        [string]$NameMovie,

        [Parameter(Mandatory)]
        [string]$OutputPath,

        [string]$ClientExecutablePath
    )

    $resolvedClientExecutablePath = Resolve-MinioClientPath -ClientExecutablePath $ClientExecutablePath
    $confirm = Read-Host "Удалить медиа через 1 день? (Y/N)"
    if ($confirm -eq "Y" -or $confirm -eq "y") {
        & $resolvedClientExecutablePath ilm rule add "$StorageAlias/movie/$NameMovie/$(Split-Path $OutputPath -Leaf)" --expire-days "1"
    }
    else {
        $confirm = Read-Host "Задать удаление медиа через определённое кол-во дней? (Y/N)"
        if ($confirm -eq "Y" -or $confirm -eq "y") {
            $expireDays = Read-Host "Укажите число дней через которое необходимо удалить медиа"
            & $resolvedClientExecutablePath ilm rule add "$StorageAlias/movie/$NameMovie/$(Split-Path $OutputPath -Leaf)" --expire-days "$expireDays"
        }
        else {
            Write-Host "Медиа будет удалён через 3 дня, как значение по умолчанию."
        }
    }
}
function SyncBucketFiles {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$LocalPath,

        [Parameter(Mandatory)]
        [string]$UploadPath,

        [string]$ClientExecutablePath,

        [switch]$DryRun
    )

    $resolvedClientExecutablePath = if ([string]::IsNullOrWhiteSpace($ClientExecutablePath)) {
        Resolve-MinioClientPath
    }
    else {
        Resolve-MinioClientPath -ClientExecutablePath $ClientExecutablePath
    }

    $mcArgs = @(
        "cp", "--recursive", $LocalPath, $UploadPath
    )
    $commandLine = Format-ProcessCommandLine -ExecutablePath $resolvedClientExecutablePath -ArgumentList $mcArgs

    if ($DryRun) {
        return [pscustomobject]@{
            Success = $true
            ExitCode = 0
            CommandLine = $commandLine
            StdOut = ""
            StdErr = ""
            StartedAt = Get-Date
            FinishedAt = Get-Date
            ErrorMessage = $null
        }
    }

    $processResult = Invoke-ProcessWithResult -ExecutablePath $resolvedClientExecutablePath -ArgumentList $mcArgs
    if (-not $processResult.Success) {
        $processResult.ErrorMessage = "mc upload завершился с ошибкой. $($processResult.ErrorMessage)"
    }

    return $processResult
}

function Set-SubtitleInfo {
    param([string]$hlsPlaylistPath)
    $content = Get-Content $hlsPlaylistPath

    for ($i = 0; $i -lt $content.Count; $i++) {
        if ($content[$i] -match '^#EXT-X-STREAM-INF:') {
            if ($content[$i] -notmatch 'SUBTITLES="subs"') {
                # Если SUBTITLES уже нет, добавляем
                if ($content[$i].EndsWith(':')) {
                    $content[$i] += 'SUBTITLES="subs"'
                } else {
                    $content[$i] += ',SUBTITLES="subs"'
                }
            }
        }
    }

    Set-Content -Path $hlsPlaylistPath -Value $content
    Add-Content -Path $hlsPlaylistPath -Value '#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="Russian",LANGUAGE="ru",AUTOSELECT=YES,DEFAULT=YES,URI="stream_vtt.m3u8"'
}

Export-ModuleMember -Function Resolve-MinioClientPath, SyncBucketFiles, Test-HlsPlaylist, Set-ExpiryPolicy, Set-SubtitleInfo
