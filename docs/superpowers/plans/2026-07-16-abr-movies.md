# ABR (adaptive bitrate) для фильмов — план реализации

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** При типе медиа `movie` предлагать ABR и производить multi-variant HLS (оригинал + до 2 разрешений ниже) одной ffmpeg-командой с `var_stream_map`.

**Architecture:** Чистая функция `Get-AbrVariantPlan` считает лестницу вариантов из высоты источника. `Invoke-HlsConversion` получает параметр `-UseAbr`, спрашивает его только для фильмов, и при включении строит ветку ffmpeg-аргументов на `filter_complex` (split→scale) + `var_stream_map` вместо одиночного вывода. Оригинал копируется, когда `-not $forceReencode`; иначе кодируется (при hardsub субтитры вжигаются во все варианты через голову filter_complex).

**Tech Stack:** PowerShell 7, Pester, ffmpeg/ffprobe.

Спека: `docs/superpowers/specs/2026-07-16-abr-movies-design.md`.

---

## Файлы

- Modify: `Modules/Hls-Converter.psm1` — новая функция `Get-AbrVariantPlan`; параметр `-UseAbr` в `Invoke-HlsConversion` и `Invoke-HlsSingleWorkflow`; ABR-ветка сборки ffmpeg-аргументов; `FfmpegArgs` в возвращаемых объектах; сырой фильтр субтитров.
- Modify: `Convert.Single.ps1` — параметр `-UseAbr`.
- Modify: `Tests/Hls-Converter.Tests.ps1` — юнит-тесты лестницы + интеграционный DryRun-тест ABR.
- Modify: `README.md`, `docs/codebase/architecture.md` — краткое описание ABR (Task 5).

---

## Task 1: `Get-AbrVariantPlan` (чистая функция + тесты)

**Files:**
- Modify: `Modules/Hls-Converter.psm1` (добавить функцию перед `Get-H264Level`, ~строка 705)
- Test: `Tests/Hls-Converter.Tests.ps1`

- [ ] **Step 1: Написать падающие тесты**

Добавь в `Tests/Hls-Converter.Tests.ps1` внутри блока `InModuleScope Hls-Converter { ... }` (рядом с существующими тестами, после `BeforeAll`):

```powershell
Context "Get-AbrVariantPlan" {
    It "returns original plus two lower rungs for 1080p" {
        $plan = Get-AbrVariantPlan -SourceWidth 1920 -SourceHeight 1080
        @($plan).Count | Should -Be 3
        $plan[0].IsOriginal | Should -BeTrue
        $plan.Height | Should -Be @(1080, 720, 480)
    }
    It "returns 720/480/360 for 720p" {
        $plan = Get-AbrVariantPlan -SourceWidth 1280 -SourceHeight 720
        $plan.Height | Should -Be @(720, 480, 360)
    }
    It "returns only one lower rung for 480p" {
        $plan = Get-AbrVariantPlan -SourceWidth 854 -SourceHeight 480
        $plan.Height | Should -Be @(480, 360)
    }
    It "returns single-element plan for 360p (fallback signal)" {
        $plan = Get-AbrVariantPlan -SourceWidth 640 -SourceHeight 360
        @($plan).Count | Should -Be 1
        $plan[0].IsOriginal | Should -BeTrue
    }
    It "keeps native height for non-standard source and picks two strictly-lower rungs" {
        $plan = Get-AbrVariantPlan -SourceWidth 1422 -SourceHeight 800
        $plan.Height | Should -Be @(800, 720, 480)
    }
    It "caps original bitrate by the nearest rung at or above its height" {
        $plan = Get-AbrVariantPlan -SourceWidth 1422 -SourceHeight 800
        $plan[0].Maxrate | Should -Be '5000k'   # 1080 rung is nearest >= 800
    }
}
```

- [ ] **Step 2: Прогнать тесты — убедиться, что падают**

Run: `pwsh -NoProfile -Command "Invoke-Pester ./Tests/Hls-Converter.Tests.ps1 -Output Detailed"`
Expected: FAIL — `The term 'Get-AbrVariantPlan' is not recognized`.

- [ ] **Step 3: Реализовать функцию**

В `Modules/Hls-Converter.psm1` добавь перед `function Get-H264Level {` (строка ~705):

