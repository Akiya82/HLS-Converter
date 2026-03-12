# Contributing

## Development Setup

1. Install PowerShell 7.
2. Ensure `ffmpeg` and `ffprobe` are available in `PATH`.
3. Install the storage CLI you plan to use:
   - `mc.exe` for MinIO
   - `yc` for Yandex Object Storage
4. Install the PowerShell test modules if they are not already available:

```powershell
Install-Module Pester -Scope CurrentUser
Install-Module PSScriptAnalyzer -Scope CurrentUser
```

## Local Workflow

Run tests before opening a pull request:

```powershell
Invoke-Pester -Path .\Tests
```

This command also runs `PSScriptAnalyzer` against `Convert.*.ps1` and `Modules/*.psm1`.
The repository test suite targets Pester 5 syntax and behavior.

GitHub Actions provisions `ffprobe` on the `windows-2025` runner before running the suite. Local development still requires `ffmpeg` and `ffprobe` in `PATH`.

Use dry-run mode when validating conversion or upload changes:

```powershell
pwsh ./Convert.Single.ps1 -DryRun -NonInteractive ...
```

## Coding Expectations

- Target PowerShell 7.
- Prefer repo-relative module imports via `$PSScriptRoot`.
- Keep scripts thin and reusable logic inside modules.
- Avoid introducing personal infrastructure defaults.
- Add tests for behavior changes, not just happy paths.

## Pull Requests

Please include:

- a short summary of the change
- the reason for the change
- verification steps you ran
- any known limitations or follow-up work

If the change affects public usage, update `README.md`.
