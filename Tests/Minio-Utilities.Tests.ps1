$modulePath = "D:\Repositories\Apps\HLS-Converter\Modules\Minio-Utilities.psm1"
Remove-Module Minio-Utilities -ErrorAction SilentlyContinue
Import-Module $modulePath -Force

Describe "Minio-Utilities" {
    InModuleScope Minio-Utilities {
        Context "Resolve-MinioClientPath" {
            It "returns mc.exe from Get-Command when available" {
                Mock Get-Command { [pscustomobject]@{ Source = "C:\Tools\mc.exe" } }
                Mock Test-Path { $false }

                $result = Resolve-MinioClientPath

                $result | Should Be "C:\Tools\mc.exe"
                Assert-MockCalled Get-Command -Exactly 1
            }

            It "falls back to default path when Get-Command does not resolve mc.exe" {
                Mock Get-Command { $null }
                Mock Test-Path {
                    param($LiteralPath)
                    $LiteralPath -eq "C:\Users\misha\AppData\Local\Minio\bin\mc.exe"
                }

                $result = Resolve-MinioClientPath

                $result | Should Be "C:\Users\misha\AppData\Local\Minio\bin\mc.exe"
            }

        }

        Context "SyncBucketFiles" {
            It "uses explicit mc.exe path and returns successful process result" {
                Mock Start-Process { [pscustomobject]@{ ExitCode = 0 } }
                Mock Get-Content { @() }
                Mock Remove-Item { }

                $result = SyncBucketFiles -LocalPath "D:\out" -UploadPath "spaceyard/series/demo" -ClientExecutablePath "C:\Tools\mc.exe"

                $result.Success | Should Be $true
                $result.ExitCode | Should Be 0
                $result.CommandLine | Should Match "mc\.exe"
                Assert-MockCalled Start-Process -Exactly 1 -ParameterFilter {
                    $FilePath -eq "C:\Tools\mc.exe" -and
                    $ArgumentList[0] -eq "cp" -and
                    $ArgumentList[1] -eq "--recursive"
                }
            }

            It "returns a descriptive mc upload error when process exit code is non-zero" {
                Mock Start-Process { [pscustomobject]@{ ExitCode = 5 } }
                Mock Get-Content { "boom" }
                Mock Remove-Item { }

                $result = SyncBucketFiles -LocalPath "D:\out" -UploadPath "spaceyard/series/demo" -ClientExecutablePath "C:\Tools\mc.exe"

                $result.Success | Should Be $false
                $result.ExitCode | Should Be 5
                $result.ErrorMessage | Should Match "mc upload"
            }
        }
    }
}
