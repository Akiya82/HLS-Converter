# Codebase Navigation

This section is the internal navigation guide for the repository. It is written for agents first and for human contributors second.

Start here before reading large implementation files.

## Recommended Reading Order

1. Read [`architecture.md`](./architecture.md) to identify the workflow entrypoints, module boundaries, and dependency directions.
2. Read [`maintenance.md`](./maintenance.md) to see which docs must be updated when behavior changes.
3. Open the smallest relevant implementation file after the workflow or subsystem has been identified.

## Where To Start By Task

- Conversion orchestration: start with `Convert.HardSub.ps1`, `Convert.Single.ps1`, `Convert.Queue.ps1`, then `Modules/Hls-Converter.psm1`.
- Storage planning or upload behavior: start with `Modules/Media-Storage.psm1`, then `Modules/Minio-Utilities.psm1` or `Modules/YandexS3.psm1`.
- Background upload queue behavior: start with `Modules/Upload-Queue.psm1`.
- Path normalization and ffmpeg path handling: start with `Modules/Path-Utilities.psm1`.
- Subtitle-specific ffmpeg helper behavior: start with `Modules/FFmpegConstructor.psm1`.
- Test expectations and current coverage: start with the test map in [`architecture.md`](./architecture.md).

## What This Documentation Covers

- Public entrypoints and the workflows they trigger
- Module responsibilities and dependency directions
- Main execution flows for conversion and upload
- Current automated test coverage boundaries

## What This Documentation Does Not Cover

- End-user CLI setup and examples in `README.md`
- Exhaustive function-by-function API reference
- Provider setup instructions outside the current repository code
