# Developing LRExportHEIC

[![CI](https://github.com/YoungCatChen/LRExportHEIC/actions/workflows/ci.yml/badge.svg)](https://github.com/YoungCatChen/LRExportHEIC/actions/workflows/ci.yml)

## How does it work?

The preferred path is an Export Service Provider (`ServiceProvider.lua`),
which owns the final destination and writes real `.heic` files. The older
Export Filter Provider (`FilterProvider.lua`) remains available for existing
presets. Both use `Dialog.lua` for settings and `Core.lua` for rendering,
encoding, and cleanup. Adaptive HDR starts one additional render session for
the whole batch; the encoder consumes the two TIFFs for each photo in turn.

In service mode:

- `updateExportSettings` saves the user's destination, naming, collision, and
  catalog choices and directs the primary render to Lightroom's temporary
  folder. A sequence prefix disambiguates staging names; Lightroom still
  expands the user's naming tokens. “Choose folder later” is resolved by
  Lightroom before session initialization.
- Before rendering, the service allocates batch-distinct names and, if needed,
  prompts once with the existing files. It allocates again under the chosen
  policy, reserving names even for skipped photos and protecting every source.
- Each staging TIFF is encoded to its final path and deleted; the HEIC is then
  added to the catalog if requested.

In filter mode, `filterSettings` makes Lightroom render the primary TIFF
into a batch working directory, and the encoded HEIF data is
written to the path Lightroom requested.

Details shared by both modes:

- Without “Keep intermediate files”, each photo's working directory is
  temporary. With it, the inputs, encoder log, and settings dumps are kept in
  `<output>-intermediates/`.
- The primary rendition, and the HDR alternate when needed, are rendered as
  TIFF files:
  - SDR export requests a 16-bit TIFF in the selected output gamut, independent
    of the requested HEIF bit depth.
  - Adaptive HDR export requests separate 16-bit SDR and HDR TIFF renditions in
    corresponding color spaces. The HDR rendition uses Lightroom's PQ encoding
    rather than its 32-bit extended-linear representation. The known pairs are
    `sRGB`/`sRGB_hdr`, `DisplayP3`/`p3_hdr`, and
    `Rec2020`/`Rec2020_hdr`. These are the same three HDR spaces exposed by
    Lightroom's built-in export UI.
- ExportHEIC uses a helper executable (`ConvertToHeic`) to encode the
  intermediate rendition or renditions in memory, inferring output color spaces
  directly from the input ICC profiles. For adaptive HDR, it computes a
  strip-streamed RGB ISO 21496-1 gain map on Metal (subsampling to 1/2x under
  tight quality budgets), hardware-encodes both primary and gain-map streams via
  VideoToolbox, and muxes the `tmap` and `altr` boxes in Swift. File-size search
  reuses the prepared gain-map buffer across in-memory probes and writes only
  the winning container atomically to disk.
- After encoding, the helper uses ImageIO's lossless image-source copy to merge
  EXIF and XMP, including IPTC fields represented in XMP, from the primary
  Lightroom rendition. This preserves the primary HEVC bitstream and gain map
  while honoring metadata and privacy filtering that Lightroom already
  applied. The XMP `dc:format` value is updated from `image/tiff` to
  `image/heic`.
- The SDK offers no custom file format or extension callback, so Lightroom's
  filename example in service mode still displays the staging `.tif`
  extension; a section at the top of the dialog explains this. Filter-mode
  files keep Lightroom's extension, normally `.jpg`.

Note that the helper executable is hidden inside a wrapper app,
`ConverterWrapper.app`. It provides no difference on functionality, but is
required by Apple to perform notarization where security checks are performed.

## History

This repository originally came from a fork of
[milch/LRExportHEIC](https://github.com/milch/LRExportHEIC).
They share the same functonality, but the plugin this repo produces can go
through Apple notarization that modern macOS expects.

Branch `upstream-main` keeps track of the origin’s `main` branch.

## Build for development / debugging purposes

Simply run `make debug`.

Install the development lint dependencies and run the checks with:

```sh
brew install lua luacheck stylua
make fmt
make lint
make test-lite
```

`make fmt` formats the Lua and Swift sources. `make lint` checks Lua 5.1
syntax, static analysis (`luacheck`), and formatting (`stylua`), Swift
formatting, shell syntax, and whitespace.
`make test-lite` runs `make test-converter` (`swift test`) and the localization
and versioning checks without requiring Lightroom Classic.

`make tools` builds `build-debug/heic-test-tool` (a link to the binary in
`tests/TestImageTool/`) with `xcrun swiftc`, without running tests. `make debug`
also builds it. For layout changes, run `make ui-screenshots` to refresh all 12
English/Chinese 2× PNGs in `tests/lua/work/screenshots/` with Lightroom open or closed.
Use `inspect` for metadata and HDR JSON, `analyze` for a human-readable report
with optional external metadata tools, `compare` for RMSE/PSNR, and `extract`
for rendered layers. `verify-heic`, `encode-heic`, `diff-watermark`, and
`generate-fixtures` support reference and fixture workflows. See the
[CLI examples and output contracts](tests/README.md#image-diagnostics-cli).

On a Mac with Adobe Lightroom Classic installed, additional test targets are
available (see `tests/README.md`):

- `make test-lrc-lite` (`test-lite` + `test-lua` + `test-bridge` + `test-ui`,
  supports `FILTER=<substr>`): boots Lightroom Classic's Lua runtime and
  `Export.lrmodule` headlessly (validating CLI flags via
  `ConvertToHeic --dump-options` in `test-lua` and running full HEIF encoding in
  `test-bridge`) without launching the Lightroom GUI.
- `make test-e2e` (`KEEP_E2E_ARTIFACTS=1`), or `make test-all` (`test-lrc-lite`
  + `test-e2e`; requires Lightroom Classic to be closed): launches Lightroom
  Classic once against an isolated `/tmp` catalog via `-runLua`, exercises
  CameraRaw rendering, watermarks, EXIF/GPS privacy filtering, and catalog
  stacking, and restores Lightroom's global preferences afterward.
- `make clean-tests` removes generated test tools, fixtures, and pass stamps
  under `tests/` (`make clean-debug` cleans only `build-debug/` and `.build/`).

A quick build using `swift build` will start to build the swift files
under the `ConvertToHeic` directory, and a plugin with `.lrdevplugin`
will be generated under the `build-debug/` directory.
Lightroom Classic should be able to import it and use it.

Note that this plugin will only work on the computer that built it,
so it’s not suitable for distribution.
We didn’t do code-sign nor notarization in this debug build process,
while macOS’s default setting requires them to help with safety.
To build a package for distribution, see the section below.

## Build for distribution

TL;DR: install Xcode. Import the code-signing certificate and the notarization
credentials into your Keychain. Then run this command:

```sh
TEAM_ID=1111YOUR1TEAM1ID \
STORED_CRED=abc \
make release
```

If you have notarization credentials as a separate API key file,
run this command instead:

```sh
TEAM_ID=1111YOUR1TEAM1ID \
API_KEY_ID=1111YOUR1KEY1ID \
API_KEY_ISSUER=11111111-2222-3333-4444-5555555555 \
API_KEY_PATH=/path/to/your/authkey.p8 \
make release
```

### Step 0: Install Xcode

Just install [Xcode](https://apps.apple.com/us/app/xcode/id497799835),
and make sure `xcodebuild -version` prints a valid version.

### Step 1: Make your code signing certificate ready

Code signing is a macOS security technology that you use to certify that an app
was created by you, and a Developer ID Application certificate
with a private key will be needed.
If you already have one and can find it in the Keychain Access app
(shown as `Developer ID Application: [Your Name]` with a private key under it),
you are good to go, and can skip this step.

If you don’t, follow
[this guide](https://developer.apple.com/help/account/create-certificates/create-developer-id-certificates/)
to create a Developer ID Application certificate.
Don’t forget to import the created certificate to your Keychain.

### Step 2: Make the notarization credentials ready

Notarization is a process that you submit your Developer ID-signed software
to Apple, which then scans it and performs security checks.
Follow one of these two options to get the credentials ready:

#### Step 2 option A: App Specific Password

Follow [this guide](https://support.apple.com/en-us/102654) to get an
App Specific Password. Then run

```sh
xcrun notarytool store-credentials abc --apple-id your_apple_id@some_mail.com --team-id 1111YOUR1TEAM1ID
```

When prompted, enter the password you just got.
The profile “abc” can be changed to other meaningful names.
Just remember to change `STORED_CRED=abc` accordingly later.

#### Step 2 option B: App Store Connect API key

Follow
[this guide](https://developer.apple.com/documentation/appstoreconnectapi/creating-api-keys-for-app-store-connect-api#Generate-a-Team-Key-and-Assign-It-a-Role)
to generate a Team Key.
When prompted to select a “Role” or an “Access”, choose “App Manager”.

Save the key as a `.p8` file, the key ID string and the key issuer string.

### Step 3: Make a release build!

`make release` is the general idea to make a release build for distribution.
It runs three actions internally - build a code-signed macOS app, notarization,
and package it with the Lightroom plugin in Lua.

The first action requires a code signing certificate.
Assuming the certificate is already imported into your Keychain,
you would need to specify via a environment variables which certificate to use.

```sh
export TEAM_ID=1111YOUR1TEAM1ID
```

The second action, notarization, needs to know notarization credentials.

```sh
# If you did Step 2 Option A:
export STORED_CRED=abc

# Or, if you did Step 2 Option B:
export API_KEY_ID=1111YOUR1KEY1ID
export API_KEY_ISSUER=11111111-2222-3333-4444-5555555555
export API_KEY_PATH=/path/to/your/authkey.p8
```

After all environment variables are set, you may make a release build with:

```sh
make release
## OR ##
make release-build     # to just build and code-sign the app
make release-notarize  # to run notarization (after an app is built)
make release           # to package up a Lightroom plugin
```

Note that environment variables can be set in the same line of the command
for convenience, for example:

```sh
TEAM_ID=1111YOUR1TEAM1ID SOME_OTHER=env_vars make release-build
```

### Step 4: Done

The newly built plugin is at `build-release/ExportHEIC.lrplugin` as a directory.
Lightroom Classic should be able to import it and use it without any issue.

To distribute the plugin, copy the zip file at
`build-release/ExportHEIC.lrplugin.zip`.
