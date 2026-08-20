$script:modulePath = Join-Path $PSScriptRoot '..\Modules\Hls-Converter.psm1'
$script:pathUtilitiesModulePath = Join-Path $PSScriptRoot '..\Modules\Path-Utilities.psm1'
Remove-Module Hls-Converter -ErrorAction SilentlyContinue
Remove-Module Path-Utilities -ErrorAction SilentlyContinue
Import-Module $script:pathUtilitiesModulePath -Force
Import-Module $script:modulePath -Force

Describe "Hls-Converter" {

    It "imports without relying on machine-specific absolute paths" {
        (Get-Command Invoke-HlsConversion -ErrorAction Stop).Source | Should -Be "Hls-Converter"
        (Get-Command Invoke-HlsSingleWorkflow -ErrorAction Stop).Source | Should -Be "Hls-Converter"
        (Get-Command Invoke-HlsQueueWorkflow -ErrorAction Stop).Source | Should -Be "Hls-Converter"
    }

    It "imports without unapproved verb warnings" {
        $modulePath = Join-Path $PSScriptRoot '..\Modules\Hls-Converter.psm1'
        Remove-Module Hls-Converter -ErrorAction SilentlyContinue
        $importOutput = Import-Module $modulePath -Force -Verbose 4>&1 | Out-String
        $module = Get-Module Hls-Converter

        $module | Should -Not -BeNullOrEmpty
        $importOutput | Should -Not -Match "does not include an approved verb"
        $importOutput | Should -Not -Match "unapproved verbs"
    }

    It "allows Test-HlsPath without a duplicate Debug parameter error" {
        { Test-HlsPath -Path 'D:\does-not-exist' } | Should -Not -Throw
    }

    It "allows Test-HlsPath to use the common Debug parameter" {
        { Test-HlsPath -Path 'D:\does-not-exist' -Debug } | Should -Not -Throw
    }

    InModuleScope Hls-Converter {
        BeforeAll {
            $script:mockMediaInfo = [pscustomobject]@{
                streams = @(
                    [pscustomobject]@{
                        index = 0
                        codec_type = 'video'
                        codec_name = 'h264'
                        pix_fmt = 'yuv420p'
                        avg_frame_rate = '24000/1001'
                        r_frame_rate = '24000/1001'
                        width = 1920
                        height = 1080
                    },
                    [pscustomobject]@{
                        index = 1
                        codec_type = 'audio'
                        codec_name = 'aac'
                        channel_layout = 'stereo'
                        channels = 2
                        tags = [pscustomobject]@{
                            language = 'jpn'
                            title = 'Japanese'
                        }
                    },
                    [pscustomobject]@{
                        index = 2
                        codec_type = 'audio'
                        codec_name = 'ac3'
                        channel_layout = '5.1(side)'
                        channels = 6
                        bit_rate = '640000'
                        tags = [pscustomobject]@{
                            language = 'rus'
                            title = 'Russian'
                        }
                    },
                    [pscustomobject]@{
                        index = 3
                        codec_type = 'subtitle'
                        codec_name = 'ass'
                        tags = [pscustomobject]@{
                            language = 'rus'
                        }
                    }
                )
                format = [pscustomobject]@{}
            }
        }

        Context "Read-HlsInput" {
            It "strips stray whitespace and quotes from pasted paths" {
                $state = New-HlsPromptState -InputQueue @(' D:\Temp\silent-witch\01 ', ' "\\host\share\file.mkv" ')
                Read-HlsInput -PromptState $state -Prompt 'path' | Should -Be 'D:\Temp\silent-witch\01'
                Read-HlsInput -PromptState $state -Prompt 'path' | Should -Be '\\host\share\file.mkv'
            }
        }

        Context "Get-EpisodeToken" {
            It "extracts the EPxx episode number, not a stray number like AAC2.0" {
                $t = Get-EpisodeToken 'Guimi.Zhi.Zhu.Tebie.Pian.Liewu.EP02.2026.1080p.WEB-DL.AAC2.0.x264-tG1R0.mkv'
                $t.EpisodeNumber | Should -Be '02'
            }
            It "ignores numbers inside release tags" {
                $b = Get-EpisodeToken 'Silent Witch - 01 [BDRip] [1xDUB, 2xMVO] [RUS+ENG Subs].mkv'
                $t = Get-EpisodeToken 'Silent Witch - 13 [BDRip] [1xDUB, 2xMVO] [RUS+ENG Subs].mkv'
                $b.EpisodeNumber | Should -Be '01'
                $t.EpisodeNumber | Should -Be '13'
                Build-OutputPath -BasePath 'D:\Temp\silent-witch\01' -BaseToken $b.Token -CurrentToken $t.Token -CurrentEpisodeNumber $t.EpisodeNumber |
                    Should -Be 'D:\Temp\silent-witch\13'
            }
            It "numbers the first folder from the episode, not from the typed leaf" {
                $b = Get-EpisodeToken 'Silent Witch - 09 [BDRip].mkv'
                Build-OutputPath -BasePath 'D:\Temp\silent-witch\01' -BaseToken $b.Token -CurrentToken $b.Token -CurrentEpisodeNumber $b.EpisodeNumber |
                    Should -Be 'D:\Temp\silent-witch\09'
            }
            It "gives distinct output folders per EPxx episode" {
                $b = Get-EpisodeToken 'Show.EP01.2026.mkv'
                $t = Get-EpisodeToken 'Show.EP03.2026.mkv'
                Build-OutputPath -BasePath 'E:\tmp\show\01' -BaseToken $b.Token -CurrentToken $t.Token -CurrentEpisodeNumber $t.EpisodeNumber |
                    Should -Be 'E:\tmp\show\03'
            }
        }

        Context "Get-AbrVariantPlan" {
            It "returns original plus two lower rungs for 1080p" {
                $plan = Get-AbrVariantPlan -SourceHeight 1080
                @($plan).Count | Should -Be 3
                $plan[0].IsOriginal | Should -BeTrue
                $plan.Height | Should -Be @(1080, 720, 480)
            }
            It "returns 720/480/360 for 720p" {
                $plan = Get-AbrVariantPlan -SourceHeight 720
                $plan.Height | Should -Be @(720, 480, 360)
            }
            It "returns only one lower rung for 480p" {
                $plan = Get-AbrVariantPlan -SourceHeight 480
                $plan.Height | Should -Be @(480, 360)
            }
            It "returns single-element plan for 360p (fallback signal)" {
                $plan = Get-AbrVariantPlan -SourceHeight 360
                @($plan).Count | Should -Be 1
                $plan[0].IsOriginal | Should -BeTrue
            }
            It "keeps native height and caps original bitrate for a non-standard source" {
                $plan = Get-AbrVariantPlan -SourceHeight 800
                $plan.Height | Should -Be @(800, 720, 480)
                $plan[0].Maxrate | Should -Be '5000k'
            }
            It "returns 2160/1440/1080 for 4K source" {
                $plan = Get-AbrVariantPlan -SourceHeight 2160
                $plan.Height | Should -Be @(2160, 1440, 1080)
            }
            It "returns 1440/1080/720 for 1440p source" {
                $plan = Get-AbrVariantPlan -SourceHeight 1440
                $plan.Height | Should -Be @(1440, 1080, 720)
            }
            It "clamps oversized source to the top rung cap" {
                $plan = Get-AbrVariantPlan -SourceHeight 4320
                $plan.Height | Should -Be @(4320, 2160, 1440)
                $plan[0].Maxrate | Should -Be '16000k'
            }
        }

        It "formats ffmpeg argument paths with quotes only when needed" {
            Mock Convert-PathForFFmpegExec { param($Path) $Path }

            Format-FfmpegArgumentPath 'D:\video.mkv' | Should -Be 'D:\video.mkv'
            Format-FfmpegArgumentPath 'D:\Video Files\demo.mkv' | Should -Be '"D:\Video Files\demo.mkv"'
            Format-FfmpegArgumentPath '"D:\Video Files\demo.mkv"' | Should -Be '"D:\Video Files\demo.mkv"'
        }

        It "normalizes media names for similarity matching" {
            ConvertTo-NormalizedName 'My.Show_S01E02 [1080p].mkv' | Should -Be 'my show s e p'
        }

        It "converts episode numbers only from valid numeric values" {
            ConvertTo-EpisodeNumber '007' | Should -Be 7
            ConvertTo-EpisodeNumber '' | Should -Be $null
            ConvertTo-EpisodeNumber 'E07' | Should -Be $null
        }

        It "runs the single-item workflow through the shared conversion/upload pipeline" {
            Mock Invoke-HlsConversion {
                @(
                    "status"
                    [pscustomobject]@{
                        PSTypeName = "HlsConvertResult"
                        Success = $true
                        SourcePath = "D:\input\demo.mkv"
                        StoragePlan = [pscustomobject]@{
                            Backend = "minio"
                            OutputPath = "D:\out"
                            UploadPath = "media/series/demo"
                            TargetPath = "media/series/demo"
                            S3Storage = "1"
                            ClientExecutablePath = "C:\Tools\mc.exe"
                        }
                    }
                )
            }

            Mock Invoke-MediaStorageUpload {
                [pscustomobject]@{
                    PSTypeName = "HlsUploadResult"
                    Success = $true
                    CommandLine = '"C:\Tools\mc.exe" cp --recursive D:\out media/series/demo'
                }
            }

            $result = Invoke-HlsSingleWorkflow -NameMovie "demo" -SourcePath "D:\input\demo.mkv" -OutputPath "D:\out" -S3Storage "1" -MediaType "series" -DryRun -NonInteractive

            $result.Success | Should -Be $true
            Assert-MockCalled Invoke-HlsConversion -Exactly 1
            Assert-MockCalled Invoke-MediaStorageUpload -Exactly 1
        }

        It "does not emit interactive track lists into the conversion output stream" {
            Mock Get-HlsMediaInfo { $script:mockMediaInfo }
            Mock Get-MediaStoragePlan {
                [pscustomobject]@{
                    Backend = "minio"
                    OutputPath = "D:\out"
                    UploadPath = "media/series/demo"
                    TargetPath = "media/series/demo"
                    S3Storage = "1"
                }
            }
            Mock Convert-PathForFFmpegExec { param($Path) $Path }
            Mock Convert-PathForFFmpegSubtitle { param($Path) 'D\\video.mkv' }
            Mock Format-FilePath { param($Path) $Path }
            Mock Read-HlsInput {
                if ($Prompt -eq 'Enter subtitle index') { return '3' }
                if ($Prompt -eq 'Enter audio index (Enter = auto)') { return '2' }
                if ($Prompt -like 'Transcode AC3 audio to AAC?*') { return 'n' }
                throw "Unexpected prompt: $Prompt"
            }

            $result = @(Invoke-HlsConversion `
                -NameMovie 'demo' `
                -SourcePath 'D:\video.mkv' `
                -OutputPath 'D:\out' `
                -S3Storage '1' `
                -MediaType 'series' `
                -ReEncode $true `
                -IncreaseVol $false `
                -UseExternalAudio $false `
                -UseHardsub $true `
                -SubtitleSource 'internal' `
                -DryRun)

            ($result | Where-Object { $_ -is [string] -and $_ -like 'Index *' }).Count | Should -Be 0
        }

        It "runs conversion past the output path existence check without Test-HlsPath binding errors" {
            $outputPath = Join-Path $TestDrive 'existing-output'
            New-Item -ItemType Directory -Path $outputPath -Force | Out-Null

            Mock Get-HlsMediaInfo { $script:mockMediaInfo }
            Mock Get-MediaStoragePlan {
                [pscustomobject]@{
                    Backend = "minio"
                    OutputPath = $outputPath
                    UploadPath = "media/series/demo"
                    TargetPath = "media/series/demo"
                    S3Storage = "1"
                }
            }
            Mock Convert-PathForFFmpegExec { param($Path) $Path }
            Mock Format-FilePath { param($Path) $Path }
            Mock Read-HlsYesNo { $true }
            Mock Start-Process { [pscustomobject]@{ ExitCode = 0 } }

            $result = Invoke-HlsConversion `
                -NameMovie 'demo' `
                -SourcePath 'D:\video.mkv' `
                -OutputPath $outputPath `
                -S3Storage '1' `
                -MediaType 'series' `
                -ReEncode $false `
                -IncreaseVol $false `
                -UseExternalAudio $false `
                -UseHardsub $false `
                -AutoConfirm `
                -NonInteractive

            ($result | Where-Object { $_.PSTypeNames -contains 'HlsConvertResult' } | Select-Object -Last 1).Success | Should -Be $true
        }

        It "keeps default AC3 copy behavior when AC3 to AAC transcoding is not requested" {
            Mock Get-HlsMediaInfo { $script:mockMediaInfo }
            Mock Get-MediaStoragePlan {
                [pscustomobject]@{
                    Backend = "minio"
                    OutputPath = "D:\out"
                    UploadPath = "media/series/demo"
                    TargetPath = "media/series/demo"
                    S3Storage = "1"
                }
            }
            Mock Convert-PathForFFmpegExec { param($Path) $Path }
            Mock Format-FilePath { param($Path) $Path }
            Mock Write-Host {}

            $result = @(Invoke-HlsConversion `
                -NameMovie 'demo' `
                -SourcePath 'D:\video.mkv' `
                -OutputPath 'D:\out' `
                -S3Storage '1' `
                -MediaType 'series' `
                -ReEncode $false `
                -IncreaseVol $false `
                -UseExternalAudio $false `
                -InternalAudioIndex 2 `
                -UseHardsub $false `
                -DryRun `
                -NonInteractive)

            $result | Should -Contain 'Audio will be copied without re-encoding.'
            Assert-MockCalled Write-Host -Exactly 1 -ParameterFilter { $Object -like 'ffmpeg * -c:a:0 copy*' }
        }

        It "transcodes internal AC3 to AAC when requested and preserves channel count" {
            Mock Get-HlsMediaInfo { $script:mockMediaInfo }
            Mock Get-MediaStoragePlan {
                [pscustomobject]@{
                    Backend = "minio"
                    OutputPath = "D:\out"
                    UploadPath = "media/series/demo"
                    TargetPath = "media/series/demo"
                    S3Storage = "1"
                }
            }
            Mock Convert-PathForFFmpegExec { param($Path) $Path }
            Mock Format-FilePath { param($Path) $Path }
            Mock Write-Host {}

            $result = @(Invoke-HlsConversion `
                -NameMovie 'demo' `
                -SourcePath 'D:\video.mkv' `
                -OutputPath 'D:\out' `
                -S3Storage '1' `
                -MediaType 'series' `
                -ReEncode $false `
                -IncreaseVol $false `
                -UseExternalAudio $false `
                -InternalAudioIndex 2 `
                -TranscodeAc3ToAac `
                -UseHardsub $false `
                -DryRun `
                -NonInteractive)

            $result | Should -Contain 'AC3 audio from internal audio stream index 2 will be transcoded to AAC because -TranscodeAc3ToAac was requested.'
            $result | Should -Contain 'Audio will be encoded as aac.'
            Assert-MockCalled Write-Host -Exactly 1 -ParameterFilter {
                $Object -like 'ffmpeg * -c:a:0 aac*' -and
                $Object -like '* -b:a:0 640k *' -and
                $Object -like '* -ac:a:0 6 *' -and
                $Object -notlike '*aac_channel_layout*'
            }
        }

        It "asks whether to transcode AC3 to AAC only when the selected interactive source is AC3" {
            Mock Get-HlsMediaInfo { $script:mockMediaInfo }
            Mock Get-MediaStoragePlan {
                [pscustomobject]@{
                    Backend = "minio"
                    OutputPath = "D:\out"
                    UploadPath = "media/series/demo"
                    TargetPath = "media/series/demo"
                    S3Storage = "1"
                }
            }
            Mock Convert-PathForFFmpegExec { param($Path) $Path }
            Mock Format-FilePath { param($Path) $Path }
            Mock Read-HlsYesNo {
                if ($Prompt -eq 'Transcode AC3 audio to AAC?') {
                    return $true
                }

                throw "Unexpected yes/no prompt: $Prompt"
            }
            Mock Write-Host {}

            $result = @(Invoke-HlsConversion `
                -NameMovie 'demo' `
                -SourcePath 'D:\video.mkv' `
                -OutputPath 'D:\out' `
                -S3Storage '1' `
                -MediaType 'series' `
                -ReEncode $false `
                -IncreaseVol $false `
                -UseExternalAudio $false `
                -InternalAudioIndex 2 `
                -UseHardsub $false `
                -DryRun)

            $result | Should -Contain 'AC3 audio from internal audio stream index 2 will be transcoded to AAC because -TranscodeAc3ToAac was requested.'
            Assert-MockCalled Read-HlsYesNo -Exactly 1 -ParameterFilter { $Prompt -eq 'Transcode AC3 audio to AAC?' }
        }

        It "does not ask about AC3 to AAC when the selected audio is not AC3" {
            Mock Get-HlsMediaInfo { $script:mockMediaInfo }
            Mock Get-MediaStoragePlan {
                [pscustomobject]@{
                    Backend = "minio"
                    OutputPath = "D:\out"
                    UploadPath = "media/series/demo"
                    TargetPath = "media/series/demo"
                    S3Storage = "1"
                }
            }
            Mock Convert-PathForFFmpegExec { param($Path) $Path }
            Mock Format-FilePath { param($Path) $Path }
            Mock Read-HlsYesNo { throw "Unexpected yes/no prompt: $Prompt" }
            Mock Write-Host {}

            $result = @(Invoke-HlsConversion `
                -NameMovie 'demo' `
                -SourcePath 'D:\video.mkv' `
                -OutputPath 'D:\out' `
                -S3Storage '1' `
                -MediaType 'series' `
                -ReEncode $false `
                -IncreaseVol $false `
                -UseExternalAudio $false `
                -InternalAudioIndex 1 `
                -UseHardsub $false `
                -DryRun)

            $result | Should -Contain 'Audio will be copied without re-encoding.'
            Assert-MockCalled Read-HlsYesNo -Exactly 0 -ParameterFilter { $Prompt -eq 'Transcode AC3 audio to AAC?' }
        }

        It "re-encodes AC3 to AAC when volume increase is enabled and transcoding is requested" {
            Mock Get-HlsMediaInfo { $script:mockMediaInfo }
            Mock Get-MediaStoragePlan {
                [pscustomobject]@{
                    Backend = "minio"
                    OutputPath = "D:\out"
                    UploadPath = "media/series/demo"
                    TargetPath = "media/series/demo"
                    S3Storage = "1"
                }
            }
            Mock Convert-PathForFFmpegExec { param($Path) $Path }
            Mock Format-FilePath { param($Path) $Path }
            Mock Write-Host {}

            $result = @(Invoke-HlsConversion `
                -NameMovie 'demo' `
                -SourcePath 'D:\video.mkv' `
                -OutputPath 'D:\out' `
                -S3Storage '1' `
                -MediaType 'series' `
                -ReEncode $false `
                -IncreaseVol $true `
                -UseExternalAudio $false `
                -InternalAudioIndex 2 `
                -TranscodeAc3ToAac `
                -UseHardsub $false `
                -DryRun `
                -NonInteractive)

            $result | Should -Contain 'Audio volume will be increased by 3dB and re-encoded.'
            $result | Should -Contain 'Audio will be encoded as aac.'
            Assert-MockCalled Write-Host -Exactly 1 -ParameterFilter { $Object -like 'ffmpeg * -af volume=3dB * -c:a:0 aac*' }
        }

        It "uses external audio metadata for AC3 to AAC decisions" {
            $externalAudioInfo = [pscustomobject]@{
                streams = @(
                    [pscustomobject]@{
                        index = 0
                        codec_type = 'audio'
                        codec_name = 'ac3'
                        channel_layout = '5.1(side)'
                        channels = 6
                        tags = [pscustomobject]@{
                            language = 'eng'
                            title = 'External'
                        }
                    }
                )
                format = [pscustomobject]@{}
            }

            Mock Get-HlsMediaInfo {
                if ($SourcePath -eq 'D:\external.ac3') {
                    return $externalAudioInfo
                }

                return $script:mockMediaInfo
            }
            Mock Get-MediaStoragePlan {
                [pscustomobject]@{
                    Backend = "minio"
                    OutputPath = "D:\out"
                    UploadPath = "media/series/demo"
                    TargetPath = "media/series/demo"
                    S3Storage = "1"
                }
            }
            Mock Convert-PathForFFmpegExec { param($Path) $Path }
            Mock Format-FilePath { param($Path) $Path }
            Mock Write-Host {}

            $result = @(Invoke-HlsConversion `
                -NameMovie 'demo' `
                -SourcePath 'D:\video.mkv' `
                -OutputPath 'D:\out' `
                -S3Storage '1' `
                -MediaType 'series' `
                -ReEncode $false `
                -IncreaseVol $false `
                -UseExternalAudio $true `
                -ExternalAudioPath 'D:\external.ac3' `
                -TranscodeAc3ToAac `
                -UseHardsub $false `
                -DryRun `
                -NonInteractive)

            $result | Should -Contain "AC3 audio from external audio file 'D:\external.ac3' will be transcoded to AAC because -TranscodeAc3ToAac was requested."
            Assert-MockCalled Write-Host -Exactly 1 -ParameterFilter {
                $Object -like 'ffmpeg * -i D:\external.ac3 * -c:a:0 aac*' -and
                $Object -like '* -b:a:0 384k *' -and
                $Object -like '* -ac:a:0 6 *'
            }
        }

        It "asks which external audio track to use and maps the chosen one" {
            $externalAudioInfo = [pscustomobject]@{
                streams = @(
                    [pscustomobject]@{
                        index = 0
                        codec_type = 'audio'
                        codec_name = 'aac'
                        channel_layout = 'stereo'
                        channels = 2
                        tags = [pscustomobject]@{ language = 'jpn'; title = 'Japanese' }
                    },
                    [pscustomobject]@{
                        index = 1
                        codec_type = 'audio'
                        codec_name = 'ac3'
                        channel_layout = '5.1(side)'
                        channels = 6
                        bit_rate = '640000'
                        tags = [pscustomobject]@{ language = 'rus'; title = 'Russian' }
                    }
                )
                format = [pscustomobject]@{}
            }

            Mock Get-HlsMediaInfo {
                if ($SourcePath -eq 'D:\external.mka') { return $externalAudioInfo }
                return $script:mockMediaInfo
            }
            Mock Get-MediaStoragePlan { [pscustomobject]@{ Backend = 'minio' } }
            Mock Convert-PathForFFmpegExec { param($Path) $Path }
            Mock Format-FilePath { param($Path) $Path }
            Mock Write-Host {}
            Mock Read-HlsInput {
                if ($Prompt -eq 'Enter external audio index (Enter = auto)') { return '1' }
                if ($Prompt -like 'Transcode AC3 audio to AAC?*') { return 'n' }
                throw "Unexpected prompt: $Prompt"
            }

            $result = @(Invoke-HlsConversion `
                -NameMovie 'demo' `
                -SourcePath 'D:\video.mkv' `
                -OutputPath 'D:\out' `
                -S3Storage '1' `
                -MediaType 'series' `
                -ReEncode $false `
                -IncreaseVol $false `
                -UseExternalAudio $true `
                -ExternalAudioPath 'D:\external.mka' `
                -UseHardsub $false `
                -DryRun)

            $convertResult = $result | Where-Object { $_ -is [psobject] -and $_.PSTypeNames -contains 'HlsConvertResult' } | Select-Object -Last 1
            ($convertResult.FfmpegArgs -join ' ') | Should -BeLike '* -map 1:a:1 *'
            Assert-MockCalled Read-HlsInput -Exactly 1 -ParameterFilter { $Prompt -eq 'Enter external audio index (Enter = auto)' }
        }

        It "keeps non AC3 audio behavior unchanged when AC3 to AAC transcoding is requested" {
            Mock Get-HlsMediaInfo { $script:mockMediaInfo }
            Mock Get-MediaStoragePlan {
                [pscustomobject]@{
                    Backend = "minio"
                    OutputPath = "D:\out"
                    UploadPath = "media/series/demo"
                    TargetPath = "media/series/demo"
                    S3Storage = "1"
                }
            }
            Mock Convert-PathForFFmpegExec { param($Path) $Path }
            Mock Format-FilePath { param($Path) $Path }
            Mock Write-Host {}

            $result = @(Invoke-HlsConversion `
                -NameMovie 'demo' `
                -SourcePath 'D:\video.mkv' `
                -OutputPath 'D:\out' `
                -S3Storage '1' `
                -MediaType 'series' `
                -ReEncode $false `
                -IncreaseVol $false `
                -UseExternalAudio $false `
                -InternalAudioIndex 1 `
                -TranscodeAc3ToAac `
                -UseHardsub $false `
                -DryRun `
                -NonInteractive)

            $result | Should -Contain 'Audio will be copied without re-encoding.'
            Assert-MockCalled Write-Host -Exactly 1 -ParameterFilter { $Object -like 'ffmpeg * -c:a:0 copy*' }
        }

        It "passes AC3 to AAC queue settings through per episode conversion inputs" {
            $queueFolder = Join-Path $TestDrive 'queue'
            $outputBase = Join-Path $TestDrive 'out'
            New-Item -ItemType Directory -Path $queueFolder -Force | Out-Null
            New-Item -ItemType Directory -Path $outputBase -Force | Out-Null
            $episodeOne = Join-Path $queueFolder 'show.s01e01.mkv'
            $episodeTwo = Join-Path $queueFolder 'show.s01e02.mkv'
            $audioOne = Join-Path $queueFolder 'show.s01e01.ac3'
            $audioTwo = Join-Path $queueFolder 'show.s01e02.ac3'
            New-Item -ItemType File -Path $episodeOne -Force | Out-Null
            New-Item -ItemType File -Path $episodeTwo -Force | Out-Null
            New-Item -ItemType File -Path $audioOne -Force | Out-Null
            New-Item -ItemType File -Path $audioTwo -Force | Out-Null

            Mock Get-HlsMediaInfo { $script:mockMediaInfo }
            Mock Invoke-HlsConversion {
                [pscustomobject]@{
                    PSTypeName = 'HlsConvertResult'
                    Success = $true
                    SourcePath = $SourcePath
                    StoragePlan = [pscustomobject]@{
                        Backend = 'minio'
                        OutputPath = $OutputPath
                        UploadPath = 'media/series/demo'
                        TargetPath = 'media/series/demo'
                        S3Storage = '1'
                    }
                }
            }
            Mock Start-UploadJob {
                [pscustomobject]@{
                    Job = [pscustomobject]@{
                        Id = 1
                        State = 'Completed'
                    }
                    Backend = 'minio'
                    TargetPath = 'media/series/demo'
                }
            }
            Mock Receive-CompletedUploadJob {
                $UploadJobs.Clear()
                @()
            }
            Mock Wait-ForUploadSlot { @() }
            Mock Read-HlsYesNo {
                if ($Prompt -like 'Continue with this queue?*') {
                    return $true
                }

                return $false
            }
            Mock Read-HlsChoice {
                if ($Prompt -like 'Audio source:*') {
                    return '1'
                }

                return $Default
            }
            Mock Read-HlsInput {
                if ($Prompt -eq 'Enter the external audio file for the first episode') {
                    return $audioOne
                }

                throw "Unexpected prompt: $Prompt"
            }
            Mock Write-Host {}

            Invoke-HlsQueueWorkflow `
                -FirstVideoPath $episodeOne `
                -OutputPath $outputBase `
                -NameMovie 'demo' `
                -S3Storage '1' `
                -MediaType 'series' `
                -TranscodeAc3ToAac `
                -NonInteractive `
                -DryRun | Out-Null

            Assert-MockCalled Invoke-HlsConversion -Exactly 1 -ParameterFilter {
                $SourcePath -eq $episodeOne -and $ExternalAudioPath -eq $audioOne -and $TranscodeAc3ToAac
            }
            Assert-MockCalled Invoke-HlsConversion -Exactly 1 -ParameterFilter {
                $SourcePath -eq $episodeTwo -and $ExternalAudioPath -eq $audioTwo -and $TranscodeAc3ToAac
            }
        }

        It "asks once for the external audio track and reuses it for every queue item" {
            $queueFolder = Join-Path $TestDrive 'queue-audio'
            $outputBase = Join-Path $TestDrive 'out-audio'
            New-Item -ItemType Directory -Path $queueFolder -Force | Out-Null
            New-Item -ItemType Directory -Path $outputBase -Force | Out-Null
            $episodeOne = Join-Path $queueFolder 'show.s01e01.mkv'
            $episodeTwo = Join-Path $queueFolder 'show.s01e02.mkv'
            $audioOne = Join-Path $queueFolder 'show.s01e01.mka'
            $audioTwo = Join-Path $queueFolder 'show.s01e02.mka'
            New-Item -ItemType File -Path $episodeOne -Force | Out-Null
            New-Item -ItemType File -Path $episodeTwo -Force | Out-Null
            New-Item -ItemType File -Path $audioOne -Force | Out-Null
            New-Item -ItemType File -Path $audioTwo -Force | Out-Null

            Mock Get-HlsMediaInfo { $script:mockMediaInfo }
            Mock Invoke-HlsConversion {
                [pscustomobject]@{
                    PSTypeName = 'HlsConvertResult'
                    Success = $true
                    SourcePath = $SourcePath
                    StoragePlan = [pscustomobject]@{ Backend = 'minio'; OutputPath = $OutputPath }
                }
            }
            Mock Start-UploadJob {
                [pscustomobject]@{
                    Job = [pscustomobject]@{ Id = 1; State = 'Completed' }
                    Backend = 'minio'
                    TargetPath = 'media/series/demo'
                }
            }
            Mock Receive-CompletedUploadJob {
                $UploadJobs.Clear()
                @()
            }
            Mock Wait-ForUploadSlot { @() }
            Mock Read-HlsYesNo { $Prompt -like 'Continue with this queue?*' }
            Mock Read-HlsChoice {
                if ($Prompt -like 'Audio source:*') { return '1' }
                return $Default
            }
            Mock Read-HlsInput {
                if ($Prompt -eq 'Enter the external audio file for the first episode') { return $audioOne }
                if ($Prompt -eq 'Enter external audio index (Enter = auto)') { return '1' }
                throw "Unexpected prompt: $Prompt"
            }
            Mock Write-Host {}

            Invoke-HlsQueueWorkflow `
                -FirstVideoPath $episodeOne `
                -OutputPath $outputBase `
                -NameMovie 'demo' `
                -S3Storage '1' `
                -MediaType 'series' `
                -TranscodeAc3ToAac `
                -DryRun | Out-Null

            Assert-MockCalled Read-HlsInput -Exactly 1 -ParameterFilter { $Prompt -eq 'Enter external audio index (Enter = auto)' }
            Assert-MockCalled Invoke-HlsConversion -Exactly 1 -ParameterFilter {
                $SourcePath -eq $episodeOne -and $ExternalAudioPath -eq $audioOne -and $ExternalAudioIndex -eq 1
            }
            Assert-MockCalled Invoke-HlsConversion -Exactly 1 -ParameterFilter {
                $SourcePath -eq $episodeTwo -and $ExternalAudioPath -eq $audioTwo -and $ExternalAudioIndex -eq 1
            }
        }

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
                $result = Invoke-HlsConversion -NameMovie 'film' -SourcePath 'D:\film.mkv' -OutputPath 'D:\out' `
                    -S3Storage '1' -MediaType 'movie' -UseAbr $true -ReEncode $false -IncreaseVol $false -UseExternalAudio $false -UseHardsub $false `
                    -DryRun -NonInteractive -AutoConfirm
                $line = ($result.FfmpegArgs -join ' ')
                $line | Should -Match '-var_stream_map'
                $line | Should -Match 'split=2'
                $line | Should -Match 'scale=-2:720'
                $line | Should -Match 'scale=-2:480'
                $line | Should -Match '-c:v:0 copy'
                $line | Should -Match 'stream_%v\.m3u8'
                # Encoder options are per-output (never global), so the copied original is not
                # handed -profile:v main (which ffmpeg rejects on a copied stream).
                $line | Should -Match '-profile:v:1 main'
                $line | Should -Not -Match '-profile:v main'
                # var_stream_map has spaces between entries; it must be quote-wrapped or
                # Start-Process splits it into separate argv tokens and ffmpeg fails.
                $vidx = [array]::IndexOf($result.FfmpegArgs, '-var_stream_map')
                $vsm = [string]$result.FfmpegArgs[$vidx + 1]
                $vsm.StartsWith('"') | Should -BeTrue
                $vsm.EndsWith('"') | Should -BeTrue
                # Audio is muxed into every variant (v:N,a:N), not shared via a rendition
                # group, because VRChat / AVPro players ignore EXT-X-MEDIA audio groups.
                $vsm | Should -Match 'v:0,a:0'
                $vsm | Should -Match 'v:1,a:1'
                $vsm | Should -Not -Match 'agroup'
                $line | Should -Match '-c:a:1'
            }

            It "re-encodes the original when re-encode is forced" {
                $result = Invoke-HlsConversion -NameMovie 'film' -SourcePath 'D:\film.mkv' -OutputPath 'D:\out' `
                    -S3Storage '1' -MediaType 'movie' -UseAbr $true -ReEncode $true -IncreaseVol $false -UseExternalAudio $false -UseHardsub $false `
                    -DryRun -NonInteractive -AutoConfirm
                $line = ($result.FfmpegArgs -join ' ')
                $line | Should -Match 'split=3'
                $line | Should -Not -Match '-c:v:0 copy'
            }

            It "quote-wraps the filter_complex when hardsub is combined with ABR" {
                $result = Invoke-HlsConversion -NameMovie 'film' -SourcePath 'D:\film.mkv' -OutputPath 'D:\out' `
                    -S3Storage '1' -MediaType 'movie' -UseAbr $true -ReEncode $false -IncreaseVol $false -UseExternalAudio $false `
                    -UseHardsub $true -SubtitleSource 'external' -ExternalSubtitlesPath 'D:\My Subs\track.srt' `
                    -DryRun -NonInteractive -AutoConfirm
                $idx = [array]::IndexOf($result.FfmpegArgs, '-filter_complex')
                $idx | Should -BeGreaterThan -1
                $fc = [string]$result.FfmpegArgs[$idx + 1]
                $fc.StartsWith('"') | Should -BeTrue
                $fc.EndsWith('"') | Should -BeTrue
                $fc | Should -Match 'subtitles='
                $fc | Should -Match 'split=3'
            }

            It "adds the volume filter when increaseVol is combined with ABR" {
                $result = Invoke-HlsConversion -NameMovie 'film' -SourcePath 'D:\film.mkv' -OutputPath 'D:\out' `
                    -S3Storage '1' -MediaType 'movie' -UseAbr $true -ReEncode $false -IncreaseVol $true -UseExternalAudio $false -UseHardsub $false `
                    -DryRun -NonInteractive -AutoConfirm
                $line = ($result.FfmpegArgs -join ' ')
                $line | Should -Match '-filter:a:0 volume=3dB'
                $line | Should -Match '-var_stream_map'
            }

            It "ignores UseAbr for non-movie media types" {
                $result = Invoke-HlsConversion -NameMovie 'show' -SourcePath 'D:\show.mkv' -OutputPath 'D:\out' `
                    -S3Storage '1' -MediaType 'series' -UseAbr $true -ReEncode $false -IncreaseVol $false -UseExternalAudio $false -UseHardsub $false `
                    -DryRun -NonInteractive -AutoConfirm
                $line = ($result.FfmpegArgs -join ' ')
                $line | Should -Not -Match '-var_stream_map'
                $line | Should -Match 'stream\.m3u8'
            }

            It "falls back to single-resolution output when the source has no lower rung" {
                Mock Get-HlsMediaInfo {
                    [pscustomobject]@{ streams = @(
                        [pscustomobject]@{ index = 0; codec_type = 'video'; codec_name = 'h264'; pix_fmt = 'yuv420p'; avg_frame_rate = '24/1'; r_frame_rate = '24/1'; width = 640; height = 360 },
                        [pscustomobject]@{ index = 1; codec_type = 'audio'; codec_name = 'aac'; channel_layout = 'stereo'; channels = 2; bit_rate = '128000'; tags = [pscustomobject]@{ language = 'eng'; title = 'English' } }
                    ) }
                }
                $result = Invoke-HlsConversion -NameMovie 'film' -SourcePath 'D:\film.mkv' -OutputPath 'D:\out' `
                    -S3Storage '1' -MediaType 'movie' -UseAbr $true -ReEncode $false -IncreaseVol $false -UseExternalAudio $false -UseHardsub $false `
                    -DryRun -NonInteractive -AutoConfirm
                $line = ($result.FfmpegArgs -join ' ')
                $line | Should -Not -Match '-var_stream_map'
                $line | Should -Match 'stream\.m3u8'
            }
        }
    }
}
