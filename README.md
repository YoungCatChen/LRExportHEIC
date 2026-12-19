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
    [Adobe Exchange](https://exchange.adobe.com/apps/cc/108244/export-heic).
- Unzip it to reveal the `ExportHEIC.lrplugin` file. Place it in a place that
  you won’t delete.
- Open Lightroom Classic. From the `File` menu, open the `Plug-in Manager`.
- Click the `Add` button, and select the plugin wherever you saved it. Make sure
  it is enabled.

## Usage

- Select images and start the export like normal (e.g. Right click + Export).
- Select `Export HEIC` from the `Export To` menu at the top of the export
  dialog. Export is disabled while the `Export HEIC` Post-Process Action is
  also inserted.
- Lightroom's filename example may end in `.tif` because its SDK requires the
  service to request a supported intermediate format. The file written by this
  destination ends in `.heic`; the notice at the top of the dialog calls out
  this limitation.
- You will see a new panel named "HEIC settings" at the bottom. Note that the
  regular File Settings panel is hidden because its settings are replaced by
  the options in the “HEIC settings” panel.
- Adjust the settings based on desired quality or file-size. Optionally, adjust
  the bit depth and color space settings.
- Optionally enable `HDR Output` for HDR (high dynamic range) photos. The HDR
  mode can store an SDR (standard dynamic range) primary with an HDR gain map,
  or a native HDR primary without a map.

![Example image quality settings](docs/assets/by-quality.png)

![Example file-size settings](docs/assets/by-filesize.png)

- Click `Export`. Your export should proceed like normal, and you will find
  `.heic` files at the location you selected.
- Export location, file naming, `Existing Files`, and `Add to This Catalog`
  (including stacking) apply to the final `.heic` files.
- EXIF and XMP metadata, including IPTC fields represented in XMP, are copied
  from Lightroom's rendered file after Lightroom applies the selected metadata
  and privacy options.

The legacy `Export HEIC` Post-Process Action remains available for existing
presets that export to `Hard Drive`. Files created that way contain HEIF/HEIC
data but retain the extension assigned by Lightroom, normally `.jpg`.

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
