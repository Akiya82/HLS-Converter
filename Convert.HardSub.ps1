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

Import-Module "D:\Repositories\Apps\HLS-Converter\Modules\Path-Utilities.psm1"
Import-Module "D:\Repositories\Apps\HLS-Converter\Modules\Media-Storage.psm1"

$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

function Read-Input {
    param([string]$Prompt)

    if ($NonInteractive) {
        throw "NonInteractive: отсутствует значение для ввода '$Prompt'"
    }

    return Read-Host $Prompt
}

function Read-YesNo {
    param(
        [string]$Prompt,
        [bool]$Default = $false
    )

    $suffix = if ($Default) { "Y/n" } else { "y/N" }
    $value = Read-Input "$Prompt ($suffix)"
    if ([string]::IsNullOrWhiteSpace($value)) {
        return $Default
    }

    return $value.Trim().ToLowerInvariant() -eq "y"
}

function Read-Choice {
    param(
        [string]$Prompt,
        [string]$Default
    )

    $value = Read-Input $Prompt
    if ([string]::IsNullOrWhiteSpace($value)) {
        return $Default
    }

    return $value.Trim().ToLowerInvariant()
}

function Resolve-Boolean {
    param(
        [Nullable[bool]]$Value,
        [string]$Prompt,
        [bool]$Default
    )

    if ($null -ne $Value) {
        return [bool]$Value
    }

    return Read-YesNo $Prompt $Default
}

function Resolve-Choice {
    param(
        [string]$Value,
        [string]$Prompt,
        [string]$Default
    )

    if (-not [string]::IsNullOrWhiteSpace($Value)) {
        return $Value.Trim().ToLowerInvariant()
    }

    return Read-Choice $Prompt $Default
}

function Resolve-MediaType {
    param(
        [string]$Value,
        [string]$Prompt,
        [string]$Default = "series"
    )

    if (-not [string]::IsNullOrWhiteSpace($Value)) {
        $normalized = $Value.Trim().ToLowerInvariant()
        if ($normalized -in @("series", "movie", "music")) {
            return $normalized
        }
    }

    $choice = Read-Choice $Prompt $Default
    if ($choice -eq "1") { return "series" }
    if ($choice -eq "2") { return "movie" }
    if ($choice -eq "3") { return "music" }
    return $Default
}

function Normalize-FfmpegPath {
    param([string]$Path)

    $converted = Convert-PathForFFmpegExec $Path
    if ([string]::IsNullOrWhiteSpace($converted)) {
        return $converted
    }
    if ($converted -match '^\s*".*"\s*$') {
        return $converted
    }
    if ($converted -match '\s') {
        return '"' + $converted + '"'
    }
    return $converted
}

function Get-VideoFps {
    param([string]$Rate)

    if ([string]::IsNullOrWhiteSpace($Rate)) {
        return 0.0
    }
    if ($Rate -notmatch "/") {
        return [double]$Rate
    }

    $parts = $Rate.Split("/", 2)
    $num = 0.0
    $den = 0.0
    if (-not [double]::TryParse($parts[0], [ref]$num)) {
        return 0.0
    }
    if (-not [double]::TryParse($parts[1], [ref]$den)) {
        return 0.0
    }
    if ($den -le 0) {
        return 0.0
    }
    return $num / $den
}

function Get-H264Level {
    param(
        [int]$Width,
        [int]$Height,
        [double]$Fps
    )

    $mbWidth = [math]::Ceiling($Width / 16.0)
    $mbHeight = [math]::Ceiling($Height / 16.0)
    $mbFrame = [int]($mbWidth * $mbHeight)
    $mbps = $mbFrame * $Fps

    $levels = @(
        [pscustomobject]@{ Level = "3.0"; MaxMBPS = 40500; MaxMBFrame = 1620 },
        [pscustomobject]@{ Level = "3.1"; MaxMBPS = 108000; MaxMBFrame = 3600 },
        [pscustomobject]@{ Level = "3.2"; MaxMBPS = 216000; MaxMBFrame = 5120 },
        [pscustomobject]@{ Level = "4.0"; MaxMBPS = 245760; MaxMBFrame = 8192 },
        [pscustomobject]@{ Level = "4.1"; MaxMBPS = 245760; MaxMBFrame = 8192 },
        [pscustomobject]@{ Level = "4.2"; MaxMBPS = 522240; MaxMBFrame = 8704 },
        [pscustomobject]@{ Level = "5.0"; MaxMBPS = 589824; MaxMBFrame = 22080 },
        [pscustomobject]@{ Level = "5.1"; MaxMBPS = 983040; MaxMBFrame = 36864 },
        [pscustomobject]@{ Level = "5.2"; MaxMBPS = 2073600; MaxMBFrame = 36864 }
    )

    foreach ($level in $levels) {
        if ($mbFrame -le $level.MaxMBFrame -and ($Fps -le 0 -or $mbps -le $level.MaxMBPS)) {
            return $level.Level
        }
    }

    return "5.2"
}

