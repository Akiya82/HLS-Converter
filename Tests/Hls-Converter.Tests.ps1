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
    }
}
