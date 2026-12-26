# LRExportHEIC Test Suites

## Single Targets

- `make test-converter`: Runs `swift test` (`ConvertToHeic` + `HEIFEncoding`).
- `make test-lua [FILTER=<substr>]`: Runs `tests/lua/` inside Lightroom
  Classic's headless Lua runtime (`Export.lrmodule`), invoking real
  `ConvertToHeic --dump-options` to validate CLI options and input TIFFs without
  HEIF encoding overhead.
- `make test-bridge [FILTER=<substr>]`: Runs the 2 full HEIF encoding smoke
  tests in `tests/lua/` across the Lua-to-`ConvertToHeic` process boundary.
- `make test-e2e [KEEP_E2E_ARTIFACTS=1]`: Launches Lightroom Classic once via
  `-runLua` against an isolated `/tmp` catalog and restores user preferences.

## Composite Targets

- `make test-lite`: `test-converter` + `scripts/*_test.lua` + localization and
  versioning checks (no Lightroom Classic dependency; used in GitHub Actions).
- `make test-lrc-lite`: `test-lite` + `test-lua` + `test-bridge` (~2s, safe
  while Lightroom Classic is open on the desktop).
- `make test-all`: `test-lrc-lite` + `test-e2e`.

## Incremental Caching & Cleaning

Generated test binaries (`tests/TestImageTool/heic-test-tool`), fixtures
(`tests/fixtures/`), pseudo-bundle links (`tests/lua/Contents/`), and pass
stamps (`tests/.stamps/*.passed`) live under `tests/` and are gitignored:

- Editing `LRPlugin/*.lua` invalidates `test-lua`, `test-bridge`, `test-e2e`,
  and script tests while skipping `test-converter`.
- Editing `ConvertToHeic/` or `HEIFEncoding/` invalidates `test-converter`,
  `test-lua`, `test-bridge`, and `test-e2e` while skipping `test-scripts`.
- Force a re-run with `make -B <target>` or `make clean-test-stamps`; remove all
  generated test artifacts with `make clean-tests` (included in `make clean`,
  kept intact by `make clean-debug`).

## Maintaining Across Lightroom Classic Upgrades

`tests/lua/` acts as an in-place pseudo-bundle (`tests/lua/Contents/Info.plist`)
that symlinks `Contents/Frameworks` and **only**
`Contents/PlugIns/Export.lrmodule` from `LRC_APP` (never symlink all of
`PlugIns/`, or `AgToolkitLoader` will load unrelated `.lrmodule`s that conflict
with `mocks.lua`). `Export.lrmodule` itself is never mocked; `tests/lua/mocks.lua`
only mocks the `Ag*` boundary modules beneath it. If a major Lightroom Classic
upgrade fails in `test-lua`, follow the Lua traceback to mock any newly imported
`Ag*` methods in `tests/lua/mocks.lua`, and if `tests/lua/host.m` fails to link
or boot, inspect exported C symbols with `nm -gU` against `AgKernel` and
`AgSubstrate`.
