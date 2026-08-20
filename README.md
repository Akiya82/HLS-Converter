# HLS-Converter

[🇷🇺 Русский](./docs/ru/README.md)

PowerShell 7 tooling for converting media files into HLS output and optionally uploading the result to MinIO or Yandex Object Storage.

## Status

This repository is structured for local Windows + PowerShell 7 workflows. The public entrypoints are:

- `Convert.HardSub.ps1` for conversion only
- `Convert.Single.ps1` for conversion + synchronous upload
- `Convert.Queue.ps1` for batch conversion + queued background uploads

## Requirements

- Windows
- PowerShell 7 (`pwsh`)
- `ffmpeg`
- `ffprobe`
- `mc.exe` for MinIO workflows
- `yc` CLI for Yandex Object Storage workflows
- Pester for tests
- PSScriptAnalyzer for lint checks

## Quick Start

Convert a single file without uploading:

```powershell
pwsh ./Convert.HardSub.ps1 `
  -NameMovie demo-show `
  -SourcePath 'D:\media\episode01.mkv' `
  -OutputPath 'D:\out\episode01' `
  -TranscodeAc3ToAac `
  -S3Storage minio `
  -MediaType series `
  -BucketName example-media `
  -StorageAlias media `
  -DryRun `
  -NonInteractive
```

Convert and upload a single file:

```powershell
pwsh ./Convert.Single.ps1 `
  -NameMovie demo-show `
  -SourcePath 'D:\media\episode01.mkv' `
  -OutputPath 'D:\out\episode01' `
  -TranscodeAc3ToAac `
  -S3Storage minio `
  -MediaType series `
  -BucketName example-media `
  -StorageAlias media `
  -NonInteractive
```

Queue processing:

```powershell
pwsh ./Convert.Queue.ps1 `
  -FirstVideoPath 'D:\media\episode01.mkv' `
  -OutputPath 'D:\out\episode01' `
  -NameMovie demo-show `
  -TranscodeAc3ToAac `
  -S3Storage minio `
  -MediaType series `
  -BucketName example-media `
  -StorageAlias media
```

## Configuration

The public scripts accept storage-related inputs explicitly:

- `-S3Storage`: `minio`, `yandex`, `1`, or `2`
- `-BucketName`: object storage bucket name, used for Yandex targets
- `-StorageAlias`: MinIO alias/prefix, used for `mc.exe` targets
- `-ExpireDays`: expiration metadata window used by storage helpers
- `-MinioClientExecutablePath`: explicit path to `mc.exe`
- `-ExternalAudioIndex`: ffprobe stream index of the track to take from the external audio file; when omitted, interactive runs list the tracks and prompt for one (files with a single track are used as is), and non-interactive runs fall back to the preferred track (5.1, then stereo, then first)
- `-TranscodeAc3ToAac`: opt in to re-encode selected AC3 audio tracks as AAC instead of preserving current AC3 copy behavior when possible
- `-UseAbr`: movie-only opt-in for adaptive bitrate output; produces the source resolution plus up to 2 lower rungs (from the 2160/1440/1080/720/480/360 ladder) as a single multi-variant HLS master playlist with audio muxed into every variant (self-contained variants for VRChat/AVPro players); ignored for series/music, and skipped with a warning if the source has no lower rung available

Optional environment variables:

- `HLS_BUCKET_NAME`
- `HLS_STORAGE_ALIAS`
- `HLS_MINIO_CLIENT_PATH`

## Architecture

- `Modules/Hls-Converter.psm1` contains the public orchestration workflows and shared prompt logic.
- `Modules/Media-Storage.psm1` contains storage plan resolution and upload execution.
- `Modules/Upload-Queue.psm1` manages background upload jobs.
- `Modules/Minio-Utilities.psm1`, `Modules/YandexS3.psm1`, and `Modules/Path-Utilities.psm1` provide provider and path helpers.

The entrypoint scripts are intentionally thin wrappers around module functions.

## Testing

Run the Pester suite from the repository root:

```powershell
Invoke-Pester -Path .\Tests
```

The Pester suite includes `PSScriptAnalyzer` checks for `Convert.*.ps1` and `Modules/*.psm1`.
Install both test modules locally before running the suite:

```powershell
Install-Module Pester -Scope CurrentUser
Install-Module PSScriptAnalyzer -Scope CurrentUser
```

GitHub Actions provisions `ffprobe` explicitly on the `windows-2025` runner before executing the suite. Local development still requires `ffmpeg` and `ffprobe` to be available in `PATH`.

Current automated coverage focuses on:

- relative module loading
- storage plan resolution
- MinIO process invocation
- upload queue behavior
- shared single-item orchestration
- `ffprobe`-driven conversion logic through an internal module wrapper that is mocked in unit tests

## Notes

- Non-interactive mode is the intended automation path.
- Interactive prompts are still supported for local/manual use.
- Dry-run mode is useful for validating ffmpeg and upload commands before execution.
