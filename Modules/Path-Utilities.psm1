#Requires -Version 7

function Format-FilePath {
    [CmdletBinding()]
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $Path
    }

    return $Path.Trim('"') -replace '/', '\'
}

function Add-QuotesInPath {
    [CmdletBinding()]
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return '""'
    }

    if ($Path -match '^".*"$') {
        return $Path
    }

    return "`"$Path`""
}

function DeleteQuotesInPath {
    [CmdletBinding()]
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $Path
    }

    return $Path.Trim('"')
}

function BackslashesPath {
    [CmdletBinding()]
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $Path
    }

    return $Path -replace '\\', '\\' -replace ':', '\:'
}

function UnbackslashesPath {
    [CmdletBinding()]
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $Path
    }

    try {
        if ($Path -match '[\\\$\^\*\+\?\{\}\(\)\|\[\]]') {
            return [regex]::Unescape($Path)
        }

        return $Path
    }
    catch {
        return $Path
    }
}

function Convert-PathForFFmpeg {
    [CmdletBinding()]
    param([string]$Path)

    return UnbackslashesPath (DeleteQuotesInPath $Path)
}

function Convert-PathForFFmpegExec {
    [CmdletBinding()]
    param([string]$Path)

    return $Path
}

function Convert-PathForFFmpegSubtitle {
    [CmdletBinding()]
    param([string]$Path)

    return BackslashesPath (DeleteQuotesInPath $Path)
}

function Test-HlsPath {
    [CmdletBinding()]
    param([string]$Path)

    $normalizedPath = UnbackslashesPath (DeleteQuotesInPath $Path)
    Write-Debug "Checking path existence: $normalizedPath"

    try {
        return [System.IO.Directory]::Exists($normalizedPath) -or [System.IO.File]::Exists($normalizedPath)
    }
    catch {
        Write-Warning "Failed to verify path existence: $Path"
        Write-Error "Path validation error: $_"
        return $false
    }
}

Export-ModuleMember -Function Format-FilePath, Add-QuotesInPath, DeleteQuotesInPath, BackslashesPath, UnbackslashesPath, Convert-PathForFFmpeg, Convert-PathForFFmpegExec, Convert-PathForFFmpegSubtitle, Test-HlsPath
