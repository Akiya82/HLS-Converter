function Format-FilePath {
    param([string]$Path)
    # ������� ������� �������, ����������� ���� � �������� ����� ����� �� �������� ��� Windows
    $Path = $Path.Trim('"') -replace '/', '\'
    # ��������� ������� ������ (ffmpeg/ffprobe ���������)
    return $Path
}
#Requires -Version 7
function Add-QuotesInPath {
    param([string]$Path)
    # ��������� �������, ���� �� ���
    if ($Path -notmatch '^".*"$') {
        return "`"$Path`""
    }
    return $Path
}
function DeleteQuotesInPath {
    param([string]$Path)
    # ������� ������� �������, ���� ��� ����
    return $Path.Trim('"')
}
function BackslashesPath {
    param([string]$Path)
    return $Path -replace '\\', '\\' -replace ':', '\:'
}
function UnbackslashesPath {
    param([string]$Path)
    if ([string]::IsNullOrEmpty($Path)) { return $Path }
    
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
    param([string]$Path)
    return $(UnbackslashesPath $(DeleteQuotesInPath $Path))
}
function Convert-PathForFFmpegExec {
    param([string]$Path)
    return $Path
}
function Convert-PathForFFmpegSubtitres {
    param([string]$Path)
    return $(BackslashesPath $(DeleteQuotesInPath $Path))
}
function Test-FileExists {
    param(
        [string]$Path,
        [switch]$Debug
        )

    $normalizedPath = $(UnbackslashesPath $(DeleteQuotesInPath $Path))
    if ($Debug) { Write-Host $normalizedPath -ForegroundColor Yellow }
    try {
        if ([System.IO.Directory]::Exists($normalizedPath)) {
            return $true
        } else {
            return $false
        }
    }
    catch {
        Write-Warning "�� ������� ��������� ������������� �����: $Path"
        Write-Error "������: $_"
        return $false
    }
}