#Requires -Version 7
Import-Module -Name "D:\Repositories\Apps\HLS-Converter\Modules\Path-Utilities.psm1"
function RewriteVideoSubtitres {
    param (
        [string]$InputPath,
        [string]$externalSubtitlesPath,
        [string]$OutputPath
    )
    $ffmpegArgs = @(
    "-hide_banner",
    "-y",  # Перезаписывать выходные файлы без подтверждения
    "-i", (Convert-PathForFFmpegExec $InputPath)
    )

    $subsPathEscaped = $(Convert-PathForFFmpegSubtitres $externalSubtitlesPath)
    $filter = "`"subtitles='$subsPathEscaped'`""
    $ffmpegArgs += @("-vf", $filter)
    $ffmpegArgs += Add-QuotesInPath $OutputPath
    Write-Host "`nБудет выполнена команда:"
    Write-Host "ffmpeg $($ffmpegArgs -join ' ')`n"
    try {
        
        # Запускаем ffmpeg
        $process = Start-Process -FilePath "ffmpeg" -ArgumentList $ffmpegArgs -NoNewWindow -Wait -PassThru
        
        if ($process.ExitCode -ne 0) {
            throw "ffmpeg завершился с ошибкой (код $($process.ExitCode))"
        }
    }
    catch {
        Write-Host "Ошибка выполнения ffmpeg: $_" -ForegroundColor Red
        exit 1
    }
    return $OutputPath
}