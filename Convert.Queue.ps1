#Requires -Version 7
param(
    [string]$FirstVideoPath,
    [string]$OutputPath,
    [string]$NameMovie,
    [string]$S3Storage,
    [string]$MediaType,
    [Nullable[int]]$InternalAudioIndex,
    [string[]]$InputQueue,
    [string]$InputQueueJson,
    [switch]$Debug,
    [switch]$DryRun,
    [switch]$AutoConfirm,
    [switch]$NonInteractive
)

Import-Module "D:\Repositories\Apps\HLS-Converter\Modules\Path-Utilities.psm1"
Import-Module "D:\Repositories\Apps\HLS-Converter\Modules\Upload-Queue.psm1"

$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

$script:InputQueueQueue = $null
$script:InputQueueSource = $InputQueue
if (-not $script:InputQueueSource -and $InputQueueJson) {
    $parsedQueue = $null
    try {
        $parsedQueue = $InputQueueJson | ConvertFrom-Json
    }
    catch {
        throw "InputQueueJson: не удалось разобрать JSON."
    }
    if ($parsedQueue -is [string]) {
        $script:InputQueueSource = @($parsedQueue)
    }
    else {
        $script:InputQueueSource = @($parsedQueue)
    }
}
if ($PSBoundParameters.ContainsKey("InputQueue") -or $InputQueueJson) {
    $script:InputQueueQueue = [System.Collections.Generic.Queue[string]]::new()
    foreach ($item in $script:InputQueueSource) {
        $null = $script:InputQueueQueue.Enqueue([string]$item)
    }
}