function Get-HlsTimeForLevel {
    param([string]$Level)

    if ([string]::IsNullOrWhiteSpace($Level)) {
        return 10
    }

    $parsed = 0.0
    if (-not [double]::TryParse($Level, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsed)) {
        return 10
    }

    if ($parsed -le 3.1) { return 4 }
    if ($parsed -le 4.1) { return 6 }
    if ($parsed -le 4.2) { return 8 }
    if ($parsed -le 5.1) { return 10 }
    return 12
}

function Get-FirstPreferredAudioStream {
    param([array]$AudioStreams)

    if (-not $AudioStreams) {
        return $null
    }

    $primaryAudio = $AudioStreams | Where-Object { $_.channel_layout -eq "5.1(side)" } | Select-Object -First 1
    if (-not $primaryAudio) {
        $primaryAudio = $AudioStreams | Where-Object { $_.channel_layout -eq "stereo" } | Select-Object -First 1
    }
    if (-not $primaryAudio) {
        $primaryAudio = $AudioStreams | Select-Object -First 1
    }

    return $primaryAudio
}

$nameMovie = if ($NameMovie) { $NameMovie } else { Read-Input "Укажите название медиа без пробелов и в нижнем регистре" }
$sourcePath = if ($SourcePath) { $SourcePath } else { Read-Input "Укажите URL-адрес до mp4-файла" }
$sourcePath = Format-FilePath $sourcePath
Write-Output "Введённый путь к исходному файлу: $sourcePath"
$outputPath = if ($OutputPath) { $OutputPath } else { Read-Input "Укажите URL-адрес вывода итогового файла" }
$outputPath = Format-FilePath $outputPath
Write-Output "Введённый путь к выходной директории: $outputPath"

$s3Storage = Resolve-Choice $S3Storage "1.Spaceyard или 2.Yandex (По умолчанию 1)" "1"
$mediaType = Resolve-MediaType $MediaType "Тип медиа: 1 - сериал, 2 - кино, 3 - музыка (По умолчанию 1)" "series"

$storagePlan = Get-MediaStoragePlan -NameMovie $nameMovie -OutputPath $outputPath -MediaType $mediaType -S3Storage $s3Storage

$reEncode = Resolve-Boolean $ReEncode "Перезаписать видео?" $false
$increaseVol = Resolve-Boolean $IncreaseVol "Увеличить громкость аудио на 3dB? (Требуется перекодировка аудио)" $false
$useExternalAudio = Resolve-Boolean $UseExternalAudio "Добавить внешнюю аудиодорожку?" $false

if ($useExternalAudio) {
    $externalAudioPath = $ExternalAudioPath
    if ([string]::IsNullOrWhiteSpace($externalAudioPath)) {
        $externalAudioPath = Read-Input "Укажите URI-адрес до файла с аудио"
    }
    $externalAudioPath = $externalAudioPath.Trim('"')
    if ([string]::IsNullOrWhiteSpace($externalAudioPath)) {
        throw "Путь до внешней аудиодорожки не указан."
    }
}

