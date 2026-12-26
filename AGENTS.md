# Agent notes

Build, test, and architecture notes live in [`DEVELOP.md`](DEVELOP.md). Run
`make fmt`, `make lint`, and `make test-lrc-lite` (or `make test-lite` when
Lightroom Classic is not installed) before committing.

## Lua style

- Name module-level constants with simple values (strings, numbers) in
  `ALL_CAPS`, for example `ServiceSettings.STAGING_PREFIX`. Lookup tables and
  enum-like tables such as `Model.hdrModes` keep camelCase.
- Put each `---@class` annotation right before the code that first uses it. A
  module's own class goes right before `local Module = {}`.
- Keep values that only one module needs private to it, for example the
  converter path inside `ExportPlan`, instead of making callers pass them in.
- Only Export Service Providers read `hideSections`, `showSections`,
  `allowFileFormats`, and similar dialog fields. Lightroom ignores them on an
  Export Filter Provider.
