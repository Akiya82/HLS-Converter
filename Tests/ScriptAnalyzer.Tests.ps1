$repoRoot = Split-Path -Path $PSScriptRoot -Parent
$settingsPath = Join-Path $repoRoot 'PSScriptAnalyzerSettings.psd1'
$targetFiles = @(
    Get-ChildItem -Path (Join-Path $repoRoot 'Modules') -Filter '*.psm1' -File | Sort-Object FullName
    Get-ChildItem -Path $repoRoot -Filter 'Convert.*.ps1' -File | Sort-Object FullName
)

function Get-ScriptAnalyzerModulePath {
    $availableModule = Get-Module -ListAvailable -Name PSScriptAnalyzer | Select-Object -First 1
    if ($availableModule) {
        return $availableModule.Path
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
            return $manifest.FullName
        }
    }

    return $null
}

Describe 'PSScriptAnalyzer' {
    It 'has a repository analyzer settings file' {
        Test-Path -LiteralPath $settingsPath | Should Be $true
    }

    It 'analyzes production PowerShell files without diagnostics' {
        $analyzerModulePath = Get-ScriptAnalyzerModulePath
        $analyzerModulePath | Should Not BeNullOrEmpty
        Import-Module $analyzerModulePath -Force -ErrorAction Stop
        $targetFiles.Count | Should BeGreaterThan 0

        $diagnostics = foreach ($targetFile in $targetFiles) {
            Invoke-ScriptAnalyzer -Path $targetFile.FullName -Settings $settingsPath -Severity @('Error', 'Warning')
        }
        if ($diagnostics) {
            $formattedDiagnostics = $diagnostics | ForEach-Object {
                '{0} {1}:{2} {3}' -f $_.RuleName, (Split-Path -Path $_.ScriptPath -Leaf), $_.Line, $_.Message
            }
            throw ($formattedDiagnostics -join [Environment]::NewLine)
        }

        $diagnostics | Should BeNullOrEmpty
    }
}
