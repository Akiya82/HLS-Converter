Describe 'PSScriptAnalyzer' {
    BeforeAll {
        $script:repoRoot = Split-Path -Path $PSScriptRoot -Parent
        $script:settingsPath = Join-Path $script:repoRoot 'PSScriptAnalyzerSettings.psd1'
        $script:targetFiles = @(
            Get-ChildItem -Path (Join-Path $script:repoRoot 'Modules') -Filter '*.psm1' -File | Sort-Object FullName
            Get-ChildItem -Path $script:repoRoot -Filter 'Convert.*.ps1' -File | Sort-Object FullName
        )
        $script:analyzerModulePath = $null
        $availableModule = Get-Module -ListAvailable -Name PSScriptAnalyzer | Sort-Object Version -Descending | Select-Object -First 1
        if ($availableModule) {
            $script:analyzerModulePath = $availableModule.Path
            return
        }

        $candidatePaths = @(
            (Join-Path $HOME 'Documents\PowerShell\Modules\PSScriptAnalyzer')
            (Join-Path $HOME 'OneDrive\Documents\PowerShell\Modules\PSScriptAnalyzer')
            (Join-Path $HOME 'OneDrive\Документы\Powershell\Modules\PSScriptAnalyzer')
        )

        foreach ($candidatePath in $candidatePaths) {
            if (-not (Test-Path -LiteralPath $candidatePath)) {
                continue
            }

            $manifest = Get-ChildItem -Path $candidatePath -Filter 'PSScriptAnalyzer.psd1' -Recurse -File -ErrorAction SilentlyContinue |
                Sort-Object FullName |
                Select-Object -First 1

            if ($manifest) {
                $script:analyzerModulePath = $manifest.FullName
                break
            }
        }
    }

    It 'has a repository analyzer settings file' {
        Test-Path -LiteralPath $script:settingsPath | Should -Be $true
    }

    It 'analyzes production PowerShell files without diagnostics' {
        $script:analyzerModulePath | Should -Not -BeNullOrEmpty
        Import-Module $script:analyzerModulePath -Force -ErrorAction Stop
        $script:targetFiles.Count | Should -BeGreaterThan 0

        $diagnostics = foreach ($targetFile in $script:targetFiles) {
            Invoke-ScriptAnalyzer -Path $targetFile.FullName -Settings $script:settingsPath -Severity @('Error', 'Warning')
        }
        if ($diagnostics) {
            $formattedDiagnostics = $diagnostics | ForEach-Object {
                '{0} {1}:{2} {3}' -f $_.RuleName, (Split-Path -Path $_.ScriptPath -Leaf), $_.Line, $_.Message
            }
            throw ($formattedDiagnostics -join [Environment]::NewLine)
        }

        $diagnostics | Should -BeNullOrEmpty
    }
}
