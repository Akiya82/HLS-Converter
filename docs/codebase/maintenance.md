# Maintenance Rules

## When To Update These Docs

Update `docs/codebase/` in the same task when a code change modifies any of the following:

- which entrypoint owns a workflow
- which module owns a responsibility
- dependency direction between modules
- conversion, upload, or queue call flow
- parameter, result, or shared object contracts used across modules
- storage backend behavior, path building, alias or bucket resolution
- test coverage boundaries or the meaning of a test file

Small refactors that do not change navigation, ownership, or behavior do not require doc edits.

## How To Use The Docs During Implementation

- Read `README.md` only for user-facing behavior, setup, and CLI examples.
- Read `docs/codebase/README.md` first for internal orientation.
- Use `architecture.md` to choose the smallest correct implementation surface before opening code files.
- Update these docs before finishing a task if they became stale while tracing or changing code.

## File Responsibilities

- `docs/codebase/README.md`
  Entry index and starting points for agents and contributors.
- `docs/codebase/architecture.md`
  Canonical map of entrypoints, module ownership, dependency directions, workflows, and test coverage.
- `docs/codebase/maintenance.md`
  Rules for when and how to maintain the code-navigation docs.

## Review Checklist

- Every public `Convert.*.ps1` entrypoint is still mapped to the correct workflow.
- Every module in `Modules/` still has an accurate one-paragraph responsibility.
- Workflow descriptions still match the actual conversion, upload, and queue orchestration.
- Test coverage notes still match the current Pester files and their intent.
- `AGENTS.md` still points agents to `docs/codebase/` as the first stop for code orientation.
