# Repository Guidelines

## Scope

This repository is a PowerShell 7 application for HLS conversion and storage upload workflows on Windows.

## Code Navigation Docs

- Treat `docs/codebase/` as the canonical navigation guide for internal code structure.
- Before reading large modules or tracing workflows, start with `docs/codebase/README.md` and follow the linked architecture notes.
- Use the codebase docs to locate the right entrypoint, module, or test file before opening implementation files in depth.

## Working Rules

- Prefer module changes over adding logic directly to `Convert.*.ps1`.
- Keep public entrypoints thin and push reusable behavior into `Modules/Hls-Converter.psm1` or provider-specific modules.
- Preserve non-interactive automation as the primary contract.
- Treat `Write-Output` as machine-consumable output and `Write-Host` as UI-only messaging.
- Avoid hardcoded machine-specific paths, aliases, bucket names, and usernames.

## Testing

- Run `Invoke-Pester -Path .\Tests` after code changes.
- Add or update Pester coverage when changing orchestration, storage, or path resolution behavior.

## Documentation

- Keep public docs in English.
- Update `README.md` and `CONTRIBUTING.md` when public CLI parameters or setup steps change.
- Update localized public docs such as `docs/*/README.md` in the same task when the corresponding English source changes.
- Keep code navigation docs in English under `docs/codebase/`.
- Update `docs/codebase/` in the same task when code changes affect architecture, workflow ownership, module responsibilities, internal call flow, parameter or result contracts, storage behavior, queue behavior, or test coverage boundaries.
- If code navigation docs are stale or incomplete for the task at hand, fix them as part of the change instead of working around them.