# Получаем полную информацию о видео и аудио потоках
$ffprobeArgs = @(
    "-v", "error",
    "-show_streams",
    "-show_format",
    "-of", "json",
    "-i", (Convert-PathForFFmpegExec $sourcePath)
)
$ffprobeJson = & ffprobe @ffprobeArgs
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace(($ffprobeJson -join ""))) {
    throw "ffprobe не смог прочитать файл: $sourcePath"
}
$mediaInfo = $ffprobeJson | ConvertFrom-Json
$videoStream = $mediaInfo.streams | Where-Object { $_.codec_type -eq "video" } | Select-Object -First 1
$audioStreams = $mediaInfo.streams | Where-Object { $_.codec_type -eq "audio" }
$subtitleStreams = $mediaInfo.streams | Where-Object { $_.codec_type -eq "subtitle" }

$isHevc = $videoStream.codec_name -eq "hevc"
$is10bit = $videoStream.pix_fmt -match "p10|yuv420p10|yuv422p10|yuv444p10"
$videoFps = Get-VideoFps ($videoStream.avg_frame_rate)
if ($videoFps -le 0) {
    $videoFps = Get-VideoFps ($videoStream.r_frame_rate)
}
$h264Level = Get-H264Level -Width $videoStream.width -Height $videoStream.height -Fps $videoFps
$hlsTime = Get-HlsTimeForLevel $h264Level
Write-Output "Выбран уровень H.264: $h264Level; hls_time: $hlsTime"

if ($isHevc) {
    Write-Warning "Исходное видео в формате HEVC - будет преобразовано в AVC (H.264)"
}
if ($is10bit) {
    Write-Warning "Исходное видео 10 бит - будет преобразовано в 8 бит"
}

$useHardsub = Resolve-Boolean $UseHardsub "Нужно прожечь субтитры (hardsub)?" $false
$hardsubFilter = $null

