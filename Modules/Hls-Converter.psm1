#Requires -Version 7

Import-Module (Join-Path $PSScriptRoot 'Path-Utilities.psm1')
Import-Module (Join-Path $PSScriptRoot 'Media-Storage.psm1')
Import-Module (Join-Path $PSScriptRoot 'Upload-Queue.psm1')

function Set-HlsConsoleEncoding {
    [CmdletBinding()]
    param()

    $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
    [Console]::OutputEncoding = $utf8NoBom
    $OutputEncoding = $utf8NoBom
}

function New-HlsPromptState {
    [CmdletBinding()]
    param(
        [string[]]$InputQueue,
        [string]$InputQueueJson
    )

    $inputQueueSource = $InputQueue
    if (-not $inputQueueSource -and $InputQueueJson) {
        try {
            $parsedQueue = $InputQueueJson | ConvertFrom-Json -ErrorAction Stop
        }
        catch {
            throw "InputQueueJson: failed to parse JSON."
        }

        if ($parsedQueue -is [string]) {
            $inputQueueSource = @($parsedQueue)
        }
        else {
            $inputQueueSource = @($parsedQueue)
        }
    }

    $queue = $null
    if ($inputQueueSource) {
        $queue = [System.Collections.Generic.Queue[string]]::new()
        foreach ($item in $inputQueueSource) {
            $null = $queue.Enqueue([string]$item)
        }
    }

    return @{
        Queue = $queue
        Source = $inputQueueSource
    }
}

function Read-HlsInput {
    [CmdletBinding()]
    param(
        [hashtable]$PromptState,
        [string]$Prompt,
        [switch]$NonInteractive
    )

    $value = if ($PromptState.Queue -and $PromptState.Queue.Count -gt 0) {
        $PromptState.Queue.Dequeue()
    }
    elseif ($NonInteractive) {
        throw "NonInteractive: missing value for input '$Prompt'."
    }
    else {
        Read-Host $Prompt
    }

    if ($null -eq $value) {
        return $value
    }

    # Pasted paths routinely carry surrounding quotes and stray spaces; a leading
    # space turns "D:\..." into the non-existent drive " D".
    return ([string]$value).Trim().Trim('"').Trim()
}

function Read-HlsYesNo {
    [CmdletBinding()]
    param(
        [hashtable]$PromptState,
        [string]$Prompt,
        [bool]$Default = $false,
        [switch]$NonInteractive
    )

    $suffix = if ($Default) { 'Y/n' } else { 'y/N' }
    $value = Read-HlsInput -PromptState $PromptState -Prompt "$Prompt ($suffix)" -NonInteractive:$NonInteractive
    if ([string]::IsNullOrWhiteSpace($value)) {
        return $Default
    }

    return $value.Trim().ToLowerInvariant() -eq 'y'
}

function Read-HlsChoice {
    [CmdletBinding()]
    param(
        [hashtable]$PromptState,
        [string]$Prompt,
        [string]$Default,
        [switch]$NonInteractive
    )

    $value = Read-HlsInput -PromptState $PromptState -Prompt $Prompt -NonInteractive:$NonInteractive
    if ([string]::IsNullOrWhiteSpace($value)) {
        return $Default
    }

    return $value.Trim().ToLowerInvariant()
}

function Resolve-HlsBoolean {
    [CmdletBinding()]
    param(
        [Nullable[bool]]$Value,
        [hashtable]$PromptState,
        [string]$Prompt,
        [bool]$Default,
        [switch]$NonInteractive
    )

    if ($null -ne $Value) {
        return [bool]$Value
    }

    return Read-HlsYesNo -PromptState $PromptState -Prompt $Prompt -Default $Default -NonInteractive:$NonInteractive
}

function Resolve-HlsChoice {
    [CmdletBinding()]
    param(
        [string]$Value,
        [hashtable]$PromptState,
        [string]$Prompt,
        [string]$Default,
        [switch]$NonInteractive
    )

    if (-not [string]::IsNullOrWhiteSpace($Value)) {
        return $Value.Trim().ToLowerInvariant()
    }

    return Read-HlsChoice -PromptState $PromptState -Prompt $Prompt -Default $Default -NonInteractive:$NonInteractive
}

function Resolve-HlsFfprobeExecutablePath {
    [CmdletBinding()]
    param()

    $ffprobeCommand = Get-Command -Name 'ffprobe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($ffprobeCommand) {
        return $ffprobeCommand.Source
    }

    throw 'ffprobe is required but was not found in PATH. Install ffmpeg/ffprobe or update PATH before running HLS conversion.'
}

function Get-HlsMediaInfo {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$SourcePath
    )

    $ffprobePath = Resolve-HlsFfprobeExecutablePath
    $ffprobeArgs = @('-v', 'error', '-show_streams', '-show_format', '-of', 'json', '-i', (Convert-PathForFFmpegExec $SourcePath))
    $ffprobeJson = & $ffprobePath @ffprobeArgs

    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace(($ffprobeJson -join ''))) {
        throw "ffprobe could not read file: $SourcePath"
    }

    return $ffprobeJson | ConvertFrom-Json
}

function Resolve-HlsMediaType {
    [CmdletBinding()]
    param(
        [string]$Value,
        [hashtable]$PromptState,
        [string]$Prompt,
        [string]$Default = 'series',
        [switch]$NonInteractive
    )

    if (-not [string]::IsNullOrWhiteSpace($Value)) {
        $normalized = $Value.Trim().ToLowerInvariant()
        if ($normalized -in @('series', 'movie', 'music')) {
            return $normalized
        }
    }

    $choice = Read-HlsChoice -PromptState $PromptState -Prompt $Prompt -Default $Default -NonInteractive:$NonInteractive
    if ($choice -eq '1') { return 'series' }
    if ($choice -eq '2') { return 'movie' }
    if ($choice -eq '3') { return 'music' }
    return $Default
}

function Format-FfmpegArgumentPath {
    [CmdletBinding()]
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

function ConvertTo-NormalizedName {
    [CmdletBinding()]
    param([string]$Value)

    $text = [System.IO.Path]::GetFileNameWithoutExtension($Value)
    $text = $text.ToLowerInvariant()
    $text = [regex]::Replace($text, '\d', ' ')
    $text = [regex]::Replace($text, '[^a-z0-9]+', ' ')
    return [regex]::Replace($text, '\s+', ' ').Trim()
}

function Get-Trigram {
    [CmdletBinding()]
    param([string]$Value)

    $text = [regex]::Replace($Value, '\s+', ' ').Trim()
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
    [CmdletBinding()]
    param(
        [string]$Left,
        [string]$Right
    )

    $leftTrigrams = Get-Trigram $Left
    $rightTrigrams = Get-Trigram $Right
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
    [CmdletBinding()]
    param([string]$Value)

    $name = [System.IO.Path]::GetFileNameWithoutExtension($Value)
    # Release tags in brackets ([BDRip], [1xDUB, 2xMVO], (2024)) carry numbers that are not
    # episode numbers, so scan without them first and only fall back to the raw name.
    $stripped = [regex]::Replace($name, '\[[^\]]*\]|\([^)]*\)', ' ')
    foreach ($candidate in @($stripped, $name)) {
        $token = Find-EpisodeTokenInName $candidate
        if ($token) { return $token }
    }

    return $null
}

function Find-EpisodeTokenInName {
    [CmdletBinding()]
    param([string]$Name)

    $name = $Name

    $match = [regex]::Match($name, '(?i)S(\d{1,2})E(\d{1,3})')
    if ($match.Success) {
        return @{
            Token = $match.Value
            EpisodeNumber = $match.Groups[2].Value
        }
    }

    $match = [regex]::Match($name, '(?i)\bEP?(\d{1,3})\b')
    if ($match.Success) {
        return @{
            Token = $match.Value
            EpisodeNumber = $match.Groups[1].Value
        }
    }

    $match = [regex]::Match($name, '(?i)(?:^|[\s._-])(?:ep|episode)?\s*(\d{1,3})(?=\s*(?:\(|$))')
    if ($match.Success) {
        return @{
            Token = $match.Groups[1].Value
            EpisodeNumber = $match.Groups[1].Value
        }
    }

    $episodeMatches = [regex]::Matches($name, '(?<![A-Za-z0-9])(\d{1,3})(?!\d)')
    if ($episodeMatches.Count -gt 0) {
        $last = $episodeMatches[$episodeMatches.Count - 1]
        return @{
            Token = $last.Value
            EpisodeNumber = $last.Value
        }
    }

    return $null
}

function Get-EpisodeRegex {
    [CmdletBinding()]
    param([string]$EpisodeNumber)

    if ([string]::IsNullOrWhiteSpace($EpisodeNumber)) {
        return $null
    }

    $escaped = [regex]::Escape($EpisodeNumber)
    return "(?i)(?<![A-Za-z0-9])(?:S\d{1,2}E|E)?0*$escaped(?!\d)"
}

function ConvertTo-EpisodeNumber {
    [CmdletBinding()]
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
    [CmdletBinding()]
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
        $score = Get-Similarity (ConvertTo-NormalizedName $candidate.Name) $TargetName
        if ($score -gt $bestScore) {
            $best = $candidate
            $bestScore = $score
        }
    }

    return $best
}