```powershell
function Get-AbrVariantPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][int]$SourceWidth,
        [Parameter(Mandatory)][int]$SourceHeight
    )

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
```

- [ ] **Step 4: Прогнать тесты — убедиться, что проходят**

Run: `pwsh -NoProfile -Command "Invoke-Pester ./Tests/Hls-Converter.Tests.ps1 -Output Detailed"`
Expected: PASS (6 новых тестов зелёные).

- [ ] **Step 5: Коммит**

```bash
git add Modules/Hls-Converter.psm1 Tests/Hls-Converter.Tests.ps1
git commit -m "feat: add Get-AbrVariantPlan resolution-ladder helper"
```

---

## Task 2: Параметр `-UseAbr` и промпт для фильмов

**Files:**
- Modify: `Convert.Single.ps1:9-11` (блок параметров)
- Modify: `Modules/Hls-Converter.psm1` — param-блоки `Invoke-HlsConversion` (~828) и `Invoke-HlsSingleWorkflow` (~1130); промпт после `Resolve-HlsMediaType` (~861); расчёт плана после warning'ов (~905)

- [ ] **Step 1: Добавить параметр в `Convert.Single.ps1`**

В `Convert.Single.ps1` в блоке `param(...)` после строки `[Nullable[bool]]$ReEncode,` (строка 10) добавь:

```powershell
    [Nullable[bool]]$UseAbr,
```

- [ ] **Step 2: Добавить параметр в оба param-блока модуля**

В `Modules/Hls-Converter.psm1`, в `function Invoke-HlsConversion` после `[Nullable[bool]]$ReEncode,` (строка ~828) добавь:

```powershell
        [Nullable[bool]]$UseAbr,
```

И идентично в `function Invoke-HlsSingleWorkflow` после её `[Nullable[bool]]$ReEncode,` (строка ~1130) добавь ту же строку:

```powershell
        [Nullable[bool]]$UseAbr,
```

(`Invoke-HlsSingleWorkflow` уже прозрачно пробрасывает `$PSBoundParameters` в `Invoke-HlsConversion`, отдельная логика проброса не нужна.)

- [ ] **Step 3: Промпт только для фильмов**

В `Invoke-HlsConversion` сразу после строки с `$mediaType = Resolve-HlsMediaType ...` (строка ~861) добавь:

```powershell
    $useAbr = $false
    if ($mediaType -eq 'movie') {
        $useAbr = Resolve-HlsBoolean -Value $UseAbr -PromptState $promptState -Prompt 'Enable ABR (multiple resolutions)?' -Default $false -NonInteractive:$NonInteractive
    }
```

- [ ] **Step 4: Расчёт плана вариантов и fallback**

В `Invoke-HlsConversion` после блока warning'ов `if ($is10bit) { Write-Warning ... }` (строка ~904) добавь:

```powershell
    $variantPlan = $null
    if ($useAbr) {
        $variantPlan = @(Get-AbrVariantPlan -SourceWidth ([int]$videoStream.width) -SourceHeight ([int]$videoStream.height))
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
```

- [ ] **Step 5: Убедиться, что модуль импортируется и старые тесты зелёные**

Run: `pwsh -NoProfile -Command "Invoke-Pester ./Tests/Hls-Converter.Tests.ps1 -Output Detailed"`
Expected: PASS (регрессий нет; ABR-ветка ffmpeg ещё не подключена — это Task 3).

- [ ] **Step 6: Коммит**

```bash
git add Convert.Single.ps1 Modules/Hls-Converter.psm1
git commit -m "feat: add -UseAbr parameter and movie-only ABR prompt"
```

---

## Task 3: ABR-ветка ffmpeg-аргументов

**Files:**
- Modify: `Modules/Hls-Converter.psm1` — hardsub-секция (сырой фильтр, ~938-946); `-vf` guard (строка 1030); ветка вывода (заменить/обернуть 1032-1066); `FfmpegArgs` в возвращаемых объектах (~1073 и ~1108)
- Test: `Tests/Hls-Converter.Tests.ps1`

- [ ] **Step 1: Написать падающий интеграционный тест**

Добавь в `Tests/Hls-Converter.Tests.ps1` внутри `InModuleScope Hls-Converter { ... }`:

