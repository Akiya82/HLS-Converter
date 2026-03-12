$modulePath = Join-Path $PSScriptRoot '..\Modules\Media-Storage.psm1'
Remove-Module Media-Storage -ErrorAction SilentlyContinue
Import-Module $modulePath -Force

Describe "Media-Storage" {
    InModuleScope Media-Storage {
        Context "Resolve-MediaStoragePlan" {
            It "resolves a minio plan with client path and target path" {
                Mock Resolve-MinioClientPath { "C:\Tools\mc.exe" }

                $storagePlan = Get-MediaStoragePlan -NameMovie "demo" -OutputPath "D:\out\01" -MediaType "series" -S3Storage "1" -BucketName "demo-bucket" -StorageAlias "media"
                $resolvedPlan = Resolve-MediaStoragePlan -StoragePlan $storagePlan

                $resolvedPlan.Backend | Should -Be "minio"
                $resolvedPlan.ClientExecutablePath | Should -Be "C:\Tools\mc.exe"
                $resolvedPlan.TargetPath | Should -Be "media/series/demo"
            }
        }

        Context "Invoke-MediaUploadWorker" {
            It "returns a standardized successful result for the MinIO backend" {
                Mock SyncBucketFiles {
                    [pscustomobject]@{
                        Success = $true
                        ExitCode = 0
                        CommandLine = '"C:\Tools\mc.exe" cp --recursive D:\out media/series/demo'
                        StartedAt = Get-Date
                        FinishedAt = Get-Date
                        ErrorMessage = $null
                    }
                }

                $storagePlan = [pscustomobject]@{
                    OutputPath = "D:\out"
                    UploadPath = "media/series/demo"
                    TargetPath = "media/series/demo"
                    Backend = "minio"
                    S3Storage = "1"
                    ClientExecutablePath = "C:\Tools\mc.exe"
                }

                $result = Invoke-MediaUploadWorker -StoragePlan $storagePlan -Episode "01" -SourcePath "D:\input\01.mkv"

                ($result.PSTypeNames -contains "HlsUploadResult") | Should -Be $true
                $result.Success | Should -Be $true
                $result.Backend | Should -Be "minio"
                $result.TargetPath | Should -Be "media/series/demo"
                Assert-MockCalled SyncBucketFiles -Exactly 1 -ParameterFilter {
                    $ClientExecutablePath -eq "C:\Tools\mc.exe"
                }
            }

            It "surfaces MinIO upload failure without throwing" {
                Mock SyncBucketFiles {
                    [pscustomobject]@{
                        Success = $false
                        ExitCode = 12
                        CommandLine = '"C:\Tools\mc.exe" cp --recursive D:\out media/series/demo'
                        StartedAt = Get-Date
                        FinishedAt = Get-Date
                        ErrorMessage = "mc upload завершился с ошибкой."
                    }
                }

                $storagePlan = [pscustomobject]@{
                    OutputPath = "D:\out"
                    UploadPath = "media/series/demo"
                    TargetPath = "media/series/demo"
                    Backend = "minio"
                    S3Storage = "1"
                    ClientExecutablePath = "C:\Tools\mc.exe"
                }

                $result = Invoke-MediaUploadWorker -StoragePlan $storagePlan -Episode "01" -SourcePath "D:\input\01.mkv"

                $result.Success | Should -Be $false
                $result.ExitCode | Should -Be 12
                $result.ErrorMessage | Should -Match "mc upload"
            }

            It "supports an offline dry-run for MinIO" {
                Mock SyncBucketFiles {
                    [pscustomobject]@{
                        Success = $true
                        ExitCode = 0
                        CommandLine = '"C:\Tools\mc.exe" cp --recursive D:\out media/series/demo'
                        StartedAt = Get-Date
                        FinishedAt = Get-Date
                        ErrorMessage = $null
                    }
                }

                $storagePlan = [pscustomobject]@{
                    OutputPath = "D:\out"
                    UploadPath = "media/series/demo"
                    TargetPath = "media/series/demo"
                    Backend = "minio"
                    S3Storage = "1"
                    ClientExecutablePath = "C:\Tools\mc.exe"
                }

                $result = Invoke-MediaUploadWorker -StoragePlan $storagePlan -Episode "01" -SourcePath "D:\input\01.mkv" -DryRun

                $result.Success | Should -Be $true
                $result.CommandLine | Should -Match "mc\.exe"
            }
        }
    }
}