function Get-FirstPreferredAudioStream {
    [CmdletBinding()]
    param([array]$AudioStreams)

    if (-not $AudioStreams) {
        return $null
    }

    $primaryAudio = $AudioStreams | Where-Object { $_.channel_layout -eq '5.1(side)' } | Select-Object -First 1
    if (-not $primaryAudio) {
        $primaryAudio = $AudioStreams | Where-Object { $_.channel_layout -eq 'stereo' } | Select-Object -First 1
    }
    if (-not $primaryAudio) {
        $primaryAudio = $AudioStreams | Select-Object -First 1
    }

    return $primaryAudio
}

function Select-ExternalAudioIndex {
    [CmdletBinding()]
    param(
        [string]$ExternalAudioPath,
        [hashtable]$PromptState,
        [switch]$NonInteractive
    )

    if ($NonInteractive -or [string]::IsNullOrWhiteSpace($ExternalAudioPath)) {
        return $null
    }

    $audioStreams = @((Get-HlsMediaInfo -SourcePath $ExternalAudioPath).streams | Where-Object { $_.codec_type -eq 'audio' })
    # A single track leaves nothing to choose; $null keeps the caller on auto-selection.
    if ($audioStreams.Count -le 1) {
        return $null
    }

    Write-Host "Audio tracks in the external file (ffmpeg stream index):" -ForegroundColor Green
    foreach ($stream in $audioStreams) {
        $lang = if ($stream.tags.language) { $stream.tags.language } else { 'unknown' }
        $layout = if ($stream.channel_layout) { $stream.channel_layout } else { 'unknown' }
        $title = if ($stream.tags.title) { $stream.tags.title } else { 'untitled' }
        Write-Host "Index $($stream.index): $lang, $layout, $($stream.codec_name), $title"
    }

    $value = Read-HlsInput -PromptState $PromptState -Prompt 'Enter external audio index (Enter = auto)' -NonInteractive:$NonInteractive
    if ([string]::IsNullOrWhiteSpace($value)) {
        return $null
    }

    return [int]$value
}

function New-AudioSelectionProfile {
    [CmdletBinding()]
    param([object]$AudioStream)

    if (-not $AudioStream) {
        return $null
    }

    return [pscustomobject]@{
        Index = [int]$AudioStream.index
        Language = [string]($AudioStream.tags.language ?? '')
        Title = [string]($AudioStream.tags.title ?? '')
        ChannelLayout = [string]($AudioStream.channel_layout ?? '')
        CodecName = [string]($AudioStream.codec_name ?? '')
    }
}

function Format-AudioSelectionProfile {
    [CmdletBinding()]
    param([object]$AudioSelectionProfile)

    if (-not $AudioSelectionProfile) {
        return 'unknown'
    }

    $parts = @(
        "index=$($AudioSelectionProfile.Index)"
        "language=$($AudioSelectionProfile.Language)"
        "title=$($AudioSelectionProfile.Title)"
        "layout=$($AudioSelectionProfile.ChannelLayout)"
        "codec=$($AudioSelectionProfile.CodecName)"
    )

    return ($parts -join ', ')
}

function Resolve-AudioStreamSelection {
    [CmdletBinding()]
    param(
        [array]$AudioStreams,
        [string]$SelectionMode,
        [object]$ReferenceProfile,
        [string]$VideoPath
    )

    if (-not $AudioStreams) {
        throw "No audio tracks were found for: $VideoPath"
    }

    if ($SelectionMode -eq 'internal-auto') {
        $selectedStream = Get-FirstPreferredAudioStream $AudioStreams
        if (-not $selectedStream) {
            throw "Unable to automatically select an audio track for: $VideoPath"
        }

        return [pscustomobject]@{
            Stream = $selectedStream
            MatchType = 'auto'
        }
    }

    if (-not $ReferenceProfile) {
        throw "Missing reference audio profile for: $VideoPath"
    }

    $selectedStream = $AudioStreams | Where-Object { [int]$_.index -eq [int]$ReferenceProfile.Index } | Select-Object -First 1
    if ($selectedStream) {
        return [pscustomobject]@{
            Stream = $selectedStream
            MatchType = 'same-index'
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
                MatchType = 'language+title'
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
                MatchType = 'language+layout+codec'
            }
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($language)) {
        $selectedStream = $AudioStreams | Where-Object { $_.tags.language -eq $language } | Select-Object -First 1
        if ($selectedStream) {
            return [pscustomobject]@{
                Stream = $selectedStream
                MatchType = 'language'
            }
        }
    }

    throw "Unable to match an audio track for '$VideoPath'. Expected profile: $(Format-AudioSelectionProfile $ReferenceProfile)"
}

function Get-AudioChannelCount {
    [CmdletBinding()]
    param([object]$AudioStream)

    if (-not $AudioStream) {
        return $null
    }

    $channelCount = 0
    if ($AudioStream.channels -and [int]::TryParse([string]$AudioStream.channels, [ref]$channelCount) -and $channelCount -gt 0) {
        return $channelCount
    }

    return $null
}

function Get-AudioBitrateValue {
    [CmdletBinding()]
    param([object]$AudioStream)

    if (-not $AudioStream -or -not $AudioStream.bit_rate) {
        return 0
    }

    $bitrate = 0
    if ([int]::TryParse([string]$AudioStream.bit_rate, [ref]$bitrate) -and $bitrate -gt 0) {
        return $bitrate
    }

    return 0
}

function Get-DefaultAacBitrate {
    [CmdletBinding()]
    param([object]$AudioStream)

    $channelCount = Get-AudioChannelCount -AudioStream $AudioStream
    if ($channelCount -ge 6) {
        return '384k'
    }

    return '192k'
}

function ConvertTo-KilobitRateString {
    [CmdletBinding()]
    param([int]$Bitrate)

    if ($Bitrate -le 0) {
        return $null
    }

    return "$([int][math]::Round($Bitrate / 1000))k"
}

function Resolve-SelectedAudioSource {
    [CmdletBinding()]
    param(
        [array]$AudioStreams,
        [object]$PrimaryAudio,
        [bool]$UseExternalAudio,
        [string]$ExternalAudioPath,
        [Nullable[int]]$ExternalAudioIndex
    )

    if ($UseExternalAudio) {
        if ([string]::IsNullOrWhiteSpace($ExternalAudioPath)) {
            throw 'External audio path is required.'
        }

        $externalMediaInfo = Get-HlsMediaInfo -SourcePath $ExternalAudioPath
        $externalAudioStreams = @($externalMediaInfo.streams | Where-Object { $_.codec_type -eq 'audio' })
        if ($externalAudioStreams.Count -eq 0) {
            throw "No audio tracks were found in external audio file: $ExternalAudioPath"
        }

        $externalAudioStream = if ($null -ne $ExternalAudioIndex) {
            $externalAudioStreams | Where-Object { [int]$_.index -eq [int]$ExternalAudioIndex } | Select-Object -First 1
        }
        else {
            Get-FirstPreferredAudioStream $externalAudioStreams
        }
        if (-not $externalAudioStream) {
            throw "Audio track with index $ExternalAudioIndex was not found in external audio file: $ExternalAudioPath"
        }

        # -map addresses the track by its ordinal among the file's audio streams, not by
        # its ffprobe stream index, so a container with video/subtitles ahead of the wanted
        # track still maps correctly.
        $externalIndices = @($externalAudioStreams | ForEach-Object { [int]$_.index })
        $externalOrdinal = [array]::IndexOf($externalIndices, [int]$externalAudioStream.index)
        if ($externalOrdinal -lt 0) {
            throw "Unable to resolve ffmpeg audio ordinal for external stream index $($externalAudioStream.index)."
        }

        return [pscustomobject]@{
            Stream = $externalAudioStream
            MapSpecifier = "1:a:$externalOrdinal"
            Description = "external audio file '$ExternalAudioPath'"
        }
    }

    if (-not $PrimaryAudio) {
        throw 'No audio tracks were found.'
    }

    $audioIndices = @($AudioStreams | ForEach-Object { $_.index })
    $audioOrdinal = [array]::IndexOf($audioIndices, $PrimaryAudio.index)
    if ($audioOrdinal -lt 0) {
        throw "Unable to resolve ffmpeg audio ordinal for stream index $($PrimaryAudio.index)."
    }

    return [pscustomobject]@{
        Stream = $PrimaryAudio
        MapSpecifier = "0:a:$audioOrdinal"
        Description = "internal audio stream index $($PrimaryAudio.index)"
    }
}

