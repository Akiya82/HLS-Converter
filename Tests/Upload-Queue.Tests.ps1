$script:modulePath = Join-Path $PSScriptRoot '..\Modules\Upload-Queue.psm1'
Remove-Module Upload-Queue -ErrorAction SilentlyContinue
Import-Module $script:modulePath -Force

Describe "Upload-Queue" {

    It "imports without unapproved verb warnings" {
        $modulePath = Join-Path $PSScriptRoot '..\Modules\Upload-Queue.psm1'
        Remove-Module Upload-Queue -ErrorAction SilentlyContinue
        $importOutput = Import-Module $modulePath -Force -Verbose 4>&1 | Out-String
        $module = Get-Module Upload-Queue

        $module | Should -Not -BeNullOrEmpty
        $importOutput | Should -Not -Match "does not include an approved verb"
        $importOutput | Should -Not -Match "unapproved verbs"
    }

    InModuleScope Upload-Queue {
        Context "Start-UploadJob" {
            It "creates a background job record for the first upload item" {
                Mock Start-ThreadJob { [pscustomobject]@{ Id = 42; State = "Running"; ChildJobs = @() } }

                $conversionResult = [pscustomobject]@{
                    StoragePlan = [pscustomobject]@{
                        Backend = "minio"
                        OutputPath = "D:\out"
                        UploadPath = "media/series/demo"
                        TargetPath = "media/series/demo"
                        S3Storage = "1"
                        ClientExecutablePath = "C:\Tools\mc.exe"
                    }
                    SourcePath = "D:\input\01.mkv"
                    S3Storage = "1"
                }

                $jobInfo = Start-UploadJob -ConversionResult $conversionResult -EpisodeLabel "01.mkv"

                $jobInfo.Job.Id | Should -Be 42
                $jobInfo.Backend | Should -Be "minio"
                $jobInfo.TargetPath | Should -Be "media/series/demo"
                Assert-MockCalled Start-ThreadJob -Exactly 1
            }
        }

        Context "Receive-CompletedUploadJob" {
            It "removes completed jobs and appends results to the results list" {
                Mock Receive-Job {
                    [pscustomobject]@{
                        PSTypeName = "HlsUploadResult"
                        Episode = "01.mkv"
                        Backend = "minio"
                        SourcePath = "D:\input\01.mkv"
                        TargetPath = "media/series/demo"
                        Success = $true
                        ExitCode = 0
                        ErrorMessage = $null
                        CommandLine = ""
                        StartedAt = Get-Date
                        FinishedAt = Get-Date
                    }
                }

                $uploadJobs = [System.Collections.Generic.List[object]]::new()
                $uploadResults = [System.Collections.Generic.List[object]]::new()
                [void]$uploadJobs.Add([pscustomobject]@{
                    Job = [pscustomobject]@{ State = "Completed"; ChildJobs = @() }
                    Episode = "01.mkv"
                    SourcePath = "D:\input\01.mkv"
                    Backend = "minio"
                    TargetPath = "media/series/demo"
                })

                $collectedResults = Receive-CompletedUploadJob -UploadJobs $uploadJobs -UploadResults $uploadResults

                $collectedResults.Count | Should -Be 1
                $uploadResults.Count | Should -Be 1
                $uploadJobs.Count | Should -Be 0
            }
        }

        Context "Wait-ForUploadSlot" {
            It "waits for an active upload job and then clears it from the queue" {
                $job = Start-Job -ScriptBlock {
                    [pscustomobject]@{
                        PSTypeName = "HlsUploadResult"
                        Episode = "01.mkv"
                        Backend = "minio"
                        SourcePath = "D:\input\01.mkv"
                        TargetPath = "media/series/demo"
                        Success = $true
                        ExitCode = 0
                        ErrorMessage = $null
                        CommandLine = ""
                        StartedAt = Get-Date
                        FinishedAt = Get-Date
                    }
                }
                $uploadJobs = [System.Collections.Generic.List[object]]::new()
                $uploadResults = [System.Collections.Generic.List[object]]::new()
                [void]$uploadJobs.Add([pscustomobject]@{
                    Job = $job
                    Episode = "01.mkv"
                    SourcePath = "D:\input\01.mkv"
                    Backend = "minio"
                    TargetPath = "media/series/demo"
                })

                $results = Wait-ForUploadSlot -UploadJobs $uploadJobs -UploadResults $uploadResults -MaxParallelUploads 1

                $results.Count | Should -Be 1
                $uploadResults.Count | Should -Be 1
                $uploadJobs.Count | Should -Be 0
            }
        }
    }
}