if (-not $PSBoundParameters.ContainsKey("AutoConfirm")) {
    $AutoConfirm = $true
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

function Normalize-Name {
    param([string]$Value)

    $text = [System.IO.Path]::GetFileNameWithoutExtension($Value)
    $text = $text.ToLowerInvariant()
    $text = [regex]::Replace($text, "\d", " ")
    $text = [regex]::Replace($text, "[^a-z0-9]+", " ")
    return [regex]::Replace($text, "\s+", " ").Trim()
}

function Read-Input {
    param([string]$Prompt)

    if (-not $script:InputQueueQueue -and $script:InputQueueSource) {
        $script:InputQueueQueue = [System.Collections.Generic.Queue[string]]::new()
        foreach ($item in $script:InputQueueSource) {
            $null = $script:InputQueueQueue.Enqueue([string]$item)
        }
    }

    if ($script:InputQueueQueue -and $script:InputQueueQueue.Count -gt 0) {
        return $script:InputQueueQueue.Dequeue()
    }

    if ($NonInteractive) {
        throw "NonInteractive: отсутствует значение для ввода '$Prompt'"
    }

    return Read-Host $Prompt
}

function Get-Trigrams {
    param([string]$Value)

    $text = [regex]::Replace($Value, "\s+", " ").Trim()
    if ($text.Length -lt 3) {
        return @($text)
    }

    $grams = New-Object System.Collections.Generic.HashSet[string]
    for ($i = 0; $i -le $text.Length - 3; $i++) {
        [void]$grams.Add($text.Substring($i, 3))
    }
    return $grams
}

function Get-Similarity {
    param(
        [string]$Left,
        [string]$Right
    )

    $leftTrigrams = Get-Trigrams $Left
    $rightTrigrams = Get-Trigrams $Right
    if ($leftTrigrams.Count -eq 0 -and $rightTrigrams.Count -eq 0) {
        return 1.0
    }
    if ($leftTrigrams.Count -eq 0 -or $rightTrigrams.Count -eq 0) {
        return 0.0
    }

    $intersection = 0
    foreach ($item in $leftTrigrams) {
        if ($rightTrigrams.Contains($item)) {
            $intersection++
        }
    }
    $union = $leftTrigrams.Count + $rightTrigrams.Count - $intersection
    return [double]$intersection / [double]$union
}

function Get-EpisodeToken {
    param([string]$Value)

    $name = [System.IO.Path]::GetFileNameWithoutExtension($Value)

    $match = [regex]::Match($name, "(?i)S(\d{1,2})E(\d{1,3})")
    if ($match.Success) {
        return @{
            Token = $match.Value
            EpisodeNumber = $match.Groups[2].Value
        }
    }

    $match = [regex]::Match($name, "(?i)\bE(\d{1,3})\b")
    if ($match.Success) {
        return @{
            Token = $match.Value
            EpisodeNumber = $match.Groups[1].Value
        }
    }

    $match = [regex]::Match($name, "(?i)(?:^|[\s._-])(?:ep|episode)?\s*(\d{1,3})(?=\s*(?:\(|$))")
    if ($match.Success) {
        return @{
            Token = $match.Groups[1].Value
            EpisodeNumber = $match.Groups[1].Value
        }
    }

    $matches = [regex]::Matches($name, "(?<![A-Za-z0-9])(\d{1,3})(?!\d)")
    if ($matches.Count -gt 0) {
        $last = $matches[$matches.Count - 1]
        return @{
            Token = $last.Value
            EpisodeNumber = $last.Value
        }
    }

    return $null
}

function Get-EpisodeRegex {
    param([string]$EpisodeNumber)

    if ([string]::IsNullOrWhiteSpace($EpisodeNumber)) {
        return $null
    }
    $escaped = [regex]::Escape($EpisodeNumber)
    return "(?i)(?<![A-Za-z0-9])(?:S\d{1,2}E|E)?0*$escaped(?!\d)"
}

function Try-ParseEpisodeNumber {
    param([string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return $null
    }

    $number = 0
    if ([int]::TryParse($Value, [ref]$number)) {
        return $number
    }

    return $null
}

function Select-BestMatch {
    param(
        [array]$Candidates,
        [string]$TargetName,
        [string]$EpisodeNumber
    )

    if (-not $Candidates -or $Candidates.Count -eq 0) {
        return $null
    }

    $episodeRegex = Get-EpisodeRegex $EpisodeNumber
    $filtered = if ($episodeRegex) {
        $Candidates | Where-Object { $_.Name -match $episodeRegex }
    }
    else {
        @()
    }

    $pool = if ($filtered.Count -gt 0) { $filtered } else { $Candidates }
    $best = $null
    $bestScore = -1.0

    foreach ($candidate in $pool) {
        $score = Get-Similarity (Normalize-Name $candidate.Name) $TargetName
        if ($score -gt $bestScore) {
            $best = $candidate
            $bestScore = $score
        }
    }

    return $best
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

function New-AudioSelectionProfile {
    param([object]$AudioStream)

    if (-not $AudioStream) {
        return $null
    }

    return [pscustomobject]@{
        Index = [int]$AudioStream.index
        Language = [string]($AudioStream.tags.language ?? "")
        Title = [string]($AudioStream.tags.title ?? "")
        ChannelLayout = [string]($AudioStream.channel_layout ?? "")
        CodecName = [string]($AudioStream.codec_name ?? "")
    }
}

function Format-AudioSelectionProfile {
    param([object]$Profile)

    if (-not $Profile) {
        return "unknown"
    }

    $parts = @(
        "index=$($Profile.Index)"
        "language=$($Profile.Language)"
        "title=$($Profile.Title)"
        "layout=$($Profile.ChannelLayout)"
        "codec=$($Profile.CodecName)"
    )
    return ($parts -join ", ")
}

function Resolve-InternalAudioSelection {
    param(
        [array]$AudioStreams,
        [string]$SelectionMode,
        [object]$ReferenceProfile,
        [string]$VideoPath
    )

    if (-not $AudioStreams) {
        throw "Во внутреннем аудио режиме аудиодорожки не найдены: $VideoPath"
    }

    if ($SelectionMode -eq "internal-auto") {
        $selectedStream = Get-FirstPreferredAudioStream $AudioStreams
        if (-not $selectedStream) {
            throw "Не удалось автоматически выбрать внутреннюю аудиодорожку: $VideoPath"
        }

        return [pscustomobject]@{
            Stream = $selectedStream
            MatchType = "auto"
        }
    }

    if (-not $ReferenceProfile) {
        throw "Не задан профиль выбранной внутренней аудиодорожки для: $VideoPath"
    }

    $selectedStream = $AudioStreams | Where-Object { [int]$_.index -eq [int]$ReferenceProfile.Index } | Select-Object -First 1
    if ($selectedStream) {
        return [pscustomobject]@{
            Stream = $selectedStream
            MatchType = "same-index"
        }
    }

    $language = [string]$ReferenceProfile.Language
    $title = [string]$ReferenceProfile.Title
    $layout = [string]$ReferenceProfile.ChannelLayout
    $codec = [string]$ReferenceProfile.CodecName

    if (-not [string]::IsNullOrWhiteSpace($language) -and -not [string]::IsNullOrWhiteSpace($title)) {
        $selectedStream = $AudioStreams | Where-Object {
            $_.tags.language -eq $language -and $_.tags.title -eq $title
        } | Select-Object -First 1
        if ($selectedStream) {
            return [pscustomobject]@{
                Stream = $selectedStream
                MatchType = "language+title"
            }
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($language)) {
        $selectedStream = $AudioStreams | Where-Object {
            $_.tags.language -eq $language -and
            $_.channel_layout -eq $layout -and
            $_.codec_name -eq $codec
        } | Select-Object -First 1
        if ($selectedStream) {
            return [pscustomobject]@{
                Stream = $selectedStream
                MatchType = "language+layout+codec"
            }
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($language)) {
        $selectedStream = $AudioStreams | Where-Object { $_.tags.language -eq $language } | Select-Object -First 1
        if ($selectedStream) {
            return [pscustomobject]@{
                Stream = $selectedStream
                MatchType = "language"
            }
        }
    }

    throw "Не удалось подобрать внутреннюю аудиодорожку для '$VideoPath'. Ожидался профиль: $(Format-AudioSelectionProfile $ReferenceProfile)"
}

function Build-OutputPath {
    param(
        [string]$BasePath,
        [string]$BaseToken,
        [string]$CurrentToken,
        [string]$CurrentEpisodeNumber
    )

    if ($BaseToken -and $CurrentToken -and $BaseToken -ieq $CurrentToken) {
        return $BasePath
    }

    if ($BaseToken -and $CurrentToken) {
        $regex = [regex]::Escape($BaseToken)
        $replaced = [regex]::Replace($BasePath, $regex, $CurrentToken, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        if ($replaced -ne $BasePath) {
            return $replaced
        }
    }

    $leaf = Split-Path -Path $BasePath -Leaf
    $parent = Split-Path -Path $BasePath -Parent
    $leafMatch = [regex]::Match($leaf, "^(?<prefix>[A-Za-z]*)(?<num>\d+)$")
    if ($leafMatch.Success) {
        $episodeValue = Try-ParseEpisodeNumber $CurrentEpisodeNumber
        if ($null -eq $episodeValue -and $CurrentToken) {
            $episodeValue = Try-ParseEpisodeNumber $CurrentToken
        }
        if ($null -ne $episodeValue) {
            $width = $leafMatch.Groups["num"].Value.Length
            $formatted = $episodeValue.ToString("D$width")
            $newLeaf = "$($leafMatch.Groups["prefix"].Value)$formatted"
            return Join-Path $parent $newLeaf
        }
    }
    if (-not $CurrentToken) {
        return $BasePath
    }
    $newLeaf = "$leaf-$CurrentToken"
    return Join-Path $parent $newLeaf
}

function Write-UploadResultStatus {
    param([psobject]$Result)

    if (-not $Result) {
        return
    }

    if ($Result.Success) {
        $exitCodeText = if ($null -ne $Result.ExitCode) { ", ExitCode=$($Result.ExitCode)" } else { "" }
        Write-Host "Фоновая загрузка завершена: $($Result.Episode) [$($Result.Backend)] -> $($Result.TargetPath)$exitCodeText" -ForegroundColor Green
    }
    else {
        Write-Warning "Фоновая загрузка завершилась ошибкой для '$($Result.Episode)' [$($Result.Backend)] -> $($Result.TargetPath): $($Result.ErrorMessage)"
    }
}

$firstVideoPath = if ($FirstVideoPath) { $FirstVideoPath } else { Read-Input "Укажите путь до первого видеофайла в очереди" }
$firstVideoPath = $firstVideoPath.Trim('"')
if (-not (Test-Path -LiteralPath $firstVideoPath)) {
    throw "Файл не найден: $firstVideoPath"
}

$videoFolder = Split-Path -Path $firstVideoPath -Parent
$firstVideoNameNorm = Normalize-Name $firstVideoPath
$firstToken = Get-EpisodeToken $firstVideoPath
$firstEpisodeNumber = $null
if ($firstToken) {
    $firstEpisodeNumber = Try-ParseEpisodeNumber $firstToken.EpisodeNumber
}

$videoExtensions = @(".mkv", ".mp4", ".avi", ".mov", ".ts", ".m4v")
$allVideos = Get-ChildItem -LiteralPath $videoFolder -File | Where-Object { $videoExtensions -contains $_.Extension.ToLowerInvariant() }
$candidates = foreach ($file in $allVideos) {
    $score = Get-Similarity (Normalize-Name $file.Name) $firstVideoNameNorm
    [pscustomobject]@{
        File = $file
        Score = $score
        Token = (Get-EpisodeToken $file.Name)
    }
}

$queue = $candidates | Where-Object { $_.Score -ge 0.35 }
if (-not $queue) {
    $queue = $candidates
}

if ($null -ne $firstEpisodeNumber) {
    $queue = $queue | Where-Object {
        $episodeValue = Try-ParseEpisodeNumber $_.Token.EpisodeNumber
        if ($null -eq $episodeValue) {
            return $true
        }
        return $episodeValue -ge $firstEpisodeNumber
    }
}

$queue = $queue | Sort-Object `
    @{ Expression = { Try-ParseEpisodeNumber $_.Token.EpisodeNumber }; Ascending = $true }, `
    @{ Expression = { $_.File.Name }; Ascending = $true }

Write-Host "Найдено файлов в очереди: $($queue.Count)" -ForegroundColor Green
foreach ($item in $queue) {
    Write-Output $item.File.FullName
}

$proceed = Read-YesNo "Продолжить обработку этой очереди?" $true
if (-not $proceed) {
    Write-Host "Операция отменена пользователем"
    exit 0
}

$nameMovie = if ($NameMovie) { $NameMovie } else { Read-Input "Укажите название медиа без пробелов и в нижнем регистре" }
$outputPathBase = if ($OutputPath) { $OutputPath } else { Read-Input "Укажите URL-адрес вывода итогового файла для первой серии" }
$outputPathBase = $outputPathBase.Trim('"')
$s3Storage = Resolve-Choice $S3Storage "1.Spaceyard или 2.Yandex (По умолчанию 1)" "1"
$mediaType = Resolve-MediaType $MediaType "Тип медиа: 1 - сериал, 2 - кино, 3 - музыка (По умолчанию 1)" "series"

$increaseVol = Read-YesNo "Увеличить громкость аудио на 3dB? (Требуется перекодировка аудио)" $false

$mediaInfo = ffprobe -v error -show_streams -show_format -of json -i (Convert-PathForFFmpegExec $firstVideoPath) | ConvertFrom-Json
$audioStreams = $mediaInfo.streams | Where-Object { $_.codec_type -eq "audio" }
$subtitleStreams = $mediaInfo.streams | Where-Object { $_.codec_type -eq "subtitle" }

$useHardsub = Read-YesNo "Нужно прожечь субтитры (hardsub)?" $false
$subtitleSource = $null
$internalSubtitlesIndex = $null
$externalSubtitlesBase = $null

if ($useHardsub) {
    if ($subtitleStreams) {
        $subtitleChoice = Read-Choice "Источник субтитров: 1 - внешние, 2 - внутренние. По умолчанию [1]:" "1"
        if ($subtitleChoice -eq "2") {
            $subtitleSource = "internal"
            Write-Host "Доступные внутренние субтитры:" -ForegroundColor Green
            foreach ($sub in $subtitleStreams) {
                $lang = if ($sub.tags.language) { $sub.tags.language } else { "unknown" }
                Write-Output "Индекс $($sub.index): $lang, $($sub.codec_name)"
            }
            $internalSubtitlesIndex = Read-Input "Введите индекс субтитров"
            $internalSubtitlesIndex = [int]$internalSubtitlesIndex
        }
        else {
            $subtitleSource = "external"
        }
    }
    else {
        $subtitleSource = "external"
    }

    if ($subtitleSource -eq "external") {
        $externalSubtitlesBase = Read-Input "Укажите путь до файла субтитров для первой серии"
        $externalSubtitlesBase = $externalSubtitlesBase.Trim('"')
        if (-not (Test-Path -LiteralPath $externalSubtitlesBase)) {
            throw "Файл субтитров не найден: $externalSubtitlesBase"
        }
    }
}

$reEncode = $false
if ($useHardsub) {
    $reEncode = $true
}
else {
    $reEncode = Read-YesNo "Перезаписать видео для сжатия?" $false
}

$useExternalAudio = $false
$externalAudioBase = $null
$resolvedInternalAudioIndex = $null
$audioSelectionMode = $null
$selectedInternalAudioProfile = $null

if ($audioStreams) {
    if ($null -ne $InternalAudioIndex) {
        $useExternalAudio = $false
        $resolvedInternalAudioIndex = [int]$InternalAudioIndex
        $audioSelectionMode = "internal-manual"
        $selectedInternalAudio = $audioStreams | Where-Object { [int]$_.index -eq $resolvedInternalAudioIndex } | Select-Object -First 1
        if (-not $selectedInternalAudio) {
            throw "Аудиодорожка с индексом $resolvedInternalAudioIndex не найдена в первом файле очереди."
        }
        $selectedInternalAudioProfile = New-AudioSelectionProfile $selectedInternalAudio
    }
    else {
        $audioChoice = Read-Choice "Аудио: 1 - внешняя дорожка, 2 - внутренняя. По умолчанию [2]:" "2"
        if ($audioChoice -eq "1") {
            $useExternalAudio = $true
            $externalAudioBase = Read-Input "Укажите путь до внешнего аудио для первой серии"
            $externalAudioBase = $externalAudioBase.Trim('"')
            if (-not (Test-Path -LiteralPath $externalAudioBase)) {
                throw "Внешняя аудиодорожка не найдена: $externalAudioBase"
            }
        }
        else {
            Write-Host "Доступные внутренние аудиодорожки:" -ForegroundColor Green
            foreach ($stream in $audioStreams) {
                $lang = if ($stream.tags.language) { $stream.tags.language } else { "unknown" }
                $layout = if ($stream.channel_layout) { $stream.channel_layout } else { "unknown" }
                $title = if ($stream.tags.title) { $stream.tags.title } else { "без названия" }
                Write-Output "Индекс $($stream.index): $lang, $layout, $($stream.codec_name), $title"
            }
            $internalAudioIndexInput = Read-Input "Введите индекс аудиодорожки"
            if ([string]::IsNullOrWhiteSpace($internalAudioIndexInput)) {
                $audioSelectionMode = "internal-auto"
                $selectedInternalAudio = Get-FirstPreferredAudioStream $audioStreams
                if (-not $selectedInternalAudio) {
                    throw "Не удалось автоматически выбрать внутреннюю аудиодорожку в первом файле очереди."
                }
                $resolvedInternalAudioIndex = [int]$selectedInternalAudio.index
            }
            else {
                $resolvedInternalAudioIndex = [int]$internalAudioIndexInput
                $audioSelectionMode = "internal-manual"
                $selectedInternalAudio = $audioStreams | Where-Object { [int]$_.index -eq $resolvedInternalAudioIndex } | Select-Object -First 1
                if (-not $selectedInternalAudio) {
                    throw "Аудиодорожка с индексом $resolvedInternalAudioIndex не найдена в первом файле очереди."
                }
            }

            if ($selectedInternalAudio) {
                $selectedInternalAudioProfile = New-AudioSelectionProfile $selectedInternalAudio
            }
        }
    }
}
else {
    $useExternalAudio = Read-YesNo "В файле нет аудиодорожек. Использовать внешнюю?" $false
    if ($useExternalAudio) {
        $externalAudioBase = Read-Input "Укажите путь до внешнего аудио для первой серии"
        $externalAudioBase = $externalAudioBase.Trim('"')
        if (-not (Test-Path -LiteralPath $externalAudioBase)) {
            throw "Внешняя аудиодорожка не найдена: $externalAudioBase"
        }
    }
}

$externalSubtitlesCandidates = @()
if ($externalSubtitlesBase) {
    $subsFolder = Split-Path -Path $externalSubtitlesBase -Parent
    $subsExtensions = @(".ass", ".ssa", ".srt", ".vtt")
    $externalSubtitlesCandidates = Get-ChildItem -LiteralPath $subsFolder -File | Where-Object { $subsExtensions -contains $_.Extension.ToLowerInvariant() }
}

$externalAudioCandidates = @()
if ($externalAudioBase) {
    $audioFolder = Split-Path -Path $externalAudioBase -Parent
    $audioExtensions = @(".mka", ".m4a", ".mp4", ".aac", ".ac3", ".mp3", ".flac", ".wav")
    $externalAudioCandidates = Get-ChildItem -LiteralPath $audioFolder -File | Where-Object { $audioExtensions -contains $_.Extension.ToLowerInvariant() }
}

$outputBaseToken = $null
if ($firstToken) {
    $outputBaseToken = $firstToken.Token
}

$uploadJobs = [System.Collections.Generic.List[object]]::new()
$uploadResults = [System.Collections.Generic.List[object]]::new()
$conversionFailure = $null

try {
    foreach ($item in $queue) {
        $videoFile = $item.File
        $token = $item.Token
        $episodeNumber = if ($token) { $token.EpisodeNumber } else { $null }
        $episodeToken = if ($token) { $token.Token } else { $null }

        $episodeOutputPath = Build-OutputPath $outputPathBase $outputBaseToken $episodeToken $episodeNumber
        $videoNameNorm = Normalize-Name $videoFile.Name

        $episodeAudioPath = $null
        if ($useExternalAudio -and $externalAudioCandidates.Count -gt 0) {
            $bestAudio = Select-BestMatch $externalAudioCandidates $videoNameNorm $episodeNumber
            if ($bestAudio) {
                $episodeAudioPath = $bestAudio.FullName
            }
        }
        if ($useExternalAudio -and -not $episodeAudioPath) {
            throw "Не удалось подобрать внешнюю аудиодорожку для $($videoFile.Name)"
        }

        $episodeInternalAudioIndex = $null
        if (-not $useExternalAudio -and $audioSelectionMode) {
            $episodeMediaInfo = ffprobe -v error -show_streams -show_format -of json -i (Convert-PathForFFmpegExec $videoFile.FullName) | ConvertFrom-Json
            $episodeAudioStreams = $episodeMediaInfo.streams | Where-Object { $_.codec_type -eq "audio" }
            $resolvedAudio = Resolve-InternalAudioSelection -AudioStreams $episodeAudioStreams -SelectionMode $audioSelectionMode -ReferenceProfile $selectedInternalAudioProfile -VideoPath $videoFile.FullName
            $episodeInternalAudioIndex = [int]$resolvedAudio.Stream.index

            if ($resolvedAudio.MatchType -ne "same-index" -and $resolvedAudio.MatchType -ne "auto") {
                Write-Warning "Внутренняя аудиодорожка для '$($videoFile.Name)' подобрана через fallback '$($resolvedAudio.MatchType)': $(Format-AudioSelectionProfile (New-AudioSelectionProfile $resolvedAudio.Stream))"
            }
        }

        $episodeSubPath = $null
        if ($useHardsub -and $subtitleSource -eq "external" -and $externalSubtitlesCandidates.Count -gt 0) {
            $bestSub = Select-BestMatch $externalSubtitlesCandidates $videoNameNorm $episodeNumber
            if ($bestSub) {
                $episodeSubPath = $bestSub.FullName
            }
        }
        if ($useHardsub -and $subtitleSource -eq "external" -and -not $episodeSubPath) {
            throw "Не удалось подобрать внешние субтитры для $($videoFile.Name)"
        }

        Write-Host "`nЗапуск обработки:" -ForegroundColor Green
        Write-Host "Видео: $($videoFile.FullName)"
        if ($episodeAudioPath) {
            Write-Host "Аудио: $episodeAudioPath"
        }
        if ($episodeSubPath) {
            Write-Host "Субтитры: $episodeSubPath"
        }
        Write-Host "Выход: $episodeOutputPath"

        $invokeParams = @{
            NameMovie = $nameMovie
            SourcePath = $videoFile.FullName
            OutputPath = $episodeOutputPath
            S3Storage = $s3Storage
            MediaType = $mediaType
            ReEncode = $reEncode
            IncreaseVol = $increaseVol
            UseExternalAudio = $useExternalAudio
            InternalAudioIndex = $episodeInternalAudioIndex
            UseHardsub = $useHardsub
            InternalSubtitlesIndex = $internalSubtitlesIndex
            AutoConfirm = $AutoConfirm
            NonInteractive = $NonInteractive
            Debug = $Debug
            DryRun = $DryRun
        }

        if ($useExternalAudio) {
            $invokeParams.ExternalAudioPath = [string]$episodeAudioPath
        }

        if ($useHardsub -and $subtitleSource) {
            $invokeParams.SubtitleSource = $subtitleSource
        }

        if ($useHardsub -and $subtitleSource -eq "external" -and $episodeSubPath) {
            $invokeParams.ExternalSubtitlesPath = $episodeSubPath
        }

        $conversionOutput = & "$PSScriptRoot\Convert.HardSub.ps1" @invokeParams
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
            throw "Конвертация не вернула успешный результат для '$($videoFile.Name)'."
        }

        foreach ($completedResult in (Collect-CompletedUploadJobs -UploadJobs $uploadJobs -UploadResults $uploadResults)) {
            Write-UploadResultStatus -Result $completedResult
        }

        foreach ($completedResult in (Wait-ForUploadSlot -UploadJobs $uploadJobs -UploadResults $uploadResults -MaxParallelUploads 1)) {
            Write-UploadResultStatus -Result $completedResult
        }

        Write-Host "Постановка фоновой S3-загрузки для '$($videoFile.Name)'. Текущий размер очереди: $($uploadJobs.Count)" -ForegroundColor Yellow
        $jobInfo = Start-UploadJob -ConversionResult $conversionResult -EpisodeLabel $videoFile.Name -DryRun:$DryRun -EnableDebugLogging:$Debug
        if (-not $jobInfo -or -not $jobInfo.Job) {
            $resultType = if ($conversionResult) { $conversionResult.GetType().FullName } else { "null" }
            throw "Не удалось поставить upload job для '$($videoFile.Name)'. Тип результата конвертации: $resultType"
        }

        [void]$uploadJobs.Add($jobInfo)
        Write-Host "S3 job создана: Id=$($jobInfo.Job.Id), State=$($jobInfo.Job.State), backend=$($jobInfo.Backend), target=$($jobInfo.TargetPath), размер очереди=$($uploadJobs.Count)" -ForegroundColor Green
        if ($uploadJobs.Count -lt 1) {
            throw "Upload job не была поставлена в очередь для '$($videoFile.Name)'."
        }

        Write-Host "Конвертация '$($videoFile.Name)' завершена, S3-загрузка запущена в фоне." -ForegroundColor Green
    }
}
catch {
    $conversionFailure = $_
}

while ($uploadJobs.Count -gt 0) {
    foreach ($completedResult in (Collect-CompletedUploadJobs -UploadJobs $uploadJobs -UploadResults $uploadResults)) {
        Write-UploadResultStatus -Result $completedResult
    }

    if ($uploadJobs.Count -gt 0) {
        $activeJob = $uploadJobs | Where-Object { $_.Job.State -in @("NotStarted", "Running") } | Select-Object -First 1
        if ($activeJob) {
            Wait-Job -Job $activeJob.Job | Out-Null
        }
    }
}

$failedUploads = @($uploadResults | Where-Object { -not $_.Success })
if ($conversionFailure) {
    throw $conversionFailure
}

if ($failedUploads.Count -gt 0) {
    Write-Host "`nОшибки фоновой загрузки:" -ForegroundColor Red
    foreach ($failedUpload in $failedUploads) {
        Write-Host "- $($failedUpload.Episode): $($failedUpload.ErrorMessage)" -ForegroundColor Red
    }
    exit 1
}

Write-Host "`nОчередь и все фоновые S3-загрузки завершены успешно!" -ForegroundColor Green