if ($useHardsub) {
    $subtitleChoice = Resolve-Choice $SubtitleSource "Источник субтитров: 1 - внешние, 2 - внутренние. По умолчанию [1]:" "1"
    if ($subtitleChoice -eq "1") {
        $subtitleChoice = "external"
    }
    elseif ($subtitleChoice -eq "2") {
        $subtitleChoice = "internal"
    }

    if ($subtitleChoice -eq "internal") {
        if (-not $subtitleStreams) {
            Write-Warning "Субтитры в файле не найдены - hardsub будет отключен."
            $useHardsub = $false
        }
        else {
            if ($null -ne $InternalSubtitlesIndex) {
                $selectedStreamIndex = [int]$InternalSubtitlesIndex
            }
            else {
                Write-Host "Доступные внутренние субтитры (ffmpeg stream index):" -ForegroundColor Green
                foreach ($sub in $subtitleStreams) {
                    $lang = if ($sub.tags.language) { $sub.tags.language } else { "unknown" }
                    $codec = if ($sub.codec_name) { $sub.codec_name } else { "unknown" }
                    Write-Output "Индекс $($sub.index): $lang, $codec"
                }
                $selectedStreamIndex = Read-Input "Введите индекс субтитров (значение из ffprobe/ffmpeg)"
                $selectedStreamIndex = [int]$selectedStreamIndex
            }
            # ffmpeg filter subtitles si=N expects ordinal of subtitle streams, not global stream index.
            $subtitleIndices = @($subtitleStreams | Sort-Object index | ForEach-Object { [int]$_.index })
            $subtitleOrdinal = [array]::IndexOf($subtitleIndices, [int]$selectedStreamIndex)
            if ($subtitleOrdinal -lt 0) {
                throw "Субтитр с индексом $selectedStreamIndex не найден."
            }
            $subsPathEscaped = Convert-PathForFFmpegSubtitres $sourcePath
            # Colon after the path must not be parsed as a scope separator, so wrap the variable in ${}.
            $hardsubFilter = "`"subtitles='${subsPathEscaped}:si=$subtitleOrdinal'`""
        }
    }
    else {
        $externalSubtitlesPath = if ($ExternalSubtitlesPath) { $ExternalSubtitlesPath } else { Read-Input "Укажите URI-адрес до файла с субтитрами" }
        $externalSubtitlesPath = Format-FilePath $externalSubtitlesPath
        $subsPathEscaped = Convert-PathForFFmpegSubtitres $externalSubtitlesPath
        $hardsubFilter = "`"subtitles='$subsPathEscaped'`""
    }
}

# Если используются субтитры, перекодирование обязательно
if ($useHardsub) {
    $reEncode = $true
}

# Видео параметры
$videoCodec = "libx264"
$videoPreset = "medium"
$videoCrf = "23"
$pixFmt = "yuv420p"
$videoRateControlArgs = @("-crf", $videoCrf)

$forceReencode = $reEncode -or $useHardsub -or $isHevc -or $is10bit
if ($forceReencode -and -not $useHardsub) {
    $videoCodec = "h264_nvenc"
    $videoPreset = "p4"
    $videoRateControlArgs = @("-rc", "vbr", "-cq", $videoCrf, "-b:v", "0", "-multipass", "2", "-tune", "hq")
    $pixFmt = "yuv420p"
}

# Выбор внутренней аудиодорожки (если не используется внешняя)
$resolvedInternalAudioIndex = $null
if (-not $useExternalAudio -and $audioStreams) {
    if ($null -ne $InternalAudioIndex) {
        $resolvedInternalAudioIndex = [int]$InternalAudioIndex
    }
    elseif ($NonInteractive) {
        $selectedAudio = Get-FirstPreferredAudioStream $audioStreams
        if ($selectedAudio) {
            $resolvedInternalAudioIndex = [int]$selectedAudio.index
        }
    }
    else {
        Write-Host "Доступные внутренние аудиодорожки (ffmpeg stream index):" -ForegroundColor Green
        foreach ($stream in $audioStreams) {
            $lang = if ($stream.tags.language) { $stream.tags.language } else { "unknown" }
            $layout = if ($stream.channel_layout) { $stream.channel_layout } else { "unknown" }
            $title = if ($stream.tags.title) { $stream.tags.title } else { "без названия" }
            Write-Output "Индекс $($stream.index): $lang, $layout, $($stream.codec_name), $title"
        }
        $internalAudioIndexInput = Read-Input "Введите индекс аудиодорожки (Enter = авто)"
        if (-not [string]::IsNullOrWhiteSpace($internalAudioIndexInput)) {
            $resolvedInternalAudioIndex = [int]$internalAudioIndexInput
        }
    }
}

# Определение основной дорожки
$primaryAudio = $null
if ($audioStreams) {
    if ($null -ne $resolvedInternalAudioIndex) {
        $primaryAudio = $audioStreams | Where-Object { $_.index -eq $resolvedInternalAudioIndex } | Select-Object -First 1
        if (-not $primaryAudio) {
            throw "Аудиодорожка с индексом $resolvedInternalAudioIndex не найдена."
        }
    }
    else {
        $primaryAudio = Get-FirstPreferredAudioStream $audioStreams
    }
}

if (-not $primaryAudio -and -not $useExternalAudio) {
    throw "Аудиодорожки не найдены."
}

$audioCodec = "aac"
$audioBitrate = "192k"
$audioCopy = $false

if ($primaryAudio) {
    if ($primaryAudio.channel_layout -eq "5.1(side)") {
        $audioCodec = "ac3"
        $audioBitrate = "640k"
    }

    $sourceBitrate = 0
    if ($primaryAudio.bit_rate) {
        [void][int]::TryParse([string]$primaryAudio.bit_rate, [ref]$sourceBitrate)
    }

    $canCopyAc3 = -not $increaseVol -and $primaryAudio.codec_name -eq "ac3" -and $sourceBitrate -gt 192000
    if ($canCopyAc3) {
        $audioCopy = $true
    }
    elseif (-not $increaseVol -and $primaryAudio.codec_name -eq $audioCodec) {
        $audioCopy = $true
    }
}

$audioOrdinal = $null
if ($primaryAudio) {
    $audioIndices = @($audioStreams | ForEach-Object { $_.index })
    $audioOrdinal = [array]::IndexOf($audioIndices, $primaryAudio.index)
}

# Формируем команду ffmpeg
$ffmpegArgs = @(
    "-hide_banner",
    "-y"
)

$ffmpegArgs += @(
    "-i", (Normalize-FfmpegPath $sourcePath)
)

if ($Debug) {
    $ffmpegArgs += "-loglevel", "debug"
}

if ($useExternalAudio -and $externalAudioPath) {
    $ffmpegArgs += @("-i", (Normalize-FfmpegPath $externalAudioPath))
}

if ($useHardsub -and $hardsubFilter) {
    $ffmpegArgs += @("-vf", $hardsubFilter)
}

# Видео поток
if (-not $forceReencode) {
    Write-Output "Видео в формате AVC и 8 бит - будет скопировано без перекодировки"
    $ffmpegArgs += @(
        "-map", "0:v:0",
        "-c:v", "copy"
    )
}
else {
    $ffmpegArgs += @(
        "-map", "0:v:0",
        "-c:v", $videoCodec,
        "-preset", $videoPreset,
        "-pix_fmt", $pixFmt,
        "-movflags", "+faststart",
        "-profile:v", "main",
        "-level", $h264Level
    )
    $ffmpegArgs += $videoRateControlArgs
    Write-Output "Видео будет перекодировано в AVC (H.264) с 8 бит"
}

# Аудио поток
if ($increaseVol) {
    $ffmpegArgs += @("-af", "volume=3dB")
    $audioCopy = $false
    Write-Output "Громкость будет увеличена на 3dB - аудио будет перекодировано"
}

if ($audioCopy) {
    Write-Output "Аудио будет скопировано без перекодировки"
    $ffmpegArgs += @(
        "-map", ($useExternalAudio ? "1:a:0" : "0:a:$audioOrdinal"),
        "-c:a:0", "copy"
    )
}
else {
    $ffmpegArgs += @(
        "-map", ($useExternalAudio ? "1:a:0" : "0:a:$audioOrdinal"),
        "-c:a:0", $audioCodec,
        "-b:a:0", $audioBitrate
    )
    Write-Output "Аудио будет перекодировано в $audioCodec"
}

Write-Host "Используется протокол HLS" -ForegroundColor Green

$segmentPath = Join-Path $outputPath.Trim('"') "segment_%03d.ts"
$playlistPath = Join-Path $outputPath.Trim('"') "stream.m3u8"

$ffmpegArgs += @(
    "-f", "hls",
    "-hls_time", $hlsTime,
    "-hls_playlist_type", "vod",
    "-hls_list_size", "0",
    "-master_pl_name", "master.m3u8",
    "-hls_flags", "independent_segments",
    "-hls_segment_type", "mpegts",
    "-hls_segment_filename", $segmentPath,
    $playlistPath
)

Write-Host "`nБудет выполнена команда:"
Write-Host "ffmpeg $($ffmpegArgs -join ' ')`n"

if ($DryRun) {
    Write-Host "DryRun: выполнение ffmpeg пропущено."
    return [pscustomobject]@{
        PSTypeName = "HlsConvertResult"
        Success = $true
        DryRun = $true
        NameMovie = $nameMovie
        SourcePath = $sourcePath
        OutputPath = $outputPath
        S3Storage = $s3Storage
        MediaType = $mediaType
        StoragePlan = $storagePlan
    }
}

$confirm = $AutoConfirm -or (Read-YesNo "Начать конвертацию?" $false)
if ($confirm) {
    if (-not (Test-FileExists $outputPath)) {
        New-Item -ItemType Directory -Path $outputPath.Trim('"') -Force | Out-Null
    }

    try {
        $process = Start-Process -FilePath "ffmpeg" -ArgumentList $ffmpegArgs -NoNewWindow -Wait -PassThru
        if ($process.ExitCode -ne 0) {
            throw "ffmpeg завершился с ошибкой (код $($process.ExitCode))"
        }
    }
    catch {
        Write-Host "Ошибка выполнения ffmpeg: $_" -ForegroundColor Red
        exit 1
    }

    Write-Host "`nКонвертация завершена успешно!"
    return [pscustomobject]@{
        PSTypeName = "HlsConvertResult"
        Success = $true
        DryRun = $false
        NameMovie = $nameMovie
        SourcePath = $sourcePath
        OutputPath = $outputPath
        S3Storage = $s3Storage
        MediaType = $mediaType
        StoragePlan = $storagePlan
    }
}
else {
    Write-Host "Операция отменена пользователем"
}