```powershell
Context "ABR movie ffmpeg arguments (DryRun)" {
    BeforeEach {
        Mock Get-MediaStoragePlan { [pscustomobject]@{ Backend = 'minio' } }
        Mock Format-FilePath { param($Path) $Path }
        Mock Test-HlsPath { $true }
        Mock Get-HlsMediaInfo {
            [pscustomobject]@{ streams = @(
                [pscustomobject]@{ index = 0; codec_type = 'video'; codec_name = 'h264'; pix_fmt = 'yuv420p'; avg_frame_rate = '24/1'; r_frame_rate = '24/1'; width = 1920; height = 1080 },
                [pscustomobject]@{ index = 1; codec_type = 'audio'; codec_name = 'aac'; channel_layout = 'stereo'; channels = 2; bit_rate = '128000'; tags = [pscustomobject]@{ language = 'eng'; title = 'English' } }
            ) }
        }
    }

    It "copies the original and scales two lower rungs via var_stream_map" {
        $result = Invoke-HlsConversion -NameMovie 'film' -SourcePath 'X:\film.mkv' -OutputPath 'X:\out' `
            -S3Storage '1' -MediaType 'movie' -UseAbr $true -DryRun -NonInteractive -AutoConfirm
        $line = ($result.FfmpegArgs -join ' ')
        $line | Should -Match '-var_stream_map'
        $line | Should -Match 'split=2'
        $line | Should -Match 'scale=-2:720'
        $line | Should -Match 'scale=-2:480'
        $line | Should -Match '-c:v:0 copy'
        $line | Should -Match 'stream_%v\.m3u8'
    }

    It "re-encodes the original when re-encode is forced" {
        $result = Invoke-HlsConversion -NameMovie 'film' -SourcePath 'X:\film.mkv' -OutputPath 'X:\out' `
            -S3Storage '1' -MediaType 'movie' -UseAbr $true -ReEncode $true -DryRun -NonInteractive -AutoConfirm
        $line = ($result.FfmpegArgs -join ' ')
        $line | Should -Match 'split=3'
        $line | Should -Not -Match '-c:v:0 copy'
    }
}
```

- [ ] **Step 2: Прогнать — убедиться, что падает**

Run: `pwsh -NoProfile -Command "Invoke-Pester ./Tests/Hls-Converter.Tests.ps1 -Output Detailed"`
Expected: FAIL — `FfmpegArgs` отсутствует / нет `var_stream_map` (ABR-ветка ещё не реализована).

- [ ] **Step 3: Сохранить сырой фильтр субтитров для filter_complex**

В `Invoke-HlsConversion`, в internal-ветке hardsub, сразу после строки
`$hardsubFilter = "`"subtitles='${subsPathEscaped}:si=$subtitleOrdinal'`""` (строка ~939) добавь:

```powershell
                $hardsubFilterRaw = "subtitles='${subsPathEscaped}:si=$subtitleOrdinal'"
```

И в external-ветке hardsub, после строки
`$hardsubFilter = "`"subtitles='$subsPathEscaped'`""` (строка ~946) добавь:

```powershell
            $hardsubFilterRaw = "subtitles='$subsPathEscaped'"
```

Также объяви `$hardsubFilterRaw = $null` рядом с `$hardsubFilter = $null` (строка ~907), чтобы переменная всегда существовала:

```powershell
    $hardsubFilter = $null
    $hardsubFilterRaw = $null
```

- [ ] **Step 4: Не добавлять `-vf` в ABR-режиме**

Заменить строку 1030:

```powershell
    if ($useHardsub -and $hardsubFilter) { $ffmpegArgs += @('-vf', $hardsubFilter) }
```

на:

```powershell
    if (-not $useAbr -and $useHardsub -and $hardsubFilter) { $ffmpegArgs += @('-vf', $hardsubFilter) }
```

- [ ] **Step 5: Обернуть секцию вывода в `if ($useAbr) { ABR } else { существующее }`**

Замени весь блок строк **1032-1066** (от `if (-not $forceReencode) {` до строки с `$ffmpegArgs += @('-f', 'hls', ...)` включительно) на:

```powershell
    if ($useAbr) {
        # ABR: decode once, split/scale into variants, let ffmpeg write master.m3u8 via var_stream_map.
        if ($useHardsub) {
            $abrVideoCodec = 'libx264'; $abrPreset = 'medium'; $abrUseNvenc = $false
        }
        else {
            $abrVideoCodec = 'h264_nvenc'; $abrPreset = 'p4'; $abrUseNvenc = $true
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
                if ($abrUseNvenc) {
                    $videoCodecArgs += @("-c:v:$varIndex", $abrVideoCodec, "-rc:v:$varIndex", 'vbr', "-cq:v:$varIndex", $videoCrf, "-b:v:$varIndex", '0', "-maxrate:v:$varIndex", $variant.Maxrate, "-bufsize:v:$varIndex", $variant.Bufsize)
                }
                else {
                    $videoCodecArgs += @("-c:v:$varIndex", $abrVideoCodec, "-crf:v:$varIndex", $videoCrf, "-maxrate:v:$varIndex", $variant.Maxrate, "-bufsize:v:$varIndex", $variant.Bufsize)
                }
                $encIndex++
            }
            $varIndex++
        }

        $head = if ($useHardsub -and $hardsubFilterRaw) { "[0:v]$hardsubFilterRaw[base];[base]" } else { '[0:v]' }
        $filterComplex = $head + "split=$encIndex" + ($splitLabels -join '') + ';' + ($scaleFilters -join ';')

        # Audio: encoded once, shared by all variants through the 'aud' rendition group.
        $audioFilterArgs = @()
        if ($increaseVol) {
            $audioFilterArgs += @('-af', 'volume=3dB')
            $audioPlan.Copy = $false
            Write-Output 'Audio volume will be increased by 3dB and re-encoded.'
        }
        if ($audioPlan.Copy) {
            $audioCodecArgs = @('-c:a:0', 'copy')
            Write-Output 'Audio will be copied without re-encoding.'
        }
        else {
            $audioCodecArgs = @('-c:a:0', $audioPlan.Codec, '-b:a:0', $audioPlan.Bitrate)
            if ($audioPlan.ChannelCount) { $audioCodecArgs += @('-ac:a:0', [string]$audioPlan.ChannelCount) }
            Write-Output "Audio will be encoded as $($audioPlan.Codec)."
        }

        $vsmParts = @()
        for ($k = 0; $k -lt $varIndex; $k++) { $vsmParts += "v:$k,agroup:aud" }
        $vsmParts += 'a:0,agroup:aud,name:aud'
        $varStreamMap = $vsmParts -join ' '

        Write-Host 'Using HLS ABR output protocol.' -ForegroundColor Green
        $segmentPath = Join-Path $outputPath.Trim('"') 'segment_%v_%03d.ts'
        $playlistPath = Join-Path $outputPath.Trim('"') 'stream_%v.m3u8'

        $ffmpegArgs += @('-filter_complex', $filterComplex)
        $ffmpegArgs += $videoMaps
        $ffmpegArgs += @('-map', $selectedAudioSource.MapSpecifier)
        $ffmpegArgs += $videoCodecArgs
        $ffmpegArgs += @('-preset', $abrPreset, '-pix_fmt', $pixFmt, '-movflags', '+faststart', '-profile:v', 'main', '-level', $h264Level)
        $ffmpegArgs += $audioFilterArgs
        $ffmpegArgs += $audioCodecArgs
        $ffmpegArgs += @('-f', 'hls', '-hls_time', $hlsTime, '-hls_playlist_type', 'vod', '-hls_list_size', '0', '-master_pl_name', 'master.m3u8', '-hls_flags', 'independent_segments', '-hls_segment_type', 'mpegts', '-var_stream_map', $varStreamMap, '-hls_segment_filename', $segmentPath, $playlistPath)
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
```

- [ ] **Step 6: Добавить `FfmpegArgs` в возвращаемые объекты**

В DryRun-объекте (`return [pscustomobject]@{ ... }` под `if ($DryRun)`, строка ~1073) добавь строку в хэш перед закрывающей `}`:

```powershell
            FfmpegArgs = $ffmpegArgs
```

И в финальном success-объекте (`return [pscustomobject]@{ ... }` в конце функции, строка ~1108) добавь аналогично:

```powershell
        FfmpegArgs = $ffmpegArgs
```

- [ ] **Step 7: Прогнать все тесты — убедиться, что проходят**

Run: `pwsh -NoProfile -Command "Invoke-Pester ./Tests/Hls-Converter.Tests.ps1 -Output Detailed"`
Expected: PASS (юнит-тесты Task 1 + оба ABR-теста + существующие).

- [ ] **Step 8: Коммит**

```bash
git add Modules/Hls-Converter.psm1 Tests/Hls-Converter.Tests.ps1
git commit -m "feat: build ABR HLS ffmpeg args via filter_complex and var_stream_map"
```

---

## Task 4: Ручная проверка на реальном файле

**Files:** нет (проверка исполнением).

- [ ] **Step 1: Прогнать DryRun на настоящем 1080p-фильме и глазами проверить команду**

Run:
```bash
pwsh -NoProfile -File ./Convert.Single.ps1 -NameMovie test -SourcePath "<путь к 1080p.mkv>" -OutputPath "<пустая папка>" -MediaType movie -UseAbr $true -S3Storage 1 -DryRun -NonInteractive -AutoConfirm
```
Проверь в выводе «Command to execute»: есть `-filter_complex ...split=2...scale=-2:720...scale=-2:480`, `-var_stream_map`, `-c:v:0 copy`, вывод `stream_%v.m3u8` + `-master_pl_name master.m3u8`.

- [ ] **Step 2: Реальный прогон (без DryRun) на коротком клипе и проверка результата**

Run тот же вызов без `-DryRun`. После завершения проверь, что в выходной папке появились `master.m3u8`, `stream_0.m3u8`, `stream_1.m3u8`, `stream_2.m3u8` и сегменты `segment_0_*.ts` и т.д.

Run: `pwsh -NoProfile -Command "Get-Content '<out>/master.m3u8'"`
Expected: несколько `#EXT-X-STREAM-INF` с разными `RESOLUTION`/`BANDWIDTH`, ссылающихся на `stream_0/1/2.m3u8`.

> Если ffmpeg ругается на квотирование `-filter_complex`/`subtitles=...` под Windows (Start-Process), это `ponytail:` риск квотирования — поправить экранирование в `$filterComplex` и коммитнуть отдельно. При отсутствии hardsub граф без кавычек и обычно проходит как есть.

- [ ] **Step 3: Коммит (если понадобились правки квотирования)**

```bash
git add Modules/Hls-Converter.psm1
git commit -m "fix: correct filter_complex quoting for ABR on Windows"
```

---

## Task 5: Документация

**Files:**
- Modify: `README.md`
- Modify: `docs/codebase/architecture.md`

- [ ] **Step 1: Добавить описание ABR**

В `README.md` в раздел параметров/использования добавь строку про `-UseAbr` (только для `movie`): «оригинал + до 2 разрешений ниже по лестнице 2160/1440/1080/720/480/360; ffmpeg пишет `master.m3u8` через `var_stream_map`». В `docs/codebase/architecture.md` добавь абзац про `Get-AbrVariantPlan` и ABR-ветку `Invoke-HlsConversion`.

- [ ] **Step 2: Коммит**

```bash
git add README.md docs/codebase/architecture.md
git commit -m "docs: document ABR movie option"
```

---

## Self-review

- **Покрытие спеки:** §1 триггер/параметр → Task 2; §2 лестница/fallback → Task 1 + Task 2 Step 4; §3 битрейт-потолки → Task 1 (таблица) + Task 3 (пер-выход `-maxrate/-bufsize`); §4 ffmpeg/var_stream_map/аудио-группа/раскладка → Task 3; §5 copy-original vs re-encode → Task 3 Step 5 (`$copyOriginal`); §6 тест → Task 1 + Task 3. Ручная проверка исполнением → Task 4. Все пункты покрыты.
- **Placeholder-scan:** нет TBD/TODO; весь код приведён целиком.
- **Согласованность типов:** `Get-AbrVariantPlan` возвращает объекты с `Name/Height/IsOriginal/Maxrate/Bufsize` — именно эти поля читаются в Task 3. Параметр `-UseAbr [Nullable[bool]]` и локальная `$useAbr [bool]` (через `Resolve-HlsBoolean`) согласованы во всех трёх файлах.
