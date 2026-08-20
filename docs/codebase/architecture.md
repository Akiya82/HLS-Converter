# Architecture Map

## Entry Points

- `Convert.HardSub.ps1` is a thin wrapper that forwards bound parameters to `Invoke-HlsConversion`.
- `Convert.Single.ps1` is a thin wrapper that forwards bound parameters to `Invoke-HlsSingleWorkflow`.
- `Convert.Queue.ps1` is a thin wrapper that forwards bound parameters to `Invoke-HlsQueueWorkflow`.

The wrappers should stay thin. Reusable behavior belongs in modules.

## Module Ownership

- `Modules/Hls-Converter.psm1`
  Owns the top-level orchestration workflows, prompt/input handling, queue discovery, media matching, audio/subtitle selection, output path building, ffprobe metadata discovery for both source and selected external audio, and ffmpeg/HLS conversion decisions.
- `Modules/Media-Storage.psm1`
  Owns storage backend normalization, upload plan construction, plan resolution, and the standardized upload result shape used by synchronous and background uploads.
- `Modules/Upload-Queue.psm1`
  Owns background upload job creation, job result collection, queue draining, and upload slot limiting.
- `Modules/Minio-Utilities.psm1`
  Owns MinIO client resolution, external process execution, MinIO copy commands, and some legacy playlist or metadata helpers.
- `Modules/YandexS3.psm1`
  Owns Yandex Object Storage upload execution and expiration timestamp generation.
- `Modules/Path-Utilities.psm1`
  Owns path cleanup, quoting, escaping, and ffmpeg-specific path normalization helpers.
- `Modules/FFmpegConstructor.psm1`
  Owns a focused subtitle-burn helper. It is narrower than `Hls-Converter` and should stay specialized if retained.

## Dependency Directions

- `Convert.*.ps1` -> `Modules/Hls-Converter.psm1`
- `Modules/Hls-Converter.psm1` -> `Modules/Path-Utilities.psm1`
- `Modules/Hls-Converter.psm1` -> `Modules/Media-Storage.psm1`
- `Modules/Hls-Converter.psm1` -> `Modules/Upload-Queue.psm1`
- `Modules/Upload-Queue.psm1` -> `Modules/Media-Storage.psm1`
- `Modules/Media-Storage.psm1` -> `Modules/Minio-Utilities.psm1`
- `Modules/Media-Storage.psm1` -> `Modules/YandexS3.psm1`
- `Modules/Minio-Utilities.psm1` -> `Modules/Path-Utilities.psm1`
- `Modules/FFmpegConstructor.psm1` -> `Modules/Path-Utilities.psm1`

Keep dependencies flowing inward from entrypoints to helpers. Avoid moving orchestration logic into wrappers.

## Main Workflows

### Conversion Only

`Convert.HardSub.ps1` calls `Invoke-HlsConversion`, which:

- normalizes prompt and parameter input
- resolves storage and media settings early
- determines audio, subtitle, and encoding behavior
- resolves the selected audio source metadata before deciding copy vs re-encode behavior

External audio files are treated like internal ones: `Select-ExternalAudioIndex` probes the file and prompts for a track when it holds more than one (skipped when `-ExternalAudioIndex` is given or the run is non-interactive), and `Resolve-SelectedAudioSource` maps the chosen track by its ordinal among the file's audio streams (`1:a:N`) instead of assuming the first one. `Invoke-HlsQueueWorkflow` asks once for the first episode and reuses `Resolve-AudioStreamSelection` to find the equivalent track in each episode's matched audio file, warning when it falls back from an exact index match.
- builds output paths and ffmpeg command shape
- returns machine-consumable output plus a final `HlsConvertResult`

When `-UseAbr` is enabled (movie media type only), `Get-AbrVariantPlan` is a pure helper that builds a variant ladder from the source height: the original height plus up to two lower rungs from the fixed [2160, 1440, 1080, 720, 480, 360] list, or a single rung with a warning if no lower rung exists. `Invoke-HlsConversion` then builds one ffmpeg invocation for the whole ladder: a `-filter_complex` graph splits and scales the decoded video per variant, the original variant is stream-copied when the source is already AVC 8-bit and no re-encode/hardsub is requested (otherwise it is encoded like the lower rungs), and `-var_stream_map` (as `v:N,a:N`) ties the variants together into `master.m3u8`, muxing the audio into every variant so each variant playlist is self-contained — VRChat/AVPro-based players do not read a separate EXT-X-MEDIA audio rendition group.

### Conversion Plus Synchronous Upload

`Convert.Single.ps1` calls `Invoke-HlsSingleWorkflow`, which:

- delegates conversion to `Invoke-HlsConversion`
- extracts the final `HlsConvertResult`
- calls `Invoke-MediaStorageUpload` for the resolved storage plan
- returns the conversion result after a successful upload

### Queue Conversion Plus Background Upload

`Convert.Queue.ps1` calls `Invoke-HlsQueueWorkflow`, which:

- discovers queue candidates from the first media file
- derives per-episode output paths and optional external media matches
- runs `Invoke-HlsConversion` item by item
- schedules background uploads through `Start-UploadJob`
- drains upload jobs through `Receive-CompletedUploadJob` and `Wait-ForUploadSlot`
- fails the workflow if conversion fails or any background upload finishes unsuccessfully

## Storage Boundaries

- Storage backend selection is normalized in `Get-MediaStorageBackend`.
- `Get-MediaStoragePlan` produces the storage-specific folder and target information used later by uploads.
- `Resolve-MediaStoragePlan` fills missing derived properties before upload execution.
- MinIO uploads use `SyncBucketFiles`.
- Yandex uploads use `UploadYandexS3Parallel`.

If a change affects bucket naming, alias resolution, target path shape, or upload result fields, inspect `Modules/Media-Storage.psm1` first and then the provider module.

## Test Map

- `Tests/Hls-Converter.Tests.ps1`
  Covers module import, import-time naming warnings, selected internal helper contracts through `InModuleScope`, the internal ffprobe wrapper contract, and the shared single-item conversion/upload orchestration path.
- `Tests/ScriptAnalyzer.Tests.ps1`
  Covers repository lint enforcement for `Convert.*.ps1` and `Modules/*.psm1` through the shared Pester 5 test entrypoint.
- `Tests/Media-Storage.Tests.ps1`
  Covers storage plan resolution and standardized upload worker behavior for MinIO paths.
- `Tests/Minio-Utilities.Tests.ps1`
  Covers MinIO client path resolution and MinIO process result handling.
- `Tests/Upload-Queue.Tests.ps1`
  Covers job creation, completed job collection, and queue slot waiting behavior.

Coverage is strongest around orchestration, storage planning, MinIO process invocation, upload queue behavior, internal ffprobe-mediated media inspection, and production PowerShell linting. It is weaker around full ffmpeg conversion details, Yandex upload behavior, and legacy helpers.