function Resolve-AudioEncodingPlan {
    [CmdletBinding()]
    param(
        [object]$AudioStream,
        [bool]$IncreaseVol,
        [bool]$TranscodeAc3ToAac
    )

    $audioCodec = 'aac'
    $audioBitrate = '192k'
    $audioCopy = $false
    $sourceCodec = [string]($AudioStream.codec_name ?? '')
    $sourceBitrate = Get-AudioBitrateValue -AudioStream $AudioStream

    if ($AudioStream.channel_layout -eq '5.1(side)') {
        $audioCodec = 'ac3'
        $audioBitrate = '640k'
    }

    $forcedAc3ToAac = $false
    if ($sourceCodec -eq 'ac3' -and $TranscodeAc3ToAac) {
        $audioCodec = 'aac'
        $audioBitrate = if ($sourceBitrate -gt 0) {
            ConvertTo-KilobitRateString -Bitrate $sourceBitrate
        }
        else {
            Get-DefaultAacBitrate -AudioStream $AudioStream
        }
        $forcedAc3ToAac = $true
    }

    $canCopyAc3 = -not $IncreaseVol -and $sourceCodec -eq 'ac3' -and $sourceBitrate -gt 192000 -and -not $forcedAc3ToAac
    if ($canCopyAc3 -or (-not $IncreaseVol -and $sourceCodec -eq $audioCodec)) {
        $audioCopy = $true
    }

    return [pscustomobject]@{
        Codec = $audioCodec
        Bitrate = $audioBitrate
        Copy = $audioCopy
        SourceCodec = $sourceCodec
        SourceBitrate = $sourceBitrate
        ForcedAc3ToAac = $forcedAc3ToAac
        ChannelCount = Get-AudioChannelCount -AudioStream $AudioStream
    }
}

function Resolve-TranscodeAc3ToAacPreference {
    [CmdletBinding()]
    param(
        [bool]$CurrentValue,
        [bool]$WasExplicitlySet,
        [object]$AudioStream,
        [hashtable]$PromptState,
        [switch]$NonInteractive
    )

    if ($WasExplicitlySet -or $NonInteractive -or -not $AudioStream) {
        return $CurrentValue
    }

    if ([string]($AudioStream.codec_name ?? '') -ne 'ac3') {
        return $CurrentValue
    }

    return Read-HlsYesNo `
        -PromptState $PromptState `
        -Prompt 'Transcode AC3 audio to AAC?' `
        -Default $false `
        -NonInteractive:$NonInteractive
}

function Get-VideoFrameRate {
    [CmdletBinding()]
    param([string]$Rate)

    if ([string]::IsNullOrWhiteSpace($Rate)) {
        return 0.0
    }
    if ($Rate -notmatch '/') {
        return [double]$Rate
    }

    $parts = $Rate.Split('/', 2)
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

function Get-AbrVariantPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][int]$SourceHeight
    )

    # Bufsize is 1.5x Maxrate per rung.
    $rungs = @(
        [pscustomobject]@{ Name = '2160'; Height = 2160; Maxrate = '16000k'; Bufsize = '24000k' }
        [pscustomobject]@{ Name = '1440'; Height = 1440; Maxrate = '9000k';  Bufsize = '13500k' }
        [pscustomobject]@{ Name = '1080'; Height = 1080; Maxrate = '5000k';  Bufsize = '7500k' }
        [pscustomobject]@{ Name = '720';  Height = 720;  Maxrate = '2800k';  Bufsize = '4200k' }
        [pscustomobject]@{ Name = '480';  Height = 480;  Maxrate = '1400k';  Bufsize = '2100k' }
        [pscustomobject]@{ Name = '360';  Height = 360;  Maxrate = '800k';   Bufsize = '1200k' }
    )

    # Original cap: smallest rung whose height is >= source; clamp to top rung for oversized sources.
    $originalRung = $rungs | Where-Object { $_.Height -ge $SourceHeight } | Select-Object -Last 1
    if (-not $originalRung) { $originalRung = $rungs[0] }

    $plan = @(
        [pscustomobject]@{
            Name       = "$SourceHeight"
            Height     = $SourceHeight
            IsOriginal = $true
            Maxrate    = $originalRung.Maxrate
            Bufsize    = $originalRung.Bufsize
        }
    )

    # Up to two rungs strictly below the source height (rungs are ordered high->low).
    $lower = @($rungs | Where-Object { $_.Height -lt $SourceHeight } | Select-Object -First 2)
    foreach ($rung in $lower) {
        $plan += [pscustomobject]@{
            Name       = $rung.Name
            Height     = $rung.Height
            IsOriginal = $false
            Maxrate    = $rung.Maxrate
            Bufsize    = $rung.Bufsize
        }
    }

    return $plan
}

function Get-H264Level {
    [CmdletBinding()]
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
        [pscustomobject]@{ Level = '3.0'; MaxMBPS = 40500; MaxMBFrame = 1620 }
        [pscustomobject]@{ Level = '3.1'; MaxMBPS = 108000; MaxMBFrame = 3600 }
        [pscustomobject]@{ Level = '3.2'; MaxMBPS = 216000; MaxMBFrame = 5120 }
        [pscustomobject]@{ Level = '4.0'; MaxMBPS = 245760; MaxMBFrame = 8192 }
        [pscustomobject]@{ Level = '4.1'; MaxMBPS = 245760; MaxMBFrame = 8192 }
        [pscustomobject]@{ Level = '4.2'; MaxMBPS = 522240; MaxMBFrame = 8704 }
        [pscustomobject]@{ Level = '5.0'; MaxMBPS = 589824; MaxMBFrame = 22080 }
        [pscustomobject]@{ Level = '5.1'; MaxMBPS = 983040; MaxMBFrame = 36864 }
        [pscustomobject]@{ Level = '5.2'; MaxMBPS = 2073600; MaxMBFrame = 36864 }
    )

    foreach ($level in $levels) {
        if ($mbFrame -le $level.MaxMBFrame -and ($Fps -le 0 -or $mbps -le $level.MaxMBPS)) {
            return $level.Level
        }
    }

    return '5.2'
}

