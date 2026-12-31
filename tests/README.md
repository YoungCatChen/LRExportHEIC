# LRExportHEIC Test Suites

## Single Targets

- `make test-converter`: Runs `swift test` (`ConvertToHeic` + `HEIFEncoding`).
- `make test-lua [FILTER=<substr>]`: Runs `tests/lua/` inside Lightroom
  Classic's headless Lua runtime (`Export.lrmodule`), invoking real
  `ConvertToHeic --dump-options` to validate CLI options and input TIFFs without
  HEIF encoding overhead.
- `make test-bridge [FILTER=<substr>]`: Runs full HEIF encoding and diagnostic smoke
  tests in `tests/lua/` across the Lua-to-`ConvertToHeic` process boundary.
- `make test-ui`: Renders the real Cocoa `AgUI` / `LrView` dialog sections
  offscreen (hidden window, zero Screen Recording permissions) in both English
  (`600 pt`) and Simplified Chinese (`760 pt`) into
  `tests/lua/work/screenshots/`, verifying zero horizontal clipping and live
  field-editor typing behavior.
- `make test-e2e [KEEP_E2E_ARTIFACTS=1]`: Launches Lightroom Classic once via
  `-runLua` against an isolated `/tmp` catalog and restores user preferences.
- `make ui-screenshots`: Always regenerates all 12 English/Chinese 2× PNGs in
  `tests/lua/work/screenshots/`, even if `test-ui` is already stamped. You can
  leave Lightroom open. Set `LRC_APP` to select an installation.

## Composite Targets

- `make test-lite`: `test-converter` + localization and
  versioning checks (no Lightroom Classic dependency; CI fallback when
  `LRC_CI_FIXTURE_KEY` is unavailable).
- `make test-lrc-lite`: `test-lite` + `test-lua` + `test-bridge` + `test-ui`
  (~2s locally, safe while Lightroom Classic is open on the desktop; runs across
  Lightroom Classic `15.0`, `15.6`, and `16.1` in GitHub Actions via
  `scripts/lrc_ci_fixture.sh` and the `ci-fixtures-v1` release assets).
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

Set `LRC_APP=/path/to/Lightroom.app` to select a version. Run
`make clean-test-stamps` between versions so cached passes do not mask a run.

To add a newer Lightroom Classic version (e.g. `16.2`) to GitHub Actions CI:

```sh
LRC_CI_FIXTURE_KEY="$(security find-generic-password -a LRExportHEIC -s LRC_CI_FIXTURE_KEY -w)" \
  scripts/lrc_ci_fixture.sh pack "/path/to/LrC-16.2.app" /tmp/lrc-16.2.tar.zst.enc
gh release upload ci-fixtures-v1 /tmp/lrc-16.2.tar.zst.enc
```

Then append `16.2` to `LRC_VERSIONS` in `.github/workflows/ci.yml`.

## Image diagnostics CLI

Build just the CLI with `make tools`, or build it alongside the plugin with
`make debug`. Both expose `build-debug/heic-test-tool` without running tests. The tool
uses ImageIO, Core Image, and the project's encoder sources directly; it has no
Swift Package Manager dependencies. Examples below use
`tool=build-debug/heic-test-tool`.

| Command | Output |
| --- | --- |
| `$tool inspect a.heic b.tif` | JSON array, one entry per path: existence and SHA-256, geometry, bit depth, ICC profile, EXIF/IPTC/XMP/GPS, ISO gain map, and decoded headroom. `renditions` contains rendition classification, declared headrooms, gain-map details, and SDR highlight statistics. |
| `$tool analyze [--json] a.heic [b.tif]` | Single-image report, or two inspections plus their comparison. Text output includes `file` and, when installed, `exiftool`, `heif-info`, or `jxlinfo`. |
| `$tool compare [--json] --rendition both a.heic b.heic` | Normalized RGB RMSE and PSNR in encoded sRGB (SDR) and BT.2100 PQ (HDR). Use `--linear-sdr` for normalized linear sRGB. `auto` compares common renditions; `sdr`, `hdr`, and `both` require the named renditions. No resize, crop, or implicit tone mapping. |
| `$tool extract --output-dir layers a.heic` | Writes available `primary-sdr.png`, `gain-map.png`, and 16-bit `hdr-pq.png`. Use `--tiff` for 16-bit TIFF layers and `--force` to replace existing layers. |
| `$tool verify-heic --sdr-reference sdr.tif --hdr-reference hdr.tif a.heic` | Requires adaptive HDR; reports independent SDR and HDR comparisons (`--json` supported). |
| `$tool encode-heic --sdr sdr.tif --hdr hdr.tif --output a.heic` | Encodes and checks an adaptive gain map. Supports `--quality 0...1`, `--output-bit-depth 8\|10`, and `--force`. |
| `$tool diff-watermark control.heic watermarked.heic` | JSON top/bottom SDR and HDR RMSE for the watermark tests. |
| `$tool generate-fixtures tests/fixtures` | Builds the Lua and E2E fixture trees and source-hash manifest. |
