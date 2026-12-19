# LRExportHEIC

[English](README.md) · [简体中文](README.zh-CN.md)

_(Forked from [milch/LRExportHEIC](https://github.com/milch/LRExportHEIC).)_

A plugin to allow Lightroom Classic to export HEIC / HEIF files.

![Example Export Window](docs/assets/export-window.png)

### Why HEIC/HEIF over JPEG?

HEIC (High-Efficiency Image Container) is a modern image format based on HEIF
and the HEVC codec, offering smaller file sizes with less quality loss.
Introduced by Apple in 2017 as the default for iPhones, it is now supported by
major platforms and newer cameras like the Sony A7 IV and Canon R5.

There are two main benefits of HEIC/HEIF:

- A better compression algorithm, meaning either a lower file size for the same
  perceived quality (typically 50% smaller[^1]), or a higher quality image
  at the same file size[^2].
- 10-bit encoding support, allowing for a wider dynamic range and giving more
  latitude for further edits than the 8-bit JPEG.

## Installation

- Download the ZIP file from the
  [latest release](https://github.com/YoungCatChen/LRExportHEIC/releases/latest).
  - Alternatively, download it from
    [Adobe Exchange](https://exchange.adobe.com/apps/cc/108244/export-heic-heif).
- Unzip it to reveal the `ExportHEIC.lrplugin` file. Place it in a place that
  you won’t delete.
- Open Lightroom Classic. From the `File` menu, open the `Plug-in Manager`.
- Click the `Add` button, and select the plugin wherever you saved it. Make sure
  it is enabled.

## Usage

- Select your photos and export as usual (for example, right-click and choose
  `Export`).
- At the top of the export dialog, set `Export To` to `Export HEIC`.
- The `File Settings` panel goes away, and a “HEIC Settings” panel shows up at
  the bottom. Pick a quality, or a file size limit, and the bit depth and
  color space you want.
- For HDR photos, turn on `HDR Output`. You can save an SDR image with an HDR
  gain map (recommended), or an HDR image only.

![Example image quality settings](docs/assets/by-quality.png)

![Example file-size settings](docs/assets/by-filesize.png)

- Click `Export`. You'll get `.heic` files wherever you told Lightroom to put
  them.

Good to know:

- The filename example in the dialog ends in `.tif`. That's expected:
  Lightroom renders a TIFF first, and the plugin turns it into HEIC. The files
  you get end in `.heic`.
- Export Location, File Naming, `Existing Files`, and `Add to This Catalog`
  (stacking included) work as usual, on the `.heic` files.
- Metadata comes along too. Whatever EXIF, XMP, and IPTC Lightroom would
  include under your Metadata settings ends up in the HEIC file.
- Don't insert the `Export HEIC` Post-Process Action at the same time.
  Lightroom greys out the `Export` button until you remove it.

Coming from v2.2 or earlier? The Post-Process Action still works for presets
that export to `Hard Drive`, but those files keep Lightroom's extension
(usually `.jpg`) even though they contain HEIC data. If an old preset has both
`Export To: Export HEIC` and the Post-Process Action, just remove the action.

## Compatibility

macOS only; okay on both Apple M1-M5 chips and Intel chips.

Because the CLI component is using macOS APIs to create the HEIC/HEIF file,
the only supported platform is macOS. Theoretically there should be nothing
preventing SDR export from working on earlier versions, but I have only
personally tested it on macOS Monterey (v12+). HDR HEIC export requires
macOS 15 or newer. It definitely won’t work on Windows.

I have tested the plugin to work with Lightroom Classic version v11 and newer.

## Development

Please refer to [`DEVELOP.md`](DEVELOP.md).

[^1]: Comparing JPEG vs HEIC: Which Is Best?
https://cloudinary.com/guides/image-formats/jpeg-vs-heic

[^2]: Comparison between JPEG, JPEG 2000, JPEG XR and HEIF.
https://commons.wikimedia.org/wiki/File:Comparison_between_JPEG,_JPEG_2000,_JPEG_XR_and_HEIF.png