function Get-HlsTimeForLevel {
    [CmdletBinding()]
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

function Build-OutputPath {
    [CmdletBinding()]
    param(
        [string]$BasePath,
        [string]$BaseToken,
        [string]$CurrentToken,
        [string]$CurrentEpisodeNumber
    )

    # A numeric leaf ('...\01') is an episode slot: renumber it from the episode number for
    # every item including the first, otherwise a queue started at episode 09 writes the first
    # item into the typed '01' folder and the rest into 10, 11, 12...
    $leaf = Split-Path -Path $BasePath -Leaf
    $parent = Split-Path -Path $BasePath -Parent
    $leafMatch = [regex]::Match($leaf, '^(?<prefix>[A-Za-z]*)(?<num>\d+)$')
    if ($leafMatch.Success) {
        $episodeValue = ConvertTo-EpisodeNumber $CurrentEpisodeNumber
        if ($null -eq $episodeValue -and $CurrentToken) {
            $episodeValue = ConvertTo-EpisodeNumber $CurrentToken
        }
        if ($null -ne $episodeValue) {
            $width = $leafMatch.Groups['num'].Value.Length
            $formatted = $episodeValue.ToString("D$width")
            $newLeaf = "$($leafMatch.Groups['prefix'].Value)$formatted"
            return Join-Path $parent $newLeaf
        }
    }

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

    if (-not $CurrentToken) {
        return $BasePath
    }

    return (Join-Path $parent "$leaf-$CurrentToken")
}

function Write-UploadResultStatus {
    [CmdletBinding()]
    param([psobject]$Result)

    if (-not $Result) {
        return
    }

    if ($Result.Success) {
        $exitCodeText = if ($null -ne $Result.ExitCode) { ", ExitCode=$($Result.ExitCode)" } else { '' }
        Write-Host "Background upload completed: $($Result.Episode) [$($Result.Backend)] -> $($Result.TargetPath)$exitCodeText" -ForegroundColor Green
    }
    else {
        Write-Warning "Background upload failed for '$($Result.Episode)' [$($Result.Backend)] -> $($Result.TargetPath): $($Result.ErrorMessage)"
    }
}

function Invoke-HlsConversion {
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

    Set-HlsConsoleEncoding
    $promptState = New-HlsPromptState
    $transcodeAc3ToAacWasExplicitlySet = $PSBoundParameters.ContainsKey('TranscodeAc3ToAac')

    $nameMovie = if ($NameMovie) { $NameMovie } else { Read-HlsInput -PromptState $promptState -Prompt 'Enter media name (lowercase, no spaces)' -NonInteractive:$NonInteractive }
    $sourcePath = if ($SourcePath) { $SourcePath } else { Read-HlsInput -PromptState $promptState -Prompt 'Enter the source media file path' -NonInteractive:$NonInteractive }
    $sourcePath = Format-FilePath $sourcePath
    Write-Output "Source path: $sourcePath"

    $outputPath = if ($OutputPath) { $OutputPath } else { Read-HlsInput -PromptState $promptState -Prompt 'Enter the output directory path' -NonInteractive:$NonInteractive }
    $outputPath = Format-FilePath $outputPath
    Write-Output "Output path: $outputPath"

    $s3Storage = Resolve-HlsChoice -Value $S3Storage -PromptState $promptState -Prompt 'Storage backend: 1 = MinIO, 2 = Yandex (default 1)' -Default '1' -NonInteractive:$NonInteractive
    $mediaType = Resolve-HlsMediaType -Value $MediaType -PromptState $promptState -Prompt 'Media type: 1 = series, 2 = movie, 3 = music (default 1)' -Default 'series' -NonInteractive:$NonInteractive
    $useAbrRequested = $UseAbr
    $useAbr = $false
    if ($mediaType -eq 'movie') {
        $useAbr = Resolve-HlsBoolean -Value $useAbrRequested -PromptState $promptState -Prompt 'Enable ABR (multiple resolutions)?' -Default $false -NonInteractive:$NonInteractive
    }

    $storagePlan = Get-MediaStoragePlan `
        -NameMovie $nameMovie `
        -OutputPath $outputPath `
        -MediaType $mediaType `
        -S3Storage $s3Storage `
        -BucketName $BucketName `
        -StorageAlias $StorageAlias `
        -ExpireDays $ExpireDays `
        -ClientExecutablePath $MinioClientExecutablePath

    $reEncode = Resolve-HlsBoolean -Value $ReEncode -PromptState $promptState -Prompt 'Re-encode video?' -Default $false -NonInteractive:$NonInteractive
    $increaseVol = Resolve-HlsBoolean -Value $IncreaseVol -PromptState $promptState -Prompt 'Increase audio volume by 3dB?' -Default $false -NonInteractive:$NonInteractive
    $useExternalAudio = Resolve-HlsBoolean -Value $UseExternalAudio -PromptState $promptState -Prompt 'Use an external audio track?' -Default $false -NonInteractive:$NonInteractive

    $resolvedExternalAudioIndex = $null
    if ($useExternalAudio) {
        $externalAudioPath = $ExternalAudioPath
        if ([string]::IsNullOrWhiteSpace($externalAudioPath)) {
            $externalAudioPath = Read-HlsInput -PromptState $promptState -Prompt 'Enter the external audio file path' -NonInteractive:$NonInteractive
        }
        $externalAudioPath = $externalAudioPath.Trim('"')
        if ([string]::IsNullOrWhiteSpace($externalAudioPath)) {
            throw 'External audio path is required.'
        }

        $resolvedExternalAudioIndex = if ($null -ne $ExternalAudioIndex) {
            [int]$ExternalAudioIndex
        }
        else {
            Select-ExternalAudioIndex -ExternalAudioPath $externalAudioPath -PromptState $promptState -NonInteractive:$NonInteractive
        }
    }

    $mediaInfo = Get-HlsMediaInfo -SourcePath $sourcePath
    $videoStream = $mediaInfo.streams | Where-Object { $_.codec_type -eq 'video' } | Select-Object -First 1
    $audioStreams = $mediaInfo.streams | Where-Object { $_.codec_type -eq 'audio' }
    $subtitleStreams = $mediaInfo.streams | Where-Object { $_.codec_type -eq 'subtitle' }

    $isHevc = $videoStream.codec_name -eq 'hevc'
    $is10bit = $videoStream.pix_fmt -match 'p10|yuv420p10|yuv422p10|yuv444p10'
    $videoFps = Get-VideoFrameRate ($videoStream.avg_frame_rate)
    if ($videoFps -le 0) {
        $videoFps = Get-VideoFrameRate ($videoStream.r_frame_rate)
    }
    $h264Level = Get-H264Level -Width $videoStream.width -Height $videoStream.height -Fps $videoFps
    $hlsTime = Get-HlsTimeForLevel $h264Level
    Write-Output "Selected H.264 level: $h264Level; hls_time: $hlsTime"

    if ($isHevc) { Write-Warning 'Source video is HEVC and will be converted to AVC (H.264).' }
    if ($is10bit) { Write-Warning 'Source video is 10-bit and will be converted to 8-bit.' }

    $variantPlan = $null
    if ($useAbr) {
        $variantPlan = @(Get-AbrVariantPlan -SourceHeight ([int]$videoStream.height))
        if ($variantPlan.Count -lt 2) {
            Write-Warning "Source height $($videoStream.height)p has no lower ABR rungs. Producing single-resolution output."
            $useAbr = $false
            $variantPlan = $null
        }
        else {
            $planHeights = ($variantPlan | ForEach-Object { $_.Height }) -join ', '
            Write-Output "ABR enabled. Variants (heights): $planHeights"
        }
    }

    $useHardsub = Resolve-HlsBoolean -Value $UseHardsub -PromptState $promptState -Prompt 'Burn subtitles into the video?' -Default $false -NonInteractive:$NonInteractive
    $hardsubFilter = $null
    $hardsubFilterRaw = $null

    if ($useHardsub) {
        $subtitleChoice = Resolve-HlsChoice -Value $SubtitleSource -PromptState $promptState -Prompt 'Subtitle source: 1 = external, 2 = internal (default 1)' -Default '1' -NonInteractive:$NonInteractive
        if ($subtitleChoice -eq '1') { $subtitleChoice = 'external' }
        elseif ($subtitleChoice -eq '2') { $subtitleChoice = 'internal' }

        if ($subtitleChoice -eq 'internal') {
            if (-not $subtitleStreams) {
                Write-Warning 'No internal subtitle streams were found. Hardsub will be disabled.'
                $useHardsub = $false
            }
            else {
                if ($null -ne $InternalSubtitlesIndex) {
                    $selectedStreamIndex = [int]$InternalSubtitlesIndex
                }
                else {
                    Write-Host 'Available internal subtitles (ffmpeg stream index):' -ForegroundColor Green
                    foreach ($sub in $subtitleStreams) {
                        $lang = if ($sub.tags.language) { $sub.tags.language } else { 'unknown' }
                        $codec = if ($sub.codec_name) { $sub.codec_name } else { 'unknown' }
                        Write-Host "Index $($sub.index): $lang, $codec"
                    }
                    $selectedStreamIndex = [int](Read-HlsInput -PromptState $promptState -Prompt 'Enter subtitle index' -NonInteractive:$NonInteractive)
                }

                $subtitleIndices = @($subtitleStreams | Sort-Object index | ForEach-Object { [int]$_.index })
                $subtitleOrdinal = [array]::IndexOf($subtitleIndices, [int]$selectedStreamIndex)
                if ($subtitleOrdinal -lt 0) {
                    throw "Subtitle index $selectedStreamIndex was not found."
                }
                $subsPathEscaped = Convert-PathForFFmpegSubtitle $sourcePath
                $hardsubFilter = "`"subtitles='${subsPathEscaped}:si=$subtitleOrdinal'`""
                $hardsubFilterRaw = "subtitles='${subsPathEscaped}:si=$subtitleOrdinal'"
            }
        }
        else {
            $externalSubtitlesPath = if ($ExternalSubtitlesPath) { $ExternalSubtitlesPath } else { Read-HlsInput -PromptState $promptState -Prompt 'Enter the external subtitles file path' -NonInteractive:$NonInteractive }
            $externalSubtitlesPath = Format-FilePath $externalSubtitlesPath
            $subsPathEscaped = Convert-PathForFFmpegSubtitle $externalSubtitlesPath
            $hardsubFilter = "`"subtitles='$subsPathEscaped'`""
            $hardsubFilterRaw = "subtitles='$subsPathEscaped'"
        }
    }

    if ($useHardsub) {
        $reEncode = $true
    }

    $videoCodec = 'libx264'
    $videoPreset = 'medium'
    $videoCrf = '23'
    $pixFmt = 'yuv420p'
    $videoRateControlArgs = @('-crf', $videoCrf)

    $forceReencode = $reEncode -or $useHardsub -or $isHevc -or $is10bit
    if ($forceReencode -and -not $useHardsub) {
        $videoCodec = 'h264_nvenc'
        $videoPreset = 'p4'
        $videoRateControlArgs = @('-rc', 'vbr', '-cq', $videoCrf, '-b:v', '0', '-multipass', '2', '-tune', 'hq')
    }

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
            Write-Host 'Available internal audio tracks (ffmpeg stream index):' -ForegroundColor Green
            foreach ($stream in $audioStreams) {
                $lang = if ($stream.tags.language) { $stream.tags.language } else { 'unknown' }
                $layout = if ($stream.channel_layout) { $stream.channel_layout } else { 'unknown' }
                $title = if ($stream.tags.title) { $stream.tags.title } else { 'untitled' }
                Write-Host "Index $($stream.index): $lang, $layout, $($stream.codec_name), $title"
            }
            $internalAudioIndexInput = Read-HlsInput -PromptState $promptState -Prompt 'Enter audio index (Enter = auto)' -NonInteractive:$NonInteractive
            if (-not [string]::IsNullOrWhiteSpace($internalAudioIndexInput)) {
                $resolvedInternalAudioIndex = [int]$internalAudioIndexInput
            }
        }
    }

    $primaryAudio = $null
    if ($audioStreams) {
        if ($null -ne $resolvedInternalAudioIndex) {
            $primaryAudio = $audioStreams | Where-Object { $_.index -eq $resolvedInternalAudioIndex } | Select-Object -First 1
            if (-not $primaryAudio) {
                throw "Audio track with index $resolvedInternalAudioIndex was not found."
            }
        }
        else {
            $primaryAudio = Get-FirstPreferredAudioStream $audioStreams
        }
    }

    $selectedAudioSource = Resolve-SelectedAudioSource `
        -AudioStreams $audioStreams `
        -PrimaryAudio $primaryAudio `
        -UseExternalAudio $useExternalAudio `
        -ExternalAudioPath $externalAudioPath `
        -ExternalAudioIndex $resolvedExternalAudioIndex
    $selectedAudioStream = $selectedAudioSource.Stream
    $transcodeAc3ToAac = Resolve-TranscodeAc3ToAacPreference `
        -CurrentValue:$TranscodeAc3ToAac `
        -WasExplicitlySet:$transcodeAc3ToAacWasExplicitlySet `
        -AudioStream $selectedAudioStream `
        -PromptState $promptState `
        -NonInteractive:$NonInteractive
    $audioPlan = Resolve-AudioEncodingPlan `
        -AudioStream $selectedAudioStream `
        -IncreaseVol:$increaseVol `
        -TranscodeAc3ToAac:$transcodeAc3ToAac

    $ffmpegArgs = @('-hide_banner', '-y')
    if (-not $forceReencode -and [System.IO.Path]::GetExtension($sourcePath).ToLowerInvariant() -eq '.avi') {
        $ffmpegArgs += @('-fflags', '+genpts')
    }
    $ffmpegArgs += @('-i', (Format-FfmpegArgumentPath $sourcePath))
    if ($Debug) { $ffmpegArgs += @('-loglevel', 'debug') }
    if ($useExternalAudio -and $externalAudioPath) { $ffmpegArgs += @('-i', (Format-FfmpegArgumentPath $externalAudioPath)) }
    if (-not $useAbr -and $useHardsub -and $hardsubFilter) { $ffmpegArgs += @('-vf', $hardsubFilter) }

    if ($useAbr) {
        # ABR: decode once, split/scale into variants, let ffmpeg write master.m3u8 via var_stream_map.
        if ($useHardsub) {
            $abrVideoCodec = 'libx264'
            $abrPreset = 'medium'
            $abrUseNvenc = $false
        }
        else {
            $abrVideoCodec = 'h264_nvenc'
            $abrPreset = 'p4'
            $abrUseNvenc = $true
        }

        $copyOriginal = -not $forceReencode
        $scaleFilters = @()
        $splitLabels = @()
        $videoMaps = @()
        $videoCodecArgs = @()
        $encIndex = 0   # split branch counter
        $varIndex = 0   # final variant order (v:0, v:1, ...)

        foreach ($variant in $variantPlan) {
            if ($variant.IsOriginal -and $copyOriginal) {
                $videoMaps += @('-map', '0:v:0')
                $videoCodecArgs += @("-c:v:$varIndex", 'copy')
            }
            else {
                $inLabel = "v$encIndex"
                $outLabel = "vout$encIndex"
                if ($variant.IsOriginal) {
                    $scaleFilters += "[$inLabel]scale=trunc(iw/2)*2:trunc(ih/2)*2[$outLabel]"
                }
                else {
                    $scaleFilters += "[$inLabel]scale=-2:$($variant.Height)[$outLabel]"
                }
                $splitLabels += "[$inLabel]"
                $videoMaps += @('-map', "[$outLabel]")
                # Encoder options are per-output (:v:N), never global, so the copied
                # original stream (-c:v:0 copy) is not handed encoder-only options like -profile.
                $encoderArgs = @("-c:v:$varIndex", $abrVideoCodec, "-preset:v:$varIndex", $abrPreset, "-profile:v:$varIndex", 'main', "-level:v:$varIndex", $h264Level, "-pix_fmt:v:$varIndex", $pixFmt)
                if ($abrUseNvenc) {
                    $encoderArgs += @("-rc:v:$varIndex", 'vbr', "-cq:v:$varIndex", $videoCrf, "-b:v:$varIndex", '0')
                }
                else {
                    $encoderArgs += @("-crf:v:$varIndex", $videoCrf)
                }
                $encoderArgs += @("-maxrate:v:$varIndex", $variant.Maxrate, "-bufsize:v:$varIndex", $variant.Bufsize)
                $videoCodecArgs += $encoderArgs
                $encIndex++
            }
            $varIndex++
        }

        $head = if ($useHardsub -and $hardsubFilterRaw) { "[0:v]$hardsubFilterRaw[base];[base]" } else { '[0:v]' }
        $filterComplex = $head + "split=$encIndex" + ($splitLabels -join '') + ';' + ($scaleFilters -join ';')

        # Audio is muxed into every variant (self-contained segments) instead of a shared
        # EXT-X-MEDIA rendition group: VRChat / AVPro-based players do not read a separate
        # audio group, so each variant must carry its own audio track.
        if ($increaseVol) {
            $audioPlan.Copy = $false
            Write-Output 'Audio volume will be increased by 3dB and re-encoded.'
        }
        $audioMaps = @()
        $audioCodecArgs = @()
        for ($k = 0; $k -lt $varIndex; $k++) {
            $audioMaps += @('-map', $selectedAudioSource.MapSpecifier)
            if ($audioPlan.Copy) {
                $audioCodecArgs += @("-c:a:$k", 'copy')
            }
            else {
                $audioCodecArgs += @("-c:a:$k", $audioPlan.Codec, "-b:a:$k", $audioPlan.Bitrate)
                if ($audioPlan.ChannelCount) { $audioCodecArgs += @("-ac:a:$k", [string]$audioPlan.ChannelCount) }
                if ($increaseVol) { $audioCodecArgs += @("-filter:a:$k", 'volume=3dB') }
            }
        }
        if ($audioPlan.Copy) {
            Write-Output 'Audio will be copied into each variant without re-encoding.'
        }
        else {
            Write-Output "Audio will be encoded as $($audioPlan.Codec) into each variant."
        }

        $vsmParts = @()
        for ($k = 0; $k -lt $varIndex; $k++) { $vsmParts += "v:$k,a:$k" }
        $varStreamMap = $vsmParts -join ' '

        Write-Host 'Using HLS ABR output protocol.' -ForegroundColor Green
        $segmentPath = Join-Path $outputPath.Trim('"') 'segment_%v_%03d.ts'
        $playlistPath = Join-Path $outputPath.Trim('"') 'stream_%v.m3u8'

        $ffmpegArgs += @('-filter_complex', "`"$filterComplex`"")
        $ffmpegArgs += $videoMaps
        $ffmpegArgs += $audioMaps
        $ffmpegArgs += $videoCodecArgs
        $ffmpegArgs += $audioCodecArgs
        # var_stream_map contains spaces between entries, so it must be quote-wrapped
        # like filter_complex or Start-Process splits it into separate argv tokens.
        $ffmpegArgs += @('-f', 'hls', '-hls_time', $hlsTime, '-hls_playlist_type', 'vod', '-hls_list_size', '0', '-master_pl_name', 'master.m3u8', '-hls_flags', 'independent_segments', '-hls_segment_type', 'mpegts', '-var_stream_map', "`"$varStreamMap`"", '-hls_segment_filename', $segmentPath, $playlistPath)
    }
    else {
        if (-not $forceReencode) {
            Write-Output 'Video is already AVC 8-bit and will be copied without re-encoding.'
            $ffmpegArgs += @('-map', '0:v:0', '-c:v', 'copy')
        }
        else {
            $ffmpegArgs += @('-map', '0:v:0', '-c:v', $videoCodec, '-preset', $videoPreset, '-pix_fmt', $pixFmt, '-movflags', '+faststart', '-profile:v', 'main', '-level', $h264Level)
            $ffmpegArgs += $videoRateControlArgs
            Write-Output 'Video will be re-encoded to AVC (H.264) 8-bit.'
        }

        if ($increaseVol) {
            $ffmpegArgs += @('-af', 'volume=3dB')
            $audioPlan.Copy = $false
            Write-Output 'Audio volume will be increased by 3dB and re-encoded.'
        }

        if ($audioPlan.Copy) {
            Write-Output 'Audio will be copied without re-encoding.'
            $ffmpegArgs += @('-map', $selectedAudioSource.MapSpecifier, '-c:a:0', 'copy')
        }
        else {
            $ffmpegArgs += @('-map', $selectedAudioSource.MapSpecifier, '-c:a:0', $audioPlan.Codec, '-b:a:0', $audioPlan.Bitrate)
            if ($audioPlan.ChannelCount) {
                $ffmpegArgs += @('-ac:a:0', [string]$audioPlan.ChannelCount)
            }
            if ($audioPlan.ForcedAc3ToAac) {
                Write-Output "AC3 audio from $($selectedAudioSource.Description) will be transcoded to AAC because -TranscodeAc3ToAac was requested."
            }
            Write-Output "Audio will be encoded as $($audioPlan.Codec)."
        }

        Write-Host 'Using HLS output protocol.' -ForegroundColor Green
        $segmentPath = Join-Path $outputPath.Trim('"') 'segment_%03d.ts'
        $playlistPath = Join-Path $outputPath.Trim('"') 'stream.m3u8'
        $ffmpegArgs += @('-f', 'hls', '-hls_time', $hlsTime, '-hls_playlist_type', 'vod', '-hls_list_size', '0', '-master_pl_name', 'master.m3u8', '-hls_flags', 'independent_segments', '-hls_segment_type', 'mpegts', '-hls_segment_filename', $segmentPath, $playlistPath)
    }

    Write-Host "`nCommand to execute:"
    Write-Host "ffmpeg $($ffmpegArgs -join ' ')`n"

    if ($DryRun) {
        Write-Host 'DryRun: ffmpeg execution skipped.'
        return [pscustomobject]@{
            PSTypeName = 'HlsConvertResult'
            Success = $true
            DryRun = $true
            NameMovie = $nameMovie
            SourcePath = $sourcePath
            OutputPath = $outputPath
            S3Storage = $s3Storage
            MediaType = $mediaType
            StoragePlan = $storagePlan
            FfmpegArgs = $ffmpegArgs
        }
    }

    $confirm = $AutoConfirm -or (Read-HlsYesNo -PromptState $promptState -Prompt 'Start conversion?' -Default $false -NonInteractive:$NonInteractive)
    if (-not $confirm) {
        Write-Host 'Operation cancelled by user.'
        return
    }

    if (-not (Test-HlsPath $outputPath)) {
        New-Item -ItemType Directory -Path $outputPath.Trim('"') -Force | Out-Null
    }

    try {
        $process = Start-Process -FilePath 'ffmpeg' -ArgumentList $ffmpegArgs -NoNewWindow -Wait -PassThru
        if ($process.ExitCode -ne 0) {
            throw "ffmpeg failed with exit code $($process.ExitCode)"
        }
    }
    catch {
        Write-Host "ffmpeg execution failed: $_" -ForegroundColor Red
        throw
    }

    Write-Host "`nConversion completed successfully!"
    return [pscustomobject]@{
        PSTypeName = 'HlsConvertResult'
        Success = $true
        DryRun = $false
        NameMovie = $nameMovie
        SourcePath = $sourcePath
        OutputPath = $outputPath
        S3Storage = $s3Storage
        MediaType = $mediaType
        StoragePlan = $storagePlan
        FfmpegArgs = $ffmpegArgs
    }
}

function Invoke-HlsSingleWorkflow {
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

    $convertParams = @{}
    foreach ($key in $PSBoundParameters.Keys) {
        $convertParams[$key] = $PSBoundParameters[$key]
    }

    $conversionOutput = Invoke-HlsConversion @convertParams
    foreach ($entry in $conversionOutput) {
        if ($entry -is [psobject] -and $entry.PSTypeNames -contains 'HlsConvertResult') {
            continue
        }
        Write-Output $entry
    }

    $conversionResult = $conversionOutput | Where-Object {
        $_ -is [psobject] -and $_.PSTypeNames -contains 'HlsConvertResult'
    } | Select-Object -Last 1
    if (-not $conversionResult -or -not $conversionResult.Success) {
        throw 'Conversion did not return a successful result.'
    }

    Write-Host 'Starting synchronous storage upload...' -ForegroundColor Green
    $uploadResult = Invoke-MediaStorageUpload -StoragePlan $conversionResult.StoragePlan -Episode ([System.IO.Path]::GetFileName($conversionResult.SourcePath)) -SourcePath $conversionResult.SourcePath -DryRun:$DryRun -EnableDebugLogging:$Debug
    if ($uploadResult.CommandLine) {
        Write-Host "Upload command: $($uploadResult.CommandLine)" -ForegroundColor Yellow
    }

    Write-Host "`nProcessing completed successfully!"
    return $conversionResult
}

function Invoke-HlsQueueWorkflow {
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

    Set-HlsConsoleEncoding
    $promptState = New-HlsPromptState -InputQueue $InputQueue -InputQueueJson $InputQueueJson
    $transcodeAc3ToAacWasExplicitlySet = $PSBoundParameters.ContainsKey('TranscodeAc3ToAac')
    if (-not $PSBoundParameters.ContainsKey('AutoConfirm')) {
        $AutoConfirm = $true
    }

    $firstVideoPath = if ($FirstVideoPath) { $FirstVideoPath } else { Read-HlsInput -PromptState $promptState -Prompt 'Enter the first video file in the queue' -NonInteractive:$NonInteractive }
    $firstVideoPath = $firstVideoPath.Trim('"')
    if (-not (Test-Path -LiteralPath $firstVideoPath)) {
        throw "File not found: $firstVideoPath"
    }

    $videoFolder = Split-Path -Path $firstVideoPath -Parent
    $firstVideoNameNorm = ConvertTo-NormalizedName $firstVideoPath
    $firstToken = Get-EpisodeToken $firstVideoPath
    $firstEpisodeNumber = if ($firstToken) { ConvertTo-EpisodeNumber $firstToken.EpisodeNumber } else { $null }

    $videoExtensions = @('.mkv', '.mp4', '.avi', '.mov', '.ts', '.m4v')
    $allVideos = Get-ChildItem -LiteralPath $videoFolder -File | Where-Object { $videoExtensions -contains $_.Extension.ToLowerInvariant() }
    $candidates = foreach ($file in $allVideos) {
        [pscustomobject]@{
            File = $file
            Score = (Get-Similarity (ConvertTo-NormalizedName $file.Name) $firstVideoNameNorm)
            Token = (Get-EpisodeToken $file.Name)
        }
    }

    $queue = $candidates | Where-Object { $_.Score -ge 0.35 }
    if (-not $queue) {
        $queue = $candidates
    }

    if ($null -ne $firstEpisodeNumber) {
        $queue = $queue | Where-Object {
            $episodeValue = ConvertTo-EpisodeNumber $_.Token.EpisodeNumber
            if ($null -eq $episodeValue) { return $true }
            return $episodeValue -ge $firstEpisodeNumber
        }
    }

    $queue = $queue | Sort-Object @{ Expression = { ConvertTo-EpisodeNumber $_.Token.EpisodeNumber }; Ascending = $true }, @{ Expression = { $_.File.Name }; Ascending = $true }
    Write-Host "Files detected in queue: $($queue.Count)" -ForegroundColor Green
    foreach ($item in $queue) {
        Write-Output $item.File.FullName
    }

    $proceed = Read-HlsYesNo -PromptState $promptState -Prompt 'Continue with this queue?' -Default $true -NonInteractive:$NonInteractive
    if (-not $proceed) {
        Write-Host 'Operation cancelled by user.'
        return
    }

    $nameMovie = if ($NameMovie) { $NameMovie } else { Read-HlsInput -PromptState $promptState -Prompt 'Enter media name (lowercase, no spaces)' -NonInteractive:$NonInteractive }
    $outputPathBase = if ($OutputPath) { $OutputPath } else { Read-HlsInput -PromptState $promptState -Prompt 'Enter the output directory for the first episode' -NonInteractive:$NonInteractive }
    $outputPathBase = $outputPathBase.Trim('"')
    $s3Storage = Resolve-HlsChoice -Value $S3Storage -PromptState $promptState -Prompt 'Storage backend: 1 = MinIO, 2 = Yandex (default 1)' -Default '1' -NonInteractive:$NonInteractive
    $mediaType = Resolve-HlsMediaType -Value $MediaType -PromptState $promptState -Prompt 'Media type: 1 = series, 2 = movie, 3 = music (default 1)' -Default 'series' -NonInteractive:$NonInteractive
    $increaseVol = Read-HlsYesNo -PromptState $promptState -Prompt 'Increase audio volume by 3dB?' -Default $false -NonInteractive:$NonInteractive

    $mediaInfo = Get-HlsMediaInfo -SourcePath $firstVideoPath
    $audioStreams = $mediaInfo.streams | Where-Object { $_.codec_type -eq 'audio' }
    $subtitleStreams = $mediaInfo.streams | Where-Object { $_.codec_type -eq 'subtitle' }

    $useHardsub = Read-HlsYesNo -PromptState $promptState -Prompt 'Burn subtitles into the video?' -Default $false -NonInteractive:$NonInteractive
    $subtitleSource = $null
    $internalSubtitlesIndex = $null
    $externalSubtitlesBase = $null

    if ($useHardsub) {
        if ($subtitleStreams) {
            $subtitleChoice = Read-HlsChoice -PromptState $promptState -Prompt 'Subtitle source: 1 = external, 2 = internal (default 1)' -Default '1' -NonInteractive:$NonInteractive
            if ($subtitleChoice -eq '2') {
                $subtitleSource = 'internal'
                Write-Host 'Available internal subtitles:' -ForegroundColor Green
                foreach ($sub in $subtitleStreams) {
                    $lang = if ($sub.tags.language) { $sub.tags.language } else { 'unknown' }
                    Write-Host "Index $($sub.index): $lang, $($sub.codec_name)"
                }
                $internalSubtitlesIndex = [int](Read-HlsInput -PromptState $promptState -Prompt 'Enter subtitle index' -NonInteractive:$NonInteractive)
            }
            else {
                $subtitleSource = 'external'
            }
        }
        else {
            $subtitleSource = 'external'
        }

        if ($subtitleSource -eq 'external') {
            $externalSubtitlesBase = (Read-HlsInput -PromptState $promptState -Prompt 'Enter the subtitle file for the first episode' -NonInteractive:$NonInteractive).Trim('"')
            if (-not (Test-Path -LiteralPath $externalSubtitlesBase)) {
                throw "Subtitle file not found: $externalSubtitlesBase"
            }
        }
    }

    $reEncode = if ($useHardsub) { $true } else { Read-HlsYesNo -PromptState $promptState -Prompt 'Re-encode video for compression?' -Default $false -NonInteractive:$NonInteractive }
    $useExternalAudio = $false
    $externalAudioBase = $null
    $audioSelectionMode = $null
    $selectedInternalAudioProfile = $null
    $selectedInternalAudio = $null

    if ($audioStreams) {
        if ($null -ne $InternalAudioIndex) {
            $resolvedInternalAudioIndex = [int]$InternalAudioIndex
            $audioSelectionMode = 'internal-manual'
            $selectedInternalAudio = $audioStreams | Where-Object { [int]$_.index -eq $resolvedInternalAudioIndex } | Select-Object -First 1
            if (-not $selectedInternalAudio) {
                throw "Audio track with index $resolvedInternalAudioIndex was not found in the first queue item."
            }
            $selectedInternalAudioProfile = New-AudioSelectionProfile $selectedInternalAudio
        }
        else {
            $audioChoice = Read-HlsChoice -PromptState $promptState -Prompt 'Audio source: 1 = external, 2 = internal (default 2)' -Default '2' -NonInteractive:$NonInteractive
            if ($audioChoice -eq '1') {
                $useExternalAudio = $true
                $externalAudioBase = (Read-HlsInput -PromptState $promptState -Prompt 'Enter the external audio file for the first episode' -NonInteractive:$NonInteractive).Trim('"')
                if (-not (Test-Path -LiteralPath $externalAudioBase)) {
                    throw "External audio file not found: $externalAudioBase"
                }
            }
            else {
                Write-Host 'Available internal audio tracks:' -ForegroundColor Green
                foreach ($stream in $audioStreams) {
                    $lang = if ($stream.tags.language) { $stream.tags.language } else { 'unknown' }
                    $layout = if ($stream.channel_layout) { $stream.channel_layout } else { 'unknown' }
                    $title = if ($stream.tags.title) { $stream.tags.title } else { 'untitled' }
                    Write-Host "Index $($stream.index): $lang, $layout, $($stream.codec_name), $title"
                }
                $internalAudioIndexInput = Read-HlsInput -PromptState $promptState -Prompt 'Enter audio track index' -NonInteractive:$NonInteractive
                if ([string]::IsNullOrWhiteSpace($internalAudioIndexInput)) {
                    $audioSelectionMode = 'internal-auto'
                    $selectedInternalAudio = Get-FirstPreferredAudioStream $audioStreams
                    if (-not $selectedInternalAudio) {
                        throw 'Unable to automatically select an internal audio track for the first queue item.'
                    }
                }
                else {
                    $resolvedInternalAudioIndex = [int]$internalAudioIndexInput
                    $audioSelectionMode = 'internal-manual'
                    $selectedInternalAudio = $audioStreams | Where-Object { [int]$_.index -eq $resolvedInternalAudioIndex } | Select-Object -First 1
                    if (-not $selectedInternalAudio) {
                        throw "Audio track with index $resolvedInternalAudioIndex was not found in the first queue item."
                    }
                }
                $selectedInternalAudioProfile = New-AudioSelectionProfile $selectedInternalAudio
            }
        }
    }
    else {
        $useExternalAudio = Read-HlsYesNo -PromptState $promptState -Prompt 'The video has no audio tracks. Use an external track?' -Default $false -NonInteractive:$NonInteractive
        if ($useExternalAudio) {
            $externalAudioBase = (Read-HlsInput -PromptState $promptState -Prompt 'Enter the external audio file for the first episode' -NonInteractive:$NonInteractive).Trim('"')
            if (-not (Test-Path -LiteralPath $externalAudioBase)) {
                throw "External audio file not found: $externalAudioBase"
            }
        }
    }

    $firstSelectedAudioSource = $null
    $externalAudioProfile = $null
    if ($useExternalAudio -and $externalAudioBase) {
        $resolvedExternalAudioIndex = if ($null -ne $ExternalAudioIndex) {
            [int]$ExternalAudioIndex
        }
        else {
            Select-ExternalAudioIndex -ExternalAudioPath $externalAudioBase -PromptState $promptState -NonInteractive:$NonInteractive
        }

        $firstSelectedAudioSource = Resolve-SelectedAudioSource `
            -AudioStreams $audioStreams `
            -PrimaryAudio $null `
            -UseExternalAudio $true `
            -ExternalAudioPath $externalAudioBase `
            -ExternalAudioIndex $resolvedExternalAudioIndex

        # Only an explicit pick is carried to the remaining episodes; auto-selection stays
        # per file so every episode gets its own preferred track.
        if ($null -ne $resolvedExternalAudioIndex) {
            $externalAudioProfile = New-AudioSelectionProfile $firstSelectedAudioSource.Stream
        }
    }
    elseif ($selectedInternalAudio) {
        $firstSelectedAudioSource = Resolve-SelectedAudioSource `
            -AudioStreams $audioStreams `
            -PrimaryAudio $selectedInternalAudio `
            -UseExternalAudio $false `
            -ExternalAudioPath $null
    }

    if ($firstSelectedAudioSource) {
        $TranscodeAc3ToAac = Resolve-TranscodeAc3ToAacPreference `
            -CurrentValue:$TranscodeAc3ToAac `
            -WasExplicitlySet:$transcodeAc3ToAacWasExplicitlySet `
            -AudioStream $firstSelectedAudioSource.Stream `
            -PromptState $promptState `
            -NonInteractive:$NonInteractive
    }

    $externalSubtitlesCandidates = @()
    if ($externalSubtitlesBase) {
        $subsFolder = Split-Path -Path $externalSubtitlesBase -Parent
        $subsExtensions = @('.ass', '.ssa', '.srt', '.vtt')
        $externalSubtitlesCandidates = Get-ChildItem -LiteralPath $subsFolder -File | Where-Object { $subsExtensions -contains $_.Extension.ToLowerInvariant() }
    }

    $externalAudioCandidates = @()
    if ($externalAudioBase) {
        $audioFolder = Split-Path -Path $externalAudioBase -Parent
        $audioExtensions = @('.mka', '.m4a', '.mp4', '.aac', '.ac3', '.mp3', '.flac', '.wav')
        $externalAudioCandidates = Get-ChildItem -LiteralPath $audioFolder -File | Where-Object { $audioExtensions -contains $_.Extension.ToLowerInvariant() }
    }

    $outputBaseToken = if ($firstToken) { $firstToken.Token } else { $null }
    $usedOutputPaths = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $uploadJobs = [System.Collections.Generic.List[object]]::new()
    $uploadResults = [System.Collections.Generic.List[object]]::new()
    $conversionFailure = $null

    try {
        foreach ($item in $queue) {
            $videoFile = $item.File
            $token = $item.Token
            $episodeNumber = if ($token) { $token.EpisodeNumber } else { $null }
            $episodeToken = if ($token) { $token.Token } else { $null }
            $episodeOutputPath = Build-OutputPath -BasePath $outputPathBase -BaseToken $outputBaseToken -CurrentToken $episodeToken -CurrentEpisodeNumber $episodeNumber
            if (-not $usedOutputPaths.Add($episodeOutputPath)) {
                throw "Output path '$episodeOutputPath' is already used by an earlier queue item; '$($videoFile.Name)' would overwrite it. Check the episode numbering in the file names."
            }
            $videoNameNorm = ConvertTo-NormalizedName $videoFile.Name

            $episodeAudioPath = $null
            if ($useExternalAudio -and $externalAudioCandidates.Count -gt 0) {
                $bestAudio = Select-BestMatch -Candidates $externalAudioCandidates -TargetName $videoNameNorm -EpisodeNumber $episodeNumber
                if ($bestAudio) { $episodeAudioPath = $bestAudio.FullName }
            }
            if ($useExternalAudio -and -not $episodeAudioPath) {
                throw "Unable to match an external audio file for $($videoFile.Name)"
            }

            $episodeExternalAudioIndex = $null
            if ($useExternalAudio -and $externalAudioProfile) {
                $episodeExternalStreams = (Get-HlsMediaInfo -SourcePath $episodeAudioPath).streams | Where-Object { $_.codec_type -eq 'audio' }
                $resolvedExternalAudio = Resolve-AudioStreamSelection -AudioStreams $episodeExternalStreams -SelectionMode 'internal-manual' -ReferenceProfile $externalAudioProfile -VideoPath $episodeAudioPath
                $episodeExternalAudioIndex = [int]$resolvedExternalAudio.Stream.index
                if ($resolvedExternalAudio.MatchType -ne 'same-index') {
                    Write-Warning "External audio for '$($videoFile.Name)' used fallback '$($resolvedExternalAudio.MatchType)': $(Format-AudioSelectionProfile (New-AudioSelectionProfile $resolvedExternalAudio.Stream))"
                }
            }

            $episodeInternalAudioIndex = $null
            if (-not $useExternalAudio -and $audioSelectionMode) {
                $episodeMediaInfo = Get-HlsMediaInfo -SourcePath $videoFile.FullName
                $episodeAudioStreams = $episodeMediaInfo.streams | Where-Object { $_.codec_type -eq 'audio' }
                $resolvedAudio = Resolve-AudioStreamSelection -AudioStreams $episodeAudioStreams -SelectionMode $audioSelectionMode -ReferenceProfile $selectedInternalAudioProfile -VideoPath $videoFile.FullName
                $episodeInternalAudioIndex = [int]$resolvedAudio.Stream.index
                if ($resolvedAudio.MatchType -notin @('same-index', 'auto')) {
                    Write-Warning "Internal audio for '$($videoFile.Name)' used fallback '$($resolvedAudio.MatchType)': $(Format-AudioSelectionProfile (New-AudioSelectionProfile $resolvedAudio.Stream))"
                }
            }

            $episodeSubPath = $null
            if ($useHardsub -and $subtitleSource -eq 'external' -and $externalSubtitlesCandidates.Count -gt 0) {
                $bestSub = Select-BestMatch -Candidates $externalSubtitlesCandidates -TargetName $videoNameNorm -EpisodeNumber $episodeNumber
                if ($bestSub) { $episodeSubPath = $bestSub.FullName }
            }
            if ($useHardsub -and $subtitleSource -eq 'external' -and -not $episodeSubPath) {
                throw "Unable to match external subtitles for $($videoFile.Name)"
            }

            Write-Host "`nStarting processing:" -ForegroundColor Green
            Write-Host "Video: $($videoFile.FullName)"
            if ($episodeAudioPath) { Write-Host "Audio: $episodeAudioPath" }
            if ($episodeSubPath) { Write-Host "Subtitles: $episodeSubPath" }
            Write-Host "Output: $episodeOutputPath"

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
                TranscodeAc3ToAac = $TranscodeAc3ToAac
                UseHardsub = $useHardsub
                InternalSubtitlesIndex = $internalSubtitlesIndex
                AutoConfirm = $AutoConfirm
                NonInteractive = $NonInteractive
                Debug = $Debug
                DryRun = $DryRun
                BucketName = $BucketName
                StorageAlias = $StorageAlias
                ExpireDays = $ExpireDays
                MinioClientExecutablePath = $MinioClientExecutablePath
            }
            if ($useExternalAudio) { $invokeParams.ExternalAudioPath = [string]$episodeAudioPath }
            if ($useExternalAudio -and $null -ne $episodeExternalAudioIndex) { $invokeParams.ExternalAudioIndex = $episodeExternalAudioIndex }
            if ($useHardsub -and $subtitleSource) { $invokeParams.SubtitleSource = $subtitleSource }
            if ($useHardsub -and $subtitleSource -eq 'external' -and $episodeSubPath) { $invokeParams.ExternalSubtitlesPath = $episodeSubPath }

            $conversionOutput = Invoke-HlsConversion @invokeParams
            foreach ($entry in $conversionOutput) {
                if ($entry -is [psobject] -and $entry.PSTypeNames -contains 'HlsConvertResult') { continue }
                Write-Output $entry
            }

            $conversionResult = $conversionOutput | Where-Object {
                $_ -is [psobject] -and $_.PSTypeNames -contains 'HlsConvertResult'
            } | Select-Object -Last 1
            if (-not $conversionResult -or -not $conversionResult.Success) {
                throw "Conversion did not return a successful result for '$($videoFile.Name)'."
            }

            foreach ($completedResult in (Receive-CompletedUploadJob -UploadJobs $uploadJobs -UploadResults $uploadResults)) {
                Write-UploadResultStatus -Result $completedResult
            }
            foreach ($completedResult in (Wait-ForUploadSlot -UploadJobs $uploadJobs -UploadResults $uploadResults -MaxParallelUploads 1)) {
                Write-UploadResultStatus -Result $completedResult
            }

            Write-Host "Scheduling background storage upload for '$($videoFile.Name)'. Current queue size: $($uploadJobs.Count)" -ForegroundColor Yellow
            $jobInfo = Start-UploadJob -ConversionResult $conversionResult -EpisodeLabel $videoFile.Name -DryRun:$DryRun -EnableDebugLogging:$Debug
            if (-not $jobInfo -or -not $jobInfo.Job) {
                $resultType = if ($conversionResult) { $conversionResult.GetType().FullName } else { 'null' }
                throw "Unable to create an upload job for '$($videoFile.Name)'. Conversion result type: $resultType"
            }

            [void]$uploadJobs.Add($jobInfo)
            Write-Host "Storage job created: Id=$($jobInfo.Job.Id), State=$($jobInfo.Job.State), backend=$($jobInfo.Backend), target=$($jobInfo.TargetPath), queue size=$($uploadJobs.Count)" -ForegroundColor Green
            Write-Host "Conversion for '$($videoFile.Name)' finished. Background upload is running." -ForegroundColor Green
        }
    }
    catch {
        $conversionFailure = $_
    }

    while ($uploadJobs.Count -gt 0) {
        foreach ($completedResult in (Receive-CompletedUploadJob -UploadJobs $uploadJobs -UploadResults $uploadResults)) {
            Write-UploadResultStatus -Result $completedResult
        }
        if ($uploadJobs.Count -gt 0) {
            $activeJob = $uploadJobs | Where-Object { $_.Job.State -in @('NotStarted', 'Running') } | Select-Object -First 1
            if ($activeJob) { Wait-Job -Job $activeJob.Job | Out-Null }
        }
    }

    $failedUploads = @($uploadResults | Where-Object { -not $_.Success })
    if ($conversionFailure) { throw $conversionFailure }
    if ($failedUploads.Count -gt 0) {
        Write-Host "`nBackground upload errors:" -ForegroundColor Red
        foreach ($failedUpload in $failedUploads) {
            Write-Host "- $($failedUpload.Episode): $($failedUpload.ErrorMessage)" -ForegroundColor Red
        }
        throw 'One or more background uploads failed.'
    }

    Write-Host "`nQueue and all background uploads completed successfully!" -ForegroundColor Green
}

Export-ModuleMember -Function Invoke-HlsConversion, Invoke-HlsSingleWorkflow, Invoke-HlsQueueWorkflow
