# Developing LRExportHEIC

[![CI](https://github.com/YoungCatChen/LRExportHEIC/actions/workflows/ci.yml/badge.svg)](https://github.com/YoungCatChen/LRExportHEIC/actions/workflows/ci.yml)

## How does it work?

The plugin creates what the Lightroom SDK calls an “Export post-process action”
or an “Export Filter Provider”. As the name suggests, it allows the plugin to
run some code after Lightroom has completed the initial processing of the image.
Here is roughly what happens:

- Lightroom renders the image according to the user’s settings.
- This plugin (ExportHEIC) starts executing and is provided with a list of
  images and their export settings.
- ExportHEIC creates a per-rendition working directory and asks Lightroom to
  render the encoder inputs into it. According to the Lightroom SDK guide, the
  plugin then becomes responsible for placing the final image in the originally
  requested location and cleaning up the working directory.
  - SDR export requests a 16-bit TIFF in the selected output gamut, independent
    of the requested HEIF bit depth.
  - Adaptive HDR export requests separate 16-bit SDR and HDR TIFF renditions in
    corresponding color spaces. The HDR rendition uses Lightroom's PQ encoding
    rather than its 32-bit extended-linear representation. The known pairs are
    `sRGB`/`sRGB_hdr`, `DisplayP3`/`p3_hdr`, and
    `Rec2020`/`Rec2020_hdr`. These are the same three HDR spaces exposed by
    Lightroom's built-in export UI.
- ExportHEIC uses a helper executable to encode the intermediate rendition or
  renditions as an HEIC file. The helper can write either rendition as the
  selected 8-bit or 10-bit primary. For adaptive HDR, it supplies the authored
  SDR and HDR pair to ImageIO during the final encode so ImageIO derives and
  compresses an RGB ISO gain map. It does not synthesize the SDR rendition by
  tone-mapping HDR. File-size search repeats this native final encoding at each
  candidate quality.
- After encoding, the helper uses ImageIO's lossless image-source copy to merge
  EXIF and XMP, including IPTC fields represented in XMP, from the primary
  Lightroom rendition. This preserves the primary HEVC bitstream and gain map
  while honoring metadata and privacy filtering that Lightroom already
  applied. The XMP `dc:format` value is updated from `image/tiff` to
  `image/heic`.
- The encoded HEIF file is written to the exact destination path supplied by
  Lightroom. Its filename therefore normally retains a `.jpg` extension even
  though the file contents are HEIF; changing the path would leave Lightroom's
  requested rendition unsatisfied.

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
brew install lua stylua
make fmt
make lint
make test
```

`make fmt` formats the Lua and Swift sources. `make lint` checks Lua 5.1
syntax and formatting, Swift formatting, shell syntax, and whitespace.
`make test` runs the Swift test suite.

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
